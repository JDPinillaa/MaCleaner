#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PROJECT_PATH="$ROOT_DIR/MaCleanerApp/MaCleanerApp.xcodeproj"
SCHEME="MaCleanerApp"
CONFIGURATION="Release"
APP_NAME="MaCleaner.app"
DMG_NAME="MaCleaner.dmg"

OUTPUT_DIR="$ROOT_DIR/dist"
INSTALL_APP=0
INSTALL_DIR="/Applications"
CREATE_DMG=1

usage() {
  cat <<'EOF'
Usage: ./scripts/package-app.sh [options]

Builds MaCleaner.app in Release mode using xcodebuild, verifies its ad-hoc code
signature, and packages dist/MaCleaner.app and dist/MaCleaner.dmg.

Options:
  --install              Copy MaCleaner.app to /Applications (or --install-dir)
  --install-dir <dir>    Target directory for --install (implies --install)
  --output-dir <dir>     Output directory for packaged artifacts (default: ./dist)
  --no-dmg               Skip creating MaCleaner.dmg
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --install)
      INSTALL_APP=1
      shift
      ;;
    --install-dir)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "Error: --install-dir requires a directory path." >&2
        exit 2
      fi
      INSTALL_APP=1
      INSTALL_DIR="$2"
      shift 2
      ;;
    --output-dir)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "Error: --output-dir requires a directory path." >&2
        exit 2
      fi
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --no-dmg)
      CREATE_DMG=0
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown option '$1'." >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ ! -d "$PROJECT_PATH" ]]; then
  echo "Error: Xcode project not found at $PROJECT_PATH" >&2
  exit 1
fi

if [[ "$INSTALL_APP" -eq 1 ]]; then
  if [[ ! -d "$INSTALL_DIR" ]]; then
    echo "Error: install directory does not exist: $INSTALL_DIR" >&2
    exit 1
  fi
  if [[ ! -w "$INSTALL_DIR" ]]; then
    echo "Error: install directory is not writable: $INSTALL_DIR" >&2
    exit 1
  fi
fi

SCRATCH_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$SCRATCH_DIR"
}
trap cleanup EXIT

DERIVED_DATA="$SCRATCH_DIR/DerivedData"
BUILD_LOG="$SCRATCH_DIR/xcodebuild.log"

echo "Building $APP_NAME ($CONFIGURATION)..."
if ! xcodebuild \
  -project "$PROJECT_PATH" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath "$DERIVED_DATA" \
  build >"$BUILD_LOG" 2>&1; then
  cat "$BUILD_LOG" >&2
  exit 1
fi

BUILT_APP="$DERIVED_DATA/Build/Products/$CONFIGURATION/$APP_NAME"
if [[ ! -d "$BUILT_APP" ]]; then
  echo "Error: expected app bundle at $BUILT_APP" >&2
  exit 1
fi

echo "Verifying app bundle and signature..."
codesign --verify --deep --strict "$BUILT_APP"

mkdir -p "$OUTPUT_DIR"
OUT_APP="$OUTPUT_DIR/$APP_NAME"
rm -rf "$OUT_APP"
ditto "$BUILT_APP" "$OUT_APP"
codesign --verify --deep --strict "$OUT_APP"
echo "Packaged app: $OUT_APP"

if [[ "$CREATE_DMG" -eq 1 ]]; then
  STAGING_DIR="$SCRATCH_DIR/dmg-staging"
  mkdir -p "$STAGING_DIR"
  ditto "$OUT_APP" "$STAGING_DIR/$APP_NAME"
  ln -s /Applications "$STAGING_DIR/Applications"

  OUT_DMG="$OUTPUT_DIR/$DMG_NAME"
  rm -f "$OUT_DMG"
  echo "Creating disk image $OUT_DMG..."
  hdiutil create \
    -volname "MaCleaner" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$OUT_DMG" >/dev/null
  hdiutil verify "$OUT_DMG" >/dev/null
  echo "Packaged DMG: $OUT_DMG"
fi

if [[ "$INSTALL_APP" -eq 1 ]]; then
  OUTPUT_REAL="$(cd "$OUTPUT_DIR" && pwd -P)"
  INSTALL_REAL="$(cd "$INSTALL_DIR" && pwd -P)"
  TARGET_APP="$INSTALL_DIR/$APP_NAME"
  if [[ "$OUTPUT_REAL" != "$INSTALL_REAL" ]]; then
    rm -rf "$TARGET_APP"
    ditto "$BUILT_APP" "$TARGET_APP"
    codesign --verify --deep --strict "$TARGET_APP"
  fi
  echo "Installed app: $TARGET_APP"
fi
