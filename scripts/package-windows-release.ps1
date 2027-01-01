# Builds Noodle for Windows on the processor the installed Swift builds for, as dist/windows-VERSION/
# Noodle-windows-ARCH.zip and the same files as the per-user installer Noodle-windows-ARCH.msi: the Windows app, its
# Messenger helper for bots, the bots' faces, msquic.dll for joining remote Hubs, WinSparkle.dll for its updates, the
# Windows App SDK's Bootstrap DLL and the Swift and Visual C++ runtimes they need; and their checksums. The Windows App
# Runtime 1.8 itself is Microsoft's, installed once per PC. The installer is built with the WiX Toolset pinned below, which
# needs the .NET SDK.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/windows-common.ps1"
$root = Split-Path -Parent $PSScriptRoot
$version = (Get-Content -Raw "$root/VERSION").Trim()
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "Invalid VERSION: $version" }
# Development hooks are never built into a release.
if ($env:NOODLE_DEV_HOOKS) { throw 'Unset NOODLE_DEV_HOOKS for a release build.' }
$arch = Get-SwiftTargetArchitecture
# The bots' faces the app ships are in Git LFS, which a checkout may have left as pointers.
& git -C $root lfs pull --include 'Shared/Brand/Sources/NoodleBrand/Faces/*'
if ($LASTEXITCODE -ne 0) { throw "Git LFS could not fetch the bots' faces." }

# The app's projections, icon and version first; then the app and Messenger.
& "$root/Windows/generate-bindings.ps1" -Architecture $arch
$app = @('build', '-c', 'release', '--package-path', "$root/Windows") + $SwiftWindowsFlags
# A stalled SwiftPM planning step must leave time to try again before the 90-minute job limit.
function Invoke-PackageBuild {
    param([int] $Seconds, [string[]] $Arguments)
    $ErrorActionPreference = 'Continue'
    & python "$PSScriptRoot/windows-swift-build.py" $Seconds @Arguments 2>&1 | ForEach-Object { "$_" }
    if ($LASTEXITCODE -ne 0) { throw "Swift package build failed with exit code $LASTEXITCODE." }
}
$limit = if ($arch -eq 'arm64') { 1200 } else { 2100 }
Invoke-PackageBuild $limit ($app + @('--product', 'NoodleWindows'))
Invoke-PackageBuild $limit (@('--stamp') + $app + @('--product', 'NoodleWindowsMessenger'))
# Only the final line is a path. Keep timeout diagnostics visible even if the query throws.
$binPath = $null
Invoke-PackageBuild 120 ($app + '--show-bin-path') | ForEach-Object {
    if ($null -ne $binPath) { Write-Host $binPath }
    $binPath = $_
}
$appBin = $binPath.Trim()
$stage = Join-Path ([IO.Path]::GetTempPath()) "noodle-windows-$([guid]::NewGuid())"
$folder = New-Item -ItemType Directory (Join-Path $stage 'Noodle')
try {
    Copy-Item "$appBin/NoodleWindows.exe", "$appBin/NoodleWindowsMessenger.exe" $folder
    # The Brand package's resources, the bots' faces, which the app finds beside it; without them it stops when it
    # first shows one.
    Copy-Item -Recurse "$appBin/Brand_NoodleBrand.bundle" $folder
    Copy-Item -Recurse "$appBin/AppletProtocol_NoodletWeb.bundle" $folder
    Copy-Item -Recurse "$appBin/ToolIcons" $folder
    $faces = @(Get-ChildItem "$folder/Brand_NoodleBrand.bundle/Faces" -Filter *.jpg)
    $sources = @(Get-ChildItem "$root/Shared/Brand/Sources/NoodleBrand/Faces" -Filter *.jpg)
    # A checkout without Git LFS has pointer files in their place.
    $pictures = @($faces | Where-Object { $bytes = [IO.File]::ReadAllBytes($_.FullName); $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xD8 })
    if ($faces.Count -eq 0 -or $faces.Count -ne $sources.Count -or $pictures.Count -ne $faces.Count) {
        throw "The app's $($sources.Count) faces are not all packed as JPEGs; fetch them from Git LFS."
    }
    foreach ($program in 'NoodleWindows.exe', 'NoodleWindowsMessenger.exe') {
        Copy-WindowsRuntime -Folder $folder -Program $program -Architecture $arch
    }
    # The app finds the Windows App Runtime through it; generate-bindings.ps1 fetched it for this processor.
    Copy-Item "$root/Windows/Bindings/Microsoft.WindowsAppRuntime.Bootstrap.dll" $folder
    & "$PSScriptRoot/fetch-msquic-windows.ps1" -Destination $folder -Architecture $arch
    Copy-Item "$root/Shared/HubLink/Sources/CNoodleQUIC/msquic/LICENSE" "$folder/msquic-LICENSE.txt"
    & "$PSScriptRoot/build-winsparkle-windows.ps1" -Destination $folder -Architecture $arch
    & "$PSScriptRoot/build-speech-windows.ps1" -Destination $folder -Architecture $arch
    # Outside a bot workspace Messenger refuses with exit 2 and its help on standard error, unless the environment
    # names one; either way, printing the help shows it starts with the runtime packed beside it.
    $check = Start-Process "$folder/NoodleWindowsMessenger.exe" -ArgumentList 'messenger', '--help' -Wait -PassThru -NoNewWindow `
        -RedirectStandardOutput "$stage/messenger.out" -RedirectStandardError "$stage/messenger.err"
    $usage = (Get-Content -Raw "$stage/messenger.out") + (Get-Content -Raw "$stage/messenger.err")
    if ($check.ExitCode -notin 0, 2 -or $usage -notmatch '--list-conversations') { throw 'Noodle Messenger did not start.' }
    if ((Get-Item "$folder/NoodleWindows.exe").VersionInfo.ProductVersion -ne $version) { throw 'The app does not carry VERSION.' }
    # Without its manifest Windows stretches the app on scaled displays, and it turns blurry.
    $image = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes("$folder/NoodleWindows.exe"))
    if (-not $image.Contains('<dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>')) {
        throw 'The app does not carry its per-monitor DPI manifest.'
    }

    $out = "$root/dist/windows-$version"
    $archive = "Noodle-windows-$arch.zip"
    New-Item -ItemType Directory -Force $out | Out-Null
    Write-ReleaseZip -Folder $folder -Archive "$out/$archive"
    Write-Output "Packed $out/$archive"

    # The WiX Toolset, at the version and package hash pinned here. Its Open Source Maintenance Fee applies only to
    # projects earning over $10,000 a year, which Noodle does not.
    $wixVersion = '6.0.2'
    $wixPackageSha512 = 'b4536ece74dc7ea01d5c809813456914f650d02607a70feec0875742d34756514673016659317788410bc54d47aeba1b131f1367accc7f2ae81bd07fe43560e6'
    $tools = "$root/.build/wix-$wixVersion"
    if (-not (Test-Path "$tools/wix.exe")) {
        & dotnet tool install --tool-path $tools wix --version $wixVersion
        if ($LASTEXITCODE -ne 0) { throw "The WiX Toolset $wixVersion could not be installed; it needs the .NET SDK." }
    }
    $package = "$tools/.store/wix/$wixVersion/wix/$wixVersion/wix.$wixVersion.nupkg"
    if ((Get-FileHash -Algorithm SHA512 $package).Hash -ne $wixPackageSha512) { throw "The WiX Toolset package is not the one pinned." }
    $installer = "Noodle-windows-$arch.msi"
    & "$tools/wix.exe" build "$root/Windows/Installer/Noodle.wxs" -arch @{ arm64 = 'arm64'; x86_64 = 'x64' }[$arch] `
        -d "Version=$version" -d "SourceDir=$folder" -d "Icon=$root/Windows/Bindings/Noodle.ico" -pdbtype none -o "$out/$installer"
    if ($LASTEXITCODE -ne 0) { throw 'The installer did not build.' }
    Write-Checksum "$out/$installer"
    Write-Output "Packed $out/$installer"
} finally {
    Remove-Item -Recurse -Force $stage
}
