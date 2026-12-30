#!/bin/bash
# Führt alle Tests des Swift-Pakets aus.
# Ohne vollständiges Xcode findet das neueste CLT-SDK das Testing-Makro-Plugin nicht
# zuverlässig — dann älteres macOS-26-SDK plus expliziter Plugin-Pfad.
set -euo pipefail
cd "$(dirname "$0")/.."
CLT=/Library/Developer/CommandLineTools
if [[ "$(xcode-select -p)" == *CommandLineTools* && -d $CLT/SDKs/MacOSX26.sdk ]]; then
  exec swift test --sdk $CLT/SDKs/MacOSX26.sdk \
    -Xswiftc -plugin-path -Xswiftc $CLT/usr/lib/swift/host/plugins/testing "$@"
fi
exec swift test "$@"
