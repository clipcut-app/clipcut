import Foundation
import MachO

enum TestRun {
    /// The same test run as this one, with only `test` in it, in a process that is not started
    /// yet. There it can be an app of its own.
    static func process(running test: String, environment: [String: String]) -> Process {
        var arguments: [String] = []
        var rest = CommandLine.arguments.dropFirst()
        while let argument = rest.popFirst() {
            if argument == "--filter" { _ = rest.popFirst() } else { arguments.append(argument) }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = arguments + ["--filter", String(test.prefix { $0 != "(" })]
        var all = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        // A sanitizer's library must be loaded before the tests that need it, and takes itself
        // out of the environment once it is.
        let images = (0..<_dyld_image_count()).compactMap { _dyld_get_image_name($0).map { String(cString: $0) } }
        if let sanitizer = images.first(where: { $0.contains("/libclang_rt.") }) {
            all["DYLD_INSERT_LIBRARIES"] = sanitizer
        }
        process.environment = all
        return process
    }
}
