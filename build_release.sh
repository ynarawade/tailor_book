#!/usr/bin/env bash
set -euo pipefail

BUILD_NUMBER="${1:-1}"

flutter clean
flutter pub get

flutter build apk --release --split-per-abi \
  --build-number="$BUILD_NUMBER"

flutter build appbundle --release \
  --build-number="$BUILD_NUMBER"

echo "APK: build/app/outputs/flutter-apk/app-arm64-v8a-release.apk"
echo "AAB: build/app/outputs/bundle/release/app-release.aab"
