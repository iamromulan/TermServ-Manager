<#
    Live install test, for a throwaway machine (CI runners). DO NOT run it on a machine you care
    about: it installs the engine into the real Remote Desktop service, restarts that service
    (which drops every Remote Desktop session), and uninstalls again.

    It checks what only a real service can show:
      - TermService starts with the DLL as its ServiceDll and has it loaded
      - the engine itself, inside the service, reports every patch as applied (event 1)
      - uninstall puts the stock ServiceDll back and the service runs again

    Run: powershell -ExecutionPolicy Bypass -File tests\Live-Install.ps1 -Source <folder with TermWrap.dll> -IUnderstand
#>
param(
    [Parameter(Mandatory)][string]$Source,
    [switch]$IUnderstand,
    [string]$Repo
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
# Not as a parameter default: with a mandatory parameter the script is "advanced", and Windows
# PowerShell 5.1 has no $PSScriptRoot yet when it evaluates the defaults
if (-not $Repo) { $Repo = Split-Path $PSScriptRoot -Parent }
if (-not $IUnderstand) { throw 'This restarts the Remote Desktop service. Pass -IUnderstand on a throwaway machine.' }
$failed = 0
function Fail([string]$m) { $script:failed++; Write-Host "  FAIL $m" }
function Pass([string]$m) { Write-Host "  ok   $m" }
$setup = Join-Path $Repo 'setup\TermWrap-Setup.ps1'
$params = 'HKLM:\SYSTEM\CurrentControlSet\Services\TermService\Parameters'
function Get-ServiceDll { (Get-Item $params).GetValue('ServiceDll', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }

$os = Get-CimInstance Win32_OperatingSystem
$svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
"Machine: $env:PROCESSOR_ARCHITECTURE, $($os.Caption) $($os.Version)"
"termsrv.dll: " + (Get-Item (Join-Path $env:SystemRoot 'System32\termsrv.dll')).VersionInfo.FileVersionRaw
"TermService before: $($svc.State), start mode $($svc.StartMode), ServiceDll = $(Get-ServiceDll)"
"Remote Desktop enabled: " + ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server').fDenyTSConnections -eq 0)
if ($svc.StartMode -eq 'Disabled') { Set-Service TermService -StartupType Manual; 'TermService was disabled; set to Manual for the test' }
$started = Get-Date

"`n=== Install"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setup -Action Install -Source $Source | ForEach-Object { "    $_" }
if ($LASTEXITCODE -ne 0) { Fail "the setup script reported a failed install (exit code $LASTEXITCODE)" } else { Pass 'the setup script reports success' }

$dll = Get-ServiceDll
if ($dll -match 'TermWrap\.dll$') { Pass "ServiceDll = $dll" } else { Fail "ServiceDll is $dll" }
$svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
if ($svc.State -eq 'Running') { Pass "TermService is running (PID $($svc.ProcessId))" } else { Fail "TermService is $($svc.State)" }
$loaded = @()
if ($svc.ProcessId) { $loaded = @(Get-Process -Id $svc.ProcessId -Module -ErrorAction SilentlyContinue | Where-Object { $_.ModuleName -ieq 'TermWrap.dll' }) }
if ($loaded.Count) { Pass "TermWrap.dll is loaded in the service: $($loaded[0].FileName)" } else { Fail 'TermWrap.dll is not loaded in the service' }

# What the engine says from inside the service
$event = $null
for ($i = 0; $i -lt 20 -and -not $event; $i++) {
    $event = Get-WinEvent -LogName Application -FilterXPath "*[System[Provider[@Name='TermWrap']]]" -MaxEvents 1 -ErrorAction SilentlyContinue | Where-Object { $_.TimeCreated -ge $started }
    if (-not $event) { Start-Sleep -Milliseconds 500 }
}
if (-not $event) { Fail 'the service wrote no TermWrap event' }
else {
    $text = if ($event.Properties.Count) { [string]$event.Properties[0].Value } else { '' }
    ($text -split "`r?`n") | ForEach-Object { "    $_" }
    if ($event.Id -eq 1) { Pass 'event 1: the engine, inside the service, applied every patch' } else { Fail "event $($event.Id): not every patch was applied" }
}

"`n=== Uninstall"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setup -Action Uninstall | Where-Object { $_ -match '^\[' } | ForEach-Object { "    $_" }
$dll = Get-ServiceDll
if ($dll -ieq '%SystemRoot%\System32\termsrv.dll') { Pass 'ServiceDll is stock again' } else { Fail "ServiceDll is $dll after uninstall" }
$svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
if ($svc.State -eq 'Running') { Pass 'TermService is running on stock' } else { Fail "TermService is $($svc.State) after uninstall" }

if ($failed) { "`n$failed check(s) FAILED"; exit 1 }
"`nAll checks passed"
exit 0
