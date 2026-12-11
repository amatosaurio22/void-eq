#!/bin/zsh
# Compila VOID EQ.
#   ./build.sh            → instala /Applications/VOID EQ.app (local.voideq), una sola copia
#   ./build.sh beta       → build/VOID EQ Beta.app (local.voideq.beta), para probar sin tocar la instalada
set -e
cd "$(dirname "$0")"

VARIANT="${1:-release}"
case "$VARIANT" in
  beta)    NAME="VOID EQ Beta"; BUNDLE_ID="local.voideq.beta" ;;
  release) NAME="VOID EQ";      BUNDLE_ID="local.voideq" ;;
  *) echo "Uso: ./build.sh [beta|release]" >&2; exit 1 ;;
esac

swift build -c release

if [ ! -f AppIcon.icns ]; then
  TMP=$(mktemp -d)
  swift make_icon.swift "$TMP/icon.png"
  mkdir -p "$TMP/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$TMP/AppIcon.iconset" -o AppIcon.icns
  rm -rf "$TMP"
fi

TRACKER_BIN="${SONY_HEAD_TRACKER_BIN:-$HOME/Downloads/sony-head-tracker-v2.2.0/unzipped/sony-head-tracker-v2.2.0-macos-universal/sony-head-tracker-macos}"
if [ ! -x "$TRACKER_BIN" ]; then
  echo "Falta el ejecutable oficial Sony Head Tracker v2.2.0: $TRACKER_BIN" >&2
  echo "Definí SONY_HEAD_TRACKER_BIN con la ruta al binario universal." >&2
  exit 1
fi

# Se arma y se firma fuera del Escritorio: iCloud le agrega atributos a los archivos de build/
# y codesign los rechaza ("resource fork, Finder information, or similar detritus").
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp .build/release/VoidEQ "$APP/Contents/MacOS/VoidEQ"
cp Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Contents/Info.plist"
plutil -replace CFBundleName -string "$NAME" "$APP/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "$NAME" "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp THIRD_PARTY_NOTICES.txt "$APP/Contents/Resources/THIRD_PARTY_NOTICES.txt"
cp Resources/hrtf-sadie-d2.bin Resources/autoeq-sony-wh-1000xm5.txt "$APP/Contents/Resources/"
ditto --noextattr --norsrc "$TRACKER_BIN" "$APP/Contents/Helpers/sony-head-tracker-macos"
chmod 755 "$APP/Contents/Helpers/sony-head-tracker-macos"
# Firma: con un certificado local fijo, macOS mantiene los permisos (Monitoreo de entrada,
# grabación de audio) entre builds. Sin él, firma ad-hoc y hay que volver a darlos en cada build.
SIGN_KC="${VOIDEQ_SIGN_KEYCHAIN:-$HOME/Library/Keychains/voideq-signing.keychain-db}"
SIGN_PASS_FILE="${VOIDEQ_SIGN_PASS_FILE:-$HOME/.config/voideq/signing-keychain-pass}"
SIGN_ID="VOID EQ Local Signing"
SIGN_ARGS=(-s -)
if [ -f "$SIGN_KC" ] && [ -f "$SIGN_PASS_FILE" ]; then
  security unlock-keychain -p "$(cat "$SIGN_PASS_FILE")" "$SIGN_KC"
  SIGN_ARGS=(-s "$SIGN_ID" --keychain "$SIGN_KC")
  echo "Firma: $SIGN_ID"
else
  echo "Firma: ad-hoc (los permisos de privacidad se pierden en cada build)"
fi
xattr -cr "$APP"
codesign --force "${SIGN_ARGS[@]}" -i local.voideq.sony-head-tracker "$APP/Contents/Helpers/sony-head-tracker-macos"
codesign --force "${SIGN_ARGS[@]}" "$APP"

LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [ "$VARIANT" = "release" ]; then
  # Una sola copia instalada: reemplaza la de /Applications y borra sólo la intermedia de release.
  DEST="/Applications/$NAME.app"
  pkill -f "$DEST/Contents/MacOS/VoidEQ" 2>/dev/null && sleep 1 || true
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  "$LSREG" -f "$DEST"
  echo "OK → $DEST"
else
  OUT="build/$NAME.app"
  pkill -f "$OUT/Contents/MacOS/VoidEQ" 2>/dev/null && sleep 1 || true
  rm -rf "$OUT"; mkdir -p build
  ditto "$APP" "$OUT"
  "$LSREG" -f "$PWD/$OUT"
  echo "OK → $PWD/$OUT"
fi
