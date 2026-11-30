import Foundation

/// The UEFI firmware an Arm virtual machine starts from: its code, read only, and the template of the variables each
/// computer keeps a copy of.
public struct WindowsFirmware: Equatable, Sendable {
    public var code: URL
    public var variables: URL

    /// Where packages install it, as Fedora's and Debian's do.
    public static let installed: [(code: URL, variables: URL)] = [
        ("/usr/share/edk2/aarch64/QEMU_EFI.fd", "/usr/share/edk2/aarch64/QEMU_VARS.fd"),
        ("/usr/share/AAVMF/AAVMF_CODE.fd", "/usr/share/AAVMF/AAVMF_VARS.fd"),
        ("/usr/share/qemu/edk2-aarch64-code.fd", "/usr/share/qemu/edk2-arm-vars.fd"),
    ].map { (URL(fileURLWithPath: $0.0), URL(fileURLWithPath: $0.1)) }

    /// The firmware an installed package has, else the copy in ncomputerd's `Firmware` folder, `QEMU_EFI.fd` and
    /// `QEMU_VARS.fd`, for a machine whose packages have none; nil when neither is there.
    public static func find(data: URL, installed: [(code: URL, variables: URL)] = installed) -> WindowsFirmware? {
        let own = data.appendingPathComponent("Firmware", isDirectory: true)
        for pair in installed + [(own.appendingPathComponent("QEMU_EFI.fd"), own.appendingPathComponent("QEMU_VARS.fd"))]
            where FileManager.default.isReadableFile(atPath: pair.code.path) && FileManager.default.isReadableFile(atPath: pair.variables.path) {
            return WindowsFirmware(code: pair.code, variables: pair.variables)
        }
        return nil
    }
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

/// One Windows 11 for Arm computer under QEMU and KVM, in its own folder: its disk, its copy of the firmware's
/// variables, its TPM's state, and while it runs, the sockets and process files in `run`. It starts on its own, so it
/// outlives a restart of ncomputerd, and only its SSH port is reached, from this machine alone.
public struct WindowsMachine: Equatable, Sendable {
    /// The discs an installation starts from.
    public struct Installation: Equatable, Sendable {
        public var windows: URL
        public var drivers: URL
        public var answers: URL
        public init(windows: URL, drivers: URL, answers: URL) { self.windows = windows; self.drivers = drivers; self.answers = answers }
    }

    public var folder: URL
    public var firmware: WindowsFirmware
    public var cpus: Int
    public var memoryGiB: Int
    public var sshPort: Int

    public init(folder: URL, firmware: WindowsFirmware, cpus: Int, memoryGiB: Int, sshPort: Int) {
        self.folder = folder; self.firmware = firmware; self.cpus = cpus; self.memoryGiB = memoryGiB; self.sshPort = sshPort
    }

    public var disk: URL { folder.appendingPathComponent("disk.qcow2") }
    public var variables: URL { folder.appendingPathComponent("efivars.fd") }
    public var tpm: URL { folder.appendingPathComponent("tpm", isDirectory: true) }
    public var run: URL { folder.appendingPathComponent("run", isDirectory: true) }
    public var monitor: URL { run.appendingPathComponent("qmp.sock") }
    public var tpmSocket: URL { run.appendingPathComponent("tpm.sock") }
    public var processFile: URL { run.appendingPathComponent("qemu.pid") }
    public var tpmProcessFile: URL { run.appendingPathComponent("swtpm.pid") }

    /// QEMU's arguments; with `installing`, the discs Windows installs from as well.
    public func arguments(installing: Installation? = nil) -> [String] {
        var arguments = [
            "-name", "noodle-windows,process=noodle-windows",
            "-machine", "virt,gic-version=3,highmem=on", "-accel", "kvm", "-cpu", "host,pmu=on",
            "-smp", "\(cpus)", "-m", "\(memoryGiB)G",
            "-drive", "if=pflash,format=raw,readonly=on,file=\(firmware.code.path)",
            "-drive", "if=pflash,format=raw,file=\(variables.path)",
            "-drive", "if=none,id=disk,file=\(disk.path),format=qcow2,discard=unmap",
            "-device", "nvme,drive=disk,serial=noodle,bootindex=0",
            "-device", "ramfb",
            "-device", "qemu-xhci,id=xhci", "-device", "usb-kbd", "-device", "usb-tablet",
            "-object", "rng-random,filename=/dev/urandom,id=rng0", "-device", "virtio-rng-pci,rng=rng0",
            "-chardev", "socket,id=chrtpm,path=\(tpmSocket.path)", "-tpmdev", "emulator,id=tpm0,chardev=chrtpm",
            "-device", "tpm-tis-device,tpmdev=tpm0",
            "-nic", "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:\(sshPort)-:22",
            "-qmp", "unix:\(monitor.path),server=on,wait=off",
            "-pidfile", processFile.path,
            "-display", "none", "-daemonize",
        ]
        if let installing {
            arguments += [
                "-drive", "if=none,id=winiso,media=cdrom,readonly=on,file=\(installing.windows.path)", "-device", "usb-storage,drive=winiso,bootindex=1",
                "-drive", "if=none,id=virtio,media=cdrom,readonly=on,file=\(installing.drivers.path)", "-device", "usb-storage,drive=virtio",
                "-drive", "if=none,id=answers,media=cdrom,readonly=on,file=\(installing.answers.path)", "-device", "usb-storage,drive=answers",
            ]
        }
        return arguments
    }

    /// swtpm's arguments, for the TPM Windows 11 asks for.
    public var tpmArguments: [String] {
        ["socket", "--tpm2", "--tpmstate", "dir=\(tpm.path)", "--ctrl", "type=unixio,path=\(tpmSocket.path)",
         "--pid", "file=\(tpmProcessFile.path)", "--terminate", "--daemon"]
    }
}

/// What makes Windows install and set itself up with no one there: the answer file, and the script its first sign-in
/// runs, which adds the VirtIO drivers, turns on OpenSSH with PowerShell and the computer's key, and keeps it awake.
public enum WindowsSetup {
    /// The account bots work as, as on Noodle Computer's other images.
    public static let account = "agent"

    /// Up to 15 letters and digits, as Windows takes a computer's name.
    public static func computerName(_ name: String) -> String {
        let kept = String(name.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(15))
        return kept.isEmpty ? "WINDOWS" : kept
    }

    public static func answerFile(computerName name: String, password: String) -> String {
        answers.replacingOccurrences(of: "@NAME@", with: computerName(name))
            .replacingOccurrences(of: "@ACCOUNT@", with: account)
            .replacingOccurrences(of: "@PASSWORD@", with: password.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;"))
    }

    private static let answers = #"""
    <?xml version="1.0" encoding="utf-8"?>
    <unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
      <settings pass="windowsPE">
        <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
          <SetupUILanguage><UILanguage>en-US</UILanguage></SetupUILanguage>
          <InputLocale>en-US</InputLocale>
          <SystemLocale>en-US</SystemLocale>
          <UILanguage>en-US</UILanguage>
          <UserLocale>en-US</UserLocale>
        </component>
        <component name="Microsoft-Windows-Setup" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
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
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
          <ComputerName>@NAME@</ComputerName>
          <TimeZone>UTC</TimeZone>
        </component>
        <component name="Microsoft-Windows-Deployment" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
          <RunSynchronous>
            <RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE /v BypassNRO /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
          </RunSynchronous>
        </component>
      </settings>
      <settings pass="oobeSystem">
        <component name="Microsoft-Windows-International-Core" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
          <InputLocale>en-US</InputLocale>
          <SystemLocale>en-US</SystemLocale>
          <UILanguage>en-US</UILanguage>
          <UserLocale>en-US</UserLocale>
        </component>
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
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
            <LogonCount>3</LogonCount>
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

    /// Runs once at the first sign-in, from the answers disc, beside the computer's public key `noodle.pub`.
    /// `C:\noodle-ready` marks a finished run; its progress is in `C:\noodle-setup.log`.
    public static let firstLogon = #"""
    $ErrorActionPreference = 'Continue'
    $log = 'C:\noodle-setup.log'
    function Say($text) { "$(Get-Date -Format s)  $text" | Tee-Object -FilePath $log -Append }
    Say 'setup started'
    $media = Split-Path -Parent $MyInvocation.MyCommand.Path

    # VirtIO drivers: every Windows 11 Arm64 folder on the virtio-win disc.
    $virtio = Get-PSDrive -PSProvider FileSystem | Where-Object { Test-Path "$($_.Root)NetKVM" } | Select-Object -First 1
    if ($virtio) {
        Get-ChildItem -Path $virtio.Root -Directory -Recurse -Depth 3 -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '\\w11\\ARM64$' } |
            ForEach-Object { Say "drivers: $($_.FullName)"; pnputil /add-driver "$($_.FullName)\*.inf" /install | Out-File -FilePath $log -Append }
    } else { Say 'virtio-win disc not found' }

    # The network the NetKVM driver brings up, which installing OpenSSH needs.
    for ($i = 0; $i -lt 60; $i++) {
        if (Test-NetConnection -ComputerName www.microsoft.com -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue) { break }
        Start-Sleep -Seconds 5
    }
    Set-NetConnectionProfile -NetworkCategory Private -ErrorAction SilentlyContinue

    # OpenSSH Server, with PowerShell as its shell and the computer's key.
    for ($i = 0; $i -lt 5; $i++) {
        $cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' | Select-Object -First 1
        if ($cap.State -eq 'Installed') { break }
        Say "openssh: installing $($cap.Name)"
        Add-WindowsCapability -Online -Name $cap.Name | Out-File -FilePath $log -Append
        Start-Sleep -Seconds 10
    }
    Set-Service -Name sshd -StartupType Automatic
    Start-Service sshd
    if (-not (Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
    }
    New-Item -Path 'HKLM:\SOFTWARE\OpenSSH' -Force | Out-Null
    New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Value 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' -PropertyType String -Force | Out-Null
    $keys = 'C:\ProgramData\ssh\administrators_authorized_keys'
    Copy-Item -Path (Join-Path $media 'noodle.pub') -Destination $keys -Force
    icacls $keys /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-File -FilePath $log -Append
    Say "openssh: $((Get-Service sshd).Status)"

    # A computer bots use: no sleep, no hibernation.
    powercfg /change standby-timeout-ac 0
    powercfg /change monitor-timeout-ac 0
    powercfg /hibernate off

    New-Item -Path 'C:\noodle-ready' -ItemType File -Force | Out-Null
    Say 'setup finished'
    """#
}
