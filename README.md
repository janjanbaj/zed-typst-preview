# Typst Preview for Zed

This Zed development extension connects Zed to [Tinymist](https://github.com/Myriad-Dreamin/tinymist) to render live previews of `.typ` files and Markdown notes with Typst or LaTeX math. The proxy feeds unsaved buffers to Tinymist, wraps Markdown in an in-memory Typst document through [cmarker](https://typst.app/universe/package/cmarker/), and routes LaTeX math through [MiTeX](https://typst.app/universe/package/mitex/) (`@preview/mitex:0.2.5`) whenever it detects LaTeX commands. You can view the result in your default browser or in a chromeless native macOS companion window without forking Zed.

## What it provides

- **Live unsaved previews** for `.typ` and Markdown buffers, switching automatically across open tabs and falling back to the most recently active file when you close a tab.
- **Typst and LaTeX math in Markdown**: `$...$` and `$$...$$` compile as native Typst math, or automatically through `@preview/mitex:0.2.5` when the document contains LaTeX syntax such as `\frac`, `\alpha`, `\mathcal`, `_{...}`, or `^{...}`.
- **Paginated Markdown layout and PDF export**: Markdown previews render on US Letter pages (`0.75in` margins, page numbers), debounce edits by `300ms` for files `>= 4 KB`, and export `<filename>.pdf` beside the `.md` file for both Typst and LaTeX math.
- **Native macOS companion window**: a standalone Swift `WKWebView` window (`companion/macos/TypstPreviewWindow.swift`) that tiles under window managers like AeroSpace and exits automatically when the language server stops.
- **Editor assistance**: Tinymist completions and document-local math history inside `.typ` and Markdown math/headers, **Typst math** diagnostics on Typst-math Markdown, and cursor-follow / click-to-jump navigation on standalone `.typ` files.

## Installation

1. Install [Zed](https://zed.dev/) and Rust via [rustup](https://rustup.rs/).
2. Clone this repository into a permanent directory and run `./scripts/setup.sh` to compile the WASM extension, native Rust proxy, and (on macOS) the companion window.
3. Open **Extensions → Install Dev Extension** in Zed and select that directory.
4. Enable the language servers in `~/.config/zed/settings.json` (the setup script prints the full snippet including `nativePath`):

```json
{
  "languages": {
    "Typst": { "language_servers": ["tinymist-preview", "!tinymist", "..."] },
    "Markdown": { "language_servers": ["markdown-typst-preview", "..."] }
  }
}
```

Keep any other Markdown language servers enabled. On first launch, the extension downloads Tinymist (`0.14.10`, Typst `0.14.2`) if none is configured or on `PATH`, and Tinymist downloads `cmarker:0.1.8` (and `mitex:0.2.5` on LaTeX Markdown). After rebuilding the extension, run **`zed: reload extensions`** and **`editor: restart language server`**.

## Usage & Code Actions

Open any `.typ` or `.md` file (see [examples/math.md](examples/math.md) and [examples/styled.md](examples/styled.md)). The preview opens automatically on a dynamically allocated loopback port.

In Markdown, single dollars render inline math (inner padding such as `$ H(t) $` is normalized for preview without shifting editor positions) and double dollars render display math. If a Markdown file uses LaTeX commands, the proxy renders its equations with MiTeX and suppresses Typst-only math diagnostics automatically.

Press **Cmd+.** (or **Cmd+Shift+P → `editor: toggle code actions`**) inside an active document for preview controls:

- **Open in Preview Window**: opens the macOS companion window (when built) and makes it the active target for the session.
- **Open in Browser**: closes any open companion window, opens the live preview in your default browser, and switches the session to browser mode.
- **Markdown Typst Preview: Export PDF**: compiles `<filename>.pdf` (US Letter) in the same directory as the `.md` file.
- **Typst Preview: Toggle Cursor Follow / Sync Cursor to Preview**: controls editor-to-preview scroll sync on standalone `.typ` files.

## Markdown Styling, Keymaps & Completions

- **Per-document styling**: Place a single triple-quoted (`"""`) Typst block at the very top of a Markdown file to run `#let`, `#set`, or `#show` rules before rendering (see [examples/styled.md](examples/styled.md)). Only a complete leading block executes; backtick fences stay ordinary code blocks.
- **Math delimiter pairing**: Merge [config/markdown-math-keymap.json](config/markdown-math-keymap.json) and [config/typst-math-keymap.json](config/typst-math-keymap.json) into your Zed keymap (`zed: open keymap file`) to auto-pair `$`, `"`, `(`, `[`, and `{` with **Tab** exit while preserving Vim normal mode.
- **Completions & math history**: Inside `$...$`/`$$...$$` or a leading `"""` header, the proxy serves Tinymist completions alongside document-local math history (up to 2,000 terms, 40 suggestions, refreshed after `180ms` idle, never written to disk). Typst-math errors in Markdown appear as **Typst math** diagnostics at the original source positions.

## macOS Companion Window

Compile the zero-dependency Swift `AppKit`/`WKWebView` companion binary:

```sh
swiftc -O -framework AppKit -framework WebKit \
  companion/macos/TypstPreviewWindow.swift \
  -o target/release/typst-preview-window
```

Both `typst-preview-proxy` (in `target/release/`) and `proxy.mjs` (in Zed's extension work directory) discover `typst-preview-window` automatically when placed beside them, or via `previewProxy.companionPath`. Otherwise they fall back to your default browser.

The window runs as a chromeless regular macOS app so AeroSpace can tile and move it on your grid, and it watches `--parent-pid` via `kqueue` to close automatically when Zed stops the LSP. Shortcuts inside the window: `Cmd+T` toggles Always-on-Top, `Cmd++`/`Cmd+-`/`Cmd+0` zoom, `Cmd+R` reloads, `Cmd+P` prints, and `Cmd+W` closes.

## Configuration

Configure `lsp.tinymist-preview.settings` and `lsp.markdown-typst-preview.settings` independently (keep `settings` and `initialization_options` identical if you supply both):

| Option (`previewProxy.*`) | Default | Effect |
| :--- | :--- | :--- |
| `openBrowser` | `true` | Auto-open the preview on first document open. |
| `companion` | `true` (macOS) | Prefer `typst-preview-window` over the system browser when available. |
| `companionPath` | auto | Explicit absolute path to `typst-preview-window`. |
| `nativePath` | unset (Node) | Explicit absolute path to the native Rust `typst-preview-proxy` binary. |
| `mode` | `"document"` | Tinymist preview mode: `"document"` or `"slide"`. |
| `followCursor` | `true` (`.typ`) | Sync preview scroll with cursor movement in standalone `.typ` files. |
| `refresh` | `"onType"` | Set `"onSave"` to recompile large Markdown notes only on save. |
| `partialRendering` | `false` | Forward Tinymist's experimental `--partial-rendering` flag. |

Set `binary.path` on either server to select a custom Tinymist executable.

## Native Rust Proxy & Development

To build the WASM extension and optional native Rust proxy:

```sh
rustup target add wasm32-wasip1
cargo build -p typst-preview-proxy --release --locked
cargo build -p zed-typst-preview --release --target wasm32-wasip1 --locked
cp target/wasm32-wasip1/release/zed_typst_preview.wasm extension.wasm
```

Point `previewProxy.nativePath` at `$PWD/target/release/typst-preview-proxy` in Zed's `settings.json` to use the Rust proxy instead of Node. Run tests with:

```sh
cargo test -p typst-preview-proxy --locked
node --test tests/*.test.mjs
PROXY_TEST_BINARY="$PWD/target/release/typst-preview-proxy" node --test tests/*.test.mjs
```

Set `TINYMIST_TEST_BINARY` to a Tinymist `0.14.10` binary to include the real-Tinymist integration tests.

## Limitations & Docs

- Markdown preview-to-source click navigation is disabled because `cmarker` has no exact source map, and edit-follow scrolling is approximate on documents with large images or tables.
- Only embedded Typst math errors map to Markdown diagnostics; header, package, and LaTeX errors remain unmapped and keep the last valid preview visible.
- See [HANDOFF.md](HANDOFF.md), [docs/WORK_LOG.md](docs/WORK_LOG.md), [docs/rust-proxy/README.md](docs/rust-proxy/README.md), and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for architecture details and attribution.
