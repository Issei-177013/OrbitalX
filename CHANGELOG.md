# Changelog

All notable changes to OrbitalX will be documented in this file.

## [2.5.0] - 2026-12-09

### Added
- **Configurable Psiphon Priority Mode (`sticky` / `stability`)**: Added `orbitalx set-psiphon-mode <sticky|stability>` and TUI setting under `Monitor & Auto-Restart Settings` (stored in `/etc/orbitalx/psiphon_mode.conf`, default: `sticky`).
  - `sticky`: Sets `TunnelPoolSize: 1` and `EstablishTunnelServerAffinityGracePeriodMilliseconds: 10000` (when unset in custom JSON) and requires `3` consecutive probe failures before restarting Psiphon, preserving the current exit IP and location.
  - `stability`: Prioritizes rapid recovery by restarting on `1` failed probe without extra server-affinity grace time.
- **Lightweight SOCKS5 Connectivity Probing (`check_socks_connectivity`)**: Uses lightweight `generate_204` endpoints (`cp.cloudflare.com`, `www.gstatic.com`) with `example.com` fallback before declaring a Psiphon tunnel unreachable.

### Fixed
- Eliminated false-positive Psiphon restarts in `monitor_daemon` caused by transient timeouts or rate-limiting/blocking on `api.ipify.org` and `checkip.amazonaws.com`.

## [2.4.1] - 2026-12-08

### Fixed
- Used `.json` suffix on temporary Xray config files validated via `xray run -test -c ...` in `sync_bridge_if_enabled` and `set_upstream` (`v2ray` mode), resolving `core: Failed to get format of .../bridge-xray.json.tmp.<pid>`.

## [2.4.0] - 2026-12-08

### Added
- **Local Multi-Protocol Xray Outbound Bridge (`orbitalx-bridge.service`)**: Exposes active Tor and Psiphon tunnels on `127.0.0.1` (`20000–20999`) via `vless` (**Recommended default**: TCP, `security=none`, zero extra cipher/TLS overhead on loopback), `vmess`, `trojan`, `shadowsocks`, or bridged `socks` so same-server panels like `x-ui` / `3x-ui` can import ready-to-use outbound links (`orbitalx bridge links`) or raw Xray outbound JSON (`orbitalx bridge outbounds`).
- **TUI & CLI Integration**: Added main menu item `12` (`Xray Outbound Bridge`), CLI subcommands `bridge <enable|disable|status|links|outbounds>`, firewall/port collision protection, automatic bridge sync on tunnel/update/restore lifecycle events, and DNS/QUIC handling inside the bridge Xray config.

### Fixed
- Guarded `realpath "$0"` in `update_core` against unexpected `set -e` failures.

## [2.3.0] - 2026-12-07

### Added
- Multi-arch GitHub Actions build workflow (`.github/workflows/release-core.yml`) packaging official `Psiphon-Labs/psiphon-tunnel-core` (`ConsoleClient`) and `XTLS/Xray-core` for `amd64` and `arm64`.
- Custom Psiphon deployment JSON support (`set-psiphon-config`, `show-psiphon-config`) with `ANY` region support.
- Real tunnel diagnostics and probing (`orbitalx test`) measuring HTTPS latency, Exit IP, landed `ConnectedServerRegion`, and Google/Gemini reachability.
- Active `monitor_daemon` implementation with Tor circuit rotation/recovery, stalled Psiphon restart recovery, and scheduled auto-restart (`set-autorestart`).
- Upstream proxy support (`set-upstream`, `test-upstream`) for `socks5://`, `socks4a://`, `http://`, and V2Ray share links (`vless://`, `vmess://`, `trojan://`, `ss://`) via bundled Xray.
- `orbitalx xray-snippet` generator and documentation for v2rayNG-compatible Xray DNS/QUIC/Sniffing configuration.
- Portable `backup` and `restore` commands, `--json` output on `list`/`test`/`status`, and `dnf`/`pacman` package manager support.

### Changed
- Migrated Psiphon binary path to `/etc/psiphon/ConsoleClient` with automatic legacy migration and restart of active units on `update`.
- Updated smart port allocation to check live sockets via `ss` and support configurable port ranges.
- Expanded supported Psiphon regions (`AU`, `BR`, `ID`, `LT`, `ANY`).

### Fixed
- Resolved `update_core()` in-memory execution issue via `post-update` re-invocation and added automatic migration hook in `monitor_daemon()` when upgrading from `v2.2.x`.
- Fixed 6-field vs 7-field `instances.conf` status parsing and TUI installation status message.

### Security
- Tunnel and upstream systemd services now run as unprivileged system user `orbitalx` with `NoNewPrivileges=true`, `ProtectSystem=strict`, `ProtectHome=true`, and `PrivateTmp=true`.
- Enforced `ListenInterface: "lo"` and protected port/data fields after merging custom Psiphon JSON.
- Added `ORBITALX-SOCKS` `iptables` chain (`orbitalx-firewall.service`) blocking non-loopback TCP access to OrbitalX-managed ports.

## [2.2.6] - 2026-04-01

### Fixed
- Updated documentation and Psiphon default config handling.
