// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import Network

/// Only still previews are eligible. No clip, package or computer screen is
/// requested speculatively. Widgets use the same downloaded files.
@MainActor final class LibraryPictures {
    static let shared = LibraryPictures()
    private let loads = PreviewLoads()
    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.checkConditions() }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    static func allowed(online: Bool, cellular: Bool, expensive: Bool, constrained: Bool,
                        lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Bool {
        online && !cellular && !expensive && !constrained && !lowPower && (thermal == .nominal || thermal == .fair)
    }

    private var allowed: Bool {
        let path = monitor.currentPath, process = ProcessInfo.processInfo
        return Self.allowed(online: path.status == .satisfied, cellular: path.usesInterfaceType(.cellular),
                            expensive: path.isExpensive, constrained: path.isConstrained,
                            lowPower: process.isLowPowerModeEnabled, thermal: process.thermalState)
    }

    private var active = true

    func setActive(_ value: Bool) {
        active = value
        checkConditions()
    }

    func checkConditions() { loads.setEligible(active && allowed) }

    func requestStarting(_ request: LinkRequest) { loads.requestStarting(request) }

    private func key(_ library: HubLibrary, _ id: UUID, _ revision: String) -> String {
        "\(ObjectIdentifier(library)):\(id):\(revision)"
    }

    private func fetch(_ library: HubLibrary, _ id: UUID, _ revision: String) async -> URL? {
        if PreviewLoads.isPreparing && (!active || !allowed) {
            loads.setEligible(false)
            return nil
        }
        guard !Task.isCancelled, library.disabled != true,
              library.noodlets.contains(where: { $0.id == id && $0.pictureRevision == revision }) else { return nil }
        let file = await library.pictureFile(of: id)
        if let file { BotWidgetPublisher.shared.previewReady(file, in: library, id: id) }
        return file
    }

    func picture(_ id: UUID, in library: HubLibrary) async -> Data? {
        guard let revision = library.noodlets.first(where: { $0.id == id })?.pictureRevision else { return nil }
        if let file = await library.pictureFile(of: id, allowDownload: false) { return try? Data(contentsOf: file) }
        guard let file = await loads.visible(key(library, id, revision), fetch: {
            await self.fetch(library, id, revision)
        }) else { return nil }
        return try? Data(contentsOf: file)
    }

    func prepare(_ library: HubLibrary) {
        checkConditions()
        for item in library.noodlets.sorted(by: { ($0.openedAt ?? .distantPast) > ($1.openedAt ?? .distantPast) }) {
            guard let revision = item.pictureRevision else { continue }
            loads.prepare(key(library, item.id, revision)) { [weak library] in
                guard let library else { return nil }
                return await self.fetch(library, item.id, revision)
            }
        }
    }
}
