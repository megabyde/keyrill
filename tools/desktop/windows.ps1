# Run only on a dedicated Hyper-V test host with a trusted offline base disk.
$ErrorActionPreference = 'Stop'
Set-Location "$PSScriptRoot\..\.."
if (!$env:KEYRILL_VHDX -or !$env:KEYRILL_GUEST_CREDENTIAL) {
    throw 'Set KEYRILL_VHDX and KEYRILL_GUEST_CREDENTIAL. See docs/testing.md.'
}
$base = (Resolve-Path -LiteralPath $env:KEYRILL_VHDX).Path
$credential = Import-Clixml -LiteralPath $env:KEYRILL_GUEST_CREDENTIAL
if ($credential -isnot [pscredential] -or (Get-VHD -Path $base).Attached) {
    throw 'Expected a test credential and an offline Windows base disk'
}
cargo xtask windows check
if ($LASTEXITCODE -ne 0) { throw 'Windows build or controlled tests failed' }
$bin = 'target\windows-rust-check'
$files = @('KeyrillRegister.exe','KeyrillTsf.dll','KeyrillSettings.exe',
           'KeyrillProofEditor.exe','KeyrillProofInspect.exe') | ForEach-Object {
    (Get-Item "$bin\$_").FullName
}
$files += @("$PSScriptRoot\guest.ps1","$PSScriptRoot\Keyboard.cs")
$token = [guid]::NewGuid().ToString()
$name = "Keyrill-$token"
$folder = "C:\$name"
$disk = Join-Path (Get-VMHost).VirtualHardDiskPath "$name.vhdx"
$hash = (Get-FileHash "$bin\KeyrillTsf.dll").Hash
Write-Host "Generated input, x64 DLL $hash"
$vm = $session = $null
$stage = 'boot'
try {
    $null = New-VHD -Path $disk -ParentPath $base -Differencing
    $vm = New-VM -Name $name -Generation 2 -MemoryStartupBytes 4GB -VHDPath $disk
    $vm | Set-VM -ProcessorCount 2 -AutomaticCheckpointsEnabled $false -AutomaticStartAction Nothing
    $vm | Get-VMNetworkAdapter | Remove-VMNetworkAdapter
    $vm | Start-VM
    $deadline = [datetime]::UtcNow.AddMinutes(4)
    while ([datetime]::UtcNow -lt $deadline) {
        try {
            if (!$session) {
                $session = New-PSSession -VMId $vm.Id -Credential $credential
            }
            if (Invoke-Command -Session $session -ScriptBlock {
                [bool](Get-Process explorer -ErrorAction SilentlyContinue)
            }) { break }
        } catch {
            if ($session) { Remove-PSSession $session; $session = $null }
        }
        Start-Sleep -Seconds 3
    }
    if (!$session -or [datetime]::UtcNow -ge $deadline) { throw 'Guest auto-login timed out' }
    $stage = 'copy'
    Invoke-Command -Session $session -ScriptBlock {
        $null = New-Item -Type Directory -Path $using:folder -ErrorAction Stop
    }
    Copy-Item -Path $files -Destination $folder -ToSession $session
    $stage = 'logon'
    Invoke-Command -Session $session -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        Set-Location $using:folder
        if ((Get-FileHash .\KeyrillTsf.dll).Hash -ne $using:hash) { throw 'DLL mismatch' }
        # PowerShell Direct runs outside the desktop. Use the existing interactive token.
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument (
            "-NoProfile -NonInteractive -WindowStyle Hidden -File $using:folder\guest.ps1 $using:token")
        $null = Register-ScheduledTask -TaskName $using:name -Action $action -Principal $principal
        Start-ScheduledTask -TaskName $using:name
    }
    $deadline = [datetime]::UtcNow.AddMinutes(2)
    while ([datetime]::UtcNow -lt $deadline) {
        $next = Invoke-Command -Session $session -ScriptBlock {
            Get-Content "$using:folder\stage.txt" -ErrorAction SilentlyContinue -First 1
        }
        if ($next -cmatch '^[a-z-]{1,24}$' -and $next -ne $stage) {
            $stage = $next
            Write-Host "Windows desktop step $stage"
        }
        if ($stage -eq 'passed') { break }
        Start-Sleep -Seconds 1
    }
    if ($stage -ne 'passed') { throw "Desktop check failed or timed out at $stage" }
} finally {
    if ($session) { Remove-PSSession $session }
    if ($vm) {
        if ((Get-VM -Id $vm.Id).State -ne 'Off') { Stop-VM -VM $vm -TurnOff -Force }
        Remove-VM -VM $vm -Force
    }
    if (Test-Path -LiteralPath $disk) { Remove-Item -LiteralPath $disk }
}
