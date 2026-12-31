// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BuildInformation
import Foundation
import NoodleCore

NoodleBuild.messenger.reportVersionIfRequested()

let result = MessengerCLI.run()
try? FileHandle.standardOutput.write(contentsOf: Data(result.standardOutput.utf8))
try? FileHandle.standardError.write(contentsOf: Data(result.standardError.utf8))
exit(result.exitCode)
