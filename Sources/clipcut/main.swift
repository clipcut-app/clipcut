import ClipCutCommandLine
import Foundation

var tool = CommandLineTool()
let status = tool.run(Array(CommandLine.arguments.dropFirst()))
FileHandle.standardOutput.write(Data(tool.standardOutput.utf8))
FileHandle.standardError.write(Data(tool.standardError.utf8))
exit(status.rawValue)
