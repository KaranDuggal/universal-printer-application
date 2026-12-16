#!/usr/bin/env bash
# Registers a locally built Linux app for "Open with" (PDF / JPG / PNG).
#
# Usage:
#   fvm flutter build linux --release
#   ./tool/install_desktop_entry.sh
#
# Remove it again with:
#   rm ~/.local/share/applications/com.duggal.universalprinter.desktop
#   update-desktop-database ~/.local/share/applications

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT/build/linux/x64/release/bundle/myprinter"
ICON="$ROOT/assets/app_icon.png"
APPS="$HOME/.local/share/applications"
DESKTOP="$APPS/com.duggal.universalprinter.desktop"

if [ ! -x "$BIN" ]; then
  echo "Linux app not built yet. Run: fvm flutter build linux --release" >&2
  exit 1
fi

mkdir -p "$APPS"

cat > "$DESKTOP" <<EOF
[Desktop Entry]
Name=Universal Printer Application
Comment=Print directly to network printers over IPP
Exec=$BIN %f
Icon=$ICON
Terminal=false
Type=Application
Categories=Office;Utility;
MimeType=application/pdf;application/x-pdf;image/jpeg;image/png;
Keywords=print;printer;pdf;photo;
StartupWMClass=com.duggal.universalprinter
EOF

chmod +x "$DESKTOP"
update-desktop-database "$APPS" 2>/dev/null || true

echo "Installed $DESKTOP"
echo "Right-click a PDF or photo -> Open With -> Universal Printer Application."
