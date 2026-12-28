// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
import NoodleCore
@testable import NoodleWindowsApp

/// What the app checks as it starts: the PC's processor against the build's, and the folders of the person's profile.
struct StartupTests {
    /// Only an x64 build on an Arm PC runs emulated. An x64 process on Arm is not WOW64, so the PC is told by its native
    /// machine, never the process's.
    @Test func onlyAnX64BuildOnAnArmPCOffersTheArmBuild() {
        let arm: UInt16 = 0xAA64, x64: UInt16 = 0x8664, unknown: UInt16 = 0
        #expect(ArmBuild.isEmulated(nativeMachine: arm, builtFor: x64))
        #expect(!ArmBuild.isEmulated(nativeMachine: arm, builtFor: arm))
        #expect(!ArmBuild.isEmulated(nativeMachine: x64, builtFor: x64))
        #expect(!ArmBuild.isEmulated(nativeMachine: unknown, builtFor: x64))
        // These tests run natively, as a build made for the PC they run on.
        let native = ArmBuild.nativeMachine
        #expect(native == ArmBuild.builtFor)
        #expect(!ArmBuild.isEmulated(nativeMachine: native ?? unknown, builtFor: ArmBuild.builtFor))
    }

    /// A profile without its AppData folders gets them, and one that has them keeps what is in them.
    @Test func aBareProfileGetsItsAppDataFolders() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try NoodleApp.prepareProfile(home: home)
        for folder in ["AppData/Local", "AppData/Roaming"] {
            var isFolder: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(folder).path, isDirectory: &isFolder) && isFolder.boolValue)
        }
        let kept = home.appendingPathComponent("AppData/Local/kept.txt")
        try Data("kept".utf8).write(to: kept)
        try NoodleApp.prepareProfile(home: home)
        #expect(try Data(contentsOf: kept) == Data("kept".utf8))
    }

    /// Only AppData\Local is needed: a Roaming folder that cannot be made, as when a company PC redirects it, does not
    /// stop the app.
    @Test func aRoamingFolderThatCannotBeMadeDoesNotStopTheApp() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("AppData", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        // A file where the folder would go, so it cannot be made.
        try Data().write(to: home.appendingPathComponent("AppData/Roaming"))
        try NoodleApp.prepareProfile(home: home)
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent("AppData/Local").path, isDirectory: &isFolder) && isFolder.boolValue)
    }
}

/// The copy an update starts again waits for the one that quit for it to let the workspace go; any other second launch
/// hands over at once.
struct LaunchAfterUpdateTests {
    private func root() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    @Test func onlyTheLaunchAnUpdateStartsWaits() {
        #expect(NoodleApp.lockWait(arguments: ["NoodleWindows.exe"]) == 0)
        #expect(NoodleApp.lockWait(arguments: ["NoodleWindows.exe", NoodleApp.afterUpdate]) == 30)
    }

    @Test func aSecondLaunchIsRefusedAtOnceToHandOver() throws {
        let folder = root()
        defer { try? FileManager.default.removeItem(at: folder) }
        let held = try WorkspaceOwnerLock(root: folder)
        defer { held.release() }
        let start = Date()
        #expect(throws: WorkspaceOwnerLock.Held.self) { try NoodleApp.lockWorkspace(folder, waitingUpTo: 0) }
        #expect(Date().timeIntervalSince(start) < 1)
    }

    @Test(.timeLimit(.minutes(1))) func theLaunchAfterAnUpdateGetsTheLockOnceTheQuittingCopyLetsGo() throws {
        let folder = root()
        defer { try? FileManager.default.removeItem(at: folder) }
        let held = try WorkspaceOwnerLock(root: folder)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { held.release() }
        let lock = try NoodleApp.lockWorkspace(folder, waitingUpTo: 30)
        lock.release()
    }

    @Test func itGivesUpOnACopyThatNeverLetsGo() throws {
        let folder = root()
        defer { try? FileManager.default.removeItem(at: folder) }
        let held = try WorkspaceOwnerLock(root: folder)
        defer { held.release() }
        #expect(throws: WorkspaceOwnerLock.Held.self) { try NoodleApp.lockWorkspace(folder, waitingUpTo: 0.5) }
    }
}
