# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

# Run from an interactive Windows desktop with Noodle closed. Point at a staged build with its
# messenger and DLLs. A UI Automation Select() would bypass the WinUI drag gesture we need to test.
param([Parameter(Mandatory)][string]$Program)
$ErrorActionPreference = 'Stop'
$Program = (Resolve-Path $Program).Path
if (Get-Process NoodleWindows -ErrorAction SilentlyContinue) { throw 'Close Noodle before testing.' }
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class PinClick {
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
}
'@

function New-TestChat($name) {
    $bot = [guid]::NewGuid().ToString()
    $chat = [guid]::NewGuid().ToString()
    $day = '2026-01-01T12:00:00Z'
    $package = "$root\Agents\$bot"
    $thread = "$root\Conversations\$chat"
    $null = New-Item -Type Directory -Path "$package\workspace","$package\runtime",$thread -Force
    '{"version":1}' | Set-Content "$package\.noodle-storage.json" -Encoding ASCII
    @{id=$bot; displayName=$name; createdAt=$day; updatedAt=$day; backstory=''; publicDescription='Test'
      harnessIdentifier='codex'; accentSeed=1; avatarColorIndex=2; avatarSymbolName='book.fill'} |
        ConvertTo-Json | Set-Content "$package\agent.json" -Encoding ASCII
    @{id=$chat; kind='direct'; participantIDs=@($bot); displayName=$name; createdAt=$day; updatedAt=$day} |
        ConvertTo-Json | Set-Content "$thread\conversation.json" -Encoding ASCII
}

function Wait-Until($description, [scriptblock]$check) {
    $until = [DateTime]::UtcNow.AddSeconds(15)
    do {
        if ($app.HasExited) { throw 'Noodle exited' }
        try { $result = & $check; if ($result) { return $result } }
        catch [Windows.Automation.ElementNotAvailableException] {}
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $until)
    throw "Timed out waiting for $description"
}

function Find-Control($property, $value) {
    $condition = [Windows.Automation.PropertyCondition]::new($property, $value)
    $window.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
}

function Get-Row($name) {
    $condition = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
    foreach ($item in $window.FindAll([Windows.Automation.TreeScope]::Descendants, $condition)) {
        if (($item.Current.Name -split ',')[0] -eq $name) { return $item }
    }
}

function Assert-Foreground {
    if ([PinClick]::GetForegroundWindow() -ne $app.MainWindowHandle) { throw 'Noodle lost focus' }
}

function Click-Row($name, [switch]$Right) {
    $row = Wait-Until $name { Get-Row $name }
    $title = $row.FindFirst([Windows.Automation.TreeScope]::Descendants,
        [Windows.Automation.PropertyCondition]::new($byID, 'Title'))
    $rect = $title.Current.BoundingRectangle
    if (!$title -or $rect.IsEmpty -or $title.Current.Name -ne $name) { throw "Missing $name label" }
    Assert-Foreground
    $null = [PinClick]::SetCursorPos($rect.X + $rect.Width/2, $rect.Y + $rect.Height/2)
    Start-Sleep -Milliseconds 120
    Assert-Foreground
    $down = if ($Right) { 8 } else { 2 }
    [PinClick]::mouse_event($down, 0, 0, 0, [UIntPtr]::Zero)
    [PinClick]::mouse_event(2*$down, 0, 0, 0, [UIntPtr]::Zero)
}

function Assert-Chat($name, $draft) {
    $null = Wait-Until "$name selected with its own title, composer and draft" {
        $row = Get-Row $name
        $title = Find-Control $byID 'TitleButton'
        $editor = Find-Control $byID 'Composer'
        $row -and $row.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected -and
            $title.Current.Name -eq $name -and $editor.Current.Name -eq "Message $name" -and
            $editor.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -ceq $draft
    }
    Write-Output "Selected $name, title and composer agree, draft [$draft]"
}

function Set-Draft($text) {
    $editor = Find-Control $byID 'Composer'
    $editor.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($text)
}

function Set-AdaPin($action) {
    Click-Row Ada -Right
    $button = Wait-Until $action { Find-Control $byName $action }
    $button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    $null = Wait-Until "$action finished" { [bool](Find-Control $byName 'Pinned') -eq ($action -eq 'Pin') }
}

$byID = [Windows.Automation.AutomationElement]::AutomationIdProperty
$byName = [Windows.Automation.AutomationElement]::NameProperty
$folder = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$root = "$folder\workspace"
$dpi = [PinClick]::SetThreadDpiAwarenessContext([IntPtr](-4))
$app = $null
try {
    New-TestChat Ada
    New-TestChat Bob
    $start = [Diagnostics.ProcessStartInfo]::new($Program)
    $start.WorkingDirectory = Split-Path $Program
    $start.UseShellExecute = $false
    $envs = $start.EnvironmentVariables
    $envs.Remove('NOODLE_DATA')
    $envs['NOODLE_LOCAL_DATA'] = $root
    $envs['USERPROFILE'] = $envs['HOME'] = "$folder\profile"
    $envs['APPDATA'] = "$folder\profile\AppData\Roaming"
    $envs['LOCALAPPDATA'] = "$folder\profile\AppData\Local"
    $envs['TEMP'] = $envs['TMP'] = "$folder\temp"
    $envs['PATH'] = "$env:SystemRoot\System32;$env:SystemRoot"
    $null = New-Item -Type Directory -Path $envs['APPDATA'],$envs['LOCALAPPDATA'],$envs['TEMP'] -Force
    $app = [Diagnostics.Process]::Start($start)
    $null = Wait-Until 'Noodle window' { $app.Refresh(); $app.MainWindowHandle -ne 0 }
    $null = [PinClick]::SetForegroundWindow($app.MainWindowHandle)
    $window = [Windows.Automation.AutomationElement]::FromHandle($app.MainWindowHandle)
    Click-Row Ada
    Assert-Chat Ada ''
    Set-Draft 'for Ada'
    Set-AdaPin Pin
    Click-Row Bob
    Assert-Chat Bob ''
    Set-Draft 'for Bob'
    Click-Row Ada
    Assert-Chat Ada 'for Ada'
    Click-Row Bob
    Assert-Chat Bob 'for Bob'
    (Get-Row Ada).SetFocus()
    Assert-Foreground
    [Windows.Forms.SendKeys]::SendWait('{ENTER}')
    Assert-Chat Ada 'for Ada'
    Set-AdaPin Unpin
    Click-Row Bob
    Assert-Chat Bob 'for Bob'
    Click-Row Ada
    Assert-Chat Ada 'for Ada'
} finally {
    if ($app -and !$app.HasExited) { $app.Kill(); $app.WaitForExit() }
    $null = [PinClick]::SetThreadDpiAwarenessContext($dpi)
    if (Test-Path $folder) { Remove-Item -LiteralPath $folder -Recurse -Force }
}
