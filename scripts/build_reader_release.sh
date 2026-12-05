#!/usr/bin/env bash
# The reader app's release build (م4أ; the owner, 5 Dec 2026: «موافق على توصياتك، ابدأ م4أ»).
#
#   scripts/build_reader_release.sh
#
# - signed with the shop's release key: frontend/android/key.properties (outside git) names the keystore and
#   its alias; the password is read here from the Mac's keychain (service khaledjewels-android-release) into
#   KJ_ANDROID_KEY_PASSWORD for Gradle -- it is never written to a file nor printed;
# - no server written into it: the address is set on the device («عنوان الخادم», services/server_address.dart);
# - refused when Gradle fell back to the debug key (the key or its password missing);
# - out: frontend/build/reader-release/khaledjewels-reader-<version>.apk and its SHA-256 beside it.
#
# Losing the keystore or its password means no update can ever be installed over the app: keep both backed
# up (the owner's choice: the external drive D:\yasargold-recovery, and a second place).
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
KEY_SERVICE="khaledjewels-android-release"
PROPS="$REPO/frontend/android/key.properties"

[ -f "$PROPS" ] || { echo "no $PROPS: the release key is not set on this Mac" >&2; exit 2; }
if ! KJ_ANDROID_KEY_PASSWORD="$(security find-generic-password -s "$KEY_SERVICE" -w 2>/dev/null)"; then
  echo "the release key's password is not in this Mac's keychain ($KEY_SERVICE)" >&2
  exit 2
fi
export KJ_ANDROID_KEY_PASSWORD

cd "$REPO/frontend"
flutter build apk --release --split-per-abi --target-platform android-arm64
APK=build/app/outputs/flutter-apk/app-arm64-v8a-release.apk

APKSIGNER="$(ls -d "$HOME"/Library/Android/sdk/build-tools/*/apksigner | sort -V | tail -1)"
CERT="$("$APKSIGNER" verify --print-certs "$APK" | grep -m1 'certificate DN' || true)"
case "$CERT" in
  "" ) echo "the APK carries no verifiable signature: refused" >&2; exit 1 ;;
  *"Android Debug"* ) echo "signed with the debug key: refused" >&2; exit 1 ;;
esac

VERSION="$(awk '/^version:/ {print $2}' pubspec.yaml)"
OUT="$REPO/frontend/build/reader-release"
NAME="khaledjewels-reader-${VERSION//+/-}.apk"
mkdir -p "$OUT"
cp "$APK" "$OUT/$NAME"
(cd "$OUT" && shasum -a 256 "$NAME" | tee "$NAME.sha256")
echo "$CERT"
echo "$OUT/$NAME"
