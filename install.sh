#!/bin/bash
# wsl-windows-proxy — One-click install
set -e

REPO="caspian-fong/wsl-windows-proxy"
BRANCH="main"
DEST="${HERMES_SKILLS_DIR:-$HOME/.hermes/skills/devops/wsl-windows-proxy}"

echo "==> Installing wsl-windows-proxy..."

# Method 1: Hermes tap (if hermes CLI is available)
if command -v hermes &>/dev/null && hermes skills tap list 2>/dev/null | grep -q "$REPO" 2>/dev/null; then
    echo "Already installed via Hermes tap."
    hermes skills tap list | grep "$REPO"
    exit 0
fi

if command -v hermes &>/dev/null; then
    echo "Trying Hermes tap..."
    if hermes skills tap add "$REPO" 2>/dev/null; then
        echo ""
        echo "  Done! Installed via Hermes tap."
        echo "  Load it with: hermes 'use wsl-windows-proxy'"
        exit 0
    fi
    echo "  (Hermes tap not supported in this version, falling back to git clone)"
fi

# Method 2: git clone
if [ -d "$DEST" ]; then
    echo "Already installed at $DEST"
    echo "To update: cd $DEST && git pull"
else
    mkdir -p "$(dirname "$DEST")"
    git clone --depth 1 --branch "$BRANCH" "https://github.com/$REPO.git" "$DEST"
    echo ""
    echo "  Done! Installed to $DEST"
fi

echo ""
echo "  Usage:"
echo "    hermes 'use wsl-windows-proxy'"
echo "    # Or manually: source \$DEST/SKILL.md for reference"
echo ""
