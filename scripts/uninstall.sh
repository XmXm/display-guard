#!/usr/bin/env bash
# Stop and remove DisplayGuard (LaunchAgent, /Applications/DisplayGuard.app, CLI).
# Keeps the user config and log, and never touches /Library/Displays/.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$REPO_ROOT/scripts/lib.sh"

stop_all
log "Stopped $SERVICE and all display-guard instances"

remove_app
rm -f "$PLIST_PATH" "$BIN_PATH"
log "Removed $APP_PATH"
log "Removed $PLIST_PATH"
log "Removed $BIN_PATH"

cat <<MSG
==> Kept (delete manually if you no longer need them):
    config: $CONFIG_PATH   (rm -rf "$(dirname "$CONFIG_PATH")")
    log:    $LOG_PATH
    /Library/Displays/ overrides were not touched
MSG
