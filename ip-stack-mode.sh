#!/bin/sh
# Portable IP stack mode switcher.
# Modes:
#   full - IPv4 and IPv6 can both initiate outbound traffic.
#   ipv4 - IPv4 can initiate outbound traffic; IPv6 is inbound/reply only.
#   ipv6 - IPv6 can initiate outbound traffic; IPv4 is inbound/reply only.

set -eu

APP_NAME="ip-stack-mode"
INSTALL_PATH="/usr/local/sbin/${APP_NAME}.sh"
CONFIG_PATH="/etc/${APP_NAME}.conf"
SERVICE_PATH="/etc/systemd/system/${APP_NAME}.service"
RAW_URL="${IP_STACK_MODE_URL:-https://raw.githubusercontent.com/iKeilo/ip-stack-mode/main/ip-stack-mode.sh}"
CHAIN4="CODEX_IPV4_INBOUND_ONLY"
CHAIN6="CODEX_IPV6_INBOUND_ONLY"
NFT_TABLE="codex_ip_stack_mode"
BACKEND="${IP_STACK_BACKEND:-auto}"
LEGACY_SERVICE="ipv6-inbound-only.service"

usage() {
  cat <<EOF
Usage:
  $0                         Interactive mode
  $0 full                    Enable full dual-stack outbound
  $0 ipv4                    IPv4 outbound, IPv6 inbound/reply only
  $0 ipv6                    IPv6 outbound, IPv4 inbound/reply only
  $0 --backend auto|nft|iptables full|ipv4|ipv6
  $0 --install-deps [auto|nft|iptables]
  $0 --apply                 Apply saved mode from ${CONFIG_PATH}
  $0 --status                Show current saved mode and firewall rules
  $0 --uninstall             Remove rules and systemd persistence

Backend:
  auto      Prefer nftables when it is already in use or iptables is missing.
  nft       Use nftables directly.
  iptables  Use iptables/ip6tables.

EOF
}

need_root() {
  if [ "$(id -u)" != "0" ]; then
    echo "ERROR: please run as root." >&2
    exit 1
  fi
}

find_cmd() {
  command -v "$1" 2>/dev/null || true
}

install_packages() {
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y "$@"
  elif command -v yum >/dev/null 2>&1; then
    yum install -y "$@"
  elif command -v zypper >/dev/null 2>&1; then
    zypper --non-interactive install "$@"
  elif command -v apk >/dev/null 2>&1; then
    apk add --no-cache "$@"
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm "$@"
  else
    echo "ERROR: no supported package manager found. Please install nftables or iptables manually." >&2
    exit 1
  fi
}

install_deps() {
  REQUESTED="${1:-auto}"
  valid_backend "$REQUESTED" || {
    echo "ERROR: invalid backend: $REQUESTED" >&2
    exit 1
  }

  case "$REQUESTED" in
    nft|auto)
      if [ -z "$(find_cmd nft)" ]; then
        echo "Installing nftables..."
        install_packages nftables
      else
        echo "nftables is already available."
      fi
      ;;
    iptables)
      if [ -z "$(find_cmd iptables)" ] || [ -z "$(find_cmd ip6tables)" ]; then
        echo "Installing iptables..."
        install_packages iptables
      else
        echo "iptables and ip6tables are already available."
      fi
      ;;
  esac
}

backend_missing_error() {
  cat >&2 <<EOF
ERROR: neither nft nor iptables/ip6tables was found.

Install a supported firewall userspace tool first, or run:
  $0 --install-deps

EOF
  exit 1
}

iptables4() {
  IPT4="$(find_cmd iptables)"
  if [ -z "$IPT4" ]; then
    echo "ERROR: iptables is required but was not found." >&2
    exit 1
  fi
  "$IPT4" "$@"
}

iptables6() {
  IPT6="$(find_cmd ip6tables)"
  if [ -z "$IPT6" ]; then
    echo "ERROR: ip6tables is required but was not found." >&2
    exit 1
  fi
  "$IPT6" "$@"
}

nft_cmd() {
  NFT="$(find_cmd nft)"
  if [ -z "$NFT" ]; then
    echo "ERROR: nftables backend requested but nft was not found." >&2
    exit 1
  fi
  "$NFT" "$@"
}

valid_backend() {
  case "${1:-}" in
    auto|nft|iptables) return 0 ;;
    *) return 1 ;;
  esac
}

detect_backend() {
  REQUESTED="${1:-auto}"
  valid_backend "$REQUESTED" || {
    echo "ERROR: invalid backend: $REQUESTED" >&2
    exit 1
  }

  NFT_BIN="$(find_cmd nft)"
  IPT4_BIN="$(find_cmd iptables)"
  IPT6_BIN="$(find_cmd ip6tables)"

  case "$REQUESTED" in
    nft)
      [ -n "$NFT_BIN" ] || {
        echo "ERROR: nft was not found." >&2
        exit 1
      }
      echo "nft"
      ;;
    iptables)
      [ -n "$IPT4_BIN" ] && [ -n "$IPT6_BIN" ] || {
        echo "ERROR: iptables and ip6tables are required." >&2
        exit 1
      }
      echo "iptables"
      ;;
    auto)
      if [ -n "$NFT_BIN" ]; then
        if [ -z "$IPT4_BIN" ] || [ -z "$IPT6_BIN" ]; then
          echo "nft"
          return 0
        fi
        if "$NFT_BIN" list ruleset >/tmp/${APP_NAME}.nftcheck.$$ 2>/dev/null; then
          if [ -s /tmp/${APP_NAME}.nftcheck.$$ ]; then
            rm -f /tmp/${APP_NAME}.nftcheck.$$
            echo "nft"
            return 0
          fi
          rm -f /tmp/${APP_NAME}.nftcheck.$$
        fi
      fi
      if [ -n "$IPT4_BIN" ] && [ -n "$IPT6_BIN" ]; then
        echo "iptables"
      elif [ -n "$NFT_BIN" ]; then
        echo "nft"
      else
        backend_missing_error
      fi
      ;;
  esac
}

valid_mode() {
  case "${1:-}" in
    full|ipv4|ipv6) return 0 ;;
    *) return 1 ;;
  esac
}

remove_jump4() {
  while iptables4 -D OUTPUT -j "$CHAIN4" 2>/dev/null; do :; done
}

remove_jump6() {
  while iptables6 -D OUTPUT -j "$CHAIN6" 2>/dev/null; do :; done
}

flush_chain4() {
  [ -n "$(find_cmd iptables)" ] || return 0
  remove_jump4
  iptables4 -F "$CHAIN4" 2>/dev/null || true
  iptables4 -X "$CHAIN4" 2>/dev/null || true
}

flush_chain6() {
  [ -n "$(find_cmd ip6tables)" ] || return 0
  remove_jump6
  iptables6 -F "$CHAIN6" 2>/dev/null || true
  iptables6 -X "$CHAIN6" 2>/dev/null || true
}

enable_ipv4_inbound_only() {
  iptables4 -N "$CHAIN4" 2>/dev/null || true
  iptables4 -F "$CHAIN4"

  iptables4 -A "$CHAIN4" -o lo -j ACCEPT
  iptables4 -A "$CHAIN4" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

  # Reject all other locally initiated IPv4 packets.
  iptables4 -A "$CHAIN4" -j REJECT --reject-with icmp-admin-prohibited

  remove_jump4
  iptables4 -I OUTPUT 1 -j "$CHAIN4"
}

enable_ipv6_inbound_only() {
  iptables6 -N "$CHAIN6" 2>/dev/null || true
  iptables6 -F "$CHAIN6"

  iptables6 -A "$CHAIN6" -o lo -j ACCEPT
  iptables6 -A "$CHAIN6" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

  # Permit IPv6 control traffic required for neighbour discovery, router
  # advertisements, path MTU discovery, and errors. Echo-request (128) is not
  # allowed, so locally initiated IPv6 ping remains blocked.
  for type in 1 2 3 4 129 133 134 135 136 137; do
    iptables6 -A "$CHAIN6" -p ipv6-icmp --icmpv6-type "$type" -j ACCEPT
  done

  # Reject all other locally initiated IPv6 packets.
  iptables6 -A "$CHAIN6" -j REJECT --reject-with icmp6-adm-prohibited

  remove_jump6
  iptables6 -I OUTPUT 1 -j "$CHAIN6"
}

nft_flush() {
  [ -n "$(find_cmd nft)" ] || return 0
  nft_cmd delete table inet "$NFT_TABLE" 2>/dev/null || true
}

nft_create_output_chain() {
  nft_cmd add table inet "$NFT_TABLE"
  nft_cmd add chain inet "$NFT_TABLE" output '{ type filter hook output priority -300; policy accept; }'
}

nft_enable_ipv4_inbound_only() {
  nft_cmd add rule inet "$NFT_TABLE" output meta nfproto ipv4 oifname lo accept
  nft_cmd add rule inet "$NFT_TABLE" output meta nfproto ipv4 ct state established,related accept
  nft_cmd add rule inet "$NFT_TABLE" output meta nfproto ipv4 reject with icmpx type admin-prohibited
}

nft_enable_ipv6_inbound_only() {
  nft_cmd add rule inet "$NFT_TABLE" output meta nfproto ipv6 oifname lo accept
  nft_cmd add rule inet "$NFT_TABLE" output meta nfproto ipv6 ct state established,related accept
  nft_cmd add rule inet "$NFT_TABLE" output meta nfproto ipv6 ip6 nexthdr icmpv6 icmpv6 type '{ 1, 2, 3, 4, 129, 133, 134, 135, 136, 137 }' accept
  nft_cmd add rule inet "$NFT_TABLE" output meta nfproto ipv6 reject with icmpx type admin-prohibited
}

apply_mode() {
  MODE="$1"
  SELECTED_BACKEND="$(detect_backend "${2:-$BACKEND}")"
  valid_mode "$MODE" || {
    echo "ERROR: invalid mode: $MODE" >&2
    exit 1
  }

  case "$SELECTED_BACKEND" in
    nft)
      flush_chain4
      flush_chain6
      nft_flush
      case "$MODE" in
        full)
          ;;
        ipv4)
          nft_create_output_chain
          nft_enable_ipv6_inbound_only
          ;;
        ipv6)
          nft_create_output_chain
          nft_enable_ipv4_inbound_only
          ;;
      esac
      ;;
    iptables)
      nft_flush
      case "$MODE" in
        full)
          flush_chain4
          flush_chain6
          ;;
        ipv4)
          flush_chain4
          enable_ipv6_inbound_only
          ;;
        ipv6)
          flush_chain6
          enable_ipv4_inbound_only
          ;;
      esac
      ;;
  esac

  umask 022
  {
    printf 'MODE=%s\n' "$MODE"
    printf 'BACKEND=%s\n' "$SELECTED_BACKEND"
  } > "$CONFIG_PATH"
  echo "Applied mode: $MODE"
  echo "Firewall backend: $SELECTED_BACKEND"
}

apply_saved_mode() {
  if [ ! -r "$CONFIG_PATH" ]; then
    echo "ERROR: no saved config at ${CONFIG_PATH}. Run interactively first." >&2
    exit 1
  fi

  # shellcheck disable=SC1090
  . "$CONFIG_PATH"
  apply_mode "${MODE:-}" "${BACKEND:-auto}"
}

install_self() {
  SRC="$0"
  if [ "$SRC" = "$INSTALL_PATH" ]; then
    return 0
  fi

  if [ -r "$SRC" ] && grep -q "APP_NAME=\"ip-stack-mode\"" "$SRC" 2>/dev/null; then
    if command -v install >/dev/null 2>&1; then
      install -m 0755 "$SRC" "$INSTALL_PATH"
    else
      cp "$SRC" "$INSTALL_PATH"
      chmod 0755 "$INSTALL_PATH"
    fi
    return 0
  fi

  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$RAW_URL" -o "$INSTALL_PATH"
    chmod 0755 "$INSTALL_PATH"
    return 0
  fi

  if command -v wget >/dev/null 2>&1; then
    wget -qO "$INSTALL_PATH" "$RAW_URL"
    chmod 0755 "$INSTALL_PATH"
    return 0
  fi

  echo "WARNING: could not install ${INSTALL_PATH}; curl or wget is required when running from stdin." >&2
}

install_service() {
  if ! command -v systemctl >/dev/null 2>&1 || [ ! -d /run/systemd/system ]; then
    echo "systemd not detected; rules are applied now but persistence was not installed."
    return 0
  fi

  # Disable the older one-mode service if this script is replacing it.
  systemctl disable --now "$LEGACY_SERVICE" >/dev/null 2>&1 || true
  rm -f "/etc/systemd/system/$LEGACY_SERVICE"

  cat > "$SERVICE_PATH" <<EOF
[Unit]
Description=Apply IP stack outbound mode
After=network-online.target firewalld.service ufw.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=${INSTALL_PATH} --apply
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable --now "${APP_NAME}.service" >/dev/null
  echo "Persistence enabled: ${APP_NAME}.service"
}

status() {
  echo "=== Saved mode ==="
  if [ -r "$CONFIG_PATH" ]; then
    cat "$CONFIG_PATH"
  else
    echo "No saved mode."
  fi

  echo
  echo "=== Firewall detection ==="
  printf 'Selected by auto: '
  set +e
  AUTO_BACKEND="$(detect_backend auto 2>&1)"
  AUTO_RC=$?
  set -e
  if [ "$AUTO_RC" -eq 0 ]; then
    echo "$AUTO_BACKEND"
  else
    echo "unavailable"
    echo "$AUTO_BACKEND" | sed 's/^/  /'
  fi
  printf 'nft: '
  if command -v nft >/dev/null 2>&1; then echo "available"; else echo "not found"; fi
  printf 'iptables: '
  if command -v iptables >/dev/null 2>&1 && command -v ip6tables >/dev/null 2>&1; then echo "available"; else echo "not found"; fi
  printf 'ufw: '
  if command -v systemctl >/dev/null 2>&1; then systemctl is-active ufw 2>/dev/null || true; else echo "unknown"; fi
  printf 'firewalld: '
  if command -v systemctl >/dev/null 2>&1; then systemctl is-active firewalld 2>/dev/null || true; else echo "unknown"; fi

  echo
  echo "=== Service ==="
  if command -v systemctl >/dev/null 2>&1; then
    systemctl is-enabled "${APP_NAME}.service" 2>/dev/null || true
    systemctl is-active "${APP_NAME}.service" 2>/dev/null || true
  else
    echo "systemctl not available"
  fi

  echo
  echo "=== nftables rules ==="
  if command -v nft >/dev/null 2>&1; then
    nft list table inet "$NFT_TABLE" 2>/dev/null || true
  else
    echo "nft not available"
  fi

  echo
  echo "=== IPv4 OUTPUT chain ==="
  iptables4 -S OUTPUT 2>/dev/null || true
  iptables4 -S "$CHAIN4" 2>/dev/null || true

  echo
  echo "=== IPv6 OUTPUT chain ==="
  iptables6 -S OUTPUT 2>/dev/null || true
  iptables6 -S "$CHAIN6" 2>/dev/null || true
}

uninstall() {
  flush_chain4
  flush_chain6
  nft_flush

  if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now "${APP_NAME}.service" >/dev/null 2>&1 || true
    rm -f "$SERVICE_PATH"
    systemctl daemon-reload || true
  fi

  rm -f "$CONFIG_PATH"
  echo "Removed rules and persistence. Installed script remains at ${INSTALL_PATH} if it was copied there."
}

interactive() {
  cat <<EOF
Select IP stack mode:
  1) full  - IPv4 and IPv6 can both initiate outbound traffic
  2) ipv4  - IPv4 outbound; IPv6 inbound/reply only
  3) ipv6  - IPv6 outbound; IPv4 inbound/reply only

EOF
  printf "Enter choice [1-3]: "
  read -r choice

  case "$choice" in
    1|full) MODE="full" ;;
    2|ipv4) MODE="ipv4" ;;
    3|ipv6) MODE="ipv6" ;;
    *)
      echo "ERROR: invalid choice." >&2
      exit 1
      ;;
  esac

  cat <<EOF

Select firewall backend:
  1) auto      - detect nftables or iptables automatically
  2) nft       - force nftables
  3) iptables  - force iptables/ip6tables

EOF
  printf "Enter backend [1-3, default 1]: "
  read -r backend_choice
  case "${backend_choice:-1}" in
    1|auto) BACKEND="auto" ;;
    2|nft) BACKEND="nft" ;;
    3|iptables) BACKEND="iptables" ;;
    *)
      echo "ERROR: invalid backend." >&2
      exit 1
      ;;
  esac

  apply_mode "$MODE" "$BACKEND"
  install_self
  install_service
}

main() {
  need_root

  if [ "${1:-}" = "--backend" ]; then
    BACKEND="${2:-}"
    shift 2 || true
    valid_backend "$BACKEND" || {
      echo "ERROR: invalid backend: $BACKEND" >&2
      exit 1
    }
  fi

  case "${1:-}" in
    --install-deps)
      install_deps "${2:-$BACKEND}"
      ;;
    "")
      interactive
      ;;
    full|ipv4|ipv6)
      apply_mode "$1" "$BACKEND"
      install_self
      install_service
      ;;
    --apply)
      apply_saved_mode
      ;;
    --status)
      status
      ;;
    --uninstall)
      uninstall
      ;;
    -h|--help)
      usage
      ;;
    *)
      usage >&2
      exit 1
      ;;
  esac
}

main "$@"
