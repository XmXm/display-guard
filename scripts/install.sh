#!/usr/bin/env bash
# Build and install the DisplayGuard menu bar app (/Applications) and the display-guard CLI, then (re)load the LaunchAgent. Safe to re-run.
# Usage: scripts/install.sh [--skip-build] [--retrain-uuid <uuid>]... [--uninstall-crisp]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$REPO_ROOT/scripts/lib.sh"

TEMPLATE="$REPO_ROOT/launchd/$LABEL.plist.template"
INFO_PLIST="$REPO_ROOT/app/Info.plist"
APP_ICON="$REPO_ROOT/app/AppIcon.icns"
BUILT_APP="$REPO_ROOT/.build/release/DisplayGuardApp"
BUILT_CLI="$REPO_ROOT/.build/release/display-guard"
# Read-only check target: this script never writes to /Library/Displays/.
OVERRIDES_DIR="/Library/Displays/Contents/Resources/Overrides"

SKIP_BUILD=0
UNINSTALL_CRISP=0
RETRAIN_ARGS=()

usage() {
  sed -n '2,3p' "$0" | sed 's/^# \{0,1\}//'
  cat <<'EOF'

  --skip-build          skip `swift build -c release` and install the existing .build/release products
  --retrain-uuid <uuid> passed to `display-guard init` when the config is first created (repeatable); ignored if a config exists
  --uninstall-crisp     once the service is running, quit and uninstall Crisp (brew cask) and verify the display overrides are unchanged
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-build) SKIP_BUILD=1 ;;
    --uninstall-crisp) UNINSTALL_CRISP=1 ;;
    --retrain-uuid)
      [[ $# -ge 2 && -n "$2" ]] || die "--retrain-uuid needs a value"
      RETRAIN_ARGS+=(--retrain-uuid "$2"); shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done

[[ -f "$TEMPLATE" ]] || die "template not found: $TEMPLATE"
plutil -lint "$INFO_PLIST" >/dev/null || die "invalid Info.plist: $INFO_PLIST"
[[ -w "$(dirname "$APP_PATH")" ]] || die "$(dirname "$APP_PATH") is not writable by the current user (this script does not use sudo)"

# 1. Build
if [[ $SKIP_BUILD -eq 0 ]]; then
  log "swift build -c release"
  swift build -c release --package-path "$REPO_ROOT"
fi
for f in "$BUILT_APP" "$BUILT_CLI"; do
  [[ -x "$f" ]] || die "executable not found: $f (run without --skip-build)"
done

# 2. Stop the LaunchAgent and every leftover instance (including the legacy headless daemon)
log "Stopping the service and leftover instances"
stop_all

# 3. Assemble and sign /Applications/DisplayGuard.app
remove_app
mkdir -p "$APP_PATH/Contents/MacOS"
install -m 0755 "$BUILT_APP" "$APP_PATH/Contents/MacOS/$APP_EXEC_NAME"
install -m 0644 "$INFO_PLIST" "$APP_PATH/Contents/Info.plist"
if [[ -f "$APP_ICON" ]]; then
  mkdir -p "$APP_PATH/Contents/Resources"
  install -m 0644 "$APP_ICON" "$APP_PATH/Contents/Resources/AppIcon.icns"
fi
codesign --force --deep --sign - "$APP_PATH"
codesign --verify --strict "$APP_PATH" || die "codesign verification failed: $APP_PATH"
log "Installed and ad-hoc signed $APP_PATH"

# 4. Install the CLI
mkdir -p "$(dirname "$BIN_PATH")"
install -m 0755 "$BUILT_CLI" "$BIN_PATH"
log "Installed $BIN_PATH"

# 5. Create the config on first install; never overwrite an existing one
if [[ -f "$CONFIG_PATH" ]]; then
  log "Keeping existing config $CONFIG_PATH"
  [[ ${#RETRAIN_ARGS[@]} -eq 0 ]] || log "Config exists, ignoring --retrain-uuid (change it in Settings or in the config file)"
else
  mkdir -p "$(dirname "$CONFIG_PATH")"
  log "Creating config $CONFIG_PATH"
  "$BIN_PATH" init --config "$CONFIG_PATH" ${RETRAIN_ARGS[@]+"${RETRAIN_ARGS[@]}"}
  [[ -f "$CONFIG_PATH" ]] || die "display-guard init did not create $CONFIG_PATH"
fi

# 6. Render the LaunchAgent (the plist must contain expanded absolute paths)
mkdir -p "$(dirname "$PLIST_PATH")" "$(dirname "$LOG_PATH")"
home_escaped="$(printf '%s' "$HOME" | sed -e 's/[\\&|]/\\&/g')"
tmp_plist="$(mktemp "${TMPDIR:-/tmp}/display-guard-plist.XXXXXX")"
trap 'rm -f "$tmp_plist"' EXIT
sed -e "s|__HOME__|$home_escaped|g" "$TEMPLATE" > "$tmp_plist"
# shellcheck disable=SC2016 # intentionally matching a literal $HOME
grep -qE '__HOME__|\$HOME|~/' "$tmp_plist" && die "rendered plist still contains unexpanded paths"
plutil -lint "$tmp_plist" >/dev/null || die "rendered plist failed plutil -lint"
install -m 0644 "$tmp_plist" "$PLIST_PATH"
log "Wrote $PLIST_PATH"

# 7. Load the service; bootout is asynchronous, so retry bootstrap briefly
loaded=0
for _ in 1 2 3 4 5; do
  if launchctl bootstrap "$DOMAIN" "$PLIST_PATH" 2>/dev/null; then loaded=1; break; fi
  sleep 1
done
[[ $loaded -eq 1 ]] || launchctl bootstrap "$DOMAIN" "$PLIST_PATH" || die "launchctl bootstrap failed"

# 8. Verify (kickstart once if RunAtLoad did not start it)
service_state() { launchctl print "$SERVICE" 2>/dev/null | awk -F' = ' '/^\tstate = /{print $2; exit}'; }
sleep 2
[[ "$(service_state)" == "running" ]] || { launchctl kickstart -k "$SERVICE" >/dev/null 2>&1 || true; sleep 2; }
info="$(launchctl print "$SERVICE")" || die "service not loaded: $SERVICE"
state="$(printf '%s\n' "$info" | awk -F' = ' '/^\tstate = /{print $2; exit}')"
pid="$(printf '%s\n' "$info" | awk -F' = ' '/^\tpid = /{print $2; exit}')"
log "Service loaded: $SERVICE state=${state:-?} pid=${pid:-?}"
if [[ "$state" == "running" ]]; then
  exe="$(ps -p "$pid" -o comm= 2>/dev/null || true)"
  [[ "$exe" == "$APP_PATH/Contents/MacOS/$APP_EXEC_NAME" ]] || warn "running process is not $APP_PATH: ${exe:-?}"
  others="$(guard_pids | grep -vx "$pid" || true)"
  [[ -z "$others" ]] || warn "extra display-guard instances found: $(printf '%s' "$others" | tr '\n' ' ')"
else
  warn "service is not running; check the log at $LOG_PATH"
fi

# 9. Optional: uninstall Crisp (explicit opt-in)
# Metadata and SHA-256 of every entry under the system display overrides (read-only).
overrides_fingerprint() {
  if [[ -d "$OVERRIDES_DIR" ]]; then
    find "$OVERRIDES_DIR" -exec stat -f '%N %z %m %i %Su:%Sg %Lp' {} + 2>/dev/null | sort || true
    find "$OVERRIDES_DIR" -type f -exec shasum -a 256 {} + 2>/dev/null | sort || true
  else
    echo "absent"
  fi
}

if [[ $UNINSTALL_CRISP -eq 1 ]]; then
  [[ "$state" == "running" ]] || die "DisplayGuard is not running; refusing to uninstall Crisp"
  command -v brew >/dev/null || die "brew not found"
  if ! HOMEBREW_NO_AUTO_UPDATE=1 brew list --cask crisp >/dev/null 2>&1; then
    log "Crisp cask not installed, skipping"
  else
    # Read only the cask's JSON metadata. Do not use `brew cat`: with API-installed casks it
    # fails and turns on Homebrew developer mode. Refuse if the metadata mentions
    # /Library/Displays anywhere; without metadata, rely on the before/after fingerprint below.
    if cask_json="$(HOMEBREW_NO_AUTO_UPDATE=1 brew info --cask --json=v2 crisp 2>/dev/null)"; then
      if grep -q '/Library/Displays' <<<"$cask_json"; then
        die "crisp cask metadata references /Library/Displays; refusing to uninstall automatically"
      fi
      log "crisp cask metadata does not reference /Library/Displays"
    else
      warn "brew info --cask --json=v2 crisp failed; relying on the override fingerprint check only"
    fi
    before="$(overrides_fingerprint)"
    log "Recorded baseline of $OVERRIDES_DIR ($(printf '%s\n' "$before" | grep -c .) lines)"
    log "Quitting Crisp"
    if pgrep -xq Crisp; then
      osascript -e 'tell application "Crisp" to quit' >/dev/null 2>&1 || true
    fi
    for _ in 1 2 3 4 5; do pgrep -xq Crisp || break; sleep 1; done
    pkill -x Crisp 2>/dev/null || true
    log "brew uninstall --cask crisp"
    HOMEBREW_NO_AUTO_UPDATE=1 brew uninstall --cask crisp
    after="$(overrides_fingerprint)"
    if [[ "$before" != "$after" ]]; then
      diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") >&2 || true
      die "$OVERRIDES_DIR changed during the Crisp uninstall (diff above)"
    fi
    log "Display overrides unchanged"
  fi
fi

log "Done. The DisplayGuard icon should be in the menu bar. CLI: $BIN_PATH status; log: tail -f $LOG_PATH"
