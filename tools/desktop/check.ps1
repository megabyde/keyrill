# No VM, registration, UI interaction, or input in ordinary CI.
$ErrorActionPreference = 'Stop'
foreach ($file in 'guest.ps1','windows.ps1') {
    $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile(
        "$PSScriptRoot\$file", [ref]$null, [ref]$errors)
    if ($errors) { throw ($errors | Out-String) }
}
Add-Type -Path "$PSScriptRoot\Keyboard.cs"
[Keyboard]::CheckEncoding()
