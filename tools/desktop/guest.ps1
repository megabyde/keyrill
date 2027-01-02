param([guid]$Token)
$ErrorActionPreference = 'Stop'
if ($Token -eq [guid]::Empty -or $PSScriptRoot -ne "C:\Keyrill-$Token" -or
    (Get-CimInstance Win32_ComputerSystem).Model -ne 'Virtual Machine' -or
    (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Virtual Machine\Guest\Parameters').VirtualMachineName -ne "Keyrill-$Token" -or
    !(Get-Process explorer | Where-Object SessionId -eq (Get-Process -Id $PID).SessionId)) {
    throw 'Requires the disposable interactive Hyper-V guest'
}
Set-Location $PSScriptRoot
function Stage($name) {
    $script:stage = $name
    Set-Content -Path stage.txt -Value $name -Encoding ASCII
}
function Wait-Until([scriptblock]$condition) {
    for ($i = 0; $i -lt 40; $i++) {
        if (& $condition) { return }
        Start-Sleep -Milliseconds 200
    }
    throw "Timeout at $script:stage"
}
function Register-Step($action, [string[]]$extra = @()) {
    Stage $action
    & .\KeyrillRegister.exe $action @extra
    if ($LASTEXITCODE -ne 0) { throw "Registrar failed at $action" }
}
function Open-Window($file) {
    $p = Start-Process $file -PassThru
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
    $null = & .\KeyrillProofInspect.exe $editor.Id $case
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
Register-Step register @("$PSScriptRoot\KeyrillTsf.dll")
Register-Step check
Register-Step enable
Stage 'preferences'
$settings = Open-Window .\KeyrillSettings.exe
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

Stage 'editor'
$editor = Open-Window .\KeyrillProofEditor.exe
Wait-Until { [Keyboard]::Focused($editor) }
Stage 'english'
for ($attempt = 0; $attempt -lt 12; $attempt++) {
    $status = & .\KeyrillProofInspect.exe $editor.Id service
    if ($LASTEXITCODE -eq 0 -and $status -match 'state=Available;' -and
        $status -match '; mode=1;' -and $status -match '; active=1; stopped=0;') { break }
    [Keyboard]::NextProfile($editor)
    Start-Sleep -Milliseconds 1200
    Wait-Until { [Keyboard]::Focused($editor) }
}
if ($attempt -eq 12) { throw 'No English profile' }
Stage 'ready'
Wait-Until { Inspect 'model-ready' }
Assert-Document empty
Stage 'typing'
[Keyboard]::Correct($editor)
Assert-Document model
Stage 'reversing'
[Keyboard]::Reverse($editor)
Assert-Document model-reversed
Start-Sleep -Seconds 2
Assert-Document model-reversed
Stage 'passed'
