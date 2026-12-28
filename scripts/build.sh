#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

APP_NAME="Kindle macOS Automator"
EXECUTABLE="kindle-macos-automator"
BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/$APP_NAME.app"
MACOS_TCC_DIR=${MACOS_TCC_DIR:-$ROOT/../macos-tcc}
[ -x "$MACOS_TCC_DIR/scripts/sign-helper-app.sh" ] || {
	echo "missing macos-tcc at $MACOS_TCC_DIR; set MACOS_TCC_DIR" >&2
	exit 1
}
INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"
CLI_LINK_DIR="${CLI_LINK_DIR:-/usr/local/bin}"

swift build -c release
BIN_DIR=$(swift build -c release --show-bin-path)
BINARY="$BIN_DIR/$EXECUTABLE"
test -x "$BINARY"

# Generate the say-voice script from the SwiftPM checkout of bevry-vibes/say-voice.
# The script must run under the system Swift interpreter because macOS lets only
# Apple-signed processes use the Siri natural voices.
SAY_VOICE_CHECKOUT="$ROOT/.build/checkouts/say-voice"
test -d "$SAY_VOICE_CHECKOUT" || {
	echo "say-voice checkout is missing at $SAY_VOICE_CHECKOUT" >&2
	exit 1
}

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/$EXECUTABLE"
cp assets/Info.plist "$APP/Contents/Info.plist"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

{
	cat "$SAY_VOICE_CHECKOUT/Sources/SayVoiceCore/VoiceOption.swift"
	cat "$SAY_VOICE_CHECKOUT/Sources/SayVoiceCore/VoiceCatalog.swift"
	cat "$SAY_VOICE_CHECKOUT/Sources/SayVoiceCore/VoiceMatcher.swift"
	cat "$SAY_VOICE_CHECKOUT/Sources/SayVoiceCore/DefaultVoice.swift"
	cat "$SAY_VOICE_CHECKOUT/Sources/SayVoiceCore/Speaker.swift"
	sed '/^import SayVoiceCore$/d' "$SAY_VOICE_CHECKOUT/Sources/SayVoiceCLI/main.swift"
} > "$APP/Contents/Resources/say-voice.swift"

"$MACOS_TCC_DIR/scripts/sign-helper-app.sh" "$APP"

mkdir -p "$INSTALL_DIR"
rm -rf "$INSTALL_DIR/$APP_NAME.app"
cp -R "$APP" "$INSTALL_DIR/$APP_NAME.app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
	-f "$INSTALL_DIR/$APP_NAME.app"

if mkdir -p "$CLI_LINK_DIR" 2>/dev/null && [ -w "$CLI_LINK_DIR" ]; then
	ln -sf "$INSTALL_DIR/$APP_NAME.app/Contents/MacOS/$EXECUTABLE" "$CLI_LINK_DIR/$EXECUTABLE"
	echo "installed CLI: $CLI_LINK_DIR/$EXECUTABLE"
else
	echo "warning: $CLI_LINK_DIR is not writable; CLI symlink not installed" >&2
fi

echo "installed $INSTALL_DIR/$APP_NAME.app"
