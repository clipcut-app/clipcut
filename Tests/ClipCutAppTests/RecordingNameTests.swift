import Foundation
import Testing

@testable import ClipCutApp

@Suite struct RecordingNameTests {
    @Test func aNameStaysAsItWasTyped() {
        for name in ["Signup bug", "Café crème", "日本語 デモ", "v1.2 (final) #3!", "👨‍👩‍👧 家族", "-"] {
            #expect(RecordingName.finished(name) == name)
            #expect(RecordingName.typed(name) == name)
        }
    }

    @Test func separatorsBecomeHyphensAsTheyAreTyped() {
        #expect(RecordingName.typed("Login/Signup: ") == "Login-Signup- ")
        #expect(RecordingName.finished("../up") == "-up")
        // With an accent after it, the slash is part of another character.
        #expect(RecordingName.typed("a/\u{301}b") == "a-\u{301}b")
        #expect(!RecordingName.typed("a/\u{301}b").utf8.contains(UInt8(ascii: "/")))
    }

    @Test func lineBreaksAndControlCharactersBecomeSpaces() {
        #expect(RecordingName.typed("one\ntwo\tthree\u{2028}four\u{0}") == "one two three four ")
        #expect(RecordingName.finished("one\r\n  two\u{A0}\u{3000}three ") == "one two three")
    }

    @Test func charactersNobodyCanSeeAreLeftOut() {
        // The first of these would show what follows it backwards.
        #expect(RecordingName.typed("bug\u{202E}4pm\u{200B}\u{FEFF}\u{2066}") == "bug4pm")
        // Scotland's flag is spelled out in them, and stays.
        let flag = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
        #expect(RecordingName.finished(flag) == flag)
    }

    @Test func theEndsAreTidiedOnceTypingHasEnded() {
        #expect(RecordingName.finished("  Signup   bug ") == "Signup bug")
        #expect(RecordingName.finished("..hidden") == "hidden")
        #expect(RecordingName.finished(". . hidden") == "hidden")
        #expect(RecordingName.finished(".\u{301}x") == "\u{301}x")
        #expect(RecordingName.finished("Signup bug.mp4") == "Signup bug")
        #expect(RecordingName.finished("Signup bug.MP4 .clipcut") == "Signup bug")
        #expect(RecordingName.finished("Signup bug.mov") == "Signup bug.mov")
    }

    @Test func nothingIsLeftOfSomeNames() {
        for name in ["", "   ", "...", ".mp4", " .clipcut.mp4 ", "\u{200B}"] {
            #expect(RecordingName.finished(name) == nil, "\(name)")
        }
    }

    @Test func aNameIsCutBetweenCharacters() throws {
        #expect(RecordingName.typed(String(repeating: "a", count: 300)).utf8.count == RecordingName.longest)
        #expect(RecordingName.typed(String(repeating: "語", count: 100)) == String(repeating: "語", count: 64))
        let family = RecordingName.typed(String(repeating: "👨‍👩‍👧", count: 40))
        #expect(family == String(repeating: "👨‍👩‍👧", count: 10))
        // One letter with more accents than a name can hold.
        let accents = try #require(RecordingName.finished("a" + String(repeating: "\u{301}", count: 400)))
        #expect(accents.utf8.count <= RecordingName.longest)
        // Cut just after a space.
        #expect(RecordingName.finished(String(repeating: "a", count: 193) + " b") == String(repeating: "a", count: 193))
    }

    @Test func anMP4HasTheNameOfItsRecording() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_797_689_520)  // 2026-12-19 14:12 UTC
        func mp4(_ name: String) -> String { RecordingName.forMP4(of: name, recordedAt: date, calendar: utc) }
        #expect(mp4("Signup bug") == "Signup bug")
        #expect(mp4("a:b") == "a-b")
        #expect(mp4("...") == RecordingName.dated(date, calendar: utc))
        #expect(RecordingName.dated(date, calendar: utc).hasSuffix(" 2026-12-19 at 14.12.00"))
        // The number a taken name got is kept on the longest name there is.
        let numbered = String(repeating: "a", count: RecordingName.longest) + " 10000"
        #expect(mp4(numbered) == numbered)
    }
}
