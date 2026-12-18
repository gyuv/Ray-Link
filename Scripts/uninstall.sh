#!/usr/bin/env bash
set -euo pipefail

echo "🧹 Uninstalling Ray-Link..."
osascript -e 'quit app "Ray-Link"' 2>/dev/null || true
rm -rf "/Applications/Ray-Link.app"
rm -rf "$HOME/Library/Application Support/RayLink"
security delete-generic-password -s "com.gyuv.raylink" 2>/dev/null || true
echo "✅ Ray-Link cleanly removed."
