#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

need() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Error: '$1' is required. $2" >&2
    exit 1
  fi
}

need rustup "Install Rust via https://rustup.rs/"
need cargo "Install Rust via https://rustup.rs/"

echo "==> Adding wasm32-wasip1 Rust target..."
rustup target add wasm32-wasip1

echo "==> Building native Rust preview proxy (release)..."
cargo build -p typst-preview-proxy --release --locked

echo "==> Building Zed extension WASM binary (release)..."
cargo build -p zed-typst-preview --release --target wasm32-wasip1 --locked
cp target/wasm32-wasip1/release/zed_typst_preview.wasm extension.wasm

COMPANION_BUILT=0
if [[ "$(uname -s)" == "Darwin" ]]; then
  if command -v swiftc >/dev/null 2>&1; then
    echo "==> Building native macOS companion window..."
    swiftc -O -framework AppKit -framework WebKit \
      companion/macos/TypstPreviewWindow.swift \
      -o target/release/typst-preview-window
    COMPANION_BUILT=1
  else
    echo "Warning: 'swiftc' not found; skipping macOS companion window (install Xcode Command Line Tools to enable it)." >&2
  fi
fi

# Sync into Zed's extension work directory if already installed on macOS.
ZED_WORK_DIR="$HOME/Library/Application Support/Zed/extensions/work/zed-typst-preview/tinymist"
if [[ -d "$ZED_WORK_DIR" ]]; then
  echo "==> Syncing proxy.mjs into Zed work directory..."
  cp proxy.mjs "$ZED_WORK_DIR/proxy.mjs"
  if [[ "$COMPANION_BUILT" -eq 1 ]]; then
    cp target/release/typst-preview-window "$ZED_WORK_DIR/typst-preview-window"
  fi
fi

PROXY_BIN="$ROOT/target/release/typst-preview-proxy"
if [[ "$(uname -s)" == MINGW* || "$(uname -s)" == CYGWIN* || "$(uname -s)" == MSYS* ]]; then
  PROXY_BIN="${PROXY_BIN}.exe"
fi

cat <<EOF

Build complete!
  Extension WASM: $ROOT/extension.wasm
  Native proxy:   $PROXY_BIN
EOF

if [[ "$COMPANION_BUILT" -eq 1 ]]; then
  echo "  macOS window:   $ROOT/target/release/typst-preview-window"
fi

cat <<EOF

Next steps in Zed:
  1. Open Extensions -> "Install Dev Extension" and select:
       $ROOT
  2. Add to ~/.config/zed/settings.json:

{
  "languages": {
    "Typst": { "language_servers": ["tinymist-preview", "!tinymist", "..."] },
    "Markdown": { "language_servers": ["markdown-typst-preview", "..."] }
  },
  "lsp": {
    "tinymist-preview": {
      "settings": {
        "previewProxy": {
          "nativePath": "$PROXY_BIN"
        }
      }
    },
    "markdown-typst-preview": {
      "settings": {
        "previewProxy": {
          "nativePath": "$PROXY_BIN"
        }
      }
    }
  }
}

  3. Run "zed: reload extensions" (and "editor: restart language server" on open files).
EOF
