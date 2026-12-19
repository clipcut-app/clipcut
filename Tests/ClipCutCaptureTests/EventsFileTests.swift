import ClipCutCore
import Foundation
import Testing

@testable import ClipCutCapture

/// The events file on its own, without a recording.
@Suite struct EventsFileTests {
    func withFile(_ body: (Int32, URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("events-\(UUID().uuidString).jsonl")
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        #expect(descriptor >= 0)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(descriptor, url)
    }

    func move(_ milliseconds: Int64, _ x: Double = 1) -> InputEvent {
        InputEvent(time: .milliseconds(milliseconds), kind: .move(x: x, y: 2))
    }

    @Test func leavesOutWhatTheFileCannotHold() throws {
        try withFile { descriptor, url in
            let file = EventsFile(descriptor: descriptor, maxEvents: 3)
            #expect(file.append(move(5)))
            #expect(!file.append(move(4)), "earlier than the event before it")
            #expect(!file.append(move(6, .nan)))
            #expect(!file.append(InputEvent(time: .milliseconds(7), kind: .cursorShape("../x"))))
            #expect(file.append(move(8)))
            #expect(file.append(move(8, 3)))
            #expect(!file.append(move(9)), "a fourth event")
            #expect(file.leftOut == 4)
            #expect(file.finish())
            let loaded = try InputEventLog.load(url)
            #expect(loaded == [move(5), move(8), move(8, 3)])
        }
    }

    @Test func staysUnderItsSizeAcrossManyBuffers() throws {
        try withFile { descriptor, url in
            let limit = EventsFile.bufferSize * 3 + 100
            let file = EventsFile(descriptor: descriptor, maxSize: limit)
            var kept: [InputEvent] = []
            for step in Int64(0)..<10_000 {
                let event = move(step, Double(step))
                if file.append(event) { kept.append(event) }
            }
            #expect(file.leftOut > 0)
            #expect(file.size <= limit)
            #expect(file.finish())
            let data = try Data(contentsOf: url)
            #expect(data.count == file.size)
            let decoded = try InputEventLog.decode(data)
            #expect(decoded == kept)
        }
    }

    @Test func eventsReachTheDiskWithinAFlushInterval() throws {
        try withFile { descriptor, url in
            let file = EventsFile(descriptor: descriptor)
            file.append(move(0))
            file.append(move(1000))
            let early = try Data(contentsOf: url)
            #expect(early.isEmpty)
            file.append(move(2000))
            let onDisk = try InputEventLog.load(url)
            #expect(onDisk == [move(0), move(1000), move(2000)])
            // A still pointer: the recording's own time moves the last event to disk.
            file.append(move(2500))
            file.keepUp(at: .milliseconds(4000))
            let later = try Data(contentsOf: url)
            #expect(try later == InputEventLog.encode([move(0), move(1000), move(2000)]))
            file.keepUp(at: .milliseconds(4500))
            let latest = try InputEventLog.load(url)
            #expect(latest.last == move(2500))
            #expect(file.finish())
        }
    }

    @Test func aDiskThatFillsMidWriteLeavesOnlyWholeLines() throws {
        // The disk takes everything up to a point partway through the second buffer.
        for room in [1, 100, EventsFile.bufferSize - 1, EventsFile.bufferSize + 7, EventsFile.bufferSize * 2 - 3] {
            try withFile { descriptor, url in
                var taken = 0
                let file = EventsFile(descriptor: descriptor) { data, descriptor in
                    let fits = max(0, min(data.count, room - taken))
                    let part = data.prefix(fits)
                    if !part.isEmpty, PackageFolder.writeAll(Data(part), to: descriptor) != nil { return EIO }
                    taken += fits
                    return fits == data.count ? nil : ENOSPC
                }
                var sent: [InputEvent] = []
                for step in Int64(0)..<4000 {
                    let event = move(step, Double(step))
                    file.append(event)
                    sent.append(event)
                }
                let named = file.finish()
                #expect(file.hasFailed)
                let data = try Data(contentsOf: url)
                #expect(data.count == file.size, "room \(room)")
                if named {
                    let loaded = try InputEventLog.decode(data)
                    #expect(loaded == Array(sent.prefix(file.count)), "room \(room)")
                    #expect(file.count > 0)
                } else {
                    #expect(data.isEmpty, "room \(room)")
                }
            }
        }
    }

    @Test func aFileThatCannotBeWrittenNamesNoEvents() throws {
        try withFile { descriptor, url in
            close(descriptor)
            let readOnly = open(url.path, O_RDONLY | O_CLOEXEC)
            let file = EventsFile(descriptor: readOnly)
            file.append(move(1))
            #expect(!file.finish())
            #expect(file.hasFailed)
        }
    }
}
