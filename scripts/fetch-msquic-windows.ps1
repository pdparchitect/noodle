# Builds the private MsQuic/OpenSSL dependency used on both Windows and Linux, then copies it beside
# the executable. The shared CMake script owns the versions, checksums and transport patch.
param([Parameter(Mandatory)] [string] $Destination, [string] $Architecture)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/windows-common.ps1"
if (-not $Architecture) { $Architecture = Get-MachineArchitecture }
if ($Architecture -notin 'arm64', 'x86_64') { throw "Unsupported processor: $Architecture" }

# OpenSSL's build invokes nmake and the target's C compiler from custom build commands.
$vswhere = "${env:ProgramFiles(x86)}/Microsoft Visual Studio/Installer/vswhere.exe"
Invoke-WindowsCppBuild -Architecture $Architecture -Action {
    foreach ($folder in @('C:/Strawberry/perl/bin', 'C:/Program Files/NASM')) {
        if (Test-Path $folder) { $env:PATH = "$folder;$env:PATH" }
    }
    # GitHub's Windows runners have Perl; a developer's PC may not.
    if (-not (Get-Command perl -ErrorAction SilentlyContinue)) {
        throw 'Building OpenSSL for Noodle QUIC needs Perl. Install it with: winget install StrawberryPerl.StrawberryPerl'
    }
    # Strawberry Perl's MinGW tools, which give OpenSSL its NASM, include a CMake whose downloads cannot verify HTTPS
    # certificates: another CMake runs the build, one on PATH or else Visual Studio's own.
    $cmake = (Get-Command cmake -All -ErrorAction SilentlyContinue | Where-Object { $_.Source -notlike 'C:\Strawberry\*' } |
        Select-Object -First 1).Source
    if (-not $cmake) {
        $cmake = & $vswhere -latest -products * -find 'Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe' | Select-Object -First 1
    }
    if (-not $cmake) { throw 'Building Noodle QUIC needs CMake. Install it with: winget install Kitware.CMake' }
    & $cmake "-DDESTINATION=$Destination" "-DARCH=$Architecture" -P "$PSScriptRoot/build-msquic.cmake"
    if ($LASTEXITCODE -ne 0) { throw 'Building Noodle QUIC failed.' }
}
