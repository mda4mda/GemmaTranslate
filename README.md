# GemmaTranslate

Native macOS DeepL-style translation app powered by Google's local **Gemma 4** GGUF models on Apple Silicon Metal (`llama.cpp`).

## Features
- **Double `⌘C` (`Cmd+C` twice)** anywhere on macOS to translate highlighted text to English.
- **System-Wide Right-Click Document Translation (Word & PDF):** Right-click any `.docx`, `.doc`, `.pdf`, `.rtf`, or `.txt` in Finder → **Quick Actions → Translate Document to English** (or **Services** / **Open With → GemmaTranslate**, or drag & drop into the window).
  - Preserves Word `.docx` formatting, tables, styles, headers/footers, and images via native OOXML XML translation (converts legacy `.doc` via `textutil`).
  - Extracts PDF text via `PDFKit` with automatic **Apple Vision OCR** fallback for scanned PDFs, and outputs clean typeset English PDFs and/or converts PDFs into editable English Word `.docx` files.
- **Built-in Gemma 4 Setup & Downloader:** Automatically uses an existing local Gemma 4 model (including Refine's `models--unsloth--gemma-4-E4B-it-GGUF` or Hugging Face cache), or lets first-time users download and install **Gemma 4 E4B (5.1 GB)** or **Gemma 4 E2B Compact (3.2 GB)** directly inside the app with live progress and GGUF header verification.
- **Modern Frosted-Glass UI:** Translucent macOS vibrancy window, two-card split canvas, instant source language detection, target language picker, tone controls (`Natural`, `Formal`, `Casual`, `Concise`), streaming Metal inference, and recent translation history.
- **Background & Tray Mode:** Runs cleanly out of the Dock (`LSUIElement`), supports hiding the menu bar icon while staying active in the background, and starts silently at login.
- **Self-Contained Bundle:** Bundles `llama-server` and `ggml` Metal/CPU backend plugins inside `Contents/Helpers/` with zero external runtime dependencies.

## Building & Packaging
Requires Swift toolchain and `llama.cpp` installed via Homebrew (`brew install llama.cpp`):

```bash
./Scripts/package.sh
```

This compiles the release binary, bundles `llama-server` + Metal plugins, signs `build/GemmaTranslate.app`, and creates `~/Desktop/GemmaTranslate.dmg`.

## Public Distribution Note
For distributing outside your own Mac without Gatekeeper warnings (and so macOS preserves Accessibility permissions across updates), sign `GemmaTranslate.app` and `GemmaTranslate.dmg` with an **Apple Developer ID Application** certificate and notarize via `xcrun notarytool`.
