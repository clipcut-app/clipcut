import AppKit
import Carbon
import OSLog
import Observation
import ServiceManagement

/// Whether ClipCut opens when the person logs in. macOS keeps the answer, and the person can
/// change it in System Settings too, so it is read again each time the Settings window comes
/// to the front.
@MainActor @Observable
final class LoginItem {
    enum State: Equatable {
        case off, on
        /// Asked for, and held back until the person allows it in System Settings.
        case needsApproval
    }

    /// What macOS does with login items. Tests replace it.
    struct Service {
        var status: @MainActor () -> SMAppService.Status = { SMAppService.mainApp.status }
        var register: @MainActor () throws -> Void = { try SMAppService.mainApp.register() }
        var unregister: @MainActor () throws -> Void = { try SMAppService.mainApp.unregister() }
        var openSettings: @MainActor () -> Void = { SMAppService.openSystemSettingsLoginItems() }
    }

    private(set) var state = State.off
    @ObservationIgnored private let service: Service

    init(service: Service = Service()) {
        self.service = service
    }

    func refresh() {
        let new: State =
            switch service.status() {
            case .enabled: .on
            case .requiresApproval: .needsApproval
            default: .off
            }
        if new != state { state = new }
    }

    /// Turns it on or off. When macOS holds it back or refuses, Login Items opens in System
    /// Settings, where the person can do it, so a press never seems to do nothing.
    func set(_ isOn: Bool) {
        refresh()
        do {
            switch (isOn, state) {
            case (true, .off): try service.register()
            case (false, .on): try service.unregister()
            default: break
            }
        } catch {
            // Turning it on throws when macOS holds it back; the status read next says so.
            let error = error as NSError
            Self.log.error("Login item: \(error.domain, privacy: .public) \(error.code)")
        }
        refresh()
        if isOn != (state == .on) { service.openSettings() }
    }

    /// Whether macOS opened ClipCut at login, told by the event that opened it. Only there to
    /// read until launching has finished.
    static func opened(by event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    private static let log = Logger(subsystem: "io.github.clipcut-app.ClipCut", category: "login")
}
