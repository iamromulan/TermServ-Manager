<#
    Tests for setup\TermWrap-Setup.ps1. The registry and service calls are replaced by mocks, so it is
    safe on a live server. It needs an x64 Release build (x64\Release) and a Win32 one (Release).
    Run: powershell -ExecutionPolicy Bypass -File tests\Setup-Tests.ps1
#>
param(
    [string]$Repo = (Split-Path $PSScriptRoot -Parent),
    [string]$Script = (Join-Path $Repo 'setup\TermWrap-Setup.ps1')
)
$ErrorActionPreference = 'Stop'
$tmp = Join-Path $env:TEMP ('twtest-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$inst = Join-Path $tmp 'install'
. $Script -Action Status -ProductName 'TestProduct' -InstallDir $inst -DataDir (Join-Path $tmp 'data')

# ---- mocks: nothing below touches the registry or any service
$global:Reg = @{}; $global:Log = New-Object System.Collections.ArrayList; $global:Scenario = @{}
function Set-HookValue([string]$Key, [string]$Name, [string]$Value, [string]$Type = 'ExpandString') { $global:Reg["$Key|$Name"] = $Value; [void]$global:Log.Add("set $Name=$Value") }
function Invoke-Clean { [void]$global:Log.Add('clean') }
function Restart-UmRdpService { [void]$global:Log.Add('restart-um') }
function Register-EventSource { [void]$global:Log.Add('register-source') }
function Unregister-EventSource { [void]$global:Log.Add('unregister-source') }
function Get-LastReport { return $null }
function Restart-TermService {
    $global:Restarts++; [void]$global:Log.Add("restart#$($global:Restarts)")
    if ($global:Scenario.FailRestarts -contains $global:Restarts) { throw "simulated restart failure #$($global:Restarts)" }
}
function Get-InstallProblem { return $global:Scenario.Problem }
function Write-Host { }   # quiet

$pass = 0; $fail = 0
function Check([string]$name, [bool]$cond) { if ($cond) { $script:pass++; Microsoft.PowerShell.Utility\Write-Host "  ok   $name" } else { $script:fail++; Microsoft.PowerShell.Utility\Write-Host "  FAIL $name" } }
function Run([hashtable]$scenario, [string]$src) {
    $global:Reg = @{}; $global:Log.Clear(); $global:Restarts = 0; $global:Scenario = $scenario
    $script:Source = $src; $script:InstallOk = $null; $script:Threw = $null
    if (Test-Path $inst) { Remove-Item $inst -Recurse -Force }
    try { Invoke-Install $false } catch { $script:Threw = $_.Exception.Message }
}
$key = "$TermSvcParams|ServiceDll"
$good = Join-Path $Repo 'x64\Release'      # has TermWrap.dll + Zydis.dll (x64 build)

Microsoft.PowerShell.Utility\Write-Host 'A: install succeeds'
Run @{ FailRestarts = @(); Problem = $null } $good
Check 'reports success' ($script:InstallOk -eq $true)
Check 'ServiceDll points at the installed DLL' (Test-SamePath $global:Reg[$key] $InstallDll)
Check 'one restart' ($global:Restarts -eq 1)
Check 'clean ran before the hook was set' ($global:Log.IndexOf('clean') -ge 0 -and $global:Log.IndexOf('clean') -lt $global:Log.IndexOf('restart#1'))
Check 'event source registered before the hook was set' ($global:Log.IndexOf('register-source') -ge 0 -and $global:Log.IndexOf('register-source') -lt $global:Log.IndexOf('restart#1'))
Check 'files copied' ((Test-Path (Join-Path $inst 'TermWrap.dll')) -and (Test-Path (Join-Path $inst 'Zydis.dll')))
Check 'no staging folder left' (@(Get-ChildItem $env:TEMP -Filter 'termwrap-setup-*' -ErrorAction SilentlyContinue).Count -eq 0)

Microsoft.PowerShell.Utility\Write-Host 'B: TermService will not start with the new DLL'
Run @{ FailRestarts = @(1); Problem = $null } $good
Check 'reports failure' ($script:InstallOk -eq $false)
Check 'ServiceDll is back to stock' ($global:Reg[$key] -eq $Stock.TermService)
Check 'service restarted again after the rollback' ($global:Restarts -eq 2)
Check 'no exception escaped' ($null -eq $script:Threw)

Microsoft.PowerShell.Utility\Write-Host 'C: service starts but the DLL is not loaded / nothing listens'
Run @{ FailRestarts = @(); Problem = 'TermWrap.dll is not loaded in TermService.' } $good
Check 'reports failure' ($script:InstallOk -eq $false)
Check 'ServiceDll is back to stock' ($global:Reg[$key] -eq $Stock.TermService)
Check 'two restarts' ($global:Restarts -eq 2)

Microsoft.PowerShell.Utility\Write-Host 'D: even the rollback restart fails'
Run @{ FailRestarts = @(1, 2); Problem = $null } $good
Check 'reports failure' ($script:InstallOk -eq $false)
Check 'registry is still back to stock' ($global:Reg[$key] -eq $Stock.TermService)
Check 'no exception escaped' ($null -eq $script:Threw)

Microsoft.PowerShell.Utility\Write-Host 'E: 32-bit DLL offered on 64-bit Windows'
Run @{ FailRestarts = @(); Problem = $null } (Join-Path $Repo 'Release')
Check 'refused with a message' ($script:Threw -match 'not a x64 build')
Check 'nothing was touched' ($global:Log.Count -eq 0)

Microsoft.PowerShell.Utility\Write-Host 'F: Zydis.dll missing next to a TermWrap.dll that needs it'
$noz = Join-Path $tmp 'nozydis'; New-Item -ItemType Directory -Force -Path $noz | Out-Null
Copy-Item (Join-Path $good 'TermWrap.dll') $noz
Run @{ FailRestarts = @(); Problem = $null } $noz
Check 'refused with a message' ($script:Threw -match 'needs Zydis.dll')
Check 'nothing was touched' ($global:Log.Count -eq 0)

Microsoft.PowerShell.Utility\Write-Host 'G: empty source folder'
$empty = Join-Path $tmp 'empty'; New-Item -ItemType Directory -Force -Path $empty | Out-Null
Run @{ FailRestarts = @(); Problem = $null } $empty
Check 'refused with a message' ($script:Threw -match 'TermWrap.dll not found')

Microsoft.PowerShell.Utility\Write-Host 'H: helpers'
Check 'ConvertTo-RegPath uses %ProgramFiles%' ((ConvertTo-RegPath (Join-Path $env:ProgramFiles 'RDP Wrapper\TermWrap.dll')) -eq '%ProgramFiles%\RDP Wrapper\TermWrap.dll')
Check 'Get-Engine: stock' ((Get-Engine $Stock.TermService) -match '^stock')
Check 'Get-Engine: RDP Wrapper' ((Get-Engine '%ProgramFiles%\RDP Wrapper\rdpwrap.dll') -eq 'RDP Wrapper')
Check 'Get-Engine: this install' ((Get-Engine $InstallDll) -eq 'TestProduct (TermWrap)')

Remove-Item $tmp -Recurse -Force
Microsoft.PowerShell.Utility\Write-Host "`n$pass passed, $fail failed"
exit $fail
