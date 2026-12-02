import Foundation
import NoodleCore

let result = MessengerCLI.run()
try? FileHandle.standardOutput.write(contentsOf: Data(result.standardOutput.utf8))
try? FileHandle.standardError.write(contentsOf: Data(result.standardError.utf8))
exit(result.exitCode)
