#!/usr/bin/env bash
# Build the snap even when LXD containers have no internet.
#
# Symptom this works around:
#   snapcraft pack
#   ...
#   Installing build-snaps
#   None
#   Detailed information: HTTPError
#   Failed to run snapcraft in instance
#
# Cause: the host's LXD bridge forwarding/NAT is broken after a reboot or
# lxd daemon restart. The build container can reach the lxdbr0 gateway but
# not the internet, so snapd's Snap Store lookups time out (HTTP 500).
#
# How it works:
#   0. Detects the lxdbr0 gateway; after a reboot LXD is socket-activated, so
#      it triggers it with "lxc network show lxdbr0" and waits for the bridge
#      IPv4 address to appear before binding the proxy.
#   1. Runs a small HTTP/HTTPS CONNECT proxy on the host, bound to the lxdbr0
#      gateway address (containers can reach that address; the host has
#      working internet).
#   2. Points the build container's snapd at that proxy. Snapcraft clears
#      "system proxy.*" at startup, so a watcher re-applies it every second.
#   3. Runs "snapcraft pack" with http_proxy/https_proxy set so apt, pub and
#      the Flutter toolchain inside the container also use the proxy.
#
# Usage:
#   ./tool/snap-pack-via-proxy.sh [extra snapcraft args, e.g. --verbose]
#
# The proper long-term fix is still to repair the host firewall/NAT, e.g.
#   sudo systemctl restart snap.lxd.daemon
# and, if that does not help, inspect:
#   sudo nft list ruleset | grep -i lxdbr0
#   sudo nft list chain ip filter FORWARD

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="snapcraft"
CONTAINER_PREFIX="snapcraft-universal-printer-"
PORT="${SNAP_PROXY_PORT:-3128}"

if ! command -v python3 >/dev/null; then
  echo "python3 is required" >&2
  exit 1
fi

detect_lxd_gateway() {
  ip -4 -o addr show lxdbr0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1 || true
}

GATEWAY="${SNAP_PROXY_GATEWAY:-}"
if [ -z "$GATEWAY" ]; then
  GATEWAY="$(detect_lxd_gateway)"
fi
if [ -z "$GATEWAY" ]; then
  # After a reboot the LXD snap daemon is socket-activated: lxdbr0 can exist
  # without an IPv4 address until something talks to the LXD socket. Trigger
  # it and wait for the bridge gateway to appear.
  lxc network show lxdbr0 >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do
    GATEWAY="$(detect_lxd_gateway)"
    [ -n "$GATEWAY" ] && break
    sleep 1
  done
fi
if [ -z "$GATEWAY" ]; then
  echo "lxdbr0 has no IPv4 address. Start LXD first (snap services lxd, or run 'lxc network show lxdbr0')." >&2
  exit 1
fi
PROXY_URL="http://$GATEWAY:$PORT"

PROXY_LOG="$(mktemp -t snap-proxy.XXXXXX.log)"
PROXY_PID=""
WATCH_PID=""

cleanup() {
  [ -n "$WATCH_PID" ] && kill "$WATCH_PID" 2>/dev/null || true
  [ -n "$PROXY_PID" ] && kill "$PROXY_PID" 2>/dev/null || true
  echo "Proxy log: $PROXY_LOG"
}
trap cleanup EXIT

python3 "$ROOT/tool/snap_proxy.py" "$GATEWAY" "$PORT" >"$PROXY_LOG" 2>&1 &
PROXY_PID=$!
sleep 1
if ! kill -0 "$PROXY_PID" 2>/dev/null; then
  echo "Could not start proxy on $GATEWAY:$PORT (is the port already in use?)" >&2
  cat "$PROXY_LOG" >&2
  exit 1
fi
echo "Local proxy listening on $PROXY_URL"

# Keep snapd's proxy setting alive: snapcraft runs
# "snap unset system proxy.http/https" at the start of the build.
(
  while true; do
    container="$(lxc list --project "$PROJECT" --format csv -c ns 2>/dev/null \
      | awk -F, -v p="$CONTAINER_PREFIX" '$2 ~ /RUNNING/ && index($1, p) == 1 {print $1; exit}')"
    if [ -n "$container" ]; then
      lxc --project "$PROJECT" exec "local:$container" -- \
        snap set system "proxy.http=$PROXY_URL" "proxy.https=$PROXY_URL" >/dev/null 2>&1 || true
    fi
    sleep 1
  done
) &
WATCH_PID=$!

cd "$ROOT"
export http_proxy="$PROXY_URL" https_proxy="$PROXY_URL"
export HTTP_PROXY="$PROXY_URL" HTTPS_PROXY="$PROXY_URL"
snapcraft pack "$@"
