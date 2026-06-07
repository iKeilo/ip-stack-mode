# ip-stack-mode

`ip-stack-mode` is a portable Linux script for switching outbound IP stack behavior while keeping inbound reply traffic working.

It is useful when a server has both IPv4 and IPv6, but you want to control which stack is allowed to initiate outbound traffic.

## Features

- Interactive mode selector.
- One-command mode switching.
- Three network modes:
  - `full`: IPv4 and IPv6 can both initiate outbound traffic.
  - `ipv4`: IPv4 can initiate outbound traffic; IPv6 is inbound/reply only.
  - `ipv6`: IPv6 can initiate outbound traffic; IPv4 is inbound/reply only.
- Keeps reply packets for inbound connections working with `ESTABLISHED,RELATED`.
- Preserves required IPv6 ICMP control traffic for neighbor discovery, router advertisements, path MTU discovery, and errors.
- Automatically detects the firewall backend:
  - `nftables`
  - `iptables/ip6tables`
  - reports `ufw` and `firewalld` status in diagnostics
- Can install missing firewall userspace tools with `--install-deps`.
- Installs a `systemd` service so the selected mode persists after reboot.
- Provides status and uninstall commands.

## One-Line Install

Interactive installer:

```sh
curl -fsSL https://raw.githubusercontent.com/iKeilo/ip-stack-mode/main/ip-stack-mode.sh | sudo sh
```

Or with `wget`:

```sh
wget -qO- https://raw.githubusercontent.com/iKeilo/ip-stack-mode/main/ip-stack-mode.sh | sudo sh
```

## One-Line Mode Switch

Full dual stack:

```sh
curl -fsSL https://raw.githubusercontent.com/iKeilo/ip-stack-mode/main/ip-stack-mode.sh | sudo sh -s -- full
```

IPv4 outbound only, IPv6 inbound/reply only:

```sh
curl -fsSL https://raw.githubusercontent.com/iKeilo/ip-stack-mode/main/ip-stack-mode.sh | sudo sh -s -- ipv4
```

IPv6 outbound only, IPv4 inbound/reply only:

```sh
curl -fsSL https://raw.githubusercontent.com/iKeilo/ip-stack-mode/main/ip-stack-mode.sh | sudo sh -s -- ipv6
```

## Manual Usage

Download and run:

```sh
curl -fsSLO https://raw.githubusercontent.com/iKeilo/ip-stack-mode/main/ip-stack-mode.sh
chmod +x ip-stack-mode.sh
sudo ./ip-stack-mode.sh
```

Direct mode selection:

```sh
sudo ./ip-stack-mode.sh full
sudo ./ip-stack-mode.sh ipv4
sudo ./ip-stack-mode.sh ipv6
```

Force a firewall backend:

```sh
sudo ./ip-stack-mode.sh --backend auto ipv4
sudo ./ip-stack-mode.sh --backend nft ipv4
sudo ./ip-stack-mode.sh --backend iptables ipv4
```

Install missing firewall tools:

```sh
sudo ./ip-stack-mode.sh --install-deps
sudo ./ip-stack-mode.sh --install-deps nft
sudo ./ip-stack-mode.sh --install-deps iptables
```

Check current status:

```sh
sudo ./ip-stack-mode.sh --status
```

Uninstall rules and persistence:

```sh
sudo ./ip-stack-mode.sh --uninstall
```

## How It Works

The script does not remove IP addresses or default routes. That is intentional.

For example, in `ipv4` mode, the server still keeps its IPv6 route so external IPv6 clients can reach the server and receive replies. The script blocks only new locally initiated IPv6 outbound traffic while allowing established and related reply traffic.

This avoids a common failure mode where deleting the IPv6 default route also breaks IPv6 inbound services.

## Installed Files

When run with a mode, the script installs:

- `/usr/local/sbin/ip-stack-mode.sh`
- `/etc/ip-stack-mode.conf`
- `/etc/systemd/system/ip-stack-mode.service`

The service runs after the network and supported firewall services start, then reapplies the saved mode.

## Firewall Notes

`ip-stack-mode` creates its own isolated rules:

- nftables backend: `inet codex_ip_stack_mode`
- iptables backend:
  - `CODEX_IPV4_INBOUND_ONLY`
  - `CODEX_IPV6_INBOUND_ONLY`

For `ufw` and `firewalld`, the script works through the underlying nftables or iptables layer and shows their status in `--status`. If you manually reload `ufw` or `firewalld`, run the selected mode again if your distribution flushes direct rules.

If the server does not have `ufw` or `firewalld`, the script can still work normally as long as `nft` or `iptables/ip6tables` is available.

If the server has no supported firewall userspace tool at all, install one first:

```sh
curl -fsSL https://raw.githubusercontent.com/iKeilo/ip-stack-mode/main/ip-stack-mode.sh | sudo sh -s -- --install-deps
```

Supported package managers for dependency installation include `apt-get`, `dnf`, `yum`, `zypper`, `apk`, and `pacman`.

## License

GPL-3.0. See [LICENSE](LICENSE).
