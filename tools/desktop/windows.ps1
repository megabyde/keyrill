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
$seed = [uint16]$env:KEYRILL_TIMING_SEED
Write-Host "Timing seed $seed"
cargo xtask windows check
if ($LASTEXITCODE -ne 0) { throw 'Windows build or controlled tests failed' }
$token = [guid]::NewGuid().ToString()
$candidate = "target/desktop-$token"
cargo xtask windows package-build --arch all
if ($LASTEXITCODE -ne 0) { throw 'Package build failed' }
cargo xtask windows package --candidate $candidate
if ($LASTEXITCODE -ne 0) { throw 'Package staging failed' }
cargo xtask windows package-verify --candidate $candidate
if ($LASTEXITCODE -ne 0) { throw 'Package verification failed' }
$bin = 'target\windows-rust-check'
$files = @('KeyrillProofEditor.exe','KeyrillProofInspect.exe','KeyrillHostInspect.exe') | ForEach-Object {
    (Get-Item "$bin\$_").FullName
}
# Stage the manifest-bound DLL before dropping privileges in the guest.
$files += (Get-Item "$candidate\x64\KeyrillTsf.dll").FullName
$files += @("$PSScriptRoot\guest.ps1","$PSScriptRoot\Keyboard.cs")
$name = "Keyrill-$token"
$folder = "C:\$name"
$disk = Join-Path (Get-VMHost).VirtualHardDiskPath "$name.vhdx"
$hash = (Get-FileHash "$candidate\package.json").Hash
Write-Host "Generated input, package SHA-256 $hash"
$vm = $session = $child = $null
$stage = 'boot'
try {
    $child = New-VHD -Path $disk -ParentPath $base -Differencing
    $vm = New-VM -Name $name -Generation 2 -MemoryStartupBytes 4GB -VHDPath $disk
    $vm | Set-VMProcessor -Count 2
    $vm | Set-VM -AutomaticCheckpointsEnabled $false -AutomaticStartAction Nothing
    $vm | Get-VMNetworkAdapter | Remove-VMNetworkAdapter -Confirm:$false
    if ($vm | Get-VMNetworkAdapter) { throw "Guest still has a network adapter" }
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
    Copy-Item -Path $candidate -Destination "$folder\candidate" -Recurse -ToSession $session
    $stage = 'setup'
    Write-Host 'Starting interactive guest setup'
    Invoke-Command -Session $session -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        Set-Location $using:folder
        if ((Get-FileHash .\candidate\package.json).Hash -ne $using:hash) { throw 'Manifest mismatch' }
        # PowerShell Direct runs outside the desktop. Use the existing interactive token.
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        # Setup needs the interactive session's loaded US and Russian keyboard layouts.
        $setup = "$using:folder\candidate\x64\KeyrillSetup.exe"
        $install = New-ScheduledTaskAction -Execute $setup -Argument "install --scope machine $using:folder\candidate"
        $admin = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
        $task = $using:name + "-Install"
        $null = Register-ScheduledTask -TaskName $task -Action $install -Principal $admin
        Start-ScheduledTask -TaskName $task
        $limit = [datetime]::UtcNow.AddMinutes(2)
        do {
            Start-Sleep -Seconds 1
            $info = Get-ScheduledTaskInfo -TaskName $task
            if ([datetime]::UtcNow -gt $limit) { throw 'Setup timed out' }
        } until ($info.LastRunTime.Year -gt 2000 -and (Get-ScheduledTask -TaskName $task).State -eq 'Ready')
        if ($info.LastTaskResult -ne 0) { throw "Setup failed with result $($info.LastTaskResult)" }
        $null = New-Item -ItemType File -Path stage.txt
        $acl = Get-Acl stage.txt
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($user,'Write','Allow'))
        Set-Acl stage.txt $acl
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument (
            "-NoProfile -NonInteractive -WindowStyle Hidden -File $using:folder\guest.ps1 $using:token $using:seed")
        $null = Register-ScheduledTask -TaskName $using:name -Action $action -Principal $principal
        Start-ScheduledTask -TaskName $using:name
    }
    $stage = 'logon'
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
        $failed = Invoke-Command -Session $session -ScriptBlock {
            $info = Get-ScheduledTaskInfo -TaskName $using:name
            if ($info.LastRunTime.Year -gt 2000 -and (Get-ScheduledTask -TaskName $using:name).State -eq 'Ready') {
                $info.LastTaskResult
            }
        }
        if ($failed) { throw "Guest failed at $stage (exit $failed)" }
        Start-Sleep -Seconds 1
    }
    if ($stage -ne 'passed') { throw "Desktop check failed or timed out at $stage" }
} finally {
    if ($session) { Remove-PSSession $session }
    if ($vm) {
        if ((Get-VM -Id $vm.Id).State -ne 'Off') { Stop-VM -VM $vm -TurnOff -Force }
        Remove-VM -VM $vm -Force
    }
    Remove-Item -LiteralPath $candidate -Recurse -Force
    if ($child -and (Test-Path -LiteralPath $disk)) { Remove-Item -LiteralPath $disk }
}
