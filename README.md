# WSL ↔ Windows Proxy Bridge

> Route WSL2 terminal traffic through Windows proxy clients (Hiddify, Clash Verge, V2RayN, etc.) — **the complete solution for the "WSL can't see my VPN" problem.**

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Skill: Hermes](https://img.shields.io/badge/skill-hermes--agent-blueviolet)](https://hermes-agent.nousresearch.com)

## One-Click Install

```bash
# Option 1: Hermes user (recommended)
hermes skills tap add caspian-fong/wsl-windows-proxy

# Option 2: No Hermes? Direct install
curl -sSL https://github.com/caspian-fong/wsl-windows-proxy/raw/main/install.sh | bash
```

## The Problem

**WSL2 has its own network namespace.** When you install a proxy client like Hiddify or Clash on Windows, it binds to `127.0.0.1` on the Windows side — which is completely invisible from WSL's separate virtual network adapter.

```
┌──────────────────────────────────────────────┐
│                   WSL2                        │
│  ┌────────────────┐                          │
│  │ curl / pip /   │   CAN'T REACH            │
│  │ node / hermes  │───127.0.0.1:PORT────────>│
│  └────────────────┘      ✗                    │
│                                              │
│  Windows host is 172.x.x.x (vEthernet)       │
│  but proxy binds only to 127.0.0.1            │
└──────────────────────────────────────────────┘
```

This skill provides a **4-step detection → bridge → verify → use** workflow to solve it.

## How It Works

```
Step 1 ─ Detect
├── Check env vars (http_proxy/https_proxy)
├── Scan common proxy ports from WSL
├── PowerShell discovery (find proxy process + ports on Windows)
└── Quick port scan from WSL to Windows host

Step 2 ─ Bridge
├── Option A: Enable LAN on proxy client ★ recommended
├── Option B: netsh port forwarding (elevated)
└── Option C: WSL2 localhostForwarding (.wslconfig)

Step 3 ─ Verify
└── curl through proxy → reach blocked endpoint?

Step 4 ─ Use
├── Set HTTPS_PROXY env vars
├── Configure Hermes proxy_settings
└── Or use Node.js ProxyAgent wrapper
```

## Features

- **Multi-client support** — Hiddify Next, Clash Verge, V2RayN, ShadowSocks, Surge
- **Diagnostic-first** — detects proxy state before attempting fixes
- **SSH tunnel fallback** — when local proxy is down, route through VPS
- **Domestic API bypass** — NO_PROXY for Chinese APIs (DashScope, etc.)
- **Node.js undici proxy** — fixes `fetch()` which ignores env vars in some builds
- **Rollback procedures** — cleanup portproxy/firewall changes safely

## Quick Start

```bash
# 1. Find your Windows proxy ports
powershell.exe -Command "Get-NetTCPConnection -State Listen | Where-Object { \$_.LocalAddress -eq '127.0.0.1' -and \$_.LocalPort -gt 10000 } | Select-Object LocalPort,OwningProcess"

# 2. Get the WSL gateway IP
WIN_HOST=$(ip route | grep default | awk '{print $3}')

# 3. Test the proxy
curl -4 --connect-timeout 5 --proxy "http://$WIN_HOST:12337" "https://www.google.com"

# 4. Use it
export https_proxy=http://$WIN_HOST:12337
export http_proxy=http://$WIN_HOST:12337
```

## For Hermes Agent Users

This is a [Hermes Agent](https://hermes-agent.nousresearch.com) skill. Install it:

```bash
hermes skills tap add caspian-fong/wsl-windows-proxy

# Then load it in your session:
# The skill auto-detects proxy state and guides you through bridging.
hermes "use wsl-windows-proxy"
```

### Manual Install

```bash
mkdir -p ~/.hermes/skills/devops/
git clone https://github.com/caspian-fong/wsl-windows-proxy.git ~/.hermes/skills/devops/wsl-windows-proxy
```

## Common Pitfalls (Hard-Won Lessons)

### 🔥 Portproxy on `0.0.0.0` breaks the proxy client

```bash
# ❌ DON'T — this prevents Hiddify from rebinding its port
netsh interface portproxy add v4tov4 listenaddress=0.0.0.0 listenport=12337 connectaddress=127.0.0.1 connectport=12337

# ✅ DO — bind to the specific WSL vEthernet IP
WSL_GW=$(ip route | grep default | awk '{print $3}')
netsh interface portproxy add v4tov4 listenaddress=$WSL_GW listenport=PORT connectaddress=127.0.0.1 connectport=PORT
```

### 🔥 Proxy is listening but NOT connected

A proxy client can have all ports open yet not forward traffic — the core process has 0 outbound connections to a proxy server. Always verify:

```bash
# Check if the proxy core actually has outbound connections
cmd.exe /c "netstat -ano | findstr CORE_PID | findstr ESTABLISHED | findstr /V 127.0.0.1"
```

### 🔥 `pip` reads uppercase `HTTP_PROXY`, `curl` reads lowercase

```bash
# ❌ Setting only lowercase breaks pip
export http_proxy=http://$WIN_HOST:PORT  # curl works, pip fails

# ✅ Set all four consistently
export http_proxy=http://$WIN_HOST:PORT
export https_proxy=http://$WIN_HOST:PORT
export HTTP_PROXY=http://$WIN_HOST:PORT
export HTTPS_PROXY=http://$WIN_HOST:PORT
```

### 🔥 Node.js `fetch()` ignores proxy env vars

Node's built-in `fetch()` (based on undici) does NOT read `HTTP_PROXY` in some builds. Use the included `node-fetch-proxy.mjs` wrapper or `undici`'s `ProxyAgent`.

### 🔥 Stale proxy env vars block domestic APIs

If you turn off the proxy but env vars remain, Chinese domestic APIs (DashScope, etc.) hang trying to reach a dead port. Set `no_proxy`:

```bash
export no_proxy="localhost,127.0.0.1,dashscope.aliyuncs.com"
```

## Fallback Strategies

| Scenario | Solution |
|----------|----------|
| Proxy client down | Direct access (DashScope, domestic APIs) |
| VPN line degraded | Switch proxy protocol (VLESS → HY2) |
| All local proxy down | SSH tunnel through VPS (`ssh -D 1080 root@VPS_IP`) |

## Architecture

### Detection Flow

```
Check env vars → scan 127.0.0.1 → PowerShell discover → scan WSL→Windows host
    │                │              │                      │
    └── fast path    │              │                      └── most reliable
                     │              └── proxy process + ports
                     └── rare (WSL1/hybrid)
```

### Bridge Options

```
┌─────────────────────────────────────────────────────┐
│ WSL → Windows Proxy Bridge                          │
├─────────────────────────────────────────────────────┤
│                                                      │
│  ┌─────────┐    ┌──────────────┐    ┌─────────────┐ │
│  │ WSL CLI │───▶│ netsh / LAN  │───▶│ Windows     │ │
│  │ (curl)  │    │ port forward │    │ Proxy Core  │ │
│  └─────────┘    └──────────────┘    └──────┬──────┘ │
│                                            │        │
│                                      ┌─────▼──────┐│
│                                      │ Upstream   ││
│                                      │ VPN Node   ││
│                                      └────────────┘│
└─────────────────────────────────────────────────────┘
```

## Requirements

- WSL2 (Windows Subsystem for Linux)
- A proxy client running on Windows (Hiddify, Clash, V2RayN, etc.)
- Windows 10/11 with PowerShell

## Related

- [Hermes Agent](https://hermes-agent.nousresearch.com) — The AI agent this skill was built for
- [vps-archive-to-obsidian](https://github.com/caspian-fong/vps-archive-to-obsidian) — VPS change tracking skill

## License

MIT
