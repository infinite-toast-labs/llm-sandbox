#!/usr/bin/env bash
# Check Zstore's supervised daemon as gem, then test it from a separate peer.
set -euo pipefail

fail() { echo "$*" >&2; exit 1; }
diagnostics() {
    curl -fsS --max-time 15 "$@" "https://$host/api/v1/diagnostics/client" |
        jq -e '.data | .tailnetIdentityAccepted == true and .httpsRequiredOutsideLoopback == true
            and .funnelSupported == false' >/dev/null
}

if [[ ${1:-} == host ]]; then
    host=$(docker exec -u gem "$2" cat /home/gem/.tailscale/https/dns-name.txt)
    [[ $host =~ ^llm-sandbox-android\.[a-z0-9-]+\.ts\.net$ ]] || fail "Unexpected Zstore certificate hostname."
    args=(--noproxy '*' --cacert "$3")
    if tailscale debug prefs 2>/dev/null | jq -e '.CorpDNS == false' >/dev/null; then
        # Keep certificate verification and SNI even without a system MagicDNS resolver.
        ip=$(tailscale status --json | jq -er --arg name "$host." '
            .Peer[] | select(.DNSName == $name and .Online and (.Expired != true)) |
            .TailscaleIPs[] | select(startswith("100."))') || fail "No active Zstore peer found."
        echo "Host Tailscale DNS is disabled. Using the peer address for this check."
        args+=(--resolve "$host:443:$ip")
    fi
    diagnostics "${args[@]}" || fail "Check host Tailscale, DNS and the exported CA."
    echo "Zstore is reachable from the host over Tailscale."
    exit 0
fi

[[ $(hostname) == llm-sandbox-android && $(id -un) == gem ]] || fail "Expected the Android sandbox as gem."
[[ ${1:-} == status || ${1:-} == reconnect ]] || fail "Expected status or reconnect."

socket="$HOME/.local/state/zstore/tailscale/tailscaled.sock"
[[ -S $socket ]] || fail "Zstore's Tailscale daemon is unavailable."
ts() { GODEBUG=cpu.all=off tailscale --socket="$socket" "$@"; }
host=$(<"$HOME/.tailscale/https/dns-name.txt")
[[ $host =~ ^llm-sandbox-android\.[a-z0-9-]+\.ts\.net$ ]] || fail "Unexpected Zstore certificate hostname."

curl -fsS --max-time 8 http://127.0.0.1:8380/health/ready |
    jq -e '.data.status == "ready"' >/dev/null || fail "Zstore backend is not ready."
echo "Zstore backend is ready."

status=$(ts status --json)
if [[ $(jq -r .BackendState <<<"$status") == NeedsLogin ]]; then
    [[ $1 == reconnect ]] || fail "Server sign-in required. Run make zstore-reconnect."
    # Preserve the current preferences. Never reset the node or force a working session out.
    prefs=$(ts debug prefs)
    [[ $(jq -r .Hostname <<<"$prefs") == "${host%%.*}" ]] || fail "Unexpected server name."
    echo "Approve this server in your usual Tailscale account using the link below."
    ts up --hostname="${host%%.*}" --accept-routes="$(jq -r .RouteAll <<<"$prefs")" \
        --ssh="$(jq -r .RunSSH <<<"$prefs")" --timeout=5m </dev/null
    status=$(ts status --json)
fi

jq -e --arg name "$host." '.BackendState == "Running" and .Self.Online and .Self.DNSName == $name' \
    <<<"$status" >/dev/null || fail "Zstore is offline or its Tailscale name has changed."
jq -r '"Server is online. Key expiry (UTC) \(.Self.KeyExpiry // "unset")"' <<<"$status"

ts serve status --json | jq -e '
    .TCP["443"].TCPForward == "127.0.0.1:8443" and
    ((.AllowFunnel // {}) | length == 0)' >/dev/null &&
    ts serve status | grep -F '(tailnet only)' >/dev/null ||
    fail "Could not confirm private Tailscale forwarding to Zstore."

diagnostics --noproxy '' --proxy socks5h://127.0.0.1:1055 \
    --cacert "$HOME/.tailscale/https/ca.crt" || fail "Private HTTPS diagnostics failed."
echo "Zstore private HTTPS diagnostics passed."
