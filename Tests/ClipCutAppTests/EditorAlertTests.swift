import AppKit
import ClipCutCore
import Testing

@testable import ClipCutApp

@MainActor @Suite struct EditorAlertTests {
    func alert(_ state: CutShortRecording.State, isRecording: Bool = false) -> EditorAlert {
        EditorAlert(state, folder: "~/Movies/ClipCut", isRecording: isRecording)
    }

    @Test func eachStateHasItsWordsAndButtons() {
        let question = alert(.recoverable(length: .milliseconds(58_000)))
        #expect(question.text == "This recording was never finished. Open the 0:58 that was saved?")
        #expect(question.spoken == "This recording was never finished. Open the 58 seconds that were saved?")
        #expect(question.buttons == [.open, .moveToTrash, .cancel])
        #expect(
            alert(.recoverable(length: .milliseconds(400))).text
                == "This recording was never finished. Open the 0.4 s that was saved?")
        #expect(alert(.empty).buttons == [.ok, .moveToTrash])
        #expect(alert(.beingWritten, isRecording: true).text.hasSuffix("Press Stop to open it."))
        #expect(alert(.beingWritten).text.hasPrefix("ClipCut may still be writing this recording."))
        #expect(alert(.notWritten).text.hasPrefix("ClipCut could not write to ~/Movies/ClipCut."))
        #expect(alert(.notWritten).buttons == [.ok, .showInFinder])
        for state in [CutShortRecording.State.mayBeRecording, .beingWritten] {
            #expect(alert(state).buttons == [.ok])
        }
    }

    @Test func alertsComeOneAfterAnother() async throws {
        let alerts = EditorAlerts(showsWindows: false)
        let texts = [alert(.empty), alert(.notTrashed), alert(.mayBeRecording)]
        var shown: [String] = []
        let asking = texts.enumerated().map { number, alert in
            Task {
                _ = await alerts.ask(alert, about: "\(number)")
                alerts.end("\(number)")
            }
        }
        for _ in 0..<1_000 where shown.count < texts.count {
            try await Task.sleep(for: .milliseconds(5))
            guard let alert = alerts.alert, shown.last != alert.messageText else { continue }
            shown.append(alert.messageText)
            alert.buttons[0].performClick(nil)
        }
        for task in asking { await task.value }
        #expect(shown.sorted() == texts.map(\.text).sorted())
        #expect(alerts.alert == nil)
    }

    @Test func aLostMP4IsSaidWithoutTakingTheKeyboard() {
        let alert = EditorAlert(couldNotMoveMP4To: "Archive/Clips")
        #expect(alert.text == "Could not write to Archive/Clips. The MP4 was not saved.")
        #expect(alert.buttons == [.ok])
        #expect(alert.comesByItself)
        #expect(!alert.takesKeyboard(isActive: true, isAnotherKey: true))
        #expect(!alert.takesKeyboard(isActive: false, isAnotherKey: false))
        #expect(!alert.takesKeyboard(isActive: false, isAnotherKey: true))
        #expect(alert.takesKeyboard(isActive: true, isAnotherKey: false))
        // One that answers what was just asked for always does.
        #expect(self.alert(.empty).takesKeyboard(isActive: false, isAnotherKey: true))
    }

    /// Until no other alert is up and nothing is recorded. Opening its recording leaves it up.
    @Test func anAlertThatComesByItselfWaits() async throws {
        let alerts = EditorAlerts(showsWindows: false)
        let toolbar = RecorderToolbarModel(defaults: try #require(UserDefaults(suiteName: "EditorAlertTests")))
        alerts.recordingIsOver = { await toolbar.becomesIdle() }
        async let first = alerts.ask(alert(.empty), about: "first")
        while alerts.alert == nil { try await Task.sleep(for: .milliseconds(5)) }
        let lost = EditorAlert(couldNotMoveMP4To: "Archive/Clips")
        async let said: Void = alerts.say(lost, about: "/a/Demo.clipcut")
        for _ in 0..<20 { await Task.yield() }
        toolbar.phase = .recording
        alerts.alert?.buttons[0].performClick(nil)
        #expect(await first == .ok)
        alerts.end("first")
        for _ in 0..<20 { await Task.yield() }
        #expect(alerts.alert == nil)
        toolbar.phase = .stopping(showsSaving: false)
        for _ in 0..<20 { await Task.yield() }
        #expect(alerts.alert == nil)

        toolbar.phase = .idle
        while alerts.alert == nil { try await Task.sleep(for: .milliseconds(5)) }
        alerts.openedAgain("/a/Demo.clipcut", isOver: true)
        alerts.end("/a/Demo.clipcut")
        #expect(alerts.alert?.messageText == lost.text)
        #expect(alerts.alert?.informativeText == "Demo")
        alerts.alert?.buttons[0].performClick(nil)
        await said
        #expect(alerts.alert == nil)
    }

    /// Its recording ended while another recording's alert was up.
    @Test func anAlertThatIsOverStopsWaiting() async throws {
        let alerts = EditorAlerts(showsWindows: false)
        async let first = alerts.ask(alert(.empty), about: "first")
        while alerts.alert == nil { try await Task.sleep(for: .milliseconds(5)) }
        async let second = alerts.ask(alert(.beingWritten, isRecording: true), about: "second")
        while !alerts.isWaiting("second") { try await Task.sleep(for: .milliseconds(5)) }
        alerts.openedAgain("second", isOver: true)
        #expect(await second == nil)
        alerts.end("second")
        let shown = try #require(alerts.alert)
        #expect(shown.messageText == alert(.empty).text)
        shown.buttons[0].performClick(nil)
        #expect(await first == .ok)
        alerts.end("first")
        #expect(alerts.alert == nil)
    }

    @Test func aNameIsOneShortLine() {
        let names = [
            "/Users/a/Movies/ClipCut/ClipCut 2026-12-24 at 11.20.03.clipcut": "ClipCut 2026-12-24 at 11.20.03",
            "/a/Demo v1.2.CLIPCUT": "Demo v1.2",
            "/a/Notes.txt": "Notes.txt",
            "/a/One\nTwo\r\u{2028}Three\u{202e}.clipcut": "One Two  Three ",
            "/a/" + String(repeating: "x", count: 60) + ".clipcut": String(repeating: "x", count: 60),
            "/a/" + String(repeating: "a", count: 40) + String(repeating: "b", count: 40) + ".clipcut":
                String(repeating: "a", count: 30) + "…" + String(repeating: "b", count: 29),
        ]
        for (path, name) in names { #expect(EditorAlert.name(ofPackageAt: path) == name) }
    }

    @Test func eachAlertNamesItsRecordingAlsoWhileItOpens() async throws {
        let alerts = EditorAlerts(showsWindows: false)
        let question = alert(.recoverable(length: .milliseconds(58_000)))
        async let first = alerts.ask(question, about: "/a/First.clipcut")
        while alerts.alert == nil { try await Task.sleep(for: .milliseconds(5)) }
        async let second = alerts.ask(question, about: "/a/Second.clipcut")
        while !alerts.isWaiting("/a/Second.clipcut") { try await Task.sleep(for: .milliseconds(5)) }
        let shown = try #require(alerts.alert)
        #expect(shown.informativeText == "First")
        shown.buttons[0].performClick(nil)
        #expect(await first == .open)
        for _ in 0..<1_000 where shown.informativeText == "First" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(shown.informativeText == "First\nOpening…")
        alerts.end("/a/First.clipcut")
        for _ in 0..<1_000 where alerts.alert == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(alerts.alert?.informativeText == "Second")
        alerts.alert?.buttons[2].performClick(nil)
        #expect(await second == .cancel)
        alerts.end("/a/Second.clipcut")
    }

    /// The text on screen has a length as `0:58`, and VoiceOver reads it as words.
    @Test func theAlertShowsOneLengthAndReadsTheOther() async throws {
        let alerts = EditorAlerts(showsWindows: false)
        let question = alert(.recoverable(length: .milliseconds(58_000)))
        async let answer = alerts.ask(question, about: "a")
        while alerts.alert == nil { try await Task.sleep(for: .milliseconds(5)) }
        let shown = try #require(alerts.alert)
        func fields(_ view: NSView) -> [NSTextField] {
            [view as? NSTextField].compactMap { $0 } + view.subviews.flatMap(fields)
        }
        let content = try #require(shown.window.contentView)
        let texts = fields(content).filter { $0.stringValue == question.text }
        #expect(texts.count == 1)
        #expect(texts.first?.accessibilityValue() == question.spoken)
        shown.buttons[2].performClick(nil)
        #expect(await answer == .cancel)
        alerts.end("a")
    }

    @Test func returnOpensAndEscapeCancels() async throws {
        let alerts = EditorAlerts(showsWindows: false)
        async let answer = alerts.ask(alert(.recoverable(length: .milliseconds(58_000))), about: "a")
        while alerts.alert == nil { try await Task.sleep(for: .milliseconds(5)) }
        let shown = try #require(alerts.alert)
        #expect(shown.buttons.map(\.title) == ["Open", "Move to Trash", "Cancel"])
        #expect(shown.buttons.map(\.keyEquivalent) == ["\r", "", "\u{1b}"])
        #expect(!shown.window.isVisible)
        shown.buttons[2].performClick(nil)
        #expect(await answer == .cancel)
        alerts.end("a")
    }
}
