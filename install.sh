#!/bin/bash
# Builds Agent Ring from source, installs it to /Applications (or ~/Applications),
# adds the `ring` command to ~/.local/bin, and offers to connect your AI tools.
set -euo pipefail
cd "$(dirname "$0")"

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "Agent Ring needs Apple's developer tools to build. Run:  xcode-select --install"
  echo "then run this script again."
  exit 1
fi

./scripts/build.sh

DEST="/Applications"
[ -w "$DEST" ] || DEST="$HOME/Applications"
mkdir -p "$DEST"
pkill -x AgentRing 2>/dev/null || true
rm -rf "$DEST/Agent Ring.app"
cp -R "dist/Agent Ring.app" "$DEST/"
echo "✓ Installed $DEST/Agent Ring.app"

mkdir -p "$HOME/.local/bin"
ln -sf "$DEST/Agent Ring.app/Contents/MacOS/ring" "$HOME/.local/bin/ring"
echo "✓ ring command at ~/.local/bin/ring"
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) echo "  (add ~/.local/bin to your PATH to type 'ring' directly: echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc)";;
esac

echo
if [ "${1:-}" = "--all" ]; then
  "$HOME/.local/bin/ring" setup --all
else
  "$HOME/.local/bin/ring" setup
fi

open "$DEST/Agent Ring.app"
echo
echo "Agent Ring is running — look for the ring of dots in your menu bar."
echo
echo "One more thing: open System Settings → Lock Screen and"
echo "  • set 'Start Screen Saver when inactive' to Never, so Apple's screensaver doesn't cover the ring"
echo "  • make 'Turn display off' longer than the ring's idle delay (5 minutes), or the screen turns off before the ring appears"
