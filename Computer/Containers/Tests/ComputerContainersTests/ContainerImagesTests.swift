// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerContainers
import ContainerizationOCI
import Foundation
import XCTest

final class ContainerImageUpdateCheckTests: XCTestCase {
    private let old = "sha256:" + String(repeating: "a", count: 64)
    private let new = "sha256:" + String(repeating: "b", count: 64)
    private let synthesized = "sha256:" + String(repeating: "c", count: 64)

    func testMultiPlatformIndexComparesTheRootDigest() {
        let current = Descriptor(mediaType: MediaTypes.index, digest: old, size: 1)
        let newer = Descriptor(mediaType: MediaTypes.index, digest: new, size: 1)
        XCTAssertEqual(ContainerImages.imageIsCurrent(stored: old, remote: current) { _ in nil }, true)
        XCTAssertEqual(ContainerImages.imageIsCurrent(stored: old, remote: newer) { _ in nil }, false)
    }

    // A single-manifest image is stored under an index the pull synthesized,
    // so its digest never matches the registry's; look inside that index.
    func testSingleManifestComparesTheManifestInsideTheSynthesizedIndex() throws {
        let manifest = Descriptor(mediaType: MediaTypes.imageManifest, digest: old, size: 1)
        let index = try JSONEncoder().encode(Index(schemaVersion: 2, manifests: [manifest]))
        let content: (String) -> Data? = { $0 == self.synthesized ? index : nil }
        XCTAssertEqual(ContainerImages.imageIsCurrent(stored: synthesized, remote: manifest, content: content), true)
        let newer = Descriptor(mediaType: MediaTypes.imageManifest, digest: new, size: 1)
        XCTAssertEqual(ContainerImages.imageIsCurrent(stored: synthesized, remote: newer, content: content), false)
    }

    // Without the stored index the answer is unknown, never a false "update available".
    func testMissingLocalIndexIsUnknown() {
        let remote = Descriptor(mediaType: MediaTypes.dockerManifest, digest: new, size: 1)
        XCTAssertNil(ContainerImages.imageIsCurrent(stored: synthesized, remote: remote) { _ in nil })
    }
}

/// Image names are checked before anything downloads, with a correction people can copy.
final class ContainerImageReferenceTests: XCTestCase {
    func testAnImageNameNeedsItsRegistryAndATag() {
        XCTAssertNoThrow(try ContainerImages.validateImageReference("ghcr.io/pdparchitect/noodle-computer-shell-image:latest"))
        XCTAssertThrowsError(try ContainerImages.validateImageReference("library/nginx:alpine")) {
            XCTAssertTrue("\($0)".contains("docker.io/library/nginx:alpine"))
        }
        XCTAssertThrowsError(try ContainerImages.validateImageReference("ghcr.io/pdparchitect/noodle-computer-shell-image")) {
            XCTAssertTrue("\($0)".contains(":latest"))
        }
    }
}
