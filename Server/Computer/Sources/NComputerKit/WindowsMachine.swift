// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import Foundation

/// The processor Windows runs on: this machine's own, as KVM runs no other. Windows 11 for Arm on an Arm machine, and
/// Windows 11 for PCs on an x86_64 one.
public enum WindowsArchitecture: Equatable, Sendable {
    case arm64, x64

    public static var current: WindowsArchitecture {
        #if arch(x86_64)
        return .x64
        #else
        return .arm64
        #endif
    }

    /// QEMU's program for it.
    public var qemu: String { self == .arm64 ? "qemu-system-aarch64" : "qemu-system-x86_64" }
    /// Its name in Microsoft's catalogue of Windows images.
    public var catalog: String { self == .arm64 ? "arm64" : "x64" }
    /// Its name in answer files.
    var answers: String { self == .arm64 ? "arm64" : "amd64" }
    /// Its folders on the virtio-win disc, as `w11\ARM64`.
    var drivers: String { self == .arm64 ? "ARM64" : "amd64" }
    /// Its name in the installation disc's.
    var disc: String { self == .arm64 ? "Arm64" : "x64" }
}

/// The UEFI firmware a virtual machine starts from: its code, read only, and the template of the variables each
/// computer keeps a copy of. edk2's ArmVirtQemu on Arm, its OVMF on a PC.
public struct WindowsFirmware: Equatable, Sendable {
    public var code: URL
    public var variables: URL

    /// Where packages install this machine's.
    public static var installed: [(code: URL, variables: URL)] { installed(for: .current) }

    /// Where packages install it: Debian's and Ubuntu's, Fedora's, Arch's, and QEMU's own.
    public static func installed(for architecture: WindowsArchitecture) -> [(code: URL, variables: URL)] {
        let paths = architecture == .arm64 ? [
            ("/usr/share/edk2/aarch64/QEMU_EFI.fd", "/usr/share/edk2/aarch64/QEMU_VARS.fd"),
            ("/usr/share/AAVMF/AAVMF_CODE.fd", "/usr/share/AAVMF/AAVMF_VARS.fd"),
            ("/usr/share/qemu/edk2-aarch64-code.fd", "/usr/share/qemu/edk2-arm-vars.fd"),
        ] : [
            ("/usr/share/OVMF/OVMF_CODE_4M.fd", "/usr/share/OVMF/OVMF_VARS_4M.fd"),
            ("/usr/share/edk2/ovmf/OVMF_CODE.fd", "/usr/share/edk2/ovmf/OVMF_VARS.fd"),
            ("/usr/share/edk2/x64/OVMF_CODE.4m.fd", "/usr/share/edk2/x64/OVMF_VARS.4m.fd"),
            ("/usr/share/qemu/edk2-x86_64-code.fd", "/usr/share/qemu/edk2-i386-vars.fd"),
        ]
        return paths.map { (URL(fileURLWithPath: $0.0), URL(fileURLWithPath: $0.1)) }
    }

    /// `QEMU_EFI.fd` and `QEMU_VARS.fd`: a copy in ncomputerd's `Firmware` folder, else the one ncomputerd brings, built
    /// to run Windows larger (Server/Computer/Firmware), else the firmware an installed package has; nil when none is.
    public static func find(data: URL, runtime: URL? = nil, installed: [(code: URL, variables: URL)] = installed) -> WindowsFirmware? {
        let runtime = runtime ?? ContainerTools.runtime(beside: ContainerTools.program)
        let own = data.appendingPathComponent("Firmware", isDirectory: true), brought = runtime.appendingPathComponent("firmware", isDirectory: true)
        for pair in [(own.appendingPathComponent("QEMU_EFI.fd"), own.appendingPathComponent("QEMU_VARS.fd")),
                     (brought.appendingPathComponent("QEMU_EFI.fd"), brought.appendingPathComponent("QEMU_VARS.fd"))] + installed
            where FileManager.default.isReadableFile(atPath: pair.code.path) && FileManager.default.isReadableFile(atPath: pair.variables.path) {
            return WindowsFirmware(code: pair.code, variables: pair.variables)
        }
        return nil
    }
}

extension WindowsFirmware {
    private static func record(in computer: URL) -> URL { computer.appendingPathComponent("firmware.sha256") }

    /// Whether the computer in `computer` last ran on other firmware, or on firmware it never remembered.
    public func isNew(to computer: URL) -> Bool {
        let remembered = try? String(contentsOf: Self.record(in: computer), encoding: .utf8)
        return remembered?.trimmingCharacters(in: .whitespacesAndNewlines) != ContainerTools.sha256Hex(of: code)
    }

    /// Remembers this firmware as the one the computer in `computer` runs on.
    public func remember(in computer: URL) throws {
        guard let identity = ContainerTools.sha256Hex(of: code) else { return }
        try Data((identity + "\n").utf8).write(to: Self.record(in: computer), options: .atomic)
    }
}

/// Windows' own display layout, which it keeps per screen: cleared, Windows takes the screen's full size at its next start.
public enum WindowsDisplay {
    public static let clearLayout = #"reg delete HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers\Configuration /f & reg delete HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers\Connectivity /f"#
}

/// The cores a Windows computer is kept to, on a machine whose cores differ.
public enum PerformanceCores {
    /// The fastest cores by their highest clock, or nil where all are alike and any will do. Windows calibrates its
    /// cycle counter once and crashes if a processor moves between an M1's performance and efficiency cores.
    public static func fastest(maximumFrequencies: [Int: Int]) -> [Int]? {
        guard let top = maximumFrequencies.values.max(), Set(maximumFrequencies.values).count > 1 else { return nil }
        return maximumFrequencies.filter { $0.value == top }.keys.sorted()
    }

    /// This machine's, from what the kernel says of each core.
    public static func onThisMachine() -> [Int]? {
        let cpus = URL(fileURLWithPath: "/sys/devices/system/cpu")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: cpus.path)) ?? []
        var frequencies: [Int: Int] = [:]
        for name in names where name.hasPrefix("cpu") {
            guard let index = Int(name.dropFirst(3)),
                  let text = try? String(contentsOf: cpus.appendingPathComponent("\(name)/cpufreq/cpuinfo_max_freq"), encoding: .utf8),
                  let frequency = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
            frequencies[index] = frequency
        }
        return fastest(maximumFrequencies: frequencies)
    }
}

/// One Windows 11 computer under QEMU and KVM, in its own folder: its disk, its copy of the firmware's
/// variables, its TPM's state, and while it runs, the sockets and process files in `run`. It starts on its own, so it
/// outlives a restart of ncomputerd. Noodle Computer's agent in it is reached through the virtio-serial port
/// org.noodle.agent, whose other end is QEMU's socket `run/agent.sock`, as on the Mac; nothing in it listens on the
/// network for it.
public struct WindowsMachine: Equatable, Sendable {
    /// The discs an installation starts from: Windows' own while it is copied to the base, and the drivers and
    /// answers discs for a computer's first start too.
    public struct Installation: Equatable, Sendable {
        public var windows: URL?
        public var drivers: URL
        public var answers: URL
        public init(windows: URL?, drivers: URL, answers: URL) { self.windows = windows; self.drivers = drivers; self.answers = answers }
        /// The discs a computer made from the base starts with the first time.
        public var firstStart: Installation { Installation(windows: nil, drivers: drivers, answers: answers) }
    }

    public var folder: URL
    public var firmware: WindowsFirmware
    public var cpus: Int
    public var memoryGiB: Int
    public var displayMode: WindowsDisplayMode?
    public var architecture: WindowsArchitecture
    /// Off, the computer has no network card, rather than none named, which would have QEMU add its own.
    public var network = true

    public init(folder: URL, firmware: WindowsFirmware, cpus: Int, memoryGiB: Int, displayMode: WindowsDisplayMode? = nil,
                architecture: WindowsArchitecture = .current) {
        self.folder = folder; self.firmware = firmware; self.cpus = cpus; self.memoryGiB = memoryGiB
        self.displayMode = displayMode; self.architecture = architecture
    }

    public enum Display: Equatable, Sendable {
        case framebuffer, stageDriver(URL), virtio
    }

    private var displayDriverMarker: URL { folder.appendingPathComponent("viogpudo.staged") }

    /// A cold start can switch the PCI adapter once Windows has its driver. Until then, boot on the
    /// firmware display and attach the cached driver disc when the host can offer the new adapter.
    func display(supportsVirtioGPU: Bool, driverDisc: URL) -> Display {
        guard supportsVirtioGPU else { return .framebuffer }
        if FileManager.default.fileExists(atPath: displayDriverMarker.path) { return .virtio }
        return FileManager.default.isReadableFile(atPath: driverDisc.path) ? .stageDriver(driverDisc) : .framebuffer
    }

    func stageDisplayDriver(run: (String) async throws -> (String, Int32)) async {
        var command = #"""
        powershell -NoProfile -NonInteractive -Command "
        $ErrorActionPreference = 'Stop';
        $inf = [IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'CDRom' -and $_.IsReady } |
            ForEach-Object { Join-Path $_.RootDirectory.FullName 'viogpudo\w11\@DRIVERS@\viogpudo.inf' } |
            Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1;
        if (!$inf) { exit 2 };
        pnputil /add-driver $inf; exit $LASTEXITCODE"
        """#.replacingOccurrences(of: "\n", with: " ")
        command = command.replacingOccurrences(of: "@DRIVERS@", with: architecture.drivers)
        do {
            let (output, status) = try await run(command)
            guard status == 0 || status == 3010 else {
                print("ncomputerd: Windows display driver staging failed (\(status)): \(output)")
                return
            }
            try Data().write(to: displayDriverMarker, options: .atomic)
        } catch {
            print("ncomputerd: could not stage the Windows display driver: \(error.localizedDescription)")
        }
    }

    public var disk: URL { Self.disk(in: folder) }
    /// A computer's own disk, a thin layer on the base, in its folder.
    public static func disk(in folder: URL) -> URL { folder.appendingPathComponent("disk.qcow2") }
    public var variables: URL { folder.appendingPathComponent("efivars.fd") }
    public var tpm: URL { folder.appendingPathComponent("tpm", isDirectory: true) }
    public var run: URL { folder.appendingPathComponent("run", isDirectory: true) }
    public var monitor: URL { run.appendingPathComponent("qmp.sock") }
    public var tpmSocket: URL { run.appendingPathComponent("tpm.sock") }
    public var agentSocket: URL { run.appendingPathComponent("agent.sock") }
    public var processFile: URL { run.appendingPathComponent("qemu.pid") }
    public var tpmProcessFile: URL { run.appendingPathComponent("swtpm.pid") }

    /// QEMU's arguments; with `installing`, the discs Windows installs from as well. `stopAtRestart` ends QEMU when
    /// Windows first restarts, as when the base is made: Windows is copied, and its first start is each computer's.
    public func arguments(installing: Installation? = nil, stopAtRestart: Bool = false, display: Display = .framebuffer) -> [String] {
        let size = WindowsDisplayMode.pixels(for: displayMode)
        var arguments = [
            "-name", "noodle-windows,process=noodle-windows",
            // A PC also has Hyper-V's enlightenments, which Windows expects of a virtual machine.
            "-machine", architecture == .arm64 ? "virt,gic-version=3,highmem=on" : "q35", "-accel", "kvm",
            "-cpu", architecture == .arm64 ? "host,pmu=on" : "host,hv_relaxed,hv_vapic,hv_spinlocks=0x1fff,hv_time",
            "-smp", "\(cpus)", "-m", "\(memoryGiB)G",
            "-drive", "if=pflash,format=raw,readonly=on,file=\(firmware.code.path)",
            "-drive", "if=pflash,format=raw,file=\(variables.path)",
            "-drive", "if=none,id=disk,file=\(disk.path),format=qcow2,discard=unmap",
            "-device", "nvme,drive=disk,serial=noodle,bootindex=0",
            "-device", display == .virtio ? "virtio-gpu-pci,xres=\(size.width),yres=\(size.height)" : architecture == .arm64 ? "ramfb" : "VGA,xres=1280,yres=800",
            "-device", "qemu-xhci,id=xhci", "-device", "usb-kbd", "-device", "usb-tablet",
            "-object", "rng-random,filename=/dev/urandom,id=rng0", "-device", "virtio-rng-pci,rng=rng0",
            "-chardev", "socket,id=chrtpm,path=\(tpmSocket.path)", "-tpmdev", "emulator,id=tpm0,chardev=chrtpm",
            "-device", architecture == .arm64 ? "tpm-tis-device,tpmdev=tpm0" : "tpm-tis,tpmdev=tpm0",
            "-device", "virtio-serial-pci,id=serial0",
            "-chardev", "socket,id=agent,path=\(agentSocket.path),server=on,wait=off",
            "-device", "virtserialport,bus=serial0.0,chardev=agent,name=org.noodle.agent",
            "-nic", network ? "user,model=virtio-net-pci" : "none",
            "-qmp", "unix:\(monitor.path),server=on,wait=off",
            "-pidfile", processFile.path,
            "-display", "none", "-daemonize",
        ]
        if stopAtRestart { arguments.append("-no-reboot") }
        if let windows = installing?.windows {
            arguments += ["-drive", "if=none,id=winiso,media=cdrom,readonly=on,file=\(windows.path)", "-device", "usb-storage,drive=winiso,bootindex=1"]
        }
        let drivers: URL?
        if case .stageDriver(let disc) = display { drivers = disc } else { drivers = installing?.drivers }
        if let drivers {
            arguments += ["-drive", "if=none,id=virtio,media=cdrom,readonly=on,file=\(drivers.path)", "-device", "usb-storage,drive=virtio"]
        }
        if let answers = installing?.answers {
            arguments += ["-drive", "if=none,id=answers,media=cdrom,readonly=on,file=\(answers.path)", "-device", "usb-storage,drive=answers"]
        }
        return arguments
    }

    /// qemu-img's arguments for this computer's disk as a thin layer on `base`, which it reads and never changes.
    public func thinDisk(on base: URL, gibibytes: Int) -> [String] {
        ["create", "-q", "-f", "qcow2", "-b", base.path, "-F", "qcow2", disk.path, "\(gibibytes)G"]
    }

    /// swtpm's arguments, for the TPM Windows 11 asks for.
    public var tpmArguments: [String] {
        ["socket", "--tpm2", "--tpmstate", "dir=\(tpm.path)", "--ctrl", "type=unixio,path=\(tpmSocket.path)",
         "--pid", "file=\(tpmProcessFile.path)", "--terminate", "--daemon"]
    }
}

/// Windows copied to a disk and stopped before its first start, kept once in ncomputerd's `Windows` folder: every
/// Windows computer is a thin disk on top of it, as on the Mac every one is a clone of its base, so only the first
/// waits for Windows to install. A base made by an older setup is made again.
public struct WindowsBase: Sendable {
    /// Raised when what the base holds changes, as the answer file.
    public static let version = 1
    public let folder: URL
    public init(folder: URL) { self.folder = folder }
    public var disk: URL { folder.appendingPathComponent("Base.qcow2") }
    public var variables: URL { folder.appendingPathComponent("Base.efivars.fd") }
    public var marker: URL { folder.appendingPathComponent("Base.json") }
    /// The account's password, which every computer made from it shares, as on the Mac.
    public var password: URL { folder.appendingPathComponent("Base.password") }
    public var staging: URL { folder.appendingPathComponent("Base.staging", isDirectory: true) }

    public var isCurrent: Bool {
        guard let data = try? Data(contentsOf: marker), let kept = try? JSONDecoder().decode([String: Int].self, from: data) else { return false }
        return kept["version"] == Self.version && FileManager.default.fileExists(atPath: disk.path) && FileManager.default.fileExists(atPath: variables.path)
    }

    public func markCurrent() throws { try JSONEncoder().encode(["version": Self.version]).write(to: marker, options: .atomic) }
}

/// Noodle Computer's agent for Windows and its setup, the same files the Mac's Noodle Computer gives its Windows
/// computers: in the checkout ncomputerd was built from, or beside it once installed.
public enum WindowsGuestFiles {
    public static let names = ["NoodleAgent.cs", "setup.ps1", "update.ps1"]

    /// The folder holding them, from where ncomputerd's program is: `windows-guest` beside it, or
    /// `Computer/Resources/Windows/guest` in the checkout it was built in.
    public static func find(beside program: URL) -> URL? {
        let folder = program.deletingLastPathComponent()
        var candidates = [folder.appendingPathComponent("windows-guest"), folder.appendingPathComponent("../share/ncomputerd/windows-guest")]
        var parent = folder
        for _ in 0..<6 {
            candidates.append(parent.appendingPathComponent("Computer/Resources/Windows/guest"))
            parent = parent.deletingLastPathComponent()
        }
        return candidates.first { candidate in names.allSatisfy { FileManager.default.fileExists(atPath: candidate.appendingPathComponent($0).path) } }
    }

    /// The running ncomputerd's.
    public static var current: URL? {
        let program = URL(fileURLWithPath: CommandLine.arguments.first ?? "").resolvingSymlinksInPath()
        let real = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")).map(URL.init(fileURLWithPath:)) ?? program
        return find(beside: real) ?? find(beside: program)
    }
}

/// What makes Windows install and set itself up with no one there: the answer file, and the script its first sign-in
/// runs, which adds the VirtIO drivers and hands over to Noodle Computer's own setup, as the Mac's Windows does.
public enum WindowsSetup {
    /// The account bots work as, as on Noodle Computer's other images.
    public static let account = "agent"

    /// The answers, for the base: each computer made from it names itself and makes the account at its first start.
    public static func answerFile(password: String, architecture: WindowsArchitecture = .current) -> String {
        answers.replacingOccurrences(of: "@ACCOUNT@", with: account).replacingOccurrences(of: "@ARCHITECTURE@", with: architecture.answers)
            .replacingOccurrences(of: "@PASSWORD@", with: password.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;"))
    }

    private static let answers = #"""
    <?xml version="1.0" encoding="utf-8"?>
    <unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
      <settings pass="windowsPE">
        <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="@ARCHITECTURE@" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
          <SetupUILanguage><UILanguage>en-US</UILanguage></SetupUILanguage>
          <InputLocale>en-US</InputLocale>
          <SystemLocale>en-US</SystemLocale>
          <UILanguage>en-US</UILanguage>
          <UserLocale>en-US</UserLocale>
        </component>
        <component name="Microsoft-Windows-Setup" processorArchitecture="@ARCHITECTURE@" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
          <RunSynchronous>
            <RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassTPMCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
            <RunSynchronousCommand wcm:action="add"><Order>2</Order><Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassSecureBootCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
            <RunSynchronousCommand wcm:action="add"><Order>3</Order><Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassRAMCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
            <RunSynchronousCommand wcm:action="add"><Order>4</Order><Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassCPUCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
          </RunSynchronous>
          <DiskConfiguration>
            <Disk wcm:action="add">
              <DiskID>0</DiskID>
              <WillWipeDisk>true</WillWipeDisk>
              <CreatePartitions>
                <CreatePartition wcm:action="add"><Order>1</Order><Type>EFI</Type><Size>300</Size></CreatePartition>
                <CreatePartition wcm:action="add"><Order>2</Order><Type>MSR</Type><Size>16</Size></CreatePartition>
                <CreatePartition wcm:action="add"><Order>3</Order><Type>Primary</Type><Extend>true</Extend></CreatePartition>
              </CreatePartitions>
              <ModifyPartitions>
                <ModifyPartition wcm:action="add"><Order>1</Order><PartitionID>1</PartitionID><Format>FAT32</Format><Label>System</Label></ModifyPartition>
                <ModifyPartition wcm:action="add"><Order>2</Order><PartitionID>3</PartitionID><Format>NTFS</Format><Label>Windows</Label><Letter>C</Letter></ModifyPartition>
              </ModifyPartitions>
            </Disk>
          </DiskConfiguration>
          <ImageInstall>
            <OSImage>
              <InstallTo><DiskID>0</DiskID><PartitionID>3</PartitionID></InstallTo>
              <InstallFrom><MetaData wcm:action="add"><Key>/IMAGE/INDEX</Key><Value>1</Value></MetaData></InstallFrom>
            </OSImage>
          </ImageInstall>
          <UserData>
            <AcceptEula>true</AcceptEula>
            <ProductKey><Key>VK7JG-NPHTM-C97JM-9MPGT-3V66T</Key><WillShowUI>OnError</WillShowUI></ProductKey>
          </UserData>
        </component>
      </settings>
      <settings pass="specialize">
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="@ARCHITECTURE@" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
          <ComputerName>*</ComputerName>
          <TimeZone>UTC</TimeZone>
        </component>
        <component name="Microsoft-Windows-Deployment" processorArchitecture="@ARCHITECTURE@" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
          <RunSynchronous>
            <RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE /v BypassNRO /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
          </RunSynchronous>
        </component>
      </settings>
      <settings pass="oobeSystem">
        <component name="Microsoft-Windows-International-Core" processorArchitecture="@ARCHITECTURE@" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
          <InputLocale>en-US</InputLocale>
          <SystemLocale>en-US</SystemLocale>
          <UILanguage>en-US</UILanguage>
          <UserLocale>en-US</UserLocale>
        </component>
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="@ARCHITECTURE@" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
          <OOBE>
            <HideEULAPage>true</HideEULAPage>
            <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
            <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
            <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
            <ProtectYourPC>3</ProtectYourPC>
          </OOBE>
          <UserAccounts>
            <LocalAccounts>
              <LocalAccount wcm:action="add">
                <Name>@ACCOUNT@</Name>
                <DisplayName>@ACCOUNT@</DisplayName>
                <Group>Administrators</Group>
                <Password><Value>@PASSWORD@</Value><PlainText>true</PlainText></Password>
              </LocalAccount>
            </LocalAccounts>
          </UserAccounts>
          <AutoLogon>
            <Enabled>true</Enabled>
            <Username>@ACCOUNT@</Username>
            <Password><Value>@PASSWORD@</Value><PlainText>true</PlainText></Password>
          </AutoLogon>
          <FirstLogonCommands>
            <SynchronousCommand wcm:action="add">
              <Order>1</Order>
              <Description>Noodle setup: drivers, OpenSSH</Description>
              <CommandLine>cmd /c for %d in (D E F G H I J K L) do @if exist %d:\noodle-setup.ps1 powershell -NoProfile -ExecutionPolicy Bypass -File %d:\noodle-setup.ps1</CommandLine>
            </SynchronousCommand>
          </FirstLogonCommands>
        </component>
      </settings>
    </unattend>
    """#

    /// Runs once at the first sign-in, from the answers disc that also holds Noodle Computer's agent and its setup:
    /// adds the VirtIO drivers, the serial one the agent's port needs among them, then copies the agent to
    /// `C:\noodle` and runs its setup there, which builds it, starts it at every sign-in and keeps the computer awake.
    public static func firstLogon(_ architecture: WindowsArchitecture = .current) -> String {
        firstLogonScript.replacingOccurrences(of: "@DRIVERS@", with: architecture.drivers)
    }
    private static let firstLogonScript = #"""
    $ErrorActionPreference = 'Continue'
    $n = 'C:\noodle'
    New-Item -ItemType Directory -Force -Path $n | Out-Null
    Start-Transcript -Path "$n\first-sign-in.log" -Append
    $media = Split-Path -Parent $MyInvocation.MyCommand.Path

    # VirtIO drivers: every Windows 11 folder on the virtio-win disc for this processor.
    $virtio = Get-PSDrive -PSProvider FileSystem | Where-Object { Test-Path "$($_.Root)NetKVM" } | Select-Object -First 1
    if ($virtio) {
        Get-ChildItem -Path $virtio.Root -Directory -Recurse -Depth 3 -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '\\w11\\@DRIVERS@$' } |
            ForEach-Object { pnputil /add-driver "$($_.FullName)\*.inf" /install }
    } else { Write-Output 'virtio-win disc not found' }

    foreach ($name in 'NoodleAgent.cs', 'setup.ps1', 'update.ps1') { Copy-Item -Path (Join-Path $media $name) -Destination $n -Force }
    Stop-Transcript
    & powershell -NoProfile -ExecutionPolicy Bypass -File C:\noodle\setup.ps1
    """#
}
