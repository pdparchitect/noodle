// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Glibc
import TrustedFiles

public enum ComputerRuntime {
    /// Use the same search order and kernel pin as the machines themselves. Probe
    /// before passing any network capabilities on to child processes.
    @MainActor public static func describe(data: URL) -> String {
        let program = ContainerTools.program
        let runtime = ContainerTools.runtime(beside: program)
        let qemu = QEMUWindows.program(WindowsArchitecture.current.qemu).map(URL.init(fileURLWithPath:))
        let mac = MacOSRuntime.find(runtime: runtime, data: data)?.qemu
        let hypervisor = ContainerTools.hypervisor(beside: program, data: data)
        let kernel = ContainerTools.kernel(beside: program, data: data)
        func describe(_ file: URL?, version: (URL) -> String? = { ProgramVersion.read($0, service: "ncomputerd") }) -> String {
            guard let file else { return "unavailable" }
            return "\(file.standardizedFileURL.path) (\(version(file) ?? "unknown"))"
        }
        let status = (try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)) ?? ""
        let held = NetworkCapabilities.effective(status: status)
        let kvm = access("/dev/kvm", R_OK | W_OK) == 0
        return [
            "KVM \(kvm)", "CAP_NET_ADMIN \(held.contains(NetworkCapabilities.admin))",
            "CAP_NET_RAW \(held.contains(NetworkCapabilities.raw))", "QEMU \(describe(qemu))",
            "macOS QEMU \(describe(mac))", "Cloud Hypervisor \(describe(hypervisor))",
            "guest kernel \(describe(kernel, version: kernelVersion))",
        ].joined(separator: ", ")
    }

    static func kernelVersion(_ file: URL) -> String? {
        guard let image = try? Data(contentsOf: file, options: .mappedIfSafe),
              let banner = image.range(of: Data("Linux version ".utf8)) else { return nil }
        let release = image[banner.upperBound...].prefix(128).prefix { (33...126).contains($0) }
        return release.isEmpty ? nil : String(decoding: release, as: UTF8.self)
    }
}
