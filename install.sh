#!/bin/sh

# Install the latest gitai release binary for this platform.
# Pure download — no Go, no source, no compilation.
#
# Usage:
#   curl -sL https://raw.githubusercontent.com/parthdande/gitai/main/install.sh | sh

set -e

REPO="parthdande/gitai"
DEST_DIR="$HOME/.local/bin"

if [ "$GITAI_UPDATE" = "true" ]; then
    echo "Updating GitAI..."
else
    echo "Installing GitAI..."
fi

# --- Detect platform -------------------------------------------------
os="$(uname -s)"
arch="$(uname -m)"

case "$os" in
    Linux)  os=linux ;;
    Darwin) os=darwin ;;
    MINGW*|MSYS*|CYGWIN*)
        os=windows
        ;;
    *)
        echo "Error: unsupported OS '$os'. Build from source instead:" >&2
        echo "  git clone https://github.com/$REPO && go build -o gitai ./cmd" >&2
        exit 1
        ;;
esac

case "$arch" in
    x86_64|amd64) arch=amd64 ;;
    arm64|aarch64) arch=arm64 ;;
    *)
        echo "Error: unsupported architecture '$arch'" >&2
        exit 1
        ;;
esac

# --- Fetch latest release (pinned version: override with GITAI_VERSION) -
version="${GITAI_VERSION:-}"
if [ -z "$version" ]; then
    version="$(
        curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" |
            grep -oE '"tag_name":\s*"v[^"]+"' |
            head -n1 |
            sed 's/.*"v\([^"]*\)"/\1/'
    )"
fi
if [ -z "$version" ]; then
    echo "Error: could not determine the latest release version. Is the network available?" >&2
    exit 1
fi
echo " Latest version: $version"

ext="tar.gz"
[ "$os" = "windows" ] && ext="zip"
asset="gitai_${version}_${os}_${arch}.${ext}"
url="https://github.com/$REPO/releases/download/v$version/$asset"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo " Downloading $asset ..."
curl -fsSL "$url" -o "$tmp/$asset"

case "$ext" in
    tar.gz) tar -xz -f "$tmp/$asset" -C "$tmp" ;;
    zip)    command -v unzip >/dev/null 2>&1 || { echo "Error: unzip is required" >&2; exit 1; }
            unzip -q -d "$tmp" "$tmp/$asset" ;;
esac

bin="gitai"
[ "$os" = "windows" ] && bin="gitai.exe"

# --- Install ---------------------------------------------------------
mkdir -p "$DEST_DIR"
if [ ! -d "$DEST_DIR" ] && [ ! -w "$DEST_DIR" ]; then
    echo "Error: cannot write to $DEST_DIR" >&2
    exit 1
fi
mv "$tmp/$bin" "$DEST_DIR/$bin"
chmod +x "$DEST_DIR/$bin"

# --- Config (first install only) --------------------------------------
CONFIG_DIR="$HOME/.gitai"
if [ ! -d "$CONFIG_DIR" ]; then
    mkdir -p "$CONFIG_DIR"
    if [ ! -f "$CONFIG_DIR/gitai.json" ]; then
        cat > "$CONFIG_DIR/gitai.json" << 'EOF'
{
  "api_base": "",
  "api_key": "",
  "model": ""
}
EOF
        echo " Created config file at $CONFIG_DIR/gitai.json"
    fi
fi

echo "--------------------------------------------------------"
if [ "$GITAI_UPDATE" = "true" ]; then
    echo " GitAI updated to $version!"
else
    echo " GitAI $version installed to $DEST_DIR/$bin"
    echo "--------------------------------------------------------"
    echo "Next steps:"
    echo "  1. Add your API settings to $CONFIG_DIR/gitai.json"
    echo "  2. Run 'gitai commit' in any Git repo with staged changes"
fi
echo "--------------------------------------------------------"
if ! printf '%s\n' "${PATH}" | tr ':' '\n' | grep -qx "$DEST_DIR"; then
    echo " Note: $DEST_DIR is not in your PATH."
    echo " Add it:  export PATH=\"\$HOME/.local/bin:\$PATH\""
fi
