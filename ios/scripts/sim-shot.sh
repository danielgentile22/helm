#!/bin/zsh
# Install the built app on a simulator, launch it, wait, and screenshot.
# Usage: scripts/sim-shot.sh [--remote] <out.png> [launch args...]   e.g. -tab ideas, -project keel, -signout
#   --remote          sign in to a non-loopback HELM_DEBUG_URL with the real app token. Without it
#                     only a loopback URL is used, with a dummy token: the real one is never loaded.
# Environment:
#   SIM               simulator name or UUID (default: iPhone 18 Pro Max)
#   HELM_DEBUG_URL    sign in at launch (Debug builds only): http://127.0.0.1:<port> for a demo
#                     server (preferred), or the tailnet URL with --remote
#   HELM_TOKEN_FILE   with --remote, the file whose last line is the app token (default
#                     ~/.helm/app/token); never printed
#   OPEN_URL          a helm:// link to open after launch
#   WAIT              seconds to wait before the shot (default 5)
set -e
SIM=${SIM:-iPhone 18 Pro Max}
REMOTE=0
if [[ "$1" == "--remote" ]]; then REMOTE=1; shift; fi
OUT=$1; shift
cd "$(dirname "$0")/.."
if [[ -n "$HELM_DEBUG_URL" ]]; then
  export SIMCTL_CHILD_HELM_DEBUG_URL="$HELM_DEBUG_URL"
  if [[ "$HELM_DEBUG_URL" =~ '^https?://(127\.0\.0\.1|localhost|\[::1\])(:[0-9]+)?/?$' ]]; then
    # Loopback: a demo server takes any token, so the real one never leaves its file.
    export SIMCTL_CHILD_HELM_DEBUG_TOKEN=loopback
  elif (( REMOTE )); then
    TOKEN_FILE=${HELM_TOKEN_FILE:-$HOME/.helm/app/token}
    [[ -f "$TOKEN_FILE" ]] && export SIMCTL_CHILD_HELM_DEBUG_TOKEN="$(tail -n 1 "$TOKEN_FILE" | tr -d '\r\n')"
  else
    echo "HELM_DEBUG_URL is not loopback; pass --remote to sign in there with the real token" >&2
    exit 2
  fi
fi
UDID=$(xcrun simctl list devices available | grep -F "$SIM (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
[[ -n "$UDID" ]] || UDID=$SIM
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl status_bar "$UDID" override --time 9:41 --batteryLevel 100 --cellularBars 4 2>/dev/null || true
APP=build/dd/Build/Products/Debug-iphonesimulator/Helm.app
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")
xcrun simctl install "$UDID" "$APP"
xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl launch "$UDID" "$BUNDLE_ID" "$@" >/dev/null
if [[ -n "$OPEN_URL" ]]; then sleep ${URL_DELAY:-3}; xcrun simctl openurl "$UDID" "$OPEN_URL"; fi
sleep ${WAIT:-5}
xcrun simctl io "$UDID" screenshot "$OUT" >/dev/null 2>&1
echo "$OUT"
