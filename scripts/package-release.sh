#!/usr/bin/env bash
# Package a release: ad-hoc signed DisplayGuard.app as .dmg and .zip (app + CLI), plus SHA256SUMS.txt.
# Usage: scripts/package-release.sh --version <vX.Y.Z> [--out-dir <dir>] [--skip-build]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INFO_PLIST="$REPO_ROOT/app/Info.plist"
APP_ICON="$REPO_ROOT/app/AppIcon.icns"
BUILT_APP="$REPO_ROOT/.build/release/DisplayGuardApp"
BUILT_CLI="$REPO_ROOT/.build/release/display-guard"

log() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,3p' "$0" | sed 's/^# \{0,1\}//'
  cat <<'EOF'

  --version <tag>   release tag, e.g. v0.4.0 (must match app/Info.plist and `display-guard --version`)
  --out-dir <dir>   output directory (default: dist, relative to the current directory)
  --skip-build      package the existing .build/release products instead of running `swift build -c release`
EOF
}

VERSION=""
OUT_DIR="dist"
SKIP_BUILD=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 && -n "$2" ]] || die "--version needs a value"
      VERSION="$2"; shift ;;
    --out-dir)
      [[ $# -ge 2 && -n "$2" ]] || die "--out-dir needs a value"
      OUT_DIR="$2"; shift ;;
    --skip-build) SKIP_BUILD=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done

[[ -n "$VERSION" ]] || { usage >&2; die "--version is required"; }
[[ "$VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.-]+)?$ ]] || die "version must look like v1.2.3, got '$VERSION'"
NUMERIC="${VERSION#v}"

# 1. Version guard: the tag, Info.plist and the CLI must agree.
plutil -lint "$INFO_PLIST" >/dev/null || die "invalid $INFO_PLIST"
plist_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")"
[[ "$plist_version" == "$NUMERIC" ]] || die "app/Info.plist CFBundleShortVersionString is $plist_version, tag is $VERSION"
[[ -f "$APP_ICON" ]] || die "app icon not found: $APP_ICON"

# 2. Build
if [[ $SKIP_BUILD -eq 0 ]]; then
  log "swift build -c release"
  swift build -c release --package-path "$REPO_ROOT"
fi
for f in "$BUILT_APP" "$BUILT_CLI"; do
  [[ -x "$f" ]] || die "executable not found: $f (run without --skip-build)"
  [[ "$(lipo -archs "$f")" == *arm64* ]] || die "$f is not built for arm64 ($(lipo -archs "$f"))"
done
cli_version="$("$BUILT_CLI" --version | awk '{print $NF}')"
[[ "$cli_version" == "$NUMERIC" ]] || die "display-guard --version reports $cli_version, tag is $VERSION"

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
BASENAME="DisplayGuard-$VERSION-macos-arm64"
DMG="$OUT_DIR/$BASENAME.dmg"
ZIP="$OUT_DIR/$BASENAME.zip"
SUMS="$OUT_DIR/SHA256SUMS.txt"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/display-guard-release.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

# 3. Assemble and ad-hoc sign the app bundle
APP="$STAGE/app/DisplayGuard.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
install -m 0755 "$BUILT_APP" "$APP/Contents/MacOS/DisplayGuard"
install -m 0644 "$INFO_PLIST" "$APP/Contents/Info.plist"
install -m 0644 "$APP_ICON" "$APP/Contents/Resources/AppIcon.icns"
# Drop removable local extended attributes (quarantine, Finder info) before sealing the bundle.
xattr -cr "$APP"
codesign --force --deep --sign - "$APP"
codesign --verify --strict "$APP" || die "codesign verification failed: $APP"
codesign --verify --strict "$BUILT_CLI" || die "codesign verification failed: $BUILT_CLI"
log "Assembled and ad-hoc signed DisplayGuard.app $NUMERIC"

# 4. DMG: the app plus an /Applications symlink for drag-and-drop install
mkdir -p "$STAGE/dmg"
ditto "$APP" "$STAGE/dmg/DisplayGuard.app"
ln -s /Applications "$STAGE/dmg/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "DisplayGuard" -srcfolder "$STAGE/dmg" -ov -format UDZO "$DMG"
hdiutil verify -quiet "$DMG" || die "hdiutil verify failed: $DMG"
log "Created $DMG"

# 5. ZIP: the app and the CLI at the top level. Code signatures live in _CodeSignature and in the
#    Mach-O binaries, not in extended attributes, so the archive leaves out xattrs and resource forks
#    (no __MACOSX/ entries, e.g. from the non-removable com.apple.provenance attribute).
mkdir -p "$STAGE/zip"
ditto "$APP" "$STAGE/zip/DisplayGuard.app"
install -m 0755 "$BUILT_CLI" "$STAGE/zip/display-guard"
rm -f "$ZIP"
ditto -c -k --norsrc --noextattr --noacl "$STAGE/zip" "$ZIP"
log "Created $ZIP"

# 6. Checksums with bare file names, so `shasum -a 256 -c SHA256SUMS.txt` works next to the files
(cd "$OUT_DIR" && shasum -a 256 "$BASENAME.dmg" "$BASENAME.zip" > SHA256SUMS.txt)
log "Wrote $SUMS"
cat "$SUMS"
