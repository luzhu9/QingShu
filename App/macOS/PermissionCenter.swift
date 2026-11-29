import AppKit
import ApplicationServices

@MainActor enum PermissionCenter {
    static var accessibilityGranted: Bool { AXIsProcessTrusted() }
    static var screenCaptureGranted: Bool { CGPreflightScreenCaptureAccess() }
    static var inputMonitoringGranted: Bool { CGPreflightListenEventAccess() }
    static var controlTitle: String {
        if #available(macOS 27, *) { return "设备控制和数据访问" }; return "辅助功能"
    }
    static var controlInstructions: String {
        "在系统设置 → 隐私与安全性 → \(controlTitle) 中允许当前这份轻枢。如果有同名旧条目，请用＋选择当前 App：\n\(Bundle.main.bundleURL.path)"
    }
    static func revealRunningCopy() { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
    // Opening Settings is always an explicit user action. No permission prompts at launch.
    static func openAccessibility() {
        // Ask as this signed process, rather than opening a preference pane anonymously.
        // AX's prompt is asynchronous; its immediate return is not a grant.
        if !accessibilityGranted {
            // The SDK exposes this constant as a mutable C global under Swift 6.
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        openPrivacy("Privacy_Accessibility")
    }
    static func openInputMonitoring() { openPrivacy("Privacy_ListenEvent") }
    static func openScreenCapture() { openPrivacy("Privacy_ScreenCapture") }
    private static func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }
}
