#!/usr/bin/env bash
# Gera NotchPrompter.app (assinatura ad hoc) a partir do código em notch-prompter/.
#
# Tenta primeiro o SwiftPM (`swift build`). Se o SwiftPM falhar (por exemplo, um
# Command Line Tools com o PackageDescription quebrado), compila direto com swiftc,
# baixando o HotKey (soffes/HotKey v0.2.1) para .build/deps.
#
# Uso: ./scripts/build-app.sh            (release)
#      CONFIG=debug ./scripts/build-app.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="${CONFIG:-release}"
APP_NAME="NotchPrompter"
# Nome exibido, diferente do NotchPrompter original para não confundir os dois apps.
DISPLAY_NAME="NotchPrompter AI"
BUNDLE_ID="io.github.felipetrevizam.notchprompter"
OUT_DIR="$ROOT/build"
# O .app é montado fora de pastas sincronizadas com o iCloud (Desktop/Documentos), que adicionam
# atributos estendidos que o codesign recusa. Padrão: ~/Applications/NotchPrompter.app
APP_DIR="${APP_DIR:-$HOME/Applications}"
APP="$APP_DIR/$APP_NAME.app"
HOTKEY_TAG="v0.2.1"
MIN_MACOS="14.0"

mkdir -p "$OUT_DIR" "$APP_DIR"
BINARY=""
MCP_BINARY=""

if [[ "${FORCE_SWIFTC:-0}" != "1" ]] && swift build -c "$CONFIG" --product "$APP_NAME" 2>"$OUT_DIR/swiftpm.log"; then
    swift build -c "$CONFIG" --product notchprompter-mcp 2>>"$OUT_DIR/swiftpm.log"
    BINARY="$(swift build -c "$CONFIG" --show-bin-path)/$APP_NAME"
    MCP_BINARY="$(swift build -c "$CONFIG" --show-bin-path)/notchprompter-mcp"
    echo "==> Compilado com SwiftPM"
else
    echo "==> SwiftPM indisponível ou falhou (veja build/swiftpm.log); compilando com swiftc"
    DEPS="$ROOT/.build/deps"
    MODS="$OUT_DIR/swiftc/modules"
    LIBS="$OUT_DIR/swiftc/lib"
    mkdir -p "$DEPS" "$MODS" "$LIBS"
    if [[ ! -d "$DEPS/HotKey" ]]; then
        git clone -q --depth 1 --branch "$HOTKEY_TAG" https://github.com/soffes/HotKey "$DEPS/HotKey"
    fi
    ARCH="$(uname -m)"
    TARGET="$ARCH-apple-macosx$MIN_MACOS"
    OPT="-O"
    [[ "$CONFIG" == "debug" ]] && OPT="-Onone -g"

    build_lib() { # nome, arquivos...
        local name="$1"; shift
        swiftc $OPT -target "$TARGET" -parse-as-library -swift-version 5 \
            -module-name "$name" -emit-module -emit-module-path "$MODS/$name.swiftmodule" \
            -emit-library -static -o "$LIBS/lib$name.a" "$@"
    }
    build_lib HotKey "$DEPS"/HotKey/Sources/HotKey/*.swift
    build_lib PrompterCore "$ROOT"/PrompterCore/*.swift

    swiftc $OPT -target "$TARGET" -parse-as-library -swift-version 5 \
        -module-name "$APP_NAME" -I "$MODS" -L "$LIBS" -lHotKey -lPrompterCore \
        -o "$OUT_DIR/swiftc/$APP_NAME" "$ROOT"/notch-prompter/*.swift
    BINARY="$OUT_DIR/swiftc/$APP_NAME"
    swiftc $OPT -target "$TARGET" -swift-version 5 \
        -module-name notchprompter_mcp -I "$MODS" -L "$LIBS" -lPrompterCore \
        -o "$OUT_DIR/swiftc/notchprompter-mcp" "$ROOT"/notchprompter-mcp/main.swift
    MCP_BINARY="$OUT_DIR/swiftc/notchprompter-mcp"
fi

echo "==> Montando $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/$APP_NAME"
# Servidor MCP (stdio) usado pelo app Claude e pelo Claude Code.
cp "$MCP_BINARY" "$APP/Contents/MacOS/notchprompter-mcp"

# Ícone do app a partir do AppIcon.appiconset (se iconutil existir).
ICONSET_SRC="$ROOT/notch-prompter/Assets.xcassets/AppIcon.appiconset"
if command -v iconutil >/dev/null && [[ -d "$ICONSET_SRC" ]]; then
    TMP_ICONSET="$(mktemp -d)/AppIcon.iconset"
    rm -rf "$TMP_ICONSET"; mkdir -p "$TMP_ICONSET"
    for s in 16 32 128 256 512; do
        cp "$ICONSET_SRC/NotchPrompterIcon-iOS-Default-${s}x${s}@1x.png" "$TMP_ICONSET/icon_${s}x${s}.png" 2>/dev/null || true
        cp "$ICONSET_SRC/NotchPrompterIcon-iOS-Default-${s}x${s}@2x.png" "$TMP_ICONSET/icon_${s}x${s}@2x.png" 2>/dev/null || true
    done
    iconutil -c icns "$TMP_ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null || true
    rm -rf "$TMP_ICONSET"
fi

# Ícone da barra de menus (NSImage lê SVG no macOS 14+); sem ele o app usa um SF Symbol.
cp "$ROOT/notch-prompter/Assets.xcassets/MenuBarIcon.imageset/MenuBarIcon.svg" "$APP/Contents/Resources/" 2>/dev/null || true

VERSION="$(git describe --tags --always 2>/dev/null || echo 1.0)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$DISPLAY_NAME</string>
    <key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>O NotchPrompter usa o microfone para seguir a sua fala no roteiro e para a ativação por voz.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>O NotchPrompter transcreve a sua fala e o áudio da reunião para acompanhar o roteiro e detectar perguntas.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>O NotchPrompter lê o slide atual do PowerPoint ou do Keynote para acompanhar a apresentação no roteiro.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>O NotchPrompter captura apenas o áudio do sistema para ouvir os outros participantes da reunião.</string>
</dict>
</plist>
PLIST

echo "==> Assinando (ad hoc)"
# Pastas sincronizadas (iCloud Desktop/Documentos) adicionam atributos estendidos que o codesign recusa.
find "$APP" -exec xattr -c {} + 2>/dev/null || true
# Requisito designado fixo pelo bundle id: assim o macOS reconhece o app recompilado como o mesmo
# e não pede de novo as permissões (Microfone, Reconhecimento de fala, Gravação de Tela).
codesign --force --deep --sign - --identifier "$BUNDLE_ID" \
    --requirements "=designated => identifier \"$BUNDLE_ID\"" "$APP"
codesign --verify "$APP" && echo "==> Pronto: $APP"
