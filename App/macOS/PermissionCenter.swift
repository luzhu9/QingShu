import AppKit
import ApplicationServices
import Security

/// What the settings guide needs to know about global hotkeys, without depending on HotkeyHub.
enum HotkeyHealth: Equatable, Sendable {
    case noBindings      // nothing to listen for, no permission needed
    case recording       // tap paused while the user records a shortcut
    case running         // tap installed and enabled
    case needsPermission // this exact copy is not trusted for Accessibility
    case needsRelaunch   // trusted, but the tap could not be installed in this process
}

/// Identifies the exact copy that macOS checks, so a tester can pick it among same-named entries.
struct RunningCopy {
    let path: String
    let exists: Bool
    let version: String
    let build: String
    let builtAt: Date?
    /// Ad-hoc (test) signatures are trusted per build, so every rebuild needs a fresh grant.
    let isAdhoc: Bool

    var summary: String {
        var parts = ["v\(version)（\(build)）"]
        if let builtAt {
            let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日 HH:mm"
            parts.append("编译于 \(f.string(from: builtAt))")
        }
        parts.append(isAdhoc ? "测试版签名" : "正式签名")
        return parts.joined(separator: " · ")
    }
}

@MainActor enum PermissionCenter {
    static var accessibilityGranted: Bool { AXIsProcessTrusted() }
    static var screenCaptureGranted: Bool { CGPreflightScreenCaptureAccess() }
    static var controlTitle: String {
        if #available(macOS 27, *) { return "设备控制和数据访问" }; return "辅助功能"
    }
    static var controlInstructions: String {
        "在系统设置 → 隐私与安全性 → \(controlTitle) 中允许当前这份轻枢。如果有同名旧条目，请用＋选择当前 App：\n\(Bundle.main.bundleURL.path)"
    }

    static var runningCopy: RunningCopy {
        let bundle = Bundle.main, url = bundle.bundleURL
        let info = bundle.infoDictionary ?? [:]
        let built = (try? bundle.executableURL?.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return RunningCopy(
            path: url.path,
            exists: FileManager.default.fileExists(atPath: url.path),
            version: info["CFBundleShortVersionString"] as? String ?? "?",
            build: info["CFBundleVersion"] as? String ?? "?",
            builtAt: built,
            isAdhoc: isAdhocSigned
        )
    }

    private static var isAdhocSigned: Bool {
        var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return true }
        // Unsigned builds have no flags; treat them like ad-hoc.
        guard let flags = dict[kSecCodeInfoFlags as String] as? UInt32 else { return true }
        return flags & SecCodeSignatureFlags.adhoc.rawValue != 0
    }

    static func revealRunningCopy() { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
    static func copyRunningPath() {
        let board = NSPasteboard.general
        board.clearContents(); board.setString(Bundle.main.bundleURL.path, forType: .string)
    }

    /// Quit and reopen this same copy. Never launches a different build.
    static func relaunch() {
        let path = Bundle.main.bundleURL.path
        guard FileManager.default.fileExists(atPath: path) else { NSApp.terminate(nil); return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"",
                          "sh", String(ProcessInfo.processInfo.processIdentifier), path]
        try? task.run()
        NSApp.terminate(nil)
    }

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
    static func openScreenCapture() { openPrivacy("Privacy_ScreenCapture") }
    private static func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }
}
