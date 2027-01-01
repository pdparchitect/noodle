# Generates the Swift projections of WinUI 3, the Windows App SDK and the Windows SDK that the app uses, into
# Bindings\ (ignored by git: the C headers alone are some 50 MB), puts msquic.dll where the app is built and builds
# the app's icon and version (generate-resources.ps1). Run it once before `swift build`, and again after changing
# $Include or a version below.
#
#   .\generate-bindings.ps1                        # swiftwinrt.exe from nuget.org
#   .\generate-bindings.ps1 -SwiftWinRT <path>     # a newer swiftwinrt.exe, such as one built from swift-winrt's main
#   .\generate-bindings.ps1 -Architecture x86_64   # the Bootstrap DLL for another processor than Swift's default
param([string]$SwiftWinRT = "", [ValidateSet("", "arm64", "x86_64")] [string]$Architecture = "")
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$Bindings = Join-Path $PSScriptRoot "Bindings"
$Packages = Join-Path $Bindings "Packages"
# The parts of Windows App SDK 1.8.260921001 that hold WinUI's metadata, and the Bootstrap DLL.
$Nuget = [ordered]@{
    "TheBrowserCompany.SwiftWinRT" = "0.6.0"
    "Microsoft.WindowsAppSDK.Foundation" = "1.8.260803002"
    "Microsoft.WindowsAppSDK.InteractiveExperiences" = "1.8.260708001"
    "Microsoft.WindowsAppSDK.WinUI" = "1.8.260803003"
    "Microsoft.Web.WebView2" = "1.0.3179.45"
}
$WindowsSDK = "10.0.26100.0"
# The types the app uses; swiftwinrt adds what they need.
$Include = @(
    "Microsoft.UI.Xaml.Application"
    "Microsoft.UI.Xaml.Hosting.WindowsXamlManager"
    "Microsoft.UI.Dispatching.DispatcherQueueController"
    "Microsoft.UI.Xaml.Window"
    "Microsoft.UI.Xaml.Controls.XamlControlsResources"
    "Microsoft.UI.Xaml.XamlTypeInfo.XamlControlsXamlMetaDataProvider"
    "Microsoft.UI.Xaml.Controls.NavigationView"
    "Microsoft.UI.Xaml.Controls.NavigationViewItem"
    "Microsoft.UI.Xaml.Controls.NavigationViewItemHeader"
    "Microsoft.UI.Xaml.Controls.InfoBadge"
    "Microsoft.UI.Xaml.Controls.InfoBar"
    "Microsoft.UI.Xaml.Controls.Grid"
    "Microsoft.UI.Xaml.Controls.StackPanel"
    "Microsoft.UI.Xaml.Controls.TextBlock"
    "Microsoft.UI.Xaml.Controls.TextBox"
    "Microsoft.UI.Xaml.Controls.PasswordBox"
    "Microsoft.UI.Xaml.Documents.Hyperlink"
    "Microsoft.UI.Xaml.Controls.Button"
    "Microsoft.UI.Xaml.Controls.ListView"
    "Microsoft.UI.Xaml.Controls.ProgressBar"
    "Microsoft.UI.Xaml.Controls.FontIcon"
    "Microsoft.UI.Xaml.Controls.PersonPicture"
    "Microsoft.UI.Xaml.Controls.TitleBar"
    "Microsoft.UI.Xaml.Controls.ToolTipService"
    "Microsoft.UI.Xaml.Controls.MenuFlyout"
    "Microsoft.UI.Xaml.Controls.MenuFlyoutItem"
    "Microsoft.UI.Xaml.Controls.MenuFlyoutSeparator"
    "Microsoft.UI.Xaml.Controls.ScrollViewer"
    "Microsoft.UI.Xaml.Media.VisualTreeHelper"
    "Microsoft.Windows.Storage.Pickers.FileOpenPicker"
    "Microsoft.Windows.Storage.Pickers.FileSavePicker"
    "Microsoft.Windows.Storage.Pickers.FolderPicker"
    "Microsoft.UI.Xaml.Controls.ContentDialog"
    "Microsoft.UI.Xaml.Controls.ComboBox"
    "Microsoft.UI.Xaml.Controls.CheckBox"
    "Microsoft.UI.Xaml.Controls.ToggleSwitch"
    "Microsoft.UI.Xaml.Controls.Flyout"
    "Microsoft.UI.Xaml.Controls.AutoSuggestBox"
    "Microsoft.UI.Xaml.Controls.SelectorBar"
    "Microsoft.UI.Xaml.Controls.MenuFlyoutSubItem"
    "Microsoft.UI.Xaml.Controls.RadioMenuFlyoutItem"
    "Microsoft.UI.Xaml.Controls.ToggleMenuFlyoutItem"
    "Microsoft.UI.Xaml.Controls.MenuFlyoutItemBase"
    "Microsoft.UI.Xaml.Controls.TextCommandBarFlyout"
    "Microsoft.UI.Xaml.Controls.AppBarButton"
    "Microsoft.UI.Xaml.Automation.AutomationProperties"
    "Microsoft.UI.Xaml.Automation.Peers.FrameworkElementAutomationPeer"
    "Microsoft.UI.Xaml.Media.MicaBackdrop"
    "Microsoft.UI.Xaml.Markup.XamlReader"
    "Microsoft.UI.Xaml.Controls.GridView"
    "Microsoft.UI.Xaml.Controls.Image"
    "Microsoft.UI.Xaml.Controls.MediaPlayerElement"
    "Windows.Media.Core.MediaSource"
    "Microsoft.UI.Xaml.Media.Imaging.WriteableBitmap"
    "Windows.Storage.StorageFile"
    "Windows.Storage.StorageFolder"
    "Windows.Graphics.Imaging.BitmapDecoder"
    "Windows.Graphics.Imaging.BitmapEncoder"
    "Windows.Graphics.Imaging.BitmapTransform"
    "Windows.Graphics.Imaging.SoftwareBitmap"
)

New-Item -ItemType Directory -Force $Packages | Out-Null
foreach ($id in $Nuget.Keys) {
    $folder = Join-Path $Packages "$id.$($Nuget[$id])"
    if (Test-Path $folder) { continue }
    $name = $id.ToLower(); $version = $Nuget[$id]
    # nuget.org now and then answers a download with an error, which another try gets past.
    for ($try = 1; ; $try++) {
        try {
            Invoke-WebRequest -UseBasicParsing "https://api.nuget.org/v3-flatcontainer/$name/$version/$name.$version.nupkg" -OutFile "$folder.zip"
            break
        } catch {
            if ($try -ge 4) { throw }
            Start-Sleep -Seconds 5
        }
    }
    Expand-Archive "$folder.zip" $folder
    Remove-Item "$folder.zip"
}
if (-not $SwiftWinRT) { $SwiftWinRT = Join-Path $Packages "TheBrowserCompany.SwiftWinRT.$($Nuget['TheBrowserCompany.SwiftWinRT'])\bin\swiftwinrt.exe" }

$Output = Join-Path $Bindings "Generated"
if (Test-Path $Output) { Remove-Item -Recurse -Force $Output }
$Arguments = @("-output $Output", "-input $WindowsSDK")
foreach ($id in $Nuget.Keys) {
    Get-ChildItem (Join-Path $Packages "$id.$($Nuget[$id])") -Filter *.winmd -Recurse | ForEach-Object { $Arguments += "-input $($_.FullName)" }
}
$Arguments += $Include | ForEach-Object { "-include $_" }
$Response = Join-Path $Bindings "swiftwinrt.rsp"
$Arguments | Out-File $Response -Encoding ascii
& $SwiftWinRT "@$Response"
if ($LASTEXITCODE -ne 0) { throw "swiftwinrt failed with $LASTEXITCODE" }
Move-Item (Join-Path $Output "Sources\*") $Output
Remove-Item (Join-Path $Output "Sources")

# An unpackaged app finds the Windows App Runtime through this DLL; the app loads it from beside itself or from here.
# It must match the processor Swift builds for: an x64 PowerShell emulated on Windows on Arm reports AMD64, and
# an arm64 app cannot load an x64 DLL, so it would not start.
if (!$Architecture) { . (Join-Path $PSScriptRoot "..\scripts\windows-common.ps1"); $Architecture = Get-SwiftTargetArchitecture }
$Runtime = @{ arm64 = "arm64"; x86_64 = "x64" }[$Architecture]
Copy-Item (Join-Path $Packages "Microsoft.WindowsAppSDK.Foundation.$($Nuget['Microsoft.WindowsAppSDK.Foundation'])\runtimes\win-$Runtime\native\Microsoft.WindowsAppRuntime.Bootstrap.dll") $Bindings

# The Hub link loads the OpenSSL build of msquic.dll from beside the app, so it goes where swift build puts the app.
. (Join-Path $PSScriptRoot "..\scripts\windows-common.ps1")
foreach ($configuration in "debug", "release") {
    $bin = Invoke-Swift build --package-path $PSScriptRoot -c $configuration @SwiftWindowsFlags --show-bin-path | Select-Object -Last 1
    New-Item -ItemType Directory -Force $bin | Out-Null
    # Give each catalogue image its Windows file extension.
    $icons = New-Item -ItemType Directory -Force (Join-Path $bin 'ToolIcons')
    Get-ChildItem "$PSScriptRoot\..\Support\ToolIcons\*.icon" -File | ForEach-Object {
        $image = $_
        $extension = switch ([IO.File]::ReadAllBytes($image.FullName)[0]) {
            0 { '.ico' }
            137 { '.png' }
            255 { '.jpg' }
            default { throw "Unknown tool icon format: $image" }
        }
        Copy-Item $image.FullName (Join-Path $icons ($image.BaseName + $extension)) -Force
    }
    & (Join-Path $PSScriptRoot "..\scripts\fetch-msquic-windows.ps1") -Destination $bin -Architecture $Architecture
    & (Join-Path $PSScriptRoot "..\scripts\build-speech-windows.ps1") -Destination $bin -Architecture $Architecture
}
& (Join-Path $PSScriptRoot "generate-resources.ps1")
"Bindings generated in $Output"
