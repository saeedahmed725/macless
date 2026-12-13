#!/usr/bin/env bash
set -euo pipefail

# Checks or applies Macless ikernel patches cleanly against an upstream tiann/iDroid checkout.
# Usage:
#   ./scripts/apply-idroid-patches.sh --check /path/to/iDroid
#   ./scripts/apply-idroid-patches.sh --apply /path/to/iDroid
#   ./scripts/apply-idroid-patches.sh --revert /path/to/iDroid

MODE="${1:---check}"
IDROID_DIR="${2:-../iDroid}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_DIR="$SCRIPT_DIR/../patches/idroid"

if [ ! -d "$IDROID_DIR/.git" ]; then
  echo "error: '$IDROID_DIR' is not a git checkout of tiann/iDroid" >&2
  exit 1
fi

PATCHES=("$PATCH_DIR"/*.patch)
if [ "${#PATCHES[@]}" -eq 0 ]; then
  echo "No patches found in $PATCH_DIR"
  exit 0
fi

case "$MODE" in
  --check)
    for p in "${PATCHES[@]}"; do
      echo "[check] $(basename "$p")"
      git -C "$IDROID_DIR" apply --check "$p"
    done
    echo "All iDroid patches apply cleanly!"
    ;;
  --apply)
    for p in "${PATCHES[@]}"; do
      echo "[apply] $(basename "$p")"
      git -C "$IDROID_DIR" apply "$p"
    done
    echo "Applied all iDroid patches."
    ;;
  --revert)
    for ((i=${#PATCHES[@]}-1; i>=0; i--)); do
      p="${PATCHES[$i]}"
      echo "[revert] $(basename "$p")"
      git -C "$IDROID_DIR" apply --reverse "$p"
    done
    echo "Reverted all iDroid patches."
    ;;
  *)
    echo "Usage: $0 [--check|--apply|--revert] /path/to/iDroid" >&2
    exit 2
    ;;
esac
