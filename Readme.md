# OrbitalX

> **Hybrid Tor & Psiphon Multi-Instance Manager for Xray**

OrbitalX is a **bash-based** CLI & TUI tool that runs multiple **Tor** exit nodes and **Psiphon (`ConsoleClient`)** instances on a single Linux server, each bound strictly to `127.0.0.1` with a **fixed local port**. It works alongside **Xray-core / 3x-ui** without modifying your Xray configuration — you copy/paste the generated outbounds and routing rules (`orbitalx xray-snippet`).

---

## ✨ Key Features

- **Hybrid Tor & Psiphon**:
  - **Tor** (35 countries) with strict exit-country verification and automatic circuit rotation
  - **Psiphon** (32 countries + `ANY` auto) built from official [`Psiphon-Labs/psiphon-tunnel-core`](https://github.com/Psiphon-Labs/psiphon-tunnel-core) (`amd64` & `arm64`)
- **Custom or Zero-Config Psiphon**: Works out of the box with a default config, or supply your own Psiphon deployment JSON (`orbitalx set-psiphon-config`)
- **Real Connection State & Probing (`orbitalx test`)**:
  - Tracks Psiphon `connecting` vs `active` and landed exit region (`ConnectedServerRegion`)
  - Measures real HTTPS latency, Exit IP, and **Google/Gemini reachability**
- **Active Monitor & Scheduled Auto-Restart**:
  - Background `orbitalx-monitor.service` restarts dead services, rotates unreachable/mismatched Tor circuits, and restarts stalled Psiphon tunnels
  - Optional scheduled auto-restart (`orbitalx set-autorestart <hours>`)
- **Upstream Proxy & V2Ray Support**:
  - Route Psiphon tunnels through an upstream SOCKS/HTTP proxy or a **V2Ray share link** (`vless://`, `vmess://`, `trojan://`, `ss://` via bundled Xray) when your server's network blocks Psiphon directly
- **v2rayNG & Karing Compatibility (`orbitalx xray-snippet`)**:
  - Generates Xray `outbounds`, `dns`, and `routing` rules that handle DNS server-side and block QUIC (`UDP:443`) so TCP-only Psiphon/Tor SOCKS5 proxies work reliably in **v2rayNG** as well as **Karing**
- **Security Hardened**:
  - Tunnel & upstream services run as unprivileged system user `orbitalx` (`NoNewPrivileges=true`, `ProtectSystem=strict`)
  - Loopback-only binding (`127.0.0.1` / `ListenInterface: "lo"`) reinforced by a dedicated `ORBITALX-SOCKS` `iptables` chain
  - Smart port allocator avoids port collisions with existing services
- **Multi-Distro & Backup/Restore**: Supports Debian/Ubuntu (`apt-get`), Fedora (`dnf`), and Arch (`pacman`), plus portable `orbitalx backup` / `restore` and `--json` output on `list`, `test`, and `status`

---

## 📦 Prerequisites

- Linux with `systemd` (`Debian/Ubuntu`, `Fedora`, or `Arch`)
- Packages installed automatically during setup: `tor`, `curl`, `nc`, `ss`, `pgrep`, `pkill`, `dialog`, `jq`, `tar`, `python3`

---

## 🚀 Quick Start

```bash
curl -sL https://raw.githubusercontent.com/Issei-177013/OrbitalX/main/orbitalx.sh | sudo bash -s install
```

Or run the interactive TUI menu first:

```bash
curl -sL https://raw.githubusercontent.com/Issei-177013/OrbitalX/main/orbitalx.sh | sudo bash
```

Manual installation:

```bash
git clone https://github.com/Issei-177013/OrbitalX.git
cd OrbitalX
chmod +x orbitalx.sh
sudo ./orbitalx.sh install
```

### 🧪 Beta Channel (`v3.0.0-beta`)

Want to try the upcoming release featuring **Multi-Server Hub + TLS-pinned gRPC Nodes**, **REST API**, **Telegram Bot**, **Docker deployment**, and modular `lib/` scripts?

- **Upgrade an existing `v2.3.0` server to Beta** (preserves all existing Tor/Psiphon instances and ports):
  ```bash
  curl -sL https://raw.githubusercontent.com/Issei-177013/OrbitalX/beta/orbitalx.sh | sudo bash -s update --beta
  ```
- **Fresh install on Beta**:
  ```bash
  curl -sL https://raw.githubusercontent.com/Issei-177013/OrbitalX/beta/orbitalx.sh | sudo bash -s install
  ```
- Once on Beta, you can switch back to `main` anytime via `sudo orbitalx update --main` (or in TUI: `Administration` → `Update OrbitalX / Switch Channel`). See the [`beta` branch README](https://github.com/Issei-177013/OrbitalX/tree/beta) for full Beta & Docker documentation.

---

## 🖥️ Usage

### Interactive TUI

```bash
sudo orbitalx
```

### CLI Commands

| Command | Description |
|---|---|
| `install` | Install `orbitalx`, `orbitalx` user, firewall service, and core binaries |
| `uninstall [--purge]` | Remove services (`--purge` deletes all configs, data, and `orbitalx` user) |
| `update` | Update OrbitalX and core binaries from GitHub |
| `update-core` | Reinstall/update Psiphon `ConsoleClient` and `xray` core binaries |
| `list [--json]` | List all instances with live connection status |
| `test [ID\|all] [--json]` | Probe latency, Exit IP, landed region, and Gemini reachability |
| `create <COUNTRY...>` | Create both Tor and Psiphon instances for countries |
| `create-tor <COUNTRY...>` | Create Tor instances only |
| `create-psiphon <COUNTRY...>` | Create Psiphon instances only (supports `ANY`) |
| `start \| stop \| restart \| remove <ID>` | Control or remove an instance |
| `set-interval <SECONDS>` | Set monitor check interval in seconds (min 30, default 600) |
| `set-autorestart <HOURS>` | Enable scheduled auto-restart every N hours (`0` disables) |
| `set-psiphon-mode <sticky\|stability>` | Choose Psiphon priority: `sticky` (keep IP/location) or `stability` (fast recovery) |
| `set-psiphon-config <file\|-\|clear>` | Set or clear custom Psiphon deployment JSON |
| `show-psiphon-config` | Print active base Psiphon config |
| `set-upstream <none\|proxy\|v2ray> [val]` | Route Psiphon through a SOCKS/HTTP proxy or V2Ray link/JSON |
| `test-upstream [proxy\|v2ray] [val]` | Test upstream connectivity and Exit IP |
| `bridge enable [vless\|vmess\|trojan\|shadowsocks\|socks]` | Expose tunnels as local `127.0.0.1` Xray outbounds (default/best: `vless`) |
| `bridge <disable\|status\|links\|outbounds>` | Manage bridge, print share links (`vless://...`), or print Xray outbound JSON |
| `xray-snippet` | Print v2rayNG-compatible Xray `dns`/`outbounds`/`routing` JSON |
| `backup [file.tar.gz]` | Export OrbitalX configuration archive |
| `restore <file.tar.gz>` | Restore archive and recreate configs/units/firewall |
| `status [--json]` | Show status TUI or JSON |

#### Examples

```bash
# Create Tor + Psiphon for US and Germany
sudo orbitalx create US DE

# Create Psiphon with automatic region selection
sudo orbitalx create-psiphon ANY

# Test all instances (latency, Exit IP, Gemini)
sudo orbitalx test all

# Route Psiphon through a V2Ray upstream link
sudo orbitalx set-upstream v2ray "vless://..."

# Print Xray config snippet compatible with v2rayNG
orbitalx xray-snippet

# Expose Tor/Psiphon tunnels as same-server VLESS outbounds for x-ui / 3x-ui
sudo orbitalx bridge enable vless
orbitalx bridge links
orbitalx bridge outbounds
```

---

## 🌉 Local Xray Outbound Bridge (`x-ui` / `3x-ui`)

When running OrbitalX and `x-ui` / `3x-ui` on the same server, `orbitalx bridge enable [protocol]` runs a dedicated local `orbitalx-bridge` Xray service bound strictly to `127.0.0.1` (ports `20000–20999`) so your panel can route traffic out through VLESS/VMess/Trojan/Shadowsocks/SOCKS links or Xray outbound JSON instead of plain SOCKS5.

| Protocol | Local Loopback Security | Best Use Case | Verdict |
| --- | --- | --- | --- |
| **`vless`** | `tcp`, `security=none`, `encryption=none` | `x-ui` / `3x-ui` outbound import (`vless://`) | ⭐ **Recommended** — zero double-encryption or TLS cert overhead on `127.0.0.1`, full TCP+UDP relay, automatic DNS & QUIC handling |
| **`vmess`** | `tcp`, AEAD (`security=none`) | Panels expecting VMess outbound links (`vmess://`) | Good fallback if VLESS isn't desired |
| **`trojan`** | `tcp`, `security=none` (password auth on loopback) | Trojan-capable outbound configs (`trojan://`) | Slightly heavier framing than VLESS |
| **`shadowsocks`** | `aes-128-gcm` on loopback | Lightweight Shadowsocks outbound (`ss://`) | Adds extra local symmetric cipher CPU overhead |
| **`socks`** | Loopback bridged SOCKS5 (`udp=true`) | Legacy SOCKS consumers needing bridge DNS/QUIC rules | Use direct tunnel SOCKS port unless bridge DNS/QUIC handling is needed |

---

## 📱 v2rayNG / Xray Compatibility Guide

Psiphon's local SOCKS5 proxy (`ConsoleClient`) and Tor's SOCKS5 proxy **only support TCP (`CONNECT`)** — they do **not** support SOCKS5 `UDP ASSOCIATE`.

- Clients like **Karing** (`sing-box`) often resolve DNS via DoH/FakeIP and avoid QUIC by default, so they work out of the box.
- Clients like **v2rayNG** (`xray-core`) often send **UDP port 53 (DNS)** and **UDP port 443 (QUIC)** through the tunnel, which fail/drop at Psiphon or Tor unless handled by your server's Xray config.

To make **both v2rayNG and Karing** work reliably:

1. Run `orbitalx xray-snippet` and merge the generated `dns`, `outbounds`, and `routing` rules into your Xray / 3x-ui config:
   - Routes `udp:53` to Xray's `dns` outbound (`DNS-OUT`) instead of Psiphon/Tor
   - Blocks `protocol: ["quic"]` and `udp:443` (`BLOCK`) so apps cleanly fall back to TCP/TLS
2. Ensure **Sniffing** (`http`, `tls`, `quic`) is enabled on your Xray / 3x-ui inbound.

---

## 🗂️ File Structure

| Path | Content |
|---|---|
| `/etc/orbitalx/instances.conf` | Configured instances |
| `/etc/orbitalx/port_allocator.conf` | Port ranges and last allocated ports |
| `/etc/orbitalx/psiphon-extra.json` | Optional user-supplied Psiphon deployment JSON |
| `/etc/orbitalx/upstream.json` | Upstream mode (`none` / `proxy` / `v2ray`) |
| `/etc/orbitalx/upstream-xray.json` | Generated Xray config for V2Ray upstream |
| `/etc/orbitalx/bridge.json` | Local outbound bridge state, protocol, and port map |
| `/etc/orbitalx/bridge-xray.json` | Generated local Xray config for `orbitalx-bridge.service` |
| `/etc/orbitalx/monitor_interval.conf` | Monitor interval in seconds |
| `/etc/orbitalx/autorestart.conf` | Scheduled auto-restart policy |
| `/etc/orbitalx/psiphon_mode.conf` | Psiphon priority mode (`sticky` or `stability`) |
| `/etc/psiphon/ConsoleClient` | Psiphon tunnel core binary |
| `/etc/psiphon/xray` | Bundled Xray binary (for V2Ray upstream mode) |
| `/etc/psiphon-instances/<ID>/` | Per-instance Psiphon config & data |
| `/var/lib/orbitalx/<ID>/` | Per-instance Tor data directory |
| `/var/log/orbitalx/` | Manager and per-instance logs |
| `/etc/systemd/system/orbitalx-*.service` | Hardened systemd units (`User=orbitalx` for tunnels/upstream) |

---

## 📜 License

MIT – feel free to use and modify.
