# Builds Noodle for Windows on the processor the installed Swift builds for, as dist/windows-VERSION/
# Noodle-windows-ARCH.zip: a Noodle folder holding NoodleWindows.exe with Noodle Server's noodled.exe and noodlectl.exe
# beside it, which the app sets up and runs on this PC, the msquic.dll they reach each other through, the Windows App
# SDK's Bootstrap DLL, the Swift and Visual C++ runtimes they need, Noodle Server's example configuration and README;
# and the archive's checksum. The Windows App Runtime 1.8 itself is Microsoft's, installed once per PC.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/windows-common.ps1"
$root = Split-Path -Parent $PSScriptRoot
$version = (Get-Content -Raw "$root/VERSION").Trim()
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "Invalid VERSION: $version" }
# Development hooks are never built into a release.
if ($env:NOODLE_DEV_HOOKS) { throw 'Unset NOODLE_DEV_HOOKS for a release build.' }
$arch = Get-SwiftTargetArchitecture

# The app's projections, icon and version first; then the app, and the server beside it.
& "$root/Windows/generate-bindings.ps1" -Architecture $arch
$app = @('build', '-c', 'release', '--package-path', "$root/Windows") + $SwiftWindowsFlags
Invoke-Swift @app --product NoodleWindows
Invoke-Swift @app --product NoodleWindowsMessenger
$appBin = (Invoke-Swift @app --show-bin-path | Select-Object -Last 1).Trim()
$server = @('build', '-c', 'release', '--package-path', "$root/Server",
            '--scratch-path', "$root/.build/server-windows-release") + $SwiftWindowsFlags
Invoke-Swift @server --product noodled
Invoke-Swift @server --product noodlectl
$serverBin = (Invoke-Swift @server --show-bin-path | Select-Object -Last 1).Trim()

$stage = Join-Path ([IO.Path]::GetTempPath()) "noodle-windows-$([guid]::NewGuid())"
$folder = New-Item -ItemType Directory (Join-Path $stage 'Noodle')
try {
    Copy-Item "$appBin/NoodleWindows.exe", "$appBin/NoodleWindowsMessenger.exe", "$serverBin/noodled.exe", "$serverBin/noodlectl.exe" $folder
    foreach ($program in 'NoodleWindows.exe', 'NoodleWindowsMessenger.exe', 'noodled.exe', 'noodlectl.exe') {
        Copy-WindowsRuntime -Folder $folder -Program $program -Architecture $arch
    }
    # The app finds the Windows App Runtime through it; generate-bindings.ps1 fetched it for this processor.
    Copy-Item "$root/Windows/Bindings/Microsoft.WindowsAppRuntime.Bootstrap.dll" $folder
    & "$PSScriptRoot/fetch-msquic-windows.ps1" -Destination $folder -Architecture $arch
    Copy-Item "$root/Shared/HubLink/Sources/CNoodleQUIC/msquic/LICENSE" "$folder/msquic-LICENSE.txt"
    Copy-Item "$root/Server/noodled.yaml" "$folder/noodled.example.yaml"
    Copy-Item "$root/Server/README.md" "$folder/Noodle Server README.md"
    $usage = & "$folder/NoodleWindowsMessenger.exe" messenger --help | Out-String
    if ($LASTEXITCODE -ne 0 -or $usage -notmatch '--list-conversations') { throw 'Noodle Messenger did not start.' }
    $usage = & "$folder/noodled.exe" --help | Out-String
    if ($usage -notmatch 'USAGE: noodled') { throw 'noodled did not start.' }
    $usage = & "$folder/noodlectl.exe" --help | Out-String
    if ($usage -notmatch 'USAGE: noodlectl') { throw 'noodlectl did not start.' }
    if ((Get-Item "$folder/NoodleWindows.exe").VersionInfo.ProductVersion -ne $version) { throw 'The app does not carry VERSION.' }

    $out = "$root/dist/windows-$version"
    $archive = "Noodle-windows-$arch.zip"
    New-Item -ItemType Directory -Force $out | Out-Null
    Write-ReleaseZip -Folder $folder -Archive "$out/$archive"
    Write-Output "Packed $out/$archive"
} finally {
    Remove-Item -Recurse -Force $stage
}
