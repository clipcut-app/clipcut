import ClipCutCommandLine
import Foundation

/// Returns the error number, or 0 once everything is written.
@discardableResult @Sendable func write(_ text: String, to file: Int32) -> Int32 {
    var bytes = Array(text.utf8)[...]
    while !bytes.isEmpty {
        let count = bytes.withUnsafeBytes { Foundation.write(file, $0.baseAddress, $0.count) }
        if count > 0 {
            bytes = bytes.dropFirst(count)
        } else if errno != EINTR {
            return errno
        }
    }
    return 0
}

func run(_ arguments: [String]) async -> Int32 {
    // An export goes on when nobody reads how far it is.
    var tool = CommandLineTool(progress: { write("\($0)\n", to: STDERR_FILENO) })
    var status = await tool.run(arguments).rawValue
    let failure = write(tool.standardOutput, to: STDOUT_FILENO)
    // A reader that has seen enough, such as `head`, is no failure. A full disk is.
    if failure != 0, failure != EPIPE {
        tool.standardError += "clipcut: could not write the output: \(String(cString: strerror(failure)))\n"
        status = CommandLineTool.ExitCode.failure.rawValue
    }
    write(tool.standardError, to: STDERR_FILENO)
    return status
}

signal(SIGPIPE, SIG_IGN)
let arguments = Array(CommandLine.arguments.dropFirst())
let command = Task { await run(arguments) }
// Every other command ends the moment it is told to, as any program does.
let stop = CommandLineTool.cleansUpWhenCancelled(arguments) ? StopSignals { command.cancel() } : nil
let status = await command.value
stop?.endIfStopped()
exit(status)
