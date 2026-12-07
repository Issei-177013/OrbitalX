# Changelog

All notable changes to OrbitalX will be documented in this file.

## [3.0.0-beta.4] - 2026-12-08

### Fixed
- Guard `realpath "$0"` in `update_core()` so `curl .../beta/orbitalx.sh | sudo bash -s update --beta` works cleanly when piped via stdin.
- Ensure `install_psiphon 0` also installs `orbitalx-ctl` when upgrading from `v2.3.0`.

## [3.0.0-beta.3] - 2026-12-08

### Added
- Update channel selection (`Current`, `Beta`, `Stable`) inside TUI (`update_tui`), Telegram bot (`Update Core` menu), REST API (`POST /api/v1/nodes/{name}/update` with `channel`), and `orbitalx-ctl` executor (`--beta` / `--main`).

### Fixed
- Safe fallback in `update_core()` when switching between modular `beta` and monolithic `main` versions.

## [3.0.0-beta.2] - 2026-12-08

### Fixed
- Fixed GitHub Actions expression syntax in `.github/workflows/docker.yml`.

## [3.0.0-beta.1] - 2026-12-08

### Added
- Multi-server control plane in Go (`orbitalx-ctl`) with central **Hub**, **REST API**, **TLS-pinned gRPC Node Agent**, and **Telegram Bot**.
- Live node system metrics (`SystemStats`: CPU %, RAM, Load, Uptime) and remote tunnel log viewing (`logs` action, `/logs` REST endpoint, and Telegram bot button).
- Structured gRPC stream authentication & logging interceptor (`StreamAuthLoggingInterceptor`).
- Full **Docker** support (`Dockerfile`, `docker-entrypoint.sh`, `docker-compose.yml`, `.env.example`, and GHCR workflow) with `network_mode: host` so proxies bind `127.0.0.1:<port>` directly for host panels.
- Process-mode (`systemd`-free) service runtime (`ORBITALX_RUNTIME=process`) and `ORBITALX_NO_FIREWALL=1` / `ORBITALX_BIND_ADDR` configuration.
- Beta / Main update channel support (`orbitalx update --beta` / `--main`).

### Changed
- Modularized monolithic `orbitalx.sh` into 11 focused modules under `lib/*.sh`.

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
