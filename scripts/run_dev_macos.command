#!/bin/bash
# Double-click in Finder: rebuild the Rust engine, then start CCS EEG Studio in debug mode.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
for tool in cargo flutter; do
  command -v "$tool" >/dev/null || { echo "$tool was not found. Install it or add it to PATH."; exit 1; }
done
echo "==> Building the engine (a few minutes the first time)"
(cd bridge && cargo build --release)
# The app prefers an engine inside its own bundle, so an old copy there must not win.
inside="build/macos/Build/Products/Debug/CCS EEG Studio.app/Contents/MacOS/ccs-eeg-engine"
if [ -f "$inside" ]; then cp -f bridge/target/release/ccs-eeg-engine "$inside"; fi
echo "==> Starting the app (keep this window open; press q here to quit)"
flutter run -d macos
