import Foundation
import LauncherCore

// Thin wrapper: all logic is in LauncherCore.BumpCommand so CoreChecks can test it. Run from the repository root.
let result = BumpCommand.run(arguments: Array(CommandLine.arguments.dropFirst()), directory: FileManager.default.currentDirectoryPath)
print(result.output)
exit(result.status)
