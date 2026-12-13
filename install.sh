#!/usr/bin/env sh
# Macless Installer for Linux & macOS
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/saeedahmed725/macless/main/install.sh | sh
# Or from a local checkout:
#   ./install.sh --local

set -eu

INSTALL_DIR="${MACLESS_INSTALL_DIR:-$HOME/.local/bin}"
REPO_URL="${MACLESS_REPO_URL:-https://github.com/saeedahmed725/macless.git}"
LOCAL_MODE=0

for arg in "$@"; do
  case "$arg" in
    --local) LOCAL_MODE=1 ;;
  esac
done

if ! command -v dart >/dev/null 2>&1; then
  echo "Error: dart not found on PATH. Install Flutter (https://flutter.dev) first." >&2
  exit 1
fi

TEMP_CLONE=""
cleanup() {
  if [ -n "$TEMP_CLONE" ] && [ -d "$TEMP_CLONE" ]; then
    rm -rf "$TEMP_CLONE"
  fi
}
trap cleanup EXIT

if [ "$LOCAL_MODE" -eq 1 ] || [ -f "./cli/bin/macless.dart" ]; then
  REPO_ROOT="$(pwd)"
  echo "==> Building from local checkout: $REPO_ROOT"
else
  if ! command -v git >/dev/null 2>&1; then
    echo "Error: git is required on PATH." >&2
    exit 1
  fi
  TEMP_CLONE="$(mktemp -d)"
  echo "==> Cloning $REPO_URL..."
  git clone --depth 1 "$REPO_URL" "$TEMP_CLONE"
  REPO_ROOT="$TEMP_CLONE"
fi

mkdir -p "$INSTALL_DIR"
echo "==> Compiling macless native binary..."
(
  cd "$REPO_ROOT/cli"
  dart pub get --offline >/dev/null 2>&1 || dart pub get
  dart compile exe bin/macless.dart -o "$INSTALL_DIR/macless"
)
chmod +x "$INSTALL_DIR/macless"

echo "  [OK] Installed $INSTALL_DIR/macless"
case ":${PATH}:" in
  *":$INSTALL_DIR:"*) ;;
  *)
    echo ""
    echo "Add $INSTALL_DIR to your shell PATH:"
    echo "  export PATH=\"$INSTALL_DIR:\$PATH\""
    ;;
esac

echo ""
echo "Macless installed successfully! Run:"
echo "  macless doctor"
echo "  macless panel"
echo "  macless run"
