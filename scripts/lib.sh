# shellcheck shell=bash
# shellcheck disable=SC2034 # variables are used by the scripts that source this file
# Paths and helpers shared by install.sh and uninstall.sh.

LABEL="io.github.xmxm.display-guard"
BUNDLE_ID="io.github.xmxm.display-guard"
APP_PATH="/Applications/DisplayGuard.app"
APP_EXEC_NAME="DisplayGuard"
BIN_PATH="$HOME/.local/bin/display-guard"
CONFIG_PATH="$HOME/.config/display-guard/config.json"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG_PATH="$HOME/Library/Logs/display-guard.log"
DOMAIN="gui/$(id -u)"
SERVICE="$DOMAIN/$LABEL"

log() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# PIDs of every guard instance owned by the current user: the menu bar app
# (installed or .build debug copy) and the legacy headless daemon.
guard_pids() {
  {
    pgrep -U "$(id -u)" -x "$APP_EXEC_NAME" || true
    pgrep -U "$(id -u)" -x DisplayGuardApp || true
    pgrep -U "$(id -u)" -f '(^|/)display-guard daemon( |$)' || true
  } | sort -u
}

# Boot out the LaunchAgent and make sure no instance is left running:
# bootout first, then SIGTERM, then SIGKILL.
stop_all() {
  launchctl bootout "$SERVICE" 2>/dev/null || true
  local pids i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    pids="$(guard_pids)"
    [[ -z "$pids" ]] && return 0
    # From the 3rd second on, SIGTERM whatever is left (covers instances not managed by launchd).
    if [[ $i -ge 3 ]]; then
      # shellcheck disable=SC2086 # split the PID list on whitespace
      kill -TERM $pids 2>/dev/null || true
    fi
    sleep 1
  done
  pids="$(guard_pids)"
  if [[ -n "$pids" ]]; then
    warn "instances ignored SIGTERM, killing: $(printf '%s' "$pids" | tr '\n' ' ')"
    # shellcheck disable=SC2086
    kill -KILL $pids 2>/dev/null || true
    sleep 1
  fi
  [[ -z "$(guard_pids)" ]] || die "display-guard instances still running: $(guard_pids | tr '\n' ' ')"
}

# Remove $APP_PATH, but only if it is our own bundle.
remove_app() {
  [[ -e "$APP_PATH" ]] || return 0
  local id
  id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)"
  [[ "$id" == "$BUNDLE_ID" ]] || die "$APP_PATH has CFBundleIdentifier '${id:-?}', not $BUNDLE_ID; refusing to remove it"
  rm -rf "$APP_PATH"
}
