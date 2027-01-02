param([guid]$Token, [uint16]$Seed, [switch]$Hosted)
$ErrorActionPreference = 'Stop'
if ($Hosted) {
    $internal = $false
    if ($env:GITHUB_EVENT_NAME -eq 'pull_request') {
        $event = Get-Content -LiteralPath $env:GITHUB_EVENT_PATH -Raw | ConvertFrom-Json
        $internal = $event.pull_request.head.repo.full_name -eq 'megabyde/keyrill' -and
            $event.pull_request.base.ref -eq 'main' -and $event.number -gt 0 -and
            $env:GITHUB_REF -eq "refs/pull/$($event.number)/merge"
    }
    $main = $env:GITHUB_EVENT_NAME -in 'push','workflow_dispatch' -and $env:GITHUB_REF -eq 'refs/heads/main'
    if ($env:RUNNER_KIND -ne 'github-hosted' -or $env:GITHUB_ACTIONS -ne 'true' -or
        $env:GITHUB_REPOSITORY -ne 'megabyde/keyrill' -or !($internal -or $main) -or
        $PSScriptRoot -ne "$env:GITHUB_WORKSPACE\target\desktop" -or
        ![Environment]::UserInteractive -or (Get-Process -Id $PID).SessionId -eq 0) {
        throw 'Requires an interactive GitHub-hosted Windows desktop for an internal PR or main'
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
function Wait-Until([scriptblock]$condition, $polls = 40) {
    for ($i = 0; $i -lt $polls; $i++) {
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
function Inspect($case) {
    if ($notepad) {
        $null = & .\KeyrillHostInspect.exe public-case $editor.Id $case
    } else {
        $null = & .\KeyrillProofInspect.exe $editor.Id $case
    }
    return $LASTEXITCODE -eq 0
}
function Assert-Document($case, $field = 101) {
    Stage $case
    Wait-Until { [Keyboard]::Focused($editor, $field) -and (Inspect $case) }
    Start-Sleep -Milliseconds 150
    if (![Keyboard]::Focused($editor, $field) -or !(Inspect $case)) { throw 'Unstable result' }
}
Stage 'initialize'
Add-Type -Path .\Keyboard.cs
Register-Step status
# Machine registration can finish before TSF enumerates the new profiles.
# Poll the read-only check in fresh processes. Never repeat installation or enablement.
Stage 'enumeration'
for ($poll = 0; $poll -lt 30; $poll++) {
    $preflight = Start-Process .\candidate\x64\KeyrillRegister.exe -ArgumentList check -NoNewWindow -Wait -PassThru
    if ($preflight.ExitCode -eq 0) { break }
    Start-Sleep -Seconds 1
}
Register-Step check
Register-Step enable
if ($Hosted) {
    $tip = '0409:{1A746212-84DB-4ACF-88B3-CAAA26352774}{0D52A994-9EB5-44AB-B18F-603DC5F69671}'
    $list = Get-WinUserLanguageList
    $english = $list | Where-Object LanguageTag -eq 'en-US'
    if ($english -and $tip -notin $english.InputMethodTips) {
        $english.InputMethodTips.Add($tip)
        Set-WinUserLanguageList $list -Force
    }
    Set-WinDefaultInputMethodOverride -InputTip $tip
    if (!(Get-Process ctfmon -ErrorAction SilentlyContinue)) {
        Start-Process "$env:windir\System32\ctfmon.exe"
    }
    Start-Sleep -Seconds 3
    Get-WinDefaultInputMethodOverride
    Register-Step check
}
Stage 'preferences'
$settings = Open-Window .\candidate\x64\KeyrillSettings.exe
[Keyboard]::Configure($settings)
if (!$settings.CloseMainWindow() -or !$settings.WaitForExit(5000)) { throw 'Settings still open' }

$notepad = $false
Stage 'editor'
$expectedDll = (Get-FileHash .\candidate\x64\KeyrillTsf.dll).Hash
$dll = Join-Path $PSScriptRoot 'KeyrillTsf.dll'
if ((Get-FileHash -LiteralPath $dll).Hash -ne $expectedDll) {
    throw 'Proof editor requires the adjacent x64 production DLL from this candidate'
}
if ($Hosted) {
    # The runner shell has installer rights. Exercise TSF with the interactive user's
    # limited token, as in the Hyper-V guest. Keep the independent inspector outside it.
    if (Get-Process KeyrillProofEditor -ErrorAction SilentlyContinue) {
        throw 'Unexpected editor left open'
    }
    $name = "Keyrill-$([guid]::NewGuid())"
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    $action = New-ScheduledTaskAction -Execute "$PSScriptRoot\KeyrillProofEditor.exe" -Argument '--select-english'
    $null = Register-ScheduledTask -TaskName $name -Action $action -Principal $principal
    try {
        Start-ScheduledTask -TaskName $name
        Wait-Until {
            $candidate = Get-Process KeyrillProofEditor -ErrorAction SilentlyContinue
            $candidate -and $candidate.MainWindowHandle -ne 0
        } -polls 150
        $editor = Get-Process KeyrillProofEditor
        if ($editor.Path -ne "$PSScriptRoot\KeyrillProofEditor.exe" -or
            $editor.SessionId -ne (Get-Process -Id $PID).SessionId) { throw 'Wrong editor identity' }
    } catch {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false
        throw
    }
    [void][Keyboard]::SetForegroundWindow($editor.MainWindowHandle)
} else {
    $editor = Open-Window .\KeyrillProofEditor.exe
}
Stage 'editor-focus'
Wait-Until { [Keyboard]::Focused($editor) } -polls 150
Stage 'english'
for ($attempt = 0; $attempt -lt 12; $attempt++) {
    if ($editor.HasExited) { throw 'Editor exited during profile activation or readback' }
    if ($Hosted -and $attempt -eq 2 -and (Inspect empty)) {
        # Some providers are loaded lazily. A lone Shift must leave the document empty.
        [Keyboard]::Shift($editor)
    }
    $status = & .\KeyrillProofInspect.exe $editor.Id service
    if ($LASTEXITCODE -eq 0) { Write-Host (($status -split '; ')[0..8] -join '; ') }
    if ($LASTEXITCODE -eq 0 -and ($status -join " ") -match 'state=Available;' -and
        $status -match '; mode=1;' -and $status -match '; active=1; stopped=0;') { break }
    if ($attempt -eq 11) {
        $loaded = @($editor.Modules | Where-Object ModuleName -eq 'KeyrillTsf.dll').Count
        throw "No English provider (loaded DLL count $loaded)"
    }
    if (!$Hosted) { [Keyboard]::NextProfile($editor) }
    Start-Sleep -Milliseconds 1200
    Wait-Until { [Keyboard]::Focused($editor) }
}
Stage 'binding'
$editor.Refresh()
$modules = @($editor.Modules | Where-Object ModuleName -eq 'KeyrillTsf.dll')
if ($modules.Count -ne 1 -or $modules[0].FileName -ne $dll -or
    (Get-FileHash -LiteralPath $modules[0].FileName).Hash -ne $expectedDll) {
    throw 'The proof editor did not load the expected adjacent production DLL'
}
Write-Host "Verified loaded x64 KeyrillTsf.dll path and file SHA-256 $expectedDll"
Stage 'ready'
try { Wait-Until { Inspect 'model-ready' } }
catch {
    & .\KeyrillProofInspect.exe $editor.Id runtime
    throw
}
Assert-Document empty
Stage 'typing'
[Keyboard]::Correct($editor, $Seed)
Assert-Document model
Stage 'reversing'
[Keyboard]::Reverse($editor)
Assert-Document model-reversed
Start-Sleep -Seconds 2
Assert-Document model-reversed

[Keyboard]::Partial($editor)
Assert-Document partial
[Keyboard]::Erase($editor)
Assert-Document model-reversed
[Keyboard]::Burst($editor)
try { Assert-Document continued }
catch {
    foreach ($case in 'literal-burst','switched-burst','boundary-only') {
        if (Inspect $case) { Write-Host "Unexpected burst result: $case" }
    }
    & .\KeyrillProofInspect.exe $editor.Id service
    & .\KeyrillProofInspect.exe $editor.Id routing
    throw
}
[Keyboard]::Reverse($editor)
Assert-Document continued
[Keyboard]::NextField($editor)
Assert-Document field-b 102
[Keyboard]::CorrectSecond($editor)
Assert-Document corrected-b 102
[Keyboard]::PreviousField($editor)
Assert-Document returned-a

# Identical text at Space, different intent. Check both fields throughout.
[Keyboard]::Space($editor)
Assert-Document commands
[Keyboard]::FirstHalf($editor)
[Keyboard]::SecondHalf($editor)
Assert-Document typed
[Keyboard]::Manual($editor)
Assert-Document converted
[Keyboard]::Reverse($editor)
Assert-Document typed
[Keyboard]::Space($editor)
Assert-Document kept

[Keyboard]::Typo($editor)
Assert-Document typo
[Keyboard]::Erase($editor)
Assert-Document shortened
[Keyboard]::LastLetter($editor)
Assert-Document repaired
[Keyboard]::Space($editor)
Assert-Document corrected
[Keyboard]::Escape($editor)
Assert-Document escaped
[Keyboard]::Reverse($editor)
Assert-Document escaped

# The word interrupted by Tab must stay literal. The next whole word must convert.
[Keyboard]::FirstHalf($editor)
Assert-Document split-a
[Keyboard]::NextField($editor)
Assert-Document split-b 102
[Keyboard]::CorrectSecond($editor)
Assert-Document split-corrected-b 102
[Keyboard]::PreviousField($editor)
Assert-Document split-returned
[Keyboard]::SecondHalf($editor)
Assert-Document split-word
[Keyboard]::Space($editor)
Assert-Document split-literal
[Keyboard]::Correct($editor, $Seed)
Assert-Document split-next

if ($Hosted) {
    $plan = @(Get-Content -LiteralPath .\history.tsv -Encoding UTF8)
    if ($plan[0] -notmatch '^(\d{1,5})\t(\d{2})$') { throw 'Missing history header' }
    $historySeed = [uint16]$Matches[1]
    $count = [int]$Matches[2]
    if ($count -lt 52 -or $count -gt 60 -or $plan.Count -ne $count + 1) {
        throw 'Incomplete history'
    }
    Write-Host "history_seed=$historySeed steps=$count"
    $field = 101
    for ($i = 0; $i -lt $count; $i++) {
        $row = $plan[$i + 1] -split "\t"
        if ($row.Count -ne 4 -or $row[0] -notmatch '^[01]$' -or
            $row[1] -cnotmatch '^(@|[cgbjrxheloKZE_<>-]{1,12})$') { throw 'Invalid history' }
        $next = 101 + [int]$row[0]
        $case = "history-$historySeed-$i"
        Write-Host "Starting $case field $next"
        if ($row[1] -eq '@') {
            if ($next -eq $field) { throw 'Missing field change' }
            if ($field -eq 101) { [Keyboard]::NextField($editor) }
            else { [Keyboard]::PreviousField($editor) }
        } else {
            if ($next -ne $field) { throw 'Unexpected field change' }
            [Keyboard]::Generated($editor, $field, $row[1])
        }
        $field = $next
        Assert-Document $case $field
    }
    Write-Host "Passed history_seed=$historySeed steps=$count"
}

# Use a fresh packaged Notepad process, never a restored user document.
Write-Host 'Passed model correction and reversal in RichEdit'
if ($Hosted) { Unregister-ScheduledTask -TaskName $name -Confirm:$false }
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
