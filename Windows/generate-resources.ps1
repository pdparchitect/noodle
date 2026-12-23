# Builds the app's Windows resources into Bindings\Noodle.res, which Package.swift links into the app when it is
# there: its icon, from the Mac app's icon (Support\Assets.xcassets, from Git LFS), its version and name, which
# Windows shows for its window, taskbar button and notifications, and its manifest. generate-bindings.ps1 runs it.
$ErrorActionPreference = "Stop"
$Root = Split-Path $PSScriptRoot
$Bindings = Join-Path $PSScriptRoot "Bindings"
New-Item -ItemType Directory -Force $Bindings | Out-Null

# An icon file of PNG images, which Windows reads at every size since Vista.
$Icons = Join-Path $Root "Support\Assets.xcassets\AppIcon.appiconset"
$Sizes = @(@(16, "icon_16x16.png"), @(32, "icon_32x32.png"), @(64, "icon_32x32@2x.png"), @(128, "icon_128x128.png"),
           @(256, "icon_256x256.png"))
$Images = @(); foreach ($size in $Sizes) {
    $bytes = [IO.File]::ReadAllBytes((Join-Path $Icons $size[1]))
    if ($bytes.Length -lt 8 -or $bytes[1] -ne 0x50) { throw "$($size[1]) is not a PNG: run git lfs pull" }
    $Images += , @($size[0], $bytes)
}
$Stream = New-Object IO.MemoryStream; $Writer = New-Object IO.BinaryWriter $Stream
$Writer.Write([UInt16]0); $Writer.Write([UInt16]1); $Writer.Write([UInt16]$Images.Count)
$Offset = 6 + 16 * $Images.Count
foreach ($image in $Images) {
    $side = if ($image[0] -ge 256) { 0 } else { $image[0] }
    $Writer.Write([Byte]$side); $Writer.Write([Byte]$side); $Writer.Write([Byte]0); $Writer.Write([Byte]0)
    $Writer.Write([UInt16]1); $Writer.Write([UInt16]32); $Writer.Write([UInt32]$image[1].Length); $Writer.Write([UInt32]$Offset)
    $Offset += $image[1].Length
}
foreach ($image in $Images) { $Writer.Write([Byte[]]$image[1]) }
[IO.File]::WriteAllBytes((Join-Path $Bindings "Noodle.ico"), $Stream.ToArray())

# The version is Noodle's own.
$Version = (Get-Content (Join-Path $Root "VERSION") -Raw).Trim()
$Parts = ($Version.Split(".") + @("0", "0", "0"))[0..2] -join ","
$Resource = @"
1 ICON "Noodle.ico"
1 VERSIONINFO
FILEVERSION $Parts,0
PRODUCTVERSION $Parts,0
FILEOS 0x40004
FILETYPE 0x1
BEGIN
  BLOCK "StringFileInfo"
  BEGIN
    BLOCK "040904B0"
    BEGIN
      VALUE "FileDescription", "Noodle"
      VALUE "ProductName", "Noodle"
      VALUE "FileVersion", "$Version"
      VALUE "ProductVersion", "$Version"
      VALUE "InternalName", "Noodle"
      VALUE "OriginalFilename", "NoodleWindows.exe"
      VALUE "LegalCopyright", "Copyright 2026 Petko D. Petkov"
    END
  END
  BLOCK "VarFileInfo"
  BEGIN
    VALUE "Translation", 0x409, 1200
  END
END
"@
# The manifest. Without it Windows takes the app as unaware of display scaling: it draws it at 100% and stretches the
# bitmap, so text and icons are blurry on any display scaled above 100%. Per-monitor v2, as Windows App SDK apps
# declare it, lets WinUI draw at each display's own scale.
$ManifestVersion = ($Parts -replace ",", ".") + ".0"
$Manifest = @"
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <assemblyIdentity type="win32" name="Noodle" version="$ManifestVersion" />
  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1">
    <application>
      <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}" />
    </application>
  </compatibility>
  <application xmlns="urn:schemas-microsoft-com:asm.v3">
    <windowsSettings>
      <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true/pm</dpiAware>
      <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>
    </windowsSettings>
  </application>
</assembly>
"@
Set-Content (Join-Path $Bindings "Noodle.manifest") $Manifest -Encoding ascii
# 1 is the process's own manifest; 24 is RT_MANIFEST.
$Resource += "`r`n1 24 `"Noodle.manifest`"`r`n"
Set-Content (Join-Path $Bindings "Noodle.rc") $Resource -Encoding ascii

# The Swift toolchain's llvm-rc, else the Windows SDK's rc.
$Compiler = (Get-Command llvm-rc -ErrorAction SilentlyContinue).Source
if (-not $Compiler) {
    $Compiler = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin" -Recurse -Filter rc.exe -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
}
if (-not $Compiler) { throw "Neither llvm-rc nor the Windows SDK's rc.exe was found" }
Push-Location $Bindings
try {
    & $Compiler /nologo /fo Noodle.res Noodle.rc
    if ($LASTEXITCODE -ne 0) { throw "$Compiler failed with $LASTEXITCODE" }
} finally { Pop-Location }
"Resources built in $(Join-Path $Bindings 'Noodle.res') with $Compiler"
