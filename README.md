# GemmaTranslate

Native macOS DeepL-style translation app powered by a local Gemma 4 E4B GGUF model via Metal GPU (`llama.cpp`).

## Features
- **Double `⌘C` (`Cmd+C` twice)** anywhere on macOS to translate highlighted text to English.
- Automatically discovers Refine's local Gemma 4 E4B model (`~/Library/Application Support/com.runjuu.refine/Models/models--unsloth--gemma-4-E4B-it-GGUF`).
- Streaming two-pane DeepL-style UI with automatic source language detection, target language selection, tone options, copy/copy-and-close shortcuts (`⌘↩` / `⇧⌘↩`), history, and menu bar controls.
- Self-contained `.app` bundle with bundled `llama-server` and `ggml` Metal/CPU backend plugins.

## Building & Packaging
Requires Swift toolchain and `llama.cpp` installed via Homebrew (`brew install llama.cpp`):

```bash
./Scripts/package.sh
```

This builds a release binary, generates `AppIcon.icns`, bundles `llama-server` and its dylibs/Metal plugins into `build/GemmaTranslate.app`, signs the bundle, and creates `~/Desktop/GemmaTranslate.dmg`.
