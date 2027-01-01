import AppKit
import Security

/// Asking macOS for Screen Recording access, and the way to ClipCut's switch for it.
///
/// Asking puts ClipCut in System Settings' Screen Recording list. The first time it also
/// brings up macOS's own prompt, whose Open System Settings button opens the list. Only that
/// prompt's buttons close it, so the list is never opened from here in the same press.
@MainActor struct ScreenRecordingAccess {
    static let askedKey = "recorder.accessAskedFor"
    /// The bundle identifier of System Settings.
    static let systemSettings = "com.apple.systempreferences"

    let defaults: UserDefaults
    /// What macOS keeps its answer for. A build it takes for another app is asked about again.
    var identity = Self.signingRequirement
    /// Never brings up a prompt. In a running app it can stay false after access is turned on.
    var isOn: () -> Bool = { CGPreflightScreenCaptureAccess() }
    var settingsInFront: () -> Bool = {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.systemSettings
    }
    var askMacOS: () -> Void = { _ = CGRequestScreenCaptureAccess() }
    var openList: () -> Void = {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Whether macOS has asked about this build, or let it record: its prompt won't come again.
    var hasAsked: Bool { defaults.string(forKey: Self.askedKey) == identity }

    func noteAsked() {
        if !hasAsked { defaults.set(identity, forKey: Self.askedKey) }
    }

    func ask() {
        noteAsked()
        askMacOS()
    }

    /// The rule macOS knows this build by: the same for every release signed with one
    /// Developer ID, and new for each build without one.
    private static let signingRequirement: String = {
        var code: SecCode?
        var signed: SecStaticCode?
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, [], &signed) == errSecSuccess, let signed,
            SecCodeCopyDesignatedRequirement(signed, [], &requirement) == errSecSuccess, let requirement,
            SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text
        else { return "unsigned" }
        return text as String
    }()
}
