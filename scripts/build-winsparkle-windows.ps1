# Builds WinSparkle.dll, Noodle for Windows' updater, from its source at the commit pinned here, and copies it and its
# licence beside the app. Its submodules (wxWidgets, expat, ed25519 and the rest) come at the commits that commit names,
# so everything compiled into the DLL is fixed by one hash. Never use WinSparkle's prebuilt release: 0.9.4 bundles
# OpenSSL 1.0.2 and expat 2.8.1, which the pinned commit no longer has. Raise the pin in a change of its own, after
# reading upstream's diff, above all src/updatedownloader.cpp, src/signatureverifier.cpp, src/appcast.cpp and src/ui.cpp.
#
# Nothing else is downloaded. WinSparkle's projects ask NuGet for five packages; instead:
# - the WebView2 SDK its release-notes view compiles against is the one generate-bindings.ps1 already fetched for the
#   Windows App SDK, so run that first;
# - SourceLink only adds source links to the debug symbols, which are not shipped, so it is left out;
# - Gettext.Tools would compile WinSparkle's translations; Noodle is in English and sets WinSparkle's language to English,
#   so the catalogues stay empty.
param([Parameter(Mandatory)] [string] $Destination, [Parameter(Mandatory)] [ValidateSet('arm64', 'x86_64')] [string] $Architecture)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$Commit = 'cdec04dea81d8595a19c441de41826ffdb4618ad'
$root = Split-Path -Parent $PSScriptRoot
$source = "$root/.build/winsparkle"
$platform = @{ arm64 = 'ARM64'; x86_64 = 'x64' }[$Architecture]

function Invoke-Git {
    $ErrorActionPreference = 'Continue'
    & git -C $source @args 2>&1 | ForEach-Object { "$_" }
    if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' ') failed." }
}
function Get-Head {
    $ErrorActionPreference = 'Continue'
    & git -C $source rev-parse -q --verify HEAD 2>$null
}

if (-not (Test-Path "$source/.git")) {
    New-Item -ItemType Directory -Force $source | Out-Null
    & git init -q $source
    Invoke-Git remote add origin https://github.com/vslavik/winsparkle.git
}
if ((Get-Head) -ne $Commit) {
    Invoke-Git fetch -q --depth 1 origin $Commit
    Invoke-Git checkout -q --force --detach $Commit
}
Invoke-Git submodule update -q --init --recursive --depth 1
if ((Get-Head) -ne $Commit) { throw "WinSparkle is not at $Commit." }
if (Invoke-Git status --porcelain --ignore-submodules=none --untracked-files=no) { throw 'The WinSparkle checkout has changes.' }

# Where WinSparkle's projects look for their NuGet packages, each path they require.
$webView2 = Get-ChildItem "$root/Windows/Bindings/Packages" -Directory -Filter 'Microsoft.Web.WebView2.*' -ErrorAction SilentlyContinue |
    Select-Object -First 1
if (-not $webView2) { throw 'The WebView2 SDK was not found: run Windows/generate-bindings.ps1 first.' }
$required = Select-String -Path "$source/WinSparkle.vcxproj", "$source/3rdparty/wx.vcxproj" -Pattern "Exists\('(?:\.\.\\)?packages\\([^\\']+)\\([^']+)'\)" -AllMatches |
    ForEach-Object { $_.Matches } | ForEach-Object { @{ Package = $_.Groups[1].Value; File = $_.Groups[2].Value } }
foreach ($item in $required) {
    $folder = "$source/packages/$($item.Package)"
    if ($item.Package -like 'Microsoft.Web.WebView2.*') {
        if (-not (Test-Path $folder)) { Copy-Item -Recurse $webView2.FullName $folder }
    } elseif (-not (Test-Path "$folder/$($item.File)")) {
        New-Item -ItemType Directory -Force (Split-Path "$folder/$($item.File)") | Out-Null
        Set-Content "$folder/$($item.File)" '<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003" />'
    }
}
# Newer than their sources, so the build takes them as compiled and does not ask for msgfmt.
foreach ($po in Get-ChildItem "$source/translations" -Filter *.po) {
    $mo = [IO.Path]::ChangeExtension($po.FullName, '.mo')
    if (-not (Test-Path $mo)) { [IO.File]::WriteAllBytes($mo, [byte[]]@()) }
}

$msbuild = & "${env:ProgramFiles(x86)}/Microsoft Visual Studio/Installer/vswhere.exe" -latest -products * -requires Microsoft.Component.MSBuild `
    -find 'MSBuild/**/Bin/MSBuild.exe' | Select-Object -First 1
if (-not $msbuild) { throw 'MSBuild was not found; WinSparkle builds with Visual Studio.' }
$ErrorActionPreference = 'Continue'
& $msbuild "$source/WinSparkle.sln" -m -nologo -v:minimal -t:WinSparkle -p:Configuration=Release -p:Platform=$platform 2>&1 | ForEach-Object { "$_" }
$built = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
if ($built -ne 0) { throw 'WinSparkle did not build.' }

$dll = "$source/$platform/Release/WinSparkle.dll"
# The machine field of the PE header, so an x64 DLL never ships beside an arm64 app.
$bytes = [IO.File]::ReadAllBytes($dll)
$machine = [BitConverter]::ToUInt16($bytes, [BitConverter]::ToInt32($bytes, 0x3C) + 4)
if ($machine -ne @{ arm64 = 0xAA64; x86_64 = 0x8664 }[$Architecture]) { throw "WinSparkle.dll was built for machine 0x$('{0:X}' -f $machine)." }
Copy-Item $dll $Destination
Copy-Item "$source/COPYING" "$Destination/WinSparkle-LICENSE.txt"
Write-Output "WinSparkle $Commit for $Architecture, SHA-256 $((Get-FileHash $dll).Hash.ToLowerInvariant())"
