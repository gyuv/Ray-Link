#!/usr/bin/env bash
set -euo pipefail

REPO="gyuv/Ray-Link"
INSTALL_DIR="/Applications"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "⚡ Ray-Link Lightweight Universal Installer (Intel & Apple Silicon)"
API_JSON="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest")"
ZIP_URL="$(echo "$API_JSON" | python3 -c "import sys,json; d=json.load(sys.stdin); print(next(a['browser_download_url'] for a in d['assets'] if a['name'].endswith('.zip')))")"
SUM_URL="$(echo "$API_JSON" | python3 -c "import sys,json; d=json.load(sys.stdin); print(next((a['browser_download_url'] for a in d['assets'] if a['name']=='SHA256SUMS.txt'), ''))")"

ZIP_FILE="$TMP_DIR/Ray-Link.zip"
echo "⬇ Downloading $(basename "$ZIP_URL")..."
curl -fsSL "$ZIP_URL" -o "$ZIP_FILE"

if [[ -n "$SUM_URL" ]]; then
  curl -fsSL "$SUM_URL" -o "$TMP_DIR/SHA256SUMS.txt"
  EXPECTED="$(grep '\.zip$' "$TMP_DIR/SHA256SUMS.txt" | awk '{print $1}')"
  ACTUAL="$(shasum -a 256 "$ZIP_FILE" | awk '{print $1}')"
  if [[ "$EXPECTED" != "$ACTUAL" ]]; then
    echo "❌ SHA-256 verification failed!"
    exit 1
  fi
  echo "✅ SHA-256 verified."
fi

echo "📦 Installing to ${INSTALL_DIR}/Ray-Link.app..."
rm -rf "${INSTALL_DIR}/Ray-Link.app"
ditto -x -k "$ZIP_FILE" "$INSTALL_DIR"
xattr -cr "${INSTALL_DIR}/Ray-Link.app" || true

echo "🚀 Installed! Launching Ray-Link..."
open "${INSTALL_DIR}/Ray-Link.app"
