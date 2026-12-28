// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerContainers
import ComputerCore
import Foundation

extension ComputerStore {
    public func updateImage(_ session: ComputerSession) async {
        guard !storageCleaning, session.computer.kind == .container, !session.phase.busy,
              imageUpdateTasks[session.id] == nil else { return }
        error = nil
        session.updateResult = nil
        let task = Task { await self.performImageUpdate(session) }
        imageUpdateTasks[session.id] = task
        defer { imageUpdateTasks[session.id] = nil }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Marks container computers whose registry has a newer image. Failures
    /// leave the mark alone; the Update button still reports them when used.
    public func checkImageUpdates() async {
        for session in sessions where session.computer.kind == .container && imageUpdateTasks[session.id] == nil {
            let current = try? await imageIsCurrent(session.computer, library.directory(for: session.id), cache)
            if let current, imageUpdateTasks[session.id] == nil { session.imageUpdateAvailable = !current }
        }
    }

    /// Checks now and then every 12 hours until cancelled. Every app that runs these computers keeps one going.
    public func watchImageUpdates(every interval: Duration = .seconds(12 * 60 * 60)) async {
        while !Task.isCancelled {
            await checkImageUpdates()
            try? await Task.sleep(for: interval)
        }
    }

    public func cancelImageUpdate(_ session: ComputerSession) {
        imageUpdateTasks[session.id]?.cancel()
    }

    private func performImageUpdate(_ session: ComputerSession) async {
        let directory = library.directory(for: session.id)
        let wasRunning = session.phase == .running
        var candidate: ContainerDiskState?
        var verifier: ContainerComputer?
        var committed = false
        defer { session.updateStatus = nil; session.updateProgress = nil }
        // One already current is left as it is, running or not; when the registry cannot say, the update finds out.
        session.updateStatus = "Checking for a new image…"
        if (try? await imageIsCurrent(session.computer, directory, cache)) == true {
            session.append("\nThe computer already has the current image.\n")
            session.updateResult = "The computer image is already up to date."
            session.imageUpdateAvailable = false
            return
        }
        do {
            let previous = try ContainerDiskState.load(in: directory)
            if session.runsFromDisks { await stop(session, force: true) }
            guard !session.runsFromDisks else {
                throw ComputerError("Stop this computer before upgrading its image.")
            }
            session.phase = .updating
            session.updateStatus = "Checking for a new image…"
            let computer = session.computer
            candidate = try await ContainerImages.prepareImage(computer: computer, directory: directory,
                cache: cache, previous: previous) { text, progress in
                    await MainActor.run {
                        session.updateStatus = text
                        session.updateProgress = progress?.fraction
                    }
                }
            if let candidate {
                try Task.checkCancellation()
                session.updateStatus = "Checking that the updated computer starts…"
                session.updateProgress = nil
                let runtime = ContainerComputer()
                verifier = runtime
                // The check needs no network or desktop: without them it is quicker, and a network problem cannot fail it.
                var offline = computer
                offline.networkEnabled = false
                _ = try await runtime.start(computer: offline, directory: directory, cache: cache,
                                            kernel: kernel, preparedState: candidate, desktop: false)
                let check = try await runtime.execute(ContainerImages.overlayCheckCommand)
                guard check.contains("[Exit 0]") else { throw ComputerError("The updated writable filesystem did not start correctly.") }
                try await runtime.stop()
                verifier = nil
                try Task.checkCancellation()
                try candidate.activate(in: directory)
                committed = true
                // Retain one complete prior base/overlay pair for recovery. Never
                // delete either the active pair or the pair we just replaced.
                if let obsolete = previous.previousGeneration,
                   obsolete != previous.generation, obsolete != candidate.generation {
                    let old = directory.appendingPathComponent("Layers").appendingPathComponent(obsolete.uuidString.lowercased())
                    try? FileManager.default.removeItem(at: old)
                }
                if ContainerImages.movesSystem(from: previous.directory(in: directory), to: candidate.directory(in: directory)) {
                    session.append("\nUpgraded the computer to an image on another system. Home folders and /workspace were kept.\n")
                    session.updateResult = "The computer image is up to date. It runs on another system now, so only home folders and /workspace were kept; install again any programs you added."
                } else {
                    session.append("\nUpgraded the computer image. Your writable layer was preserved.\n")
                    session.updateResult = "The computer image is up to date."
                }
                session.imageUpdateAvailable = false
            } else {
                session.append("\nThe computer already has the current image.\n")
                session.updateResult = "The computer image is already up to date."
                session.imageUpdateAvailable = false
            }
            session.phase = .stopped
            if wasRunning && !Task.isCancelled { await start(session) }
        } catch {
            var candidateStopped = true
            if let verifier {
                do { try await verifier.stop() }
                catch { candidateStopped = false }
            }
            if !committed, candidateStopped, let candidate {
                try? FileManager.default.removeItem(at: candidate.directory(in: directory))
            }
            if !session.runsFromDisks { session.phase = .stopped }
            if !Task.isCancelled {
                self.error = "The image could not be upgraded. Your current disk is unchanged.\n\n\(error.localizedDescription)"
                if wasRunning && !committed { await start(session) }
            }
        }
    }
}
