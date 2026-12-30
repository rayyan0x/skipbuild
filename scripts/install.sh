#!/usr/bin/env bash
set -euo pipefail

REPO="rayyan0x/skipbuild"
INSTALL_DIR="${SKIPBUILD_INSTALL_DIR:-$HOME/.local/bin}"
VERSION="${1:-latest}"

# Detect OS and arch
OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH="$(uname -m)"
case "$ARCH" in
    x86_64|amd64) ARCH="x64" ;;
    aarch64|arm64) ARCH="arm64" ;;
    *) echo "Unsupported architecture: $ARCH" >&2; exit 1 ;;
esac

# Map OS to asset name
case "$OS" in
    linux) ASSET="skipbuild-linux-${ARCH}" ;;
    darwin) ASSET="skipbuild-macos-${ARCH}" ;;
    *) echo "Unsupported OS: $OS" >&2; exit 1 ;;
esac

# Portable SHA-256 tool (coreutils on Linux, shasum on macOS)
if command -v sha256sum >/dev/null 2>&1; then
    SHA256="sha256sum"
elif command -v shasum >/dev/null 2>&1; then
    SHA256="shasum -a 256"
else
    echo "No SHA-256 tool found (sha256sum or shasum); refusing to install an unverified binary." >&2
    exit 1
fi

# Resolve version via the release redirect instead of the unauthenticated API,
# which is rate-limited on shared CI runner IPs.
if [ "$VERSION" = "latest" ]; then
    LATEST_URL=$(curl -fsSLI -o /dev/null -w '%{url_effective}' --retry 3 --retry-delay 1 "https://github.com/$REPO/releases/latest" || true)
    VERSION=$(printf '%s\n' "$LATEST_URL" | sed -nE 's#.*/releases/tag/v([^/]+)/?$#\1#p')
    if [ -z "$VERSION" ]; then
        echo "Failed to determine latest version" >&2
        exit 1
    fi
fi

URL="https://github.com/$REPO/releases/download/v$VERSION/$ASSET"
SUMS_URL="https://github.com/$REPO/releases/download/v$VERSION/SHA256SUMS"

echo "Installing skipbuild v$VERSION ($ASSET) to $INSTALL_DIR"

# Create install directory
mkdir -p "$INSTALL_DIR"

# Download binary
TMP=$(mktemp)
SUMS_TMP="$TMP.sha256"
trap 'rm -f "$TMP" "$SUMS_TMP"' EXIT
curl -fsSL --retry 3 --retry-delay 1 "$URL" -o "$TMP"
chmod +x "$TMP"

# Verification is mandatory: a missing sums file or an unlisted asset must not
# silently install an unverified binary.
if ! curl -fsSL --retry 3 --retry-delay 1 "$SUMS_URL" -o "$SUMS_TMP"; then
    echo "Failed to download SHA256SUMS; refusing to install an unverified binary." >&2
    exit 1
fi
EXPECTED=$(awk -v asset="$ASSET" '$2 == asset || $2 == "*" asset { print $1; exit }' "$SUMS_TMP")
if [ -z "$EXPECTED" ]; then
    echo "Asset $ASSET is not listed in SHA256SUMS; refusing to install an unverified binary." >&2
    exit 1
fi
ACTUAL=$($SHA256 "$TMP" | awk '{print $1}')
if [ "$EXPECTED" != "$ACTUAL" ]; then
    echo "Checksum mismatch for $ASSET (expected $EXPECTED, got $ACTUAL)!" >&2
    exit 1
fi
echo "Checksum verified"

# Install
mv "$TMP" "$INSTALL_DIR/skipbuild"
echo "Installed skipbuild to $INSTALL_DIR/skipbuild"

# Make it usable immediately in this shell, and persist it for future shells.
# A script piped to `bash` (curl ... | bash) runs in a child process, so env
# changes cannot reach the caller's shell; updating the profile is what makes
# a new terminal pick it up.
case ":$PATH:" in
    *":$INSTALL_DIR:"*)
        echo "Path already contains $INSTALL_DIR."
        ;;
    *)
        export PATH="$INSTALL_DIR:$PATH"

        rc=""
        case "$(basename "${SHELL:-}")" in
            zsh)  rc="$HOME/.zshrc" ;;
            bash)
                if [ "$OS" = "darwin" ]; then rc="$HOME/.bash_profile"; else rc="$HOME/.bashrc"; fi
                ;;
            *) ;;
        esac

        added=""
        if [ -n "$rc" ] && [ "${SKIPBUILD_NO_MODIFY_PATH:-0}" != "1" ]; then
            if [ ! -f "$rc" ] || ! grep -Fqs "export PATH=\"$INSTALL_DIR:\$PATH\"" "$rc"; then
                printf '\n# added by skipbuild installer\nexport PATH="%s:$PATH"\n' "$INSTALL_DIR" >> "$rc"
                echo "Added $INSTALL_DIR to PATH in $rc."
            else
                echo "$rc already adds $INSTALL_DIR to PATH."
            fi
            added="$rc"
        fi

        echo ""
        if [ -n "$added" ]; then
            echo "Open a new terminal (or run 'source $added') so your shell picks up skipbuild."
        else
            echo "NOTE: '$INSTALL_DIR' is not on your PATH in this shell."
            if [ -z "$rc" ]; then
                echo "      Add this to your shell profile, then open a new terminal:"
                echo "        export PATH=\"$INSTALL_DIR:\$PATH\""
            elif [ "${SKIPBUILD_NO_MODIFY_PATH:-0}" = "1" ]; then
                echo "      Add this to $rc, then open a new terminal:"
                echo "        export PATH=\"$INSTALL_DIR:\$PATH\""
            fi
        fi
        ;;
esac

echo ""
echo "skipbuild is installed."
echo "  Verify:  skipbuild --version"
echo "  Next:    cd <your-project> && skipbuild --init"
echo "  Build:   cmake -S . -B build -G Ninja && cmake --build build"