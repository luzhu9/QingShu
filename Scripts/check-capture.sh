#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
check="$PWD/.build/capture-check"
mkdir -p "$check"
swiftc -swift-version 6 -emit-library -emit-module -module-name CoreKit CoreKit/*.swift \
  -emit-module-path "$check/CoreKit.swiftmodule" -o "$check/libCoreKit.dylib"
swiftc -swift-version 6 -parse-as-library -I "$check" -L "$check" -lCoreKit \
  App/Modules/Capture/*.swift App/macOS/PermissionCenter.swift Tests/CaptureChecks/main.swift -o "$check/CaptureChecks"
"$check/CaptureChecks"
