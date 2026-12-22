import ClipCutCommandLine
import Foundation

@Sendable func write(_ text: String, to file: FileHandle) {
    // Whoever reads the output may have stopped reading. The command goes on.
    try? file.write(contentsOf: Data(text.utf8))
}

func run(_ arguments: [String]) async -> Int32 {
    var tool = CommandLineTool(progress: { write("\($0)\n", to: .standardError) })
    let status = await tool.run(arguments)
    write(tool.standardOutput, to: .standardOutput)
    write(tool.standardError, to: .standardError)
    return status.rawValue
}

signal(SIGPIPE, SIG_IGN)
let arguments = Array(CommandLine.arguments.dropFirst())
let command = Task { await run(arguments) }
// Every other command ends the moment it is told to, as any program does.
let stop = CommandLineTool.cleansUpWhenCancelled(arguments) ? StopSignals { command.cancel() } : nil
let status = await command.value
stop?.endIfStopped()
exit(status)
