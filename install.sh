#!/usr/bin/env sh
# Macless Installer for Linux & macOS
# Usage (instant prebuilt release):
#   curl -fsSL https://raw.githubusercontent.com/saeedahmed725/macless/main/install.sh | sh
# Build from local checkout or source:
#   ./install.sh --local
#   ./install.sh --from-source

set -eu

INSTALL_DIR="${MACLESS_INSTALL_DIR:-$HOME/.local/bin}"
REPO="${MACLESS_REPO:-saeedahmed725/macless}"
VERSION="${MACLESS_VERSION:-latest}"
LOCAL_MODE=0
FROM_SOURCE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --local) LOCAL_MODE=1 ;;
    --from-source) FROM_SOURCE=1 ;;
    --version)
      shift
      VERSION="${1:-latest}"
      ;;
  esac
  shift
done

TMP_DIR=""
cleanup() {
  if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

detect_asset() {
  os="$(uname -s)"
  arch="$(uname -m)"
  case "$os" in
    Linux) os_part="linux" ;;
    Darwin) os_part="macos" ;;
    *) return 1 ;;
  esac
  case "$arch" in
    x86_64|amd64) arch_part="x64" ;;
    aarch64|arm64) arch_part="arm64" ;;
    *) return 1 ;;
  esac
  if [ "$os_part" = "macos" ] && [ "$arch_part" = "x64" ]; then
    return 1
  fi
  printf '%s' "macless-${os_part}-${arch_part}.tar.gz"
}

download_file() {
  url="$1"
  out="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$out"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$out" "$url"
  else
    return 1
  fi
}

try_install_prebuilt() {
  asset="$(detect_asset)" || return 1
  if [ "$VERSION" = "latest" ]; then
    url="https://github.com/${REPO}/releases/latest/download/${asset}"
  else
    url="https://github.com/${REPO}/releases/download/${VERSION}/${asset}"
  fi

  TMP_DIR="$(mktemp -d)"
  archive="$TMP_DIR/$asset"
  echo "==> Downloading prebuilt Macless ($VERSION: $asset)..."
  if ! download_file "$url" "$archive"; then
    echo "  [!] Prebuilt download unavailable; falling back to building from source..." >&2
    rm -rf "$TMP_DIR"
    TMP_DIR=""
    return 1
  fi

  tar -xzf "$archive" -C "$TMP_DIR"
  if [ ! -f "$TMP_DIR/macless" ]; then
    echo "  [!] Archive did not contain macless binary; falling back to source..." >&2
    rm -rf "$TMP_DIR"
    TMP_DIR=""
    return 1
  fi

  mkdir -p "$INSTALL_DIR"
  cp "$TMP_DIR/macless" "$INSTALL_DIR/macless"
  chmod +x "$INSTALL_DIR/macless"
  echo "  [OK] Installed $INSTALL_DIR/macless"
  return 0
}

INSTALLED=0
if [ "$LOCAL_MODE" -eq 0 ] && [ "$FROM_SOURCE" -eq 0 ]; then
  if try_install_prebuilt; then
    INSTALLED=1
  fi
fi

if [ "$INSTALLED" -eq 0 ]; then
  if ! command -v dart >/dev/null 2>&1; then
    echo "Error: dart not found on PATH. Install Flutter (https://flutter.dev) first." >&2
    exit 1
  fi

  if [ "$LOCAL_MODE" -eq 1 ] || [ -f "./cli/bin/macless.dart" ]; then
    REPO_ROOT="$(pwd)"
    echo "==> Building from local checkout: $REPO_ROOT"
  else
    if ! command -v git >/dev/null 2>&1; then
      echo "Error: git is required to build from source." >&2
      exit 1
    fi
    TMP_DIR="$(mktemp -d)"
    REPO_URL="https://github.com/${REPO}.git"
    echo "==> Cloning $REPO_URL..."
    git clone --depth 1 "$REPO_URL" "$TMP_DIR/repo"
    REPO_ROOT="$TMP_DIR/repo"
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
fi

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
