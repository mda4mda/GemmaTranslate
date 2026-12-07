#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$PROJECT_DIR/build"
APP_NAME="GemmaTranslate"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
HELPERS_DIR="$APP_BUNDLE/Contents/Helpers"
DESKTOP_DMG="/Users/michael.anderson/Desktop/$APP_NAME.dmg"

echo "==> Building release binary..."
cd "$PROJECT_DIR"
swift build -c release --disable-sandbox

BIN_PATH="$PROJECT_DIR/.build/release/$APP_NAME"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "ERROR: release binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$BUILD_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$HELPERS_DIR"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# Use prebuilt AppIcon.icns if available, otherwise generate it
if [[ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$PROJECT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
else
  ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
  swift "$PROJECT_DIR/Scripts/make_icon.swift" "$ICONSET_DIR"
  iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
  rm -rf "$ICONSET_DIR"
fi

# Write Info.plist
cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>GemmaTranslate</string>
    <key>CFBundleExecutable</key>
    <string>GemmaTranslate</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.michaelanderson.GemmaTranslate</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>GemmaTranslate</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.5.2</string>
    <key>CFBundleVersion</key>
    <string>13</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Word &amp; PDF Documents</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.pdf</string>
                <string>org.openxmlformats.wordprocessingml.document</string>
                <string>com.microsoft.word.doc</string>
                <string>public.rtf</string>
                <string>public.plain-text</string>
            </array>
        </dict>
    </array>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>Translate Document to English with GemmaTranslate</string>
            </dict>
            <key>NSMessage</key>
            <string>translateDocumentService</string>
            <key>NSPortName</key>
            <string>GemmaTranslate</string>
            <key>NSSendFileTypes</key>
            <array>
                <string>com.adobe.pdf</string>
                <string>org.openxmlformats.wordprocessingml.document</string>
                <string>com.microsoft.word.doc</string>
                <string>public.rtf</string>
                <string>public.plain-text</string>
            </array>
            <key>NSSendTypes</key>
            <array>
                <string>public.file-url</string>
                <string>NSFilenamesPboardType</string>
            </array>
        </dict>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>Translate Selection to English with GemmaTranslate</string>
            </dict>
            <key>NSMessage</key>
            <string>translateSelectionService</string>
            <key>NSPortName</key>
            <string>GemmaTranslate</string>
            <key>NSSendTypes</key>
            <array>
                <string>NSStringPboardType</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

echo "==> Bundling self-contained llama-server + Metal/CPU ggml plugins..."
LLAMA_SERVER_SRC="$(readlink -f /opt/homebrew/bin/llama-server)"
cp "$LLAMA_SERVER_SRC" "$HELPERS_DIR/llama-server"
chmod 755 "$HELPERS_DIR/llama-server"

# Copy all ggml backend .so plugins (Metal, BLAS, Apple Silicon CPUs)
GGML_LIBEXEC="$(brew --prefix ggml)/libexec"
for plugin in "$GGML_LIBEXEC"/*.so; do
  cp "$(readlink -f "$plugin")" "$HELPERS_DIR/$(basename "$plugin")"
  chmod 755 "$HELPERS_DIR/$(basename "$plugin")"
done

# Recursively copy all non-system dylibs referenced by llama-server and plugins, rewriting paths to @loader_path
python3 - "$HELPERS_DIR" << 'PYEOF'
import os, sys, shutil, subprocess

helpers_dir = sys.argv[1]
search_dirs = [
    "/opt/homebrew/opt/llama.cpp/lib",
    "/opt/homebrew/opt/ggml/lib",
    "/opt/homebrew/opt/libomp/lib",
    "/opt/homebrew/opt/openssl@4/lib",
    "/opt/homebrew/lib",
]

def get_deps(path):
    out = subprocess.check_output(["otool", "-L", path], text=True)
    deps = []
    for line in out.splitlines()[1:]:
        dep = line.strip().split(" (", 1)[0]
        if dep.startswith("/System/") or dep.startswith("/usr/lib/"):
            continue
        deps.append(dep)
    return deps

def resolve_dep(dep):
    if dep.startswith("@"):
        name = os.path.basename(dep)
        for d in search_dirs:
            cand = os.path.join(d, name)
            if os.path.exists(cand):
                return os.path.realpath(cand), name
        raise RuntimeError(f"Cannot resolve {dep}")
    if os.path.exists(dep):
        return os.path.realpath(dep), os.path.basename(dep)
    raise RuntimeError(f"Missing dep {dep}")

processed = set()
queue = [os.path.join(helpers_dir, f) for f in os.listdir(helpers_dir)]

while queue:
    target = queue.pop(0)
    if target in processed or not os.path.isfile(target):
        continue
    processed.add(target)
    os.chmod(target, 0o755)

    # Set dylib id for shared libs
    if target.endswith(".dylib") or target.endswith(".so"):
        subprocess.run(["install_name_tool", "-id", f"@loader_path/{os.path.basename(target)}", target], check=False)

    for dep in get_deps(target):
        if dep.startswith("@loader_path/"):
            continue
        src_real, dep_name = resolve_dep(dep)
        dest = os.path.join(helpers_dir, dep_name)
        if not os.path.exists(dest):
            shutil.copy2(src_real, dest)
            os.chmod(dest, 0o755)
            queue.append(dest)
        subprocess.run(["install_name_tool", "-change", dep, f"@loader_path/{dep_name}", target], check=True)

# Clean old Homebrew rpaths on llama-server and set @loader_path
server_bin = os.path.join(helpers_dir, "llama-server")
out = subprocess.check_output(["otool", "-l", server_bin], text=True)
lines = out.splitlines()
for i, line in enumerate(lines):
    if "cmd LC_RPATH" in line and i + 2 < len(lines):
        rpath = lines[i+2].strip().split(" ", 2)[1]
        subprocess.run(["install_name_tool", "-delete_rpath", rpath, server_bin], check=False)
subprocess.run(["install_name_tool", "-add_rpath", "@loader_path", server_bin], check=False)
print(f"Bundled {len(processed)} helper binaries/libraries into {helpers_dir}")
PYEOF

echo "==> Ad-hoc code signing bundled helpers and app..."
for f in "$HELPERS_DIR"/*.dylib "$HELPERS_DIR"/*.so "$HELPERS_DIR/llama-server"; do
  codesign --force --sign - "$f"
done
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Verifying bundled llama-server has zero /opt/homebrew dependencies..."
if otool -L "$HELPERS_DIR/llama-server" "$HELPERS_DIR"/*.dylib "$HELPERS_DIR"/*.so | grep -q "/opt/homebrew"; then
  echo "WARNING: Found remaining /opt/homebrew reference!" >&2
  otool -L "$HELPERS_DIR/llama-server" "$HELPERS_DIR"/*.dylib "$HELPERS_DIR"/*.so | grep "/opt/homebrew"
  exit 1
fi
env -u DYLD_LIBRARY_PATH "$HELPERS_DIR/llama-server" --version

DMG_STAGING="$BUILD_DIR/dmg-staging"
rm -rf "$DMG_STAGING"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"

if [[ "${SKIP_DMG:-0}" == "1" ]]; then
  echo "==> Skipping DMG creation (SKIP_DMG=1). Staging ready at: $DMG_STAGING"
  exit 0
fi

echo "==> Creating DMG installer on Desktop: $DESKTOP_DMG..."
rm -f "$DESKTOP_DMG"
hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$DMG_STAGING" \
  -ov \
  -format UDZO \
  "$DESKTOP_DMG"

echo "==> Done! Installer saved to: $DESKTOP_DMG"
ls -lh "$DESKTOP_DMG"
