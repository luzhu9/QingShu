#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
check="$PWD/.build/window-check"
mkdir -p "$check"
swiftc -swift-version 6 -emit-library -emit-module -module-name CoreKit CoreKit/*.swift -emit-module-path "$check/CoreKit.swiftmodule" -o "$check/libCoreKit.dylib"
swiftc -swift-version 6 -I "$check" -L "$check" -lCoreKit App/Modules/WindowLoop/LayoutWheel.swift App/Modules/WindowLoop/LandingPreview.swift Tests/WindowChecks/main.swift -o "$check/WindowChecks"
"$check/WindowChecks"
swiftc -swift-version 6 -I "$check" -L "$check" -lCoreKit Tests/CoreTests/*.swift -o "$check/CoreChecks"
"$check/CoreChecks"
