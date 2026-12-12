<div align="center">

# XProtocol

**Multi-protocol VPN control panel in a single static Linux binary.**

English · [فارسی](README.fa.md)

[![Latest Release](https://img.shields.io/github/v/release/PouryaDe/XProtocol?style=flat-square)](https://github.com/PouryaDe/XProtocol/releases/latest)
[![License](https://img.shields.io/github/license/PouryaDe/XProtocol?style=flat-square)](LICENSE)

</div>

---

## Install

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/PouryaDe/XProtocol/main/install.sh)
```

Non-interactive example with custom port:

```bash
curl -fsSL https://raw.githubusercontent.com/PouryaDe/XProtocol/main/install.sh | sudo bash -s -- --port 2053 -y
```

Download prebuilt static binaries from the [Releases](https://github.com/PouryaDe/XProtocol/releases) page (`linux/amd64` and `linux/arm64`) with SHA-256 verification via `SHA256SUMS`.

## Highlights

- **Single binary** — Zero runtime dependencies, embedded web UI, SQLite WAL storage.
- **8 VPN & Proxy Protocols** — OpenVPN (UDP/TCP), WireGuard + AmneziaWG obfuscation, OpenConnect (`ocserv`), IKEv2 (`strongSwan`), L2TP/IPsec, Xray-core (`VLESS`/`VMess`/`Trojan`/`Shadowsocks`/`Hysteria 2`), MTProto fake-TLS proxy, and SmartDNS.
- **Unlimited Clients & Nodes** — No client limits or commercial license gates. Multi-node management with ratio multipliers, live throughput, connection kick, and automated quotas.
- **Egress Routing** — Route outbound traffic per inbound, domain, geoip/geosite, port, or CIDR via Cloudflare WARP, Psiphon, NordVPN, or upstream SOCKS5/HTTP proxies.
- **6 Subscription Portal Themes** — Night, Aurora, Pop, Ticket, Orbit, and Mono with per-client QR codes, profile downloads, and bilingual (`EN` / `FA` RTL) support.
- **Modular Extensions (`P9`)** — Built-in plugin registry with Network Diagnostics (`TCP` probe, `DNS` lookup, host interface inspection).

## Management CLI

Once installed, manage the panel from your terminal using:

```bash
xprotocol-manage
```

Common subcommands:

```bash
xprotocol-manage status      # Check panel & systemd service health
xprotocol-manage info        # Print panel URL, port, and subscription path
xprotocol-manage update      # Upgrade binary in-place from GitHub Releases
xprotocol-manage backup      # Create SQLite + config backup archive
xprotocol-manage uninstall   # Remove services and optionally purge data
```

## Releases

| Asset | Architecture | Description |
| :--- | :--- | :--- |
| `xprotocol-linux-amd64` | `x86_64` | Static Linux panel & node binary |
| `xprotocol-xray-linux-amd64` | `x86_64` | Custom Xray + Hysteria 2 node engine |
| `xprotocol-linux-arm64` | `aarch64` | Static Linux panel & node binary |
| `xprotocol-xray-linux-arm64` | `aarch64` | Custom Xray + Hysteria 2 node engine |
| `install.sh` | Any Linux | One-line installer & manager |
| `SHA256SUMS` | — | SHA-256 verification manifest |
