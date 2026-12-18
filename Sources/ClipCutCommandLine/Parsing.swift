import ClipCutCore

/// A small argument parser: positionals in order, `--flag value` pairs and bare `--switch`es.
struct Options {
    private var positionals: ArraySlice<String>
    var flags: [String: String] = [:]
    var switches: Set<String> = []

    init(_ args: ArraySlice<String>, flags allowedFlags: Set<String> = [], switches allowedSwitches: Set<String> = [])
        throws
    {
        var rest: [String] = []
        var args = args
        while let arg = args.popFirst() {
            if allowedFlags.contains(arg) {
                guard let value = args.popFirst() else { throw UsageError("\(arg) needs a value") }
                flags[arg] = value
            } else if allowedSwitches.contains(arg) {
                switches.insert(arg)
            } else if arg.hasPrefix("--") {
                throw UsageError("unknown option '\(arg)'")
            } else {
                rest.append(arg)
            }
        }
        positionals = rest[...]
    }

    mutating func positional(_ name: String) throws -> String {
        guard let value = positionals.popFirst() else { throw UsageError("missing <\(name)>") }
        return value
    }

    func finish() throws {
        if let extra = positionals.first { throw UsageError("unexpected argument '\(extra)'") }
    }
}

/// Turns `edit` arguments such as `cut 3.2 5` into an `EditCommand`.
enum EditParser {
    static func parse(_ change: String, _ values: [String]) throws -> EditCommand {
        func expect(_ count: ClosedRange<Int>, _ shape: String) throws {
            guard count.contains(values.count) else { throw UsageError("usage: edit <project> \(change) \(shape)") }
        }
        func number(_ index: Int) throws -> Double {
            guard let value = Double(values[index]), value.isFinite else {
                throw UsageError("'\(values[index])' is not a number")
            }
            return value
        }
        func time(_ index: Int) throws -> MediaTime {
            guard let time = MediaTime(seconds: try number(index)) else {
                throw UsageError("'\(values[index])' is out of range for a time in seconds")
            }
            return time
        }
        func range() throws -> TimeRange {
            TimeRange(start: try time(0), end: try time(1))
        }
        func toggle() throws -> Bool {
            switch values[0] {
            case "on": return true
            case "off": return false
            default: throw UsageError("expected on or off, got '\(values[0])'")
            }
        }
        func color(_ index: Int) throws -> RGBAColor {
            guard let color = RGBAColor(hex: values[index]) else {
                throw UsageError("'\(values[index])' is not a colour like #1A2B3C")
            }
            return color
        }

        switch change {
        case "trim":
            try expect(2...2, "<start> <end>")
            return .trim(try range())
        case "cut":
            try expect(2...2, "<start> <end>")
            return .cut(try range())
        case "uncut":
            try expect(1...1, "<cut-id>")
            return .removeCut(id: values[0])
        case "background":
            try expect(1...3, "<#RRGGBB> | <#from> <#to> <angle>")
            if values.count == 1 { return .setBackground(.solid(try color(0))) }
            try expect(3...3, "<#from> <#to> <angle>")
            return .setBackground(.linearGradient(from: try color(0), to: try color(1), angle: try number(2)))
        case "padding":
            try expect(1...1, "<value>")
            return .setPadding(try number(0))
        case "corner-radius":
            try expect(1...1, "<value>")
            return .setCornerRadius(try number(0))
        case "shadow":
            try expect(1...1, "<value>")
            return .setShadow(try number(0))
        case "cursor-scale":
            try expect(1...1, "<value>")
            return .setCursorScale(try number(0))
        case "cursor-smoothing":
            try expect(1...1, "<value>")
            return .setCursorSmoothing(try number(0))
        case "cursor-hide-idle":
            try expect(1...1, "on|off")
            return .setCursorHidesWhenIdle(try toggle())
        case "zoom":
            try expect(1...1, "on|off")
            return .setZoomEnabled(try toggle())
        case "zoom-add":
            try expect(3...5, "<start> <end> <scale> [<x> <y>]")
            guard values.count != 4 else { throw UsageError("give both <x> and <y>, or neither") }
            let focus = values.count == 5 ? NormalizedPoint(x: try number(3), y: try number(4)) : nil
            return .addZoom(range: try range(), scale: try number(2), focus: focus)
        case "zoom-remove":
            try expect(1...1, "<zoom-id>")
            return .removeZoom(id: values[0])
        default:
            throw UsageError("unknown change '\(change)'")
        }
    }
}
