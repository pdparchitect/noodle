# Installs the swift.org toolchain for this machine's processor, checked against its pinned checksum. The
# installer puts Swift on this user's PATH for new terminals; in a GitHub Actions job it also goes on the PATH
# of the job's later steps. Visual Studio provides the Windows SDK.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/windows-common.ps1"
# Swift 6.4, the same as the Linux builds.
$version = '6.4.1'
$swift = Join-Path $env:LOCALAPPDATA 'Programs/Swift'
$swiftBin = Join-Path $swift "Toolchains/$version+Asserts/usr/bin"
$swiftExe = Join-Path $swiftBin 'swift.exe'
$installer = @{
    arm64 = @{ Suffix = '-arm64'; Sha256 = 'FAFF6A12CDAE099D76372CA971B0C83B13280AD704E1022FAA599DBE0B146E64' }
    x86_64 = @{ Suffix = ''; Sha256 = '9382E14919EEAE5E7B5DBFE0575452FE2154178E089A595C8B44D03960D91D59' }
}[(Get-MachineArchitecture)]
$suffix = $installer.Suffix

# Whether the installed Swift starts: an install that went wrong can leave swift.exe without files it loads.
function Test-SwiftStarts {
    $ErrorActionPreference = 'Continue'
    $path = $env:PATH
    $env:PATH = "$swiftBin;$(Join-Path $swift "Runtimes/$version/usr/bin");$path"
    try {
        & $swiftExe --version 2>&1 | Out-Null
        return $LASTEXITCODE -eq 0
    } catch {
        return $false
    } finally {
        $env:PATH = $path
    }
}

$work = New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "swift-$([guid]::NewGuid())")
try {
    $file = Join-Path $work "swift-$version$suffix.exe"
    Invoke-WebRequest "https://download.swift.org/swift-$version-release/windows10$suffix/swift-$version-RELEASE/swift-$version-RELEASE-windows10$suffix.exe" -OutFile $file
    if ((Get-FileHash -Algorithm SHA256 $file).Hash -ne $installer.Sha256) { throw 'Swift installer checksum mismatch.' }
    $attempts = 3
    for ($attempt = 1; $attempt -le $attempts; $attempt++) {
        $log = Join-Path $work "install-$attempt.log"
        $process = Start-Process -Wait -PassThru -FilePath $file -ArgumentList '/quiet', '/norestart', '/log', "`"$log`""
        # The installer can report success with a reboot pending, and also with files missing.
        if ($process.ExitCode -notin @(0, 1641, 3010)) {
            $failure = "Swift installer exited with code $($process.ExitCode)."
        } elseif (!(Test-Path -LiteralPath $swiftExe -PathType Leaf)) {
            $failure = "Swift installer exited with code $($process.ExitCode), but $swiftExe is missing."
        } elseif (!(Test-SwiftStarts)) {
            $failure = "Swift installer exited with code $($process.ExitCode), but $swiftExe does not start."
        } else {
            break
        }
        # The installer's own words on what went wrong, from its log and those of the parts it installs.
        Get-ChildItem $work -Filter "install-$attempt*.log" | Select-String -Pattern 'error', 'return value 3' |
            Select-Object -Last 20 | ForEach-Object { Write-Output "$($_.Filename): $($_.Line)" }
        if ($attempt -eq $attempts) { throw $failure }
        # Installing again over a broken install leaves it broken, so what is there goes first.
        Write-Warning "$failure Removing it and installing again."
        Start-Process -Wait -FilePath $file -ArgumentList '/uninstall', '/quiet', '/norestart'
    }
} finally {
    Remove-Item -Recurse -Force $work
}

if (-not $env:GITHUB_ACTIONS) {
    Write-Output "Installed Swift $version. Open a new terminal to use it."
    return
}
Add-Content $env:GITHUB_PATH $swiftBin
Add-Content $env:GITHUB_PATH (Join-Path $swift "Runtimes/$version/usr/bin")
Add-Content $env:GITHUB_ENV "SDKROOT=$(Join-Path $swift "Platforms/$version/Windows.platform/Developer/SDKs/Windows.sdk")"
