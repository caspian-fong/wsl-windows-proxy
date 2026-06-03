# WSL → Windows Proxy Routing

Route terminal/API traffic from **WSL (Windows Subsystem for Linux)** through
**Windows-side proxy tools** (Hiddify Next, Clash Verge, V2RayN, ShadowSocks,
Surge, etc.). The core challenge: proxy clients bind to `127.0.0.1` on Windows,
which is invisible from WSL's separate network namespace.

## When to Use

- Running any CLI tool inside WSL and hitting network blocks
- Your proxy/VPN client is running on Windows but unreachable from WSL
- Blocked APIs (Google, OpenAI, etc.) are unreachable from WSL
- All three detection approaches (env vars, localhost scan, WSL→Windows scan)
  returned nothing but the proxy client is confirmed running

## Workflow Overview

```
Step 1 → Detect: is the proxy running? What ports?
Step 2 → Bridge: make the proxy reachable from WSL
Step 3 → Verify: test proxied access to a blocked endpoint
Step 4 → Use: set HTTPS_PROXY and proceed
```

---

## Architecture Note: Proxy Client Process Model

Many modern proxy clients (Hiddify Next, Clash Verge) run as **two processes**:
- **UI process** — the GUI app with PID visible in Task Manager
- **Core process** — the actual proxy engine (sing-box, Xray, Clash kernel) that listens on ports and handles traffic

When discovering ports, always check the core process, not the UI. The core typically has a separate PID.

Example (Hiddify):
```bash
# UI process
powershell.exe -Command "Get-Process hiddify* | Select-Object Id,ProcessName"

# Core process — listen on proxy ports (PID differs from UI PID)
cmd.exe /c "netstat -ano | findstr LISTENING | findstr 12337"
# → shows PID 6700 (core), not PID 85860 (UI)
```

## Hiddify Next-specific Discovery

Hiddify stores its config at:
```
C:\Users\<username>\AppData\Roaming\Hiddify\hiddify\data\current-config.json
```

Key config structure (sing-box format):
| Field | Purpose |
|-------|---------|
| `inbounds` | Proxy ports (mixed=HTTP/SOCKS, direct) |
| `outbounds` | Proxy nodes (Hysteria2, VLESS, etc.) + selector groups |
| `route` | Routing rules (.cn→direct, etc.) |
| `experimental.clash_api` | Management API at `127.0.0.1:PORT` |

Example inspection:
```bash
python3 -c "
import json
import os
username = os.environ.get('USER', 'YOUR_USERNAME')
config_path = f'/mnt/c/Users/{username}/AppData/Roaming/Hiddify/hiddify/data/current-config.json'
with open(config_path) as f:
    cfg = json.load(f)
for i, ob in enumerate(cfg.get('outbounds', [])):
    print(f'  [{i}] type={ob[\"type\"]} tag={ob[\"tag\"]} server={ob.get(\"server\",\"\")}:{ob.get(\"server_port\",\"\")}')
"
```

Hiddify port roles:
| Port | Label | Purpose |
|------|-------|---------|
| 12337 | 混合端口 (mixed) | HTTP + SOCKS4 + SOCKS5 all-in-one |
| 12334 | 本地直连 (local direct) | Bypasses proxy, direct only |

However, **these ports alone don't guarantee proxy works** — Hiddify must also be connected to an upstream node.

## Step 1: Detect the Proxy

### 1a. Check Environment Variables (fastest)

```bash
echo "http_proxy=$http_proxy"
echo "https_proxy=$https_proxy"
echo "all_proxy=$all_proxy"
# Also check uppercase variants
echo "HTTP_PROXY=$HTTP_PROXY"
echo "HTTPS_PROXY=$HTTPS_PROXY"
```

If any are set, you already have a proxy configured. Test it immediately.

### 1b. Scan Common Local Proxy Ports

```bash
for port in 7890 7891 1080 1088 10808 10809 12337 12334 2080 9090 8080; do
  result=$(curl -4 --connect-timeout 2 -m 5 -s -o /dev/null -w "%{http_code}" \
    --proxy "http://127.0.0.1:$port" "https://www.google.com" 2>/dev/null)
  [ "$result" != "000" ] && [ -n "$result" ] && echo "FOUND HTTP at 127.0.0.1:$port → $result"

  result2=$(curl -4 --connect-timeout 2 -m 5 -s -o /dev/null -w "%{http_code}" \
    --socks5 "127.0.0.1:$port" "https://www.google.com" 2>/dev/null)
  [ "$result2" != "000" ] && [ -n "$result2" ] && echo "FOUND SOCKS5 at 127.0.0.1:$port → $result2"
done
```

NOTE: This only works if the proxy client binds to WSL's `127.0.0.1`, which is
rare. Normally WSL and Windows have separate loopback interfaces. If this scan
finds nothing, proceed to Step 1c.

### 1c. PowerShell Discovery (WSL → Windows)

If the proxy is on Windows only, use PowerShell from WSL to find it:

```bash
# Find the proxy process by name
powershell.exe -Command "Get-Process hiddify*,clash*,v2ray*,trojan* | Select-Object Id,ProcessName,CPU,StartTime"

# Get its listening ports (replace PID with actual)
powershell.exe -Command "Get-NetTCPConnection -OwningProcess REPLACE_PID -State Listen | Select-Object LocalAddress,LocalPort"
```

**Common proxy client port layouts:**

| Client | HTTP/Mixed Port | SOCKS5 Port | Notes |
|--------|----------------|-------------|-------|
| Hiddify Next | `12337` | `12334` | Ports may vary per install |
| Clash Verge | `7890` | `7891` | Also `9090` for dashboard |
| V2RayN | `10809` | `10808` | HTTP + SOCKS split |
| Clash Meta/CFW | `7890` | `7891` | Common defaults |

### 1d. Quick Port Scan from WSL to Windows Host

```bash
WIN_HOST=$(ip route | grep default | awk '{print $3}')
for port in 7890 7891 10808 10809 12337 12334 1080 1088; do
  curl -4 --connect-timeout 2 -m 5 --proxy "http://$WIN_HOST:$port" "https://www.google.com" 2>/dev/null && echo "FOUND: $port"
done
```

---

## Step 2: Bridge — Making the Proxy Reachable

Once you know the proxy ports exist on Windows (`127.0.0.1` only), you have
**two options** to make them reachable from WSL.

### Option A: Enable LAN on the Proxy Client (recommended)

Ask the user to enable "Allow connections from LAN" in their proxy client:

- **Hiddify Next:** Settings → "Allow LAN Connections" toggle
- **Clash Verge:** Settings → "Allow LAN"
- **V2RayN:** Settings → "Allow connections from the LAN"

Once enabled, the proxy binds to `0.0.0.0` and is immediately reachable from
WSL via the Windows host IP on the same port.

### Option B: netsh Port Forwarding (when LAN can't be enabled)

Create a port forwarding rule on Windows from WSL via PowerShell.
Triggers a UAC dialog on Windows — the user must click "Yes".

```bash
# Forward one port
powershell.exe -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile -Command netsh interface portproxy add v4tov4 listenaddress=0.0.0.0 listenport=12337 connectaddress=127.0.0.1 connectport=12337'"

# Verify
powershell.exe -Command "netsh interface portproxy show all"

# Test from WSL
WIN_HOST=$(ip route | grep default | awk '{print $3}')
curl -4 --connect-timeout 5 -m 15 --proxy "http://$WIN_HOST:12337" "https://www.google.com"
```

> **IMPORTANT: Conflict with 0.0.0.0 binding.** If the proxy core is already
> listening on `0.0.0.0:PORT` (after enabling LAN mode), netsh portproxy on
> the same `0.0.0.0:PORT` will **conflict** and silently fail. In that case,
> either:
> - Skip portproxy entirely (LAN mode already exposes the port)
> - Bind portproxy to a **specific IP** (the WSL vEthernet adapter):
>   ```bash
>   WSL_GW=$(ip route | grep default | awk '{print $3}')
>   powershell.exe -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile -Command netsh interface portproxy add v4tov4 listenaddress=$WSL_GW listenport=12337 connectaddress=127.0.0.1 connectport=12337'"
>   ```
> - Or flush all portproxy rules: `netsh interface portproxy flush`

**Cleanup:** Remove the forwarding later:
```bash
powershell.exe -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile -Command netsh interface portproxy delete v4tov4 listenport=12337'"
```

### 🔥 Critical: Don't Use `0.0.0.0` for Portproxy

Binding `netsh interface portproxy add v4tov4 listenaddress=0.0.0.0 listenport=PORT`
puts the Windows NAT layer in front of that port. When the proxy client
restarts, it may fail to bind to its own port and silently exit. **Always**
prefer binding portproxy to the **specific WSL vEthernet IP** instead:

```bash
WSL_GW=$(ip route | grep default | awk '{print $3}')
powershell.exe -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile -Command netsh interface portproxy add v4tov4 listenaddress=$WSL_GW listenport=PORT connectaddress=127.0.0.1 connectport=PORT'"
```

### Option C: WSL2 `[wsl2]` kernel networking

If you're on WSL2, the `localhostForward` setting in `%USERPROFILE%\.wslconfig`
may help for some configurations:
```
[wsl2]
localhostForwarding=true
```

But this only works for forwarded ports from WSL→Windows, not Windows→WSL.
For proxy access, use Option A or B.

---

## Step 3: Verify the Connection

```bash
export HTTPS_PROXY=http://$WIN_HOST:PORT  # or socks5://$WIN_HOST:PORT
export HTTP_PROXY=http://$WIN_HOST:PORT

curl -4 --connect-timeout 10 -m 30 -s "https://www.google.com" -o /dev/null -w "HTTP %{http_code}, time %{time_total}s"
```

If this returns HTTP 200, the proxy is correctly bridged.

---

## Step 4: Use the Proxy

Set the proxy env vars and proceed with the task:

```bash
export https_proxy=http://$WIN_HOST:PORT
export http_proxy=http://$WIN_HOST:PORT
```

For `execute_code` environments where you can't set env vars externally, pass
`proxies` dict directly to `urllib.request` in Python code:
```python
import urllib.request
proxies = {"http": "http://WIN_HOST:PORT", "https": "http://WIN_HOST:PORT"}
proxy_handler = urllib.request.ProxyHandler(proxies)
opener = urllib.request.build_opener(proxy_handler)
urllib.request.install_opener(opener)
```

---

## Step 5: Proxy Is Listening but NOT Forwarding Traffic

A proxy client can have all its ports open and listening on 0.0.0.0, yet
**not actually be proxying traffic** because it's not connected to an
upstream server. This is the most common hidden failure mode.

### 5a. Check for Outbound Connections from the Proxy Core

After discovering the core PID, check if it has
any established outbound connections to non-local addresses:

```bash
# Check Hiddify core (replace 6700 with actual PID)
cmd.exe /c "netstat -ano | findstr 6700 | findstr ESTABLISHED | findstr /V 127.0.0.1 | findstr /V ::1"
```

If this returns **zero results**, the proxy core is listening but not
connected to any VPN/proxy server node. The user needs to:
1. Open their proxy client UI
2. Select and connect to an active proxy configuration/node
3. Verify the client shows "Connected" status

### 5b. Check Clash API for Group Selection (Hiddify / Clash-based clients)

Hiddify and Clash-family clients expose a management API that shows which
proxy group/outbound is currently selected:

```bash
# Find the Clash API port from current-config.json
python3 -c "
import json
import os
username = os.environ.get('USER', 'YOUR_USERNAME')
config_path = f'/mnt/c/Users/{username}/AppData/Roaming/Hiddify/hiddify/data/current-config.json'
with open(config_path) as f:
    cfg = json.load(f)
api = cfg.get('experimental', {}).get('clash_api', {})
print(f'controller={api.get(\"external_controller\")} secret={api.get(\"secret\")}')
"

# Check proxy selection via the API (from Windows, since API binds to 127.0.0.1)
cmd.exe /c "curl.exe -s --connect-timeout 5 -H \"Authorization: Bearer SECRET\" http://127.0.0.1:PORT/proxies/" 2>/dev/null
```

If the selected outbound is "direct" or "direct-hide", the proxy is
bypassing the VPN tunnel — select a proxy node instead.

---

## Step 6: Using the Proxy via PowerShell/CMD on Windows

When WSL cannot reach the proxy even after bridging, you can bypass WSL's
network stack entirely by running commands **from Windows via PowerShell**:

```bash
# Write a PowerShell script to Windows temp
WIN_USER=$(powershell.exe -Command "[Environment]::UserName" 2>/dev/null | tr -d '\r\n')
cat > /mnt/c/Users/$WIN_USER/AppData/Local/Temp/fetch.ps1 << 'EOF'
param($Url)
$resp = Invoke-WebRequest -Uri $Url -TimeoutSec 30 -UseBasicParsing
$resp.Content | Out-File "$env:TEMP\output.json" -Encoding utf8
Write-Output "Done"
EOF

# Execute it on Windows
powershell.exe -ExecutionPolicy Bypass -File "C:\Users\$WIN_USER\AppData\Local\Temp\fetch.ps1" -Url "https://api.example.com/data"

# Read back the result
cat /mnt/c/Users/$WIN_USER/AppData/Local/Temp/output.json
```

---

## Node.js `fetch()` — Proxy Bypass (undici)

**Node.js built-in `fetch()` (based on undici) does NOT read HTTP_PROXY environment variables**
in some builds (tested on Node v22). This means all scripts using native `fetch()`
will fail through the proxy while `curl` works fine in the same environment.

### Symptoms

```bash
# curl works
curl -s https://api.example.com -> HTTP 200

# Node.js fetch fails
node script.mjs -> Error: fetch failed

# undici debug shows proxy not set
NODE_DEBUG=undici node script.mjs
# -> connecting to api.example.com using https:undefined
```

### Solution: undici ProxyAgent

Use the included `node-fetch-proxy.mjs` wrapper:

```bash
# 1. Install undici
cd /tmp && npm install undici

# 2. Use the proxy wrapper
export HTTPS_PROXY=http://WIN_HOST:PORT
export HTTP_PROXY=http://WIN_HOST:PORT
node node-fetch-proxy.mjs /path/to/target-script.mjs --args
```

Or in your own scripts:
```javascript
import { setGlobalDispatcher, ProxyAgent } from 'undici';

const proxyUrl = process.env.HTTPS_PROXY || process.env.HTTP_PROXY || 'http://WIN_HOST:PORT';
setGlobalDispatcher(new ProxyAgent(proxyUrl));
```

---

## Common Pitfalls

### 🔥 pip silently uses uppercase `HTTP_PROXY`

Many Linux tools (curl, wget) read lower-case `http_proxy`, but Python's
pip reads **uppercase** `HTTP_PROXY` / `HTTPS_PROXY` (from PEP 518).
If those are set to a **different port** than the lower-case vars — a
common Hiddify misconfiguration — pip fails with `ProxyError`.

When pip fails but curl succeeds, check:

```bash
echo "lower http_proxy=$http_proxy"
echo "lower https_proxy=$https_proxy"
echo "UPPER HTTP_PROXY=$HTTP_PROXY"
echo "UPPER HTTPS_PROXY=$HTTPS_PROXY"
```

Fix by exporting all four consistently:
```bash
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY
export http_proxy=http://WIN_HOST:PORT
export https_proxy=http://WIN_HOST:PORT
export HTTP_PROXY=http://WIN_HOST:PORT
export HTTPS_PROXY=http://WIN_HOST:PORT
```

### 🔥 Proxies can break localhost APIs

If you're also talking to local services (Docker, Ollama), the proxy env var
may route those through the proxy too. Use `NO_PROXY`:

```bash
export NO_PROXY=localhost,127.0.0.1,::1
```

### 🔥 Domestic API endpoints hang with stale proxy env vars

If you turned off your proxy client but the terminal still has `https_proxy`
set, requests to Chinese domestic APIs (DashScope, etc.) will try to connect
to the dead proxy port and hang. Set `no_proxy`:

```bash
export no_proxy="localhost,127.0.0.1,dashscope.aliyuncs.com"
```

### 🔥 Python `requests` ignores `proxies=None` when env vars are set

When proxy env vars are set globally, Python's `requests` library picks them
up regardless of `proxies={}` or `proxies=None`. The reliable fix:

```python
import os
for k in ['http_proxy','https_proxy','HTTP_PROXY','HTTPS_PROXY','ALL_PROXY']:
    os.environ.pop(k, None)
r = requests.get(url, timeout=15)
```

Alternative: create a fresh Session with `trust_env = False`:
```python
s = requests.Session()
s.trust_env = False
r = s.get(url, headers=headers, timeout=15)
```

### 🔥 Port proxy survives reboot

Use `netsh interface portproxy delete` or `flush` to clean up when done,
unless you want it permanent.

### 🔥 Windows Firewall can still block

Even with portproxy, test with curl before assuming it works.

### 🔥 PowerShell encoding

When parsing output from `powershell.exe`, be aware that it returns CRLF line
endings and Unicode-aware output. Use `tr -d '\r\n'` or similar to clean up.

---

## Rollback / Cleanup (Revert Changes When Proxy Breaks)

If you set up portproxy and the proxy client stopped working:

### Step 1: Remove all portproxy rules

```bash
powershell.exe -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile -Command netsh interface portproxy flush; Write-Host DONE'"
```

Verify:
```bash
powershell.exe -Command "netsh interface portproxy show v4tov4"
# Should output nothing (empty)
```

### Step 2: Remove any firewall rules you created

```bash
powershell.exe -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile -Command netsh advfirewall firewall delete rule name=RULE_NAME; Write-Host DONE'"
```

### Step 3: Verify ports are released

```bash
powershell.exe -Command "netstat -ano | findstr ':PORT'"
# Should return nothing (empty)
```

### Step 4: Restart proxy client

The proxy client (Hiddify, Clash, etc.) should now start normally from
the Windows desktop.

---

## Fallback: Survive Without the Proxy

### DashScope Fallback (Domestic Provider)

When the proxy client is down but you still need to work, use a domestic
API provider (accessible from China without proxy):

```bash
# Test
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY
curl -s --max-time 10 https://dashscope.aliyuncs.com/compatible-mode/v1/models \
  -H "Authorization: Bearer $DASHSCOPE_API_KEY" \
  -o /dev/null -w "HTTP %{http_code}, time %{time_total}s"
```

Configure as fallback in Hermes Agent:
```yaml
# ~/.hermes/config.yaml
fallback_model:
  provider: dashscope
  model: qwen-plus
```

### VPS as Proxy Bridge (Ultimate Fallback)

When even domestic APIs are unreachable:

```bash
# SSH dynamic port forwarding through VPS
ssh -D 1080 root@YOUR_VPS_IP -N &

# Point tools to use local SOCKS5 proxy
export http_proxy=socks5://127.0.0.1:1080
export https_proxy=socks5://127.0.0.1:1080
```

Requires the VPS to be reachable by SSH and have full internet
outbound access.

---

## For Hermes Agent Users

Configure `proxy_settings` in `~/.hermes/config.yaml`:

```yaml
proxy_settings:
  http: http://WIN_HOST:PORT
  https: http://WIN_HOST:PORT
```

This is consumed by Hermes' internal tools (`terminal`, `execute_code`, etc.)
when they need outbound access. The value of `WIN_HOST` can be discovered at
runtime:
```bash
WIN_HOST=$(ip route | grep default | awk '{print $3}')
```
