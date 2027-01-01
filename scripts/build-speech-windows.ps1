# whisper.cpp v1.9.6. Only the CPU engine ships with the app. The model is optional.
param([Parameter(Mandatory)][string]$Destination, [Parameter(Mandatory)][ValidateSet('arm64','x86_64')][string]$Architecture)
$ErrorActionPreference = 'Stop'
$revision = '96ec4d9823e9d0211944172da35f9f29134af990'
$hash = '4d46e659151f31535b3947e322a58b0c604d3cbe93dfb284294e989a19d25ad7'
$root = Split-Path -Parent $PSScriptRoot
$cache = "$root/.build/speech"
$archive = "$cache/$revision.tar.gz"
$source = "$cache/whisper.cpp-$revision"
$build = "$cache/$Architecture-$revision"
New-Item -ItemType Directory -Force $cache | Out-Null
if (!(Test-Path $archive)) {
    & curl.exe --fail --location --retry 3 --output $archive "https://codeload.github.com/ggml-org/whisper.cpp/tar.gz/$revision"
    if ($LASTEXITCODE) { throw 'Could not download whisper.cpp.' }
}
if ((Get-FileHash $archive).Hash -ne $hash) { throw 'Unexpected whisper.cpp source checksum.' }
if (!(Test-Path "$source/.extracted")) {
    & tar.exe -xf $archive -C $cache
    if ($LASTEXITCODE) { throw 'Could not extract whisper.cpp.' }
    Set-Content "$source/.extracted" $revision
}
$vswhere = "${env:ProgramFiles(x86)}/Microsoft Visual Studio/Installer/vswhere.exe"
$tools = & $vswhere -latest -products * -find 'Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe' | Select-Object -First 1
$vcvars = & $vswhere -latest -products * -find 'VC/Auxiliary/Build/vcvarsall.bat' | Select-Object -First 1
# Pair x64 MSVC headers with their own compiler. ARM uses Swift's native clang-cl.
$compiler = if ($Architecture -eq 'arm64') { (Get-Command clang-cl.exe).Source } else { 'cl.exe' }
$target = if ($Architecture -eq 'arm64') { 'arm64' } else { 'x64' }
if (!$tools -or !$vcvars) { throw 'Install Visual Studio C++ and CMake tools.' }
$ninja = Join-Path (Split-Path -Parent $tools) '../../Ninja/ninja.exe'
$environment = & $env:COMSPEC /d /c "call `"$vcvars`" $target >nul && set"
if ($LASTEXITCODE) { throw 'Could not prepare the Windows C++ environment.' }
$old = @{}
try {
    foreach ($line in $environment) {
        if ($line -match '^([^=]+)=(.*)$') {
            $old[$Matches[1]] = [Environment]::GetEnvironmentVariable($Matches[1])
            [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process')
        }
    }
    $variants = @('')
    if ($Architecture -eq 'x86_64') { $variants += 'AVX2' }
    foreach ($suffix in $variants) {
        $optimized = if ($suffix) { 'ON' } else { 'OFF' }
        & $tools -S "$root/Windows/Speech" -B "$build$suffix" "-DSPEECH_AVX2=$optimized" -G Ninja "-DCMAKE_MAKE_PROGRAM=$ninja" "-DWHISPER_SOURCE=$source" `
            "-DCMAKE_C_COMPILER=$compiler" "-DCMAKE_CXX_COMPILER=$compiler" -DCMAKE_BUILD_TYPE=Release
        if ($LASTEXITCODE) { throw 'Could not configure NoodleSpeech.' }
        & $tools --build "$build$suffix" --target NoodleSpeech --parallel 4
        if ($LASTEXITCODE) { throw 'Could not build NoodleSpeech.' }
        Copy-Item "$build$suffix/NoodleSpeech$suffix.dll" $Destination -Force
    }
} finally {
    foreach ($key in $old.Keys) { [Environment]::SetEnvironmentVariable($key, $old[$key], 'Process') }
}
Copy-Item "$source/LICENSE" "$Destination/whisper-LICENSE.txt" -Force
