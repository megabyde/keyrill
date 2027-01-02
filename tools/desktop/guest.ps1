param([guid]$Token, [uint16]$Seed, [switch]$Hosted)
$ErrorActionPreference = 'Stop'
if ($Hosted) {
    if ($env:RUNNER_KIND -ne 'github-hosted' -or $env:GITHUB_ACTIONS -ne 'true' -or
        $env:GITHUB_REPOSITORY -ne 'megabyde/keyrill' -or $env:GITHUB_REF -ne 'refs/pull/53/merge' -or
        $PSScriptRoot -ne "$env:GITHUB_WORKSPACE\target\desktop" -or
        ![Environment]::UserInteractive -or (Get-Process -Id $PID).SessionId -eq 0) {
        throw 'Requires an interactive GitHub-hosted Windows desktop for PR 53'
    }
} elseif ($Token -eq [guid]::Empty -or $PSScriptRoot -ne "C:\Keyrill-$Token" -or
    (Get-CimInstance Win32_ComputerSystem).Model -ne 'Virtual Machine' -or
    (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Virtual Machine\Guest\Parameters').VirtualMachineName -ne "Keyrill-$Token" -or
    !(Get-Process explorer | Where-Object SessionId -eq (Get-Process -Id $PID).SessionId)) {
    throw 'Requires the disposable interactive Hyper-V guest'
}
Set-Location $PSScriptRoot
function Stage($name) {
    $script:stage = $name
    Write-Host "Desktop stage $name"
    [IO.File]::WriteAllText("$PSScriptRoot\stage.txt", $name)
}
function Wait-Until([scriptblock]$condition) {
    for ($i = 0; $i -lt 40; $i++) {
        if (& $condition) { return }
        Start-Sleep -Milliseconds 200
    }
    throw "Timeout at $script:stage"
}
function Register-Step($action) {
    Stage $action
    & .\candidate\x64\KeyrillRegister.exe $action
    if ($LASTEXITCODE -ne 0) { throw "Registrar failed at $action" }
}
function Open-Window($file) {
    $p = Start-Process (Resolve-Path $file).Path -PassThru
    Wait-Until { $p.Refresh(); $p.MainWindowHandle -ne 0 }
    [void][Keyboard]::SetForegroundWindow($p.MainWindowHandle)
    return $p
}
function Control($id) {
    $condition = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty, [string]$id)
    return $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
}
function Inspect($case) {
    if ($notepad) {
        $null = & .\KeyrillHostInspect.exe public-case $editor.Id $case
    } else {
        $null = & .\KeyrillProofInspect.exe $editor.Id $case
    }
    return $LASTEXITCODE -eq 0
}
function Assert-Document($case) {
    Stage $case
    Wait-Until { [Keyboard]::Focused($editor) -and (Inspect $case) }
    Start-Sleep -Milliseconds 150
    if (![Keyboard]::Focused($editor) -or !(Inspect $case)) { throw 'Unstable result' }
}
Stage 'initialize'
Add-Type -Path .\Keyboard.cs
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
Register-Step status
Register-Step check
Register-Step enable
Stage 'preferences'
$settings = Open-Window .\candidate\x64\KeyrillSettings.exe
$window = [System.Windows.Automation.AutomationElement]::FromHandle($settings.MainWindowHandle)
Wait-Until { (Control 116).Current.IsEnabled }
foreach ($id in 101,102) {
    $box = (Control $id).GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern)
    $expected = if ($id -eq 101) { 'On' } else { 'Off' }
    if ($box.Current.ToggleState.ToString() -ne $expected) { $box.Toggle() }
    if ($box.Current.ToggleState.ToString() -ne $expected) { throw 'Preference mismatch' }
}
(Control 116).GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
Wait-Until { (Control 119).Current.Name -like 'Saved.*' }
if (!$settings.CloseMainWindow() -or !$settings.WaitForExit(5000)) { throw 'Settings still open' }

$notepad = $false
Stage 'editor'
$editor = Open-Window .\KeyrillProofEditor.exe
Wait-Until { [Keyboard]::Focused($editor) }
Stage 'english'
for ($attempt = 0; $attempt -lt 12; $attempt++) {
    $status = & .\KeyrillProofInspect.exe $editor.Id service
    if ($LASTEXITCODE -eq 0 -and ($status -join " ") -match 'state=Available;' -and
        $status -match '; mode=1;' -and $status -match '; active=1; stopped=0;') { break }
    if ($attempt -eq 11) { throw "No English profile" }
    [Keyboard]::NextProfile($editor)
    Start-Sleep -Milliseconds 1200
    Wait-Until { [Keyboard]::Focused($editor) }
}
Stage 'ready'
Wait-Until { Inspect 'model-ready' }
Assert-Document empty
Stage 'typing'
[Keyboard]::Correct($editor, $Seed)
Assert-Document model
Stage 'reversing'
[Keyboard]::Reverse($editor)
Assert-Document model-reversed
Start-Sleep -Seconds 2
Assert-Document model-reversed

# Use a fresh packaged Notepad process, never a restored user document.
Write-Host 'Passed model correction and reversal in RichEdit'
Stage 'notepad'
$package = Get-AppxPackage -Name Microsoft.WindowsNotepad
if ($package.Architecture -ne 'X64' -or
    $package.Version -notin '11.2607.14.0','11.2609.11.0') {
    if ($Hosted) {
        Write-Host '::warning::Notepad not tested. Supported Windows 11 package absent.'
        'Notepad **not tested**. No supported package on this runner.' >> $env:GITHUB_STEP_SUMMARY
        return
    }
    throw 'Unsupported Notepad package'
}
if (Get-Process Notepad -ErrorAction SilentlyContinue) { throw 'Expected clean desktop' }
Start-Process notepad.exe
Wait-Until { @(Get-Process Notepad -ErrorAction SilentlyContinue).Count -eq 1 }
$editor = Get-Process Notepad
$notepad = $true
Wait-Until { [Keyboard]::Focused($editor) }
$identity = @(& .\KeyrillHostInspect.exe host $editor.Id)
if ($LASTEXITCODE -ne 0 -or $identity[0] -notmatch ' kind=2 version=11\.260(7\.14|9\.11)\.0 ') {
    throw 'Unrecognized Notepad process'
}
Assert-Document empty
Stage 'notepad-typing'
[Keyboard]::Correct($editor, $Seed)
Assert-Document model-en
Stage 'notepad-reversing'
[Keyboard]::Reverse($editor)
Assert-Document model-en-literal
Stage 'passed'
