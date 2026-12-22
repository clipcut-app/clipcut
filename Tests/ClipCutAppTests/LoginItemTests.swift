import Carbon
import Foundation
import ServiceManagement
import Testing

@testable import ClipCutApp

/// Open at Login, with a stand-in for macOS: a test must not add a login item to the Mac it
/// runs on.
@MainActor struct LoginItemTests {
    @MainActor final class FakeService {
        var status = SMAppService.Status.notRegistered
        /// What the status is after turning it on.
        var granted = SMAppService.Status.enabled
        var refusal: (any Error)?
        var calls: [String] = []

        var service: LoginItem.Service {
            .init(
                status: { self.status },
                register: {
                    self.calls.append("register")
                    self.status = self.granted
                    if let refusal = self.refusal { throw refusal }
                },
                unregister: {
                    self.calls.append("unregister")
                    self.status = .notRegistered
                },
                openSettings: { self.calls.append("settings") })
        }
    }

    let fake = FakeService()

    @Test func isOffUntilTurnedOn() {
        let item = LoginItem(service: fake.service)
        #expect(item.state == .off)
        #expect(fake.calls.isEmpty)
        item.set(true)
        #expect(item.state == .on)
        item.set(false)
        #expect(item.state == .off)
        #expect(fake.calls == ["register", "unregister"])
    }

    @Test func aBuildMacOSDoesNotKnowReadsAsOff() {
        fake.status = .notFound
        let item = LoginItem(service: fake.service)
        #expect(item.state == .off)
        item.set(true)
        #expect(item.state == .on)
    }

    @Test func aChangeInSystemSettingsShows() {
        let item = LoginItem(service: fake.service)
        fake.status = .enabled
        item.refresh()
        #expect(item.state == .on)
        fake.status = .requiresApproval
        item.refresh()
        #expect(item.state == .needsApproval)
    }

    @Test func opensSystemSettingsWhenMacOSHoldsItBack() {
        // macOS registers it, throws, and waits for the person.
        fake.granted = .requiresApproval
        fake.refusal = NSError(domain: "SMAppServiceErrorDomain", code: 1)
        let item = LoginItem(service: fake.service)
        item.set(true)
        #expect(item.state == .needsApproval)
        #expect(fake.calls == ["register", "settings"])
        // Asking again only opens System Settings.
        item.set(true)
        #expect(fake.calls == ["register", "settings", "settings"])
    }

    @Test func opensSystemSettingsWhenMacOSRefuses() {
        fake.granted = .notRegistered
        fake.refusal = NSError(domain: "SMAppServiceErrorDomain", code: 3)
        let item = LoginItem(service: fake.service)
        item.set(true)
        #expect(item.state == .off)
        #expect(fake.calls == ["register", "settings"])
    }

    @Test func tellsALaunchAtLoginFromOneByHand() {
        let login = Int(keyAELaunchedAsLogInItem)
        #expect(LoginItem.opened(by: .opening(Int(kAEOpenApplication), reason: login)))
        #expect(!LoginItem.opened(by: .opening(Int(kAEOpenApplication), reason: nil)))
        #expect(!LoginItem.opened(by: .opening(Int(kAEOpenDocuments), reason: login)))
        #expect(!LoginItem.opened(by: nil))
    }

    @Test func turningOnWhatIsOnAlreadyDoesNothing() {
        let item = LoginItem(service: fake.service)
        fake.status = .enabled
        item.set(true)
        #expect(item.state == .on)
        #expect(fake.calls.isEmpty)
    }
}

extension NSAppleEventDescriptor {
    /// The event macOS opens an app with, and the reason it gives.
    static func opening(_ id: Int, reason: Int?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(id), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let reason {
            event.setParam(NSAppleEventDescriptor(enumCode: OSType(reason)), forKeyword: AEKeyword(keyAEPropData))
        }
        return event
    }
}
