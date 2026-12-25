<#
    Tests for setup\SetupMenu.cmd. The registry, the services and the system folders are replaced by
    mocks, so it is safe on a live server. It needs the x64 and Win32 builds, default and static
    (x64\Release, x64\ReleaseStatic, Release, ReleaseStatic).
    Run: powershell -ExecutionPolicy Bypass -File tests\Setup-Tests.ps1
#>
param(
    [string]$Repo = (Split-Path $PSScriptRoot -Parent),
    [string]$Script = (Join-Path $Repo 'setup\SetupMenu.cmd')
)
$ErrorActionPreference = 'Stop'
$tmp = Join-Path $env:TEMP ('twtest-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$inst = Join-Path $tmp 'install'
# The file is a cmd script and a PowerShell script in one. Dot-sourcing its text loads the
# functions without running anything (the script notices that it was dot-sourced).
$env:SETUPMENU_FILE = $Script
. ([scriptblock]::Create([IO.File]::ReadAllText($Script))) -Action Status -ProductName 'TestProduct' -InstallDir $inst -DataDir (Join-Path $tmp 'data')

# The real EndpWrap step is tested by itself at the end, with the system folders pointed elsewhere
$realInstallEndpWrap = ${function:Install-EndpWrap}

# ---- mocks: nothing below touches the registry, a service or a system folder
$global:Reg = @{}; $global:Log = New-Object System.Collections.ArrayList; $global:Scenario = @{}
function Set-HookValue([string]$Key, [string]$Name, [string]$Value, [string]$Type = 'ExpandString') { $global:Reg["$Key|$Name"] = $Value; [void]$global:Log.Add("set $Name=$Value") }
function Invoke-Clean { [void]$global:Log.Add('clean') }
function Restart-UmRdpService { [void]$global:Log.Add('restart-um') }
function Register-EventSource { [void]$global:Log.Add('register-source') }
function Unregister-EventSource { [void]$global:Log.Add('unregister-source') }
function Get-LastReport { return $null }
function Get-UmWrapReport { return $null }
function Restart-TermService {
    $global:Restarts++; [void]$global:Log.Add("restart#$($global:Restarts)")
    if ($global:Scenario.FailRestarts -contains $global:Restarts) { throw "simulated restart failure #$($global:Restarts)" }
}
function Get-InstallProblem { return $global:Scenario.Problem }
function Install-EndpWrap([string]$Stage) {
    [void]$global:Log.Add('endpwrap:' + (Test-Path (Join-Path $Stage 'EndpWrap.dll')) + ':' + (Test-Path (Join-Path $Stage 'EndpWrap32.dll')))
    return $true
}
# The edition and the architecture of "this Windows" are part of each scenario
function Get-Edition { [pscustomobject]@{ Name = 'Test Windows'; EditionId = $global:Scenario.Edition; NeedsExtras = ($global:Scenario.Edition -like 'Core*' -or $global:Scenario.Edition -like 'Server*') } }
function Get-OsArch { if ($global:Scenario.Arch) { return $global:Scenario.Arch }; return 'x64' }
function Write-Host { }   # quiet

$pass = 0; $fail = 0
function Check([string]$name, [bool]$cond) { if ($cond) { $script:pass++; Microsoft.PowerShell.Utility\Write-Host "  ok   $name" } else { $script:fail++; Microsoft.PowerShell.Utility\Write-Host "  FAIL $name" } }
function Run([hashtable]$scenario, [string]$src) {
    $global:Reg = @{}; $global:Log.Clear(); $global:Restarts = 0; $global:Scenario = $scenario
    if (-not $global:Scenario.ContainsKey('Edition')) { $global:Scenario.Edition = 'Professional' }
    if (-not $global:Scenario.ContainsKey('Arch')) { $global:Scenario.Arch = $null }
    $State.Source = $src; $State.InstallOk = $null; $script:Threw = $null
    if (Test-Path $inst) { Remove-Item $inst -Recurse -Force }
    try { Invoke-Install } catch { $script:Threw = $_.Exception.Message }
}
$key = "$TermSvcParams|ServiceDll"
$umKey = "$UmRdpParams|ServiceDll"
$good = Join-Path $Repo 'x64\Release'            # TermWrap.dll + Zydis.dll (x64, default build)
$static64 = Join-Path $Repo 'x64\ReleaseStatic'  # x64, nothing else needed
$static86 = Join-Path $Repo 'ReleaseStatic'      # x86, nothing else needed

Microsoft.PowerShell.Utility\Write-Host 'A: install succeeds'
Run @{ FailRestarts = @(); Problem = $null } $good
Check 'reports success' ($State.InstallOk -eq $true)
Check 'ServiceDll points at the installed DLL' (Test-SamePath $global:Reg[$key] $InstallDll)
Check 'one restart' ($global:Restarts -eq 1)
Check 'clean ran before the hook was set' ($global:Log.IndexOf('clean') -ge 0 -and $global:Log.IndexOf('clean') -lt $global:Log.IndexOf('restart#1'))
Check 'event source registered before the hook was set' ($global:Log.IndexOf('register-source') -ge 0 -and $global:Log.IndexOf('register-source') -lt $global:Log.IndexOf('restart#1'))
Check 'files copied' ((Test-Path (Join-Path $inst 'TermWrap.dll')) -and (Test-Path (Join-Path $inst 'Zydis.dll')))
Check 'the script itself is in the install folder' (Test-Path (Join-Path $inst 'SetupMenu.cmd'))
Check 'Professional edition: no UmWrap, no EndpWrap' (-not $global:Reg.ContainsKey($umKey) -and -not (Test-Path (Join-Path $inst 'UmWrap.dll')) -and -not @($global:Log | Where-Object { $_ -like 'endpwrap:*' }).Count)
Check 'no staging folder left' (@(Get-ChildItem $env:TEMP -Filter 'termwrap-setup-*' -ErrorAction SilentlyContinue).Count -eq 0)

Microsoft.PowerShell.Utility\Write-Host 'B: TermService will not start with the new DLL'
Run @{ FailRestarts = @(1); Problem = $null } $good
Check 'reports failure' ($State.InstallOk -eq $false)
Check 'ServiceDll is back to stock' ($global:Reg[$key] -eq $Stock.TermService)
Check 'service restarted again after the rollback' ($global:Restarts -eq 2)
Check 'no exception escaped' ($null -eq $script:Threw)

Microsoft.PowerShell.Utility\Write-Host 'C: service starts but the DLL is not loaded / nothing listens'
Run @{ FailRestarts = @(); Problem = 'TermWrap.dll is not loaded in TermService.' } $good
Check 'reports failure' ($State.InstallOk -eq $false)
Check 'ServiceDll is back to stock' ($global:Reg[$key] -eq $Stock.TermService)
Check 'two restarts' ($global:Restarts -eq 2)

Microsoft.PowerShell.Utility\Write-Host 'D: even the rollback restart fails'
Run @{ FailRestarts = @(1, 2); Problem = $null } $good
Check 'reports failure' ($State.InstallOk -eq $false)
Check 'registry is still back to stock' ($global:Reg[$key] -eq $Stock.TermService)
Check 'no exception escaped' ($null -eq $script:Threw)

Microsoft.PowerShell.Utility\Write-Host 'E: only a 32-bit DLL offered on 64-bit Windows'
Run @{ FailRestarts = @(); Problem = $null } (Join-Path $Repo 'Release')
Check 'refused, and the message says what the file is' ($script:Threw -match 'No TermWrap dll for this Windows \(x64\)' -and $script:Threw -match 'TermWrap\.dll is a x86 build')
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
Check 'refused with a message' ($script:Threw -match 'TermWrap dll not found')

Microsoft.PowerShell.Utility\Write-Host 'H: helpers'
Check 'ConvertTo-RegPath uses %ProgramFiles%' ((ConvertTo-RegPath (Join-Path $env:ProgramFiles 'RDP Wrapper\TermWrap.dll')) -eq '%ProgramFiles%\RDP Wrapper\TermWrap.dll')
Check 'Get-Engine: stock' ((Get-Engine $Stock.TermService) -match '^stock')
Check 'Get-Engine: RDP Wrapper' ((Get-Engine '%ProgramFiles%\RDP Wrapper\rdpwrap.dll') -eq 'RDP Wrapper')
Check 'Get-Engine: this install' ((Get-Engine $InstallDll) -eq 'TestProduct (TermWrap)')

# ---- a folder laid out like a release: every architecture side by side, names with the architecture
$rel = Join-Path $tmp 'release'; New-Item -ItemType Directory -Force -Path $rel | Out-Null
foreach ($w in 'TermWrap', 'UmWrap', 'EndpWrap') {
    Copy-Item (Join-Path $static64 "$w.dll") (Join-Path $rel "$w-x64.dll")
    Copy-Item (Join-Path $static86 "$w.dll") (Join-Path $rel "$w-x86.dll")
}
Copy-Item $Script $rel

Microsoft.PowerShell.Utility\Write-Host 'I: a release folder on 64-bit Windows Home'
Run @{ FailRestarts = @(); Problem = $null; Edition = 'Core' } $rel
Check 'reports success' ($State.InstallOk -eq $true)
Check 'the x64 engine was installed, under its plain name' ((Test-Path (Join-Path $inst 'TermWrap.dll')) -and (Get-PeMachine (Join-Path $inst 'TermWrap.dll')) -eq 0x8664 -and -not (Test-Path (Join-Path $inst 'TermWrap-x64.dll')))
Check 'no Zydis.dll: the static build does not need it' (-not (Test-Path (Join-Path $inst 'Zydis.dll')))
Check 'Home edition: UmWrap installed and hooked' ((Test-Path (Join-Path $inst 'UmWrap.dll')) -and (Test-SamePath $global:Reg[$umKey] $UmWrapDll) -and $global:Log.Contains('restart-um'))
Check 'Home edition: EndpWrap installed, with its 32-bit copy' ($global:Log.Contains('endpwrap:True:True'))
Check 'the script came along' (Test-Path (Join-Path $inst 'SetupMenu.cmd'))

Microsoft.PowerShell.Utility\Write-Host 'J: the same folder on 64-bit Windows Pro'
Run @{ FailRestarts = @(); Problem = $null; Edition = 'Professional' } $rel
Check 'reports success' ($State.InstallOk -eq $true)
Check 'no UmWrap, no EndpWrap' (-not (Test-Path (Join-Path $inst 'UmWrap.dll')) -and -not $global:Reg.ContainsKey($umKey) -and -not @($global:Log | Where-Object { $_ -like 'endpwrap:*' }).Count)

Microsoft.PowerShell.Utility\Write-Host 'K: the same folder on 32-bit Windows Home'
Run @{ FailRestarts = @(); Problem = $null; Edition = 'Core'; Arch = 'x86' } $rel
Check 'reports success' ($State.InstallOk -eq $true)
Check 'the 32-bit engine was installed' ((Get-PeMachine (Join-Path $inst 'TermWrap.dll')) -eq 0x014C)
Check 'the 32-bit UmWrap was installed' ((Test-Path (Join-Path $inst 'UmWrap.dll')) -and (Get-PeMachine (Join-Path $inst 'UmWrap.dll')) -eq 0x014C)
Check 'EndpWrap installed, without a second copy' ($global:Log.Contains('endpwrap:True:False'))

Microsoft.PowerShell.Utility\Write-Host 'L: the same folder on ARM64 Windows: no ARM64 dll in it'
Run @{ FailRestarts = @(); Problem = $null; Arch = 'arm64' } $rel
Check 'refused, and the message lists what is there' ($script:Threw -match 'No TermWrap dll for this Windows \(arm64\)' -and $script:Threw -match 'TermWrap-x64\.dll is a x64 build')
Check 'nothing was touched' ($global:Log.Count -eq 0)

Microsoft.PowerShell.Utility\Write-Host 'M: which extras, decided before anything is touched'
$global:Scenario = @{ Edition = 'ServerStandard'; Arch = $null }; $State.Source = $rel
$src = Find-Source
$plan = Get-Plan $src
Check 'Server edition: both' ($plan.UmWrap -and $plan.EndpWrap -and -not $plan.Notes.Count)
$Extras = 'None'; $plan = Get-Plan $src
Check '-Extras None: neither' (-not $plan.UmWrap -and -not $plan.EndpWrap)
$WithUmWrap = $true; $plan = Get-Plan $src
Check '-Extras None -WithUmWrap: UmWrap only' ($plan.UmWrap -and -not $plan.EndpWrap)
$WithUmWrap = $false; $Extras = 'All'; $global:Scenario.Edition = 'Professional'; $plan = Get-Plan $src
Check '-Extras All on Pro: both' ($plan.UmWrap -and $plan.EndpWrap)
# without the 32-bit EndpWrap, 32-bit programs would lose remote audio: do not install it
$no32 = Join-Path $tmp 'no32'; New-Item -ItemType Directory -Force -Path $no32 | Out-Null
Copy-Item (Join-Path $rel '*-x64.dll') $no32
$State.Source = $no32; $src = Find-Source
$Extras = 'Auto'; $global:Scenario.Edition = 'Core'; $plan = Get-Plan $src
Check 'Home, 32-bit EndpWrap missing: UmWrap yes, EndpWrap no, with a note' ($plan.UmWrap -and -not $plan.EndpWrap -and ($plan.Notes -join ' ') -match '32-bit EndpWrap')
$Extras = 'All'; $threw = $null; try { [void](Get-Plan $src) } catch { $threw = $_.Exception.Message }
Check '-Extras All, 32-bit EndpWrap missing: refused' ($threw -match 'EndpWrap was asked for')
# the default build's EndpWrap needs Zydis.dll in the system folders: not installed either
$State.Source = $good; $src = Find-Source
$Extras = 'Auto'; $plan = Get-Plan $src
Check 'Home, default build: EndpWrap not installed, with a note' (-not $plan.EndpWrap -and ($plan.Notes -join ' ') -match 'static build')

Microsoft.PowerShell.Utility\Write-Host 'N: a folder per architecture'
$perArch = Join-Path $tmp 'perarch'; New-Item -ItemType Directory -Force -Path (Join-Path $perArch 'x64'), (Join-Path $perArch 'x86') | Out-Null
Copy-Item (Join-Path $static64 '*.dll') (Join-Path $perArch 'x64'); Copy-Item (Join-Path $static86 '*.dll') (Join-Path $perArch 'x86')
$State.Source = $perArch
$src = Find-Source
Check 'engine, UmWrap, EndpWrap and the 32-bit EndpWrap found' ($src.TermWrap -like '*\x64\TermWrap.dll' -and $src.UmWrap -like '*\x64\UmWrap.dll' -and $src.EndpWrap -like '*\x64\EndpWrap.dll' -and $src.EndpWrap32 -like '*\x86\EndpWrap.dll')

Microsoft.PowerShell.Utility\Write-Host 'P: the EndpWrap step itself, with stand-ins for the two system folders'
$Sys32 = Join-Path $tmp 'sys32'; $SysWow = Join-Path $tmp 'syswow'; New-Item -ItemType Directory -Force -Path $Sys32, $SysWow | Out-Null
$stage = Join-Path $tmp 'stage'; New-Item -ItemType Directory -Force -Path $stage | Out-Null
Copy-Item (Join-Path $static64 'EndpWrap.dll') (Join-Path $stage 'EndpWrap.dll'); Copy-Item (Join-Path $static86 'EndpWrap.dll') (Join-Path $stage 'EndpWrap32.dll')
$audioKey = "$RdpTcp|AudioEnumeratorDll"
$global:Reg = @{}; $global:LoadOk = $true
function Test-LoadLibrary([string]$Path) { return $global:LoadOk }
$ok = & $realInstallEndpWrap $stage
Check 'reports success' ($ok -eq $true)
Check 'the 64-bit dll is in the system folder and the 32-bit one in the 32-bit system folder' ((Get-PeMachine (Join-Path $Sys32 'EndpWrap.dll')) -eq 0x8664 -and (Get-PeMachine (Join-Path $SysWow 'EndpWrap.dll')) -eq 0x014C)
Check 'Windows is pointed at EndpWrap.dll' ($global:Reg[$audioKey] -eq 'EndpWrap.dll')
Remove-Item (Join-Path $Sys32 'EndpWrap.dll'), (Join-Path $SysWow 'EndpWrap.dll') -Force
$global:Reg = @{}; $global:LoadOk = $false
$ok = & $realInstallEndpWrap $stage
Check 'a dll that does not load: reports failure' ($ok -eq $false)
Check 'Windows stays pointed at its own rdpendp.dll' ($global:Reg[$audioKey] -eq $Stock.Audio)
Check 'and the copies are taken away again' (-not (Test-Path (Join-Path $Sys32 'EndpWrap.dll')) -and -not (Test-Path (Join-Path $SysWow 'EndpWrap.dll')))

Microsoft.PowerShell.Utility\Write-Host 'O: the file as a cmd script'
$prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$out = @(cmd /c "`"$Script`" -Action Bogus" 2>&1 | ForEach-Object { "$_" })
$code = $LASTEXITCODE
$ErrorActionPreference = $prev
Check 'cmd hands the arguments to PowerShell (a wrong -Action is refused by name)' (($out -join ' ') -match 'Bogus')
Check 'cmd adds no message of its own' (-not (($out -join ' ') -match 'batch file|is not recognized as an internal'))
Check 'the failure reaches the caller as an exit code' ($code -ne 0)

Remove-Item $tmp -Recurse -Force
Microsoft.PowerShell.Utility\Write-Host "`n$pass passed, $fail failed"
exit $fail
