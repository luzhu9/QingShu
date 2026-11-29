#!/bin/bash
# Standalone AppKit test host for a logged-in desktop. No keyboard monitoring,
# screenshots of other apps, or real configuration writes.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ui-check
swiftc -swift-version 6 -emit-library -emit-module -module-name CoreKit CoreKit/*.swift \
  -emit-module-path .build/ui-check/CoreKit.swiftmodule -o .build/ui-check/libCoreKit.dylib
swiftc -swift-version 6 -I .build/ui-check -L .build/ui-check -lCoreKit \
  App/Modules/Launcher/*.swift App/Modules/FileSearch/*.swift App/macOS/{Theme,SettingsPanel,PanelManager,PermissionCenter,ShortcutKit}.swift App/Modules/Capture/{CaptureText,TranslateRoute}.swift \
  Tests/PanelChecks/main.swift -o .build/ui-check/PanelChecks
.build/ui-check/PanelChecks
