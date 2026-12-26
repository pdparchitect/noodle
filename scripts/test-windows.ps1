# Tests Noodle for Windows: NoodleWindowsTests, on the processor the installed Swift builds for. It needs the projections
# from Windows/generate-bindings.ps1, which package-windows-release.ps1 also makes. The tests load msquic.dll from
# beside their runner, as the app does from beside itself.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/windows-common.ps1"
$root = Split-Path -Parent $PSScriptRoot

if (-not (Test-Path "$root/Windows/Bindings/Generated")) {
    & "$root/Windows/generate-bindings.ps1" -Architecture (Get-SwiftTargetArchitecture)
}
$options = @('--package-path', "$root/Windows") + $SwiftWindowsFlags
Invoke-Swift build --build-tests @options
& "$PSScriptRoot/fetch-msquic-windows.ps1" -Destination (Invoke-Swift build @options --show-bin-path | Select-Object -Last 1) -Architecture (Get-SwiftTargetArchitecture)
Invoke-Swift test --skip-build @options
