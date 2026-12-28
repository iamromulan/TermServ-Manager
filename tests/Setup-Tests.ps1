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
# The real download is tested by itself further down, with GitHub replaced by stand-ins
$realGetRelease = ${function:Get-Release}
$realInvokeInstall = ${function:Invoke-Install}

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
# The firewall is the test machine's own: never touched. NoFwRules stands for Windows Home, which has no Remote Desktop rules.
# (The real "what does the firewall allow" is tested by itself further down, with stand-in rules.)
$realFirewallState = ${function:Get-FirewallState}
# OwnFwRule: this setup's rule is there already (someone asked for it earlier).
function Open-RdpFirewall { [void]$global:Log.Add('firewall'); return [bool]$global:Scenario['NoFwRules'] }
function Test-BuiltinFirewallRules { return (-not [bool]$global:Scenario['NoFwRules']) }
function Test-OwnFirewallRules { return [bool]$global:Scenario['OwnFwRule'] }
function Get-FirewallState { [pscustomobject]@{ Open = $true; Text = 'allowed (stand-in)' } }
function Remove-OwnFirewallRules { [void]$global:Log.Add('firewall-removed') }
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
    $State.Firewall = if ($global:Scenario['Firewall']) { $global:Scenario['Firewall'] } else { 'Keep' }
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
Check 'Windows has its own firewall rules: none is added, once the engine runs' (-not $global:Log.Contains('firewall') -and $global:Log.IndexOf('firewall-removed') -gt $global:Log.IndexOf('restart#1'))
Check 'the script itself is in the install folder' (Test-Path (Join-Path $inst 'SetupMenu.cmd'))
Check 'Professional edition: no UmWrap, no EndpWrap' (-not $global:Reg.ContainsKey($umKey) -and -not (Test-Path (Join-Path $inst 'UmWrap.dll')) -and -not @($global:Log | Where-Object { $_ -like 'endpwrap:*' }).Count)
Check 'no staging folder left' (@(Get-ChildItem $env:TEMP -Filter 'termwrap-setup-*' -ErrorAction SilentlyContinue).Count -eq 0)

Microsoft.PowerShell.Utility\Write-Host 'B: TermService will not start with the new DLL'
Run @{ FailRestarts = @(1); Problem = $null } $good
Check 'reports failure' ($State.InstallOk -eq $false)
Check 'ServiceDll is back to stock' ($global:Reg[$key] -eq $Stock.TermService)
Check 'service restarted again after the rollback' ($global:Restarts -eq 2)
Check 'a failed install does not open the firewall' (-not $global:Log.Contains('firewall'))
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
Check 'EndpWrap is kept in the install folder too, under the names a release uses' ((Get-PeMachine (Join-Path $inst 'EndpWrap-x64.dll')) -eq 0x8664 -and (Get-PeMachine (Join-Path $inst 'EndpWrap-x86.dll')) -eq 0x014C)
$keep = Join-Path $tmp 'as-installed'; Copy-Item $inst $keep -Recurse
$State.Source = $keep; $again = Find-Source; $planAgain = Get-Plan $again
Check 'so Install / repair from the install folder finds every part again' ($again.TermWrap -and $again.UmWrap -and $again.EndpWrap -and $again.EndpWrap32 -and $planAgain.UmWrap -and $planAgain.EndpWrap -and -not $planAgain.Notes.Count)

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

Microsoft.PowerShell.Utility\Write-Host 'Q: what a build says about itself'
$v = Get-DllVersion (Join-Path $static64 'TermWrap.dll')
# Built from a tag it is that tag; otherwise "v1.2.3-4-gabcdef12", or "Unknown" where the build
# had no tags to look at (a branch build in CI)
Check 'a built dll says what it was built from, and the commit' (($v.Tag -match '^v\d' -or $v.Tag -eq 'Unknown') -and $v.Commit -match '^[0-9a-f]{8}$')
Check 'and when it was built' ($v.Built -is [DateTime] -and $v.Built -gt [DateTime]::UtcNow.AddYears(-1) -and $v.Built -le [DateTime]::UtcNow.AddDays(1))
Check 'a missing dll has no version' ($null -eq (Get-DllVersion (Join-Path $tmp 'nothing.dll')))
Check 'the name of a release is told from the name of a development build' ($null -ne (ConvertTo-Version 'v0.8.0') -and $null -ne (ConvertTo-Version 'v0.8.0-pre.1') -and $null -eq (ConvertTo-Version 'v0.8.0-3-gabcdef12') -and $null -eq (ConvertTo-Version 'v0.8.0-pre.1-12-g0123abcd') -and $null -eq (ConvertTo-Version 'Unknown'))
$t = New-Object DateTime 2026, 12, 25, 20, 27, 40, ([DateTimeKind]::Utc)
Check 'dates from GitHub are read as UTC, in both forms it uses' ((ConvertTo-UtcDate '2026-12-25T20:27:40Z') -eq $t -and (ConvertTo-UtcDate 'Fri, 25 Dec 2026 20:27:40 GMT') -eq $t -and $null -eq (ConvertTo-UtcDate '') -and $null -eq (ConvertTo-UtcDate 'soon'))

Microsoft.PowerShell.Utility\Write-Host 'R: is there an update? One rule: the latest release is newer when it was published after the build was made'
function Day([string]$d) { if ($d) { return [DateTime]::SpecifyKind([DateTime]::ParseExact($d, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture), [DateTimeKind]::Utc) } }
function Get-ReleaseTags { $global:Asked++; return $global:Releases }
function Get-InstalledVersion { if ($global:Installed) { [pscustomobject]@{ Tag = $global:Installed; Commit = '0badc0de'; Built = (Day $global:Built); IsRelease = [bool](ConvertTo-Version $global:Installed) } } }
function Rel([string]$t, [string]$published = '') { [pscustomobject]@{ Tag = $t; Published = (Day $published) } }
function State([string]$installed, [string]$built, $releases) { $global:Installed = $installed; $global:Built = $built; $global:Releases = @($releases); $global:Asked = 0; return Get-UpdateState }
$s = State '' '' @(Rel 'v0.8.0' '2026-06-02')
Check 'nothing installed: says so, and does not ask GitHub' ($s.Result -eq 'NotInstalled' -and $global:Asked -eq 0)
$s = State 'v0.8.0' '2026-06-01' @(Rel 'v0.8.0' '2026-06-02')
Check 'the latest release is installed: up to date, though it was published after it was built' ($s.Result -eq 'UpToDate' -and $s.Newest -eq 'v0.8.0')
$s = State 'v0.8.0' '2026-06-01' @((Rel 'v0.8.0' '2026-06-02'), (Rel 'v0.9.0' '2026-07-01'))
Check 'a release published after the installed build: newer' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.9.0')
$s = State 'v0.9.0' '2026-07-01' @(Rel 'v0.8.0' '2026-06-02')
Check 'the installed build is more recent than the latest release: nothing newer' ($s.Result -eq 'UpToDate')
$s = State 'v0.9.0' '2026-07-01' @((Rel 'v0.9.0' '2026-07-02'), (Rel 'v0.8.1' '2026-08-01'), (Rel 'v0.8.0' '2026-06-02'))
Check 'the date decides, not the number: the release published last is the latest' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.8.1')
$s = State 'v0.8.0' '2026-06-01' @((Rel 'v0.8.0' '2026-06-02'), (Rel 'v0.9.0-pre.1' '2026-07-01'))
Check 'a pre-release is a release like any other: published later, it is the update' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.9.0-pre.1')
$s = State 'v0.8.0-pre.1' '2026-06-01' @((Rel 'v0.8.0-pre.1' '2026-06-02'), (Rel 'v0.8.0-pre.2' '2026-06-10'))
Check 'from one pre-release to the next' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.8.0-pre.2')
$s = State 'v0.8.0-pre.2' '2026-06-10' @((Rel 'v0.8.0-pre.2' '2026-06-11'), (Rel 'v0.8.0' '2026-07-01'))
Check 'from a pre-release to the release that follows' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.8.0')
$s = State 'v0.8.0-pre.2' '2026-06-10' @(Rel 'v0.8.0' '2026-07-01')
Check 'the installed pre-release has been deleted and a release has taken its place: that release is the update' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.8.0')
$s = State 'v0.8.0' '2026-06-01' @()
Check 'no release at all: says so' ($s.Result -eq 'NoRelease' -and $null -eq $s.Newest)
$s = State 'v0.8.0' '' @(Rel 'v0.9.0' '2026-07-01')
Check 'a build without a date: cannot be told' ($s.Result -eq 'Unknown' -and $s.Newest -eq 'v0.9.0')
$s = State 'v0.8.0' '2026-06-01' @(Rel 'v0.9.0')
Check 'a release without a date: cannot be told' ($s.Result -eq 'Unknown')
$s = State 'v0.8.0' '' @(Rel 'v0.8.0')
Check 'the same release needs no dates to be up to date' ($s.Result -eq 'UpToDate')

Microsoft.PowerShell.Utility\Write-Host 'T: the same rule for a development build'
$s = State 'v0.7-34-g45e86244' '2026-06-01' @(Rel 'v0.8.0' '2026-07-01')
Check 'built before the latest release was published: the release is newer' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.8.0' -and -not $s.IsRelease)
$s = State 'v0.7-34-g45e86244' '2026-08-01' @(Rel 'v0.8.0' '2026-07-01')
Check 'built after it: nothing newer' ($s.Result -eq 'UpToDate')
$s = State 'v0.9.0-3-gabcdef12' '2026-06-01' @(Rel 'v0.8.0' '2026-07-01')
Check 'the number in its name does not count' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.8.0')
$s = State 'Unknown' '2026-06-01' @(Rel 'v0.8.0' '2026-07-01')
Check 'a build that names no tag at all is treated the same' ($s.Result -eq 'Newer' -and -not $s.IsRelease)
$s = State 'v0.8.0-3-gabcdef12' '2026-06-01' @(Rel 'v0.8.0-pre.1' '2026-07-01')
Check 'only a pre-release exists, published after the build: it is the update' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.8.0-pre.1')
$s = State 'v0.8.0-3-gabcdef12' '2026-08-01' @((Rel 'v0.8.0' '2026-07-01'), (Rel 'v0.9.0-pre.1' '2026-07-15'))
Check 'built after every release: nothing newer' ($s.Result -eq 'UpToDate' -and $s.Newest -eq 'v0.9.0-pre.1')

Microsoft.PowerShell.Utility\Write-Host 'S: the update itself (the release is a stand-in that writes down how it was called)'
$fake = Join-Path $tmp 'release'; New-Item -ItemType Directory -Force -Path $fake | Out-Null
function Set-FakeRelease([int]$code) { [IO.File]::WriteAllText((Join-Path $fake 'SetupMenu.cmd'), "@echo %*> `"%~dp0args.txt`"`r`n@exit /b $code`r`n", [Text.Encoding]::ASCII) }
function Get-Release([string]$Release = $Tag) { $global:Fetched = $Release; return $fake }
function Get-InstalledExtras { [pscustomobject]@{ UmWrap = $global:HasUm; EndpWrap = $global:HasEndp } }
function Test-Admin { return $true }
function Test-EngineInstalled { return [bool]$global:Installed }
function Show-Status { }
function FakeArgs { ([IO.File]::ReadAllText((Join-Path $fake 'args.txt'))).Trim() }
function Main([string]$action, [string]$asked = '') { $script:Action = $action; $script:AskedTag = $asked; $global:Fetched = $null; $State.InstallOk = $false; Remove-Item (Join-Path $fake 'args.txt') -ErrorAction SilentlyContinue; Invoke-Main }
$older = @((Rel 'v0.8.0' '2026-06-02'), (Rel 'v0.9.0' '2026-07-01'))
Set-FakeRelease 0
$global:HasUm = $true; $global:HasEndp = $false
[void](State 'v0.8.0' '2026-06-01' $older)
Main 'Update'
Check 'the newer release is fetched' ($global:Fetched -eq 'v0.9.0')
Check 'its own setup installs it, with the parts that were installed' ((FakeArgs) -eq '-Action Install -Extras None -WithUmWrap')
Check 'reports success' ($State.InstallOk -eq $true -and $State.ExitCode -eq 0)
$global:HasUm = $true; $global:HasEndp = $true
Main 'Update'
Check 'UmWrap and EndpWrap both installed: both again' ((FakeArgs) -eq '-Action Install -Extras None -WithUmWrap -WithEndpWrap')
$global:HasUm = $false; $global:HasEndp = $false
Main 'Update'
Check 'neither installed: neither added' ((FakeArgs) -eq '-Action Install -Extras None')
Set-FakeRelease 1
Main 'Update'
Check 'the new setup fails: reported as a failure' ($State.InstallOk -eq $false -and $State.ExitCode -eq 1)
Set-FakeRelease 0
[void](State 'v0.9.0' '2026-06-30' $older)
Main 'Update'
Check 'already the latest: nothing is fetched, and that is a success' ($null -eq $global:Fetched -and $State.ExitCode -eq 0)
Main 'Update' 'v0.8.0'
Check 'a release named with -Tag is installed even when it is older' ($global:Fetched -eq 'v0.8.0' -and $State.InstallOk -eq $true -and $State.ExitCode -eq 0)
[void](State 'v0.7-34-g45e86244' '2026-06-01' @(Rel 'v0.8.0' '2026-07-01'))
Main 'Update'
Check 'a development build older than the release is updated to it' ($global:Fetched -eq 'v0.8.0' -and $State.ExitCode -eq 0)
Main 'CheckUpdate'
Check 'and CheckUpdate says so (exit code 2)' ($State.ExitCode -eq 2)
[void](State 'v0.7-34-g45e86244' '2026-08-01' @(Rel 'v0.8.0' '2026-07-01'))
Main 'Update'
Check 'a development build newer than the release is left alone' ($null -eq $global:Fetched -and $State.ExitCode -eq 0)
[void](State 'v0.7-34-g45e86244' '2026-06-01' @(Rel 'v0.8.0'))
Main 'Update'
Check 'when it cannot be told which is newer, nothing is replaced without -Tag' ($null -eq $global:Fetched -and $State.ExitCode -eq 2)
[void](State '' '' @(Rel 'v0.8.0' '2026-06-02'))
Main 'Update'
Check 'not installed: Update refuses' ($null -eq $global:Fetched -and $State.ExitCode -eq 1)
Main 'Update' 'v0.8.0'
Check 'not installed: Update -Tag refuses too' ($null -eq $global:Fetched -and $State.ExitCode -eq 1)
function Test-Admin { return $false }
[void](State 'v0.8.0' '2026-06-01' $older)
Main 'CheckUpdate'
Check 'CheckUpdate needs no administrator rights; exit code 2 means an update is available' ($State.ExitCode -eq 2 -and $null -eq $global:Fetched)
[void](State 'v0.9.0' '2026-06-30' $older)
Main 'CheckUpdate'
Check 'CheckUpdate: exit code 0 when up to date' ($State.ExitCode -eq 0)
function Get-ReleaseTags { throw 'no network' }
Main 'CheckUpdate'
Check 'CheckUpdate: GitHub cannot be reached is a failure, not "up to date"' ($State.ExitCode -eq 1)
Remove-Item (Join-Path $fake 'SetupMenu.cmd') -Force
function Test-Admin { return $true }
function Get-ReleaseTags { $global:Asked++; return $global:Releases }
function Invoke-Install { $global:Log.Add("install-here:$($State.Source):$($State.Parts.UmWrap):$($State.Parts.EndpWrap)") | Out-Null; $State.InstallOk = $true }
$global:Log.Clear(); $global:HasUm = $true; $global:HasEndp = $false
[void](State 'v0.8.0' '2026-06-01' $older)
Main 'Update'
Check 'a release that brings no setup file of its own is installed by this script, from its files, with the same parts' ($global:Log.Contains("install-here:${fake}:True:False") -and $State.InstallOk -eq $true -and $null -eq $State.Parts)
Set-Item function:Invoke-Install $realInvokeInstall
$script:Action = 'Status'; $script:AskedTag = ''; $State.Source = $null

Microsoft.PowerShell.Utility\Write-Host 'V: release folders the script downloaded are removed, and nothing else'
$mine = Join-Path $tmp ('setupmenu-' + ('a' * 32)); $started = Join-Path $tmp ('setupmenu-' + ('b' * 32)); $other = Join-Path $tmp 'somebody-elses-folder'
New-Item -ItemType Directory -Force -Path $mine, $started, $other | Out-Null
$State.Temp = @($mine, $started, $other); $State.Started = $started
Remove-Downloads
Check 'a folder it downloaded is gone' (-not (Test-Path $mine))
Check 'the folder of the copy it started with administrator rights stays' (Test-Path $started)
Check 'a folder that does not have the name it gives its downloads is never touched' (Test-Path $other)
$State.Temp = @(); $State.Started = $null

Microsoft.PowerShell.Utility\Write-Host 'W: who may sign in over Remote Desktop (the accounts, the group and the rights are stand-ins)'
$global:Accounts = @([pscustomobject]@{ Name = 'boss'; Sid = 'S-1-5-21-1-1001' }, [pscustomobject]@{ Name = 'ann'; Sid = 'S-1-5-21-1-1002' }, [pscustomobject]@{ Name = 'bob'; Sid = 'S-1-5-21-1-1003' })
function Get-LocalAccounts { return $global:Accounts }
function Test-RdpUsersGroup { return $global:HasGroup }
function Get-GroupSids([string]$Sid) { if ($Sid -eq $AdminsSid) { return @('S-1-5-21-1-1001') }; return @($global:GroupMembers) }
function Get-RightHolders { return @($AdminsSid, $RdpUsersSid) + @($global:Rights) }
function Grant-RdpRight([string]$Sid) { $global:Rights = @(@($global:Rights) + $Sid | Select-Object -Unique) }
function Revoke-RdpRight([string]$Sid) { $global:Rights = @($global:Rights | Where-Object { $_ -ne $Sid }) }
function Add-LocalGroupMember { param($SID, $Member) $global:GroupMembers = @($global:GroupMembers) + $Member }
# The listener's permission lists live in two registry values: stand-ins that keep them in memory
$global:DefaultSddl = 'O:SYG:SYD:(A;;CC;;;IU)(A;;0xf03bf;;;SY)(A;;CCSWLOSDRCWDWO;;;LS)(A;;CCLO;;;NS)(A;;0xf03bf;;;BA)(A;;CCWPCR;;;RD)'
$global:OwnSddl = $null
function Get-ListenerSd([string]$Name) { $s = if ($Name -eq 'Security') { $global:OwnSddl } else { $global:DefaultSddl }; if ($s) { New-Object Security.AccessControl.RawSecurityDescriptor $s } }
function Set-ListenerSd($Sd) { $global:OwnSddl = if ($Sd) { $Sd.GetSddlForm('All') } else { $null } }
function Remove-LocalGroupMember { param($SID, $Member) $global:GroupMembers = @($global:GroupMembers | Where-Object { $_ -ne $Member }) }
function How([string]$name) { (Get-RemoteUsers | Where-Object { $_.Name -eq $name }).How }
function Flip([string]$name) { Switch-RemoteUser (Get-RemoteUsers | Where-Object { $_.Name -eq $name }) }
$global:HasGroup = $true; $global:GroupMembers = @('S-1-5-21-1-1002'); $global:Rights = @()
Check 'an administrator, a member of the group and an account that is neither are told apart' ((How 'boss') -eq 'Admin' -and (How 'ann') -eq 'Group' -and (How 'bob') -eq 'No')
Check 'the summary names who may and who may not' ((Format-RemoteUsers) -eq 'boss (administrator), ann; not allowed: bob')
Flip 'bob'
Check 'with the group: allowing an account puts it in the group, not a right of its own' ((How 'bob') -eq 'Group' -and $global:Rights.Count -eq 0)
Flip 'bob'
Check 'and stopping it takes it out again' ((How 'bob') -eq 'No' -and $global:GroupMembers -notcontains 'S-1-5-21-1-1003')
Flip 'boss'
Check 'an administrator is left as it is' ((How 'boss') -eq 'Admin' -and $global:Rights.Count -eq 0)
$global:HasGroup = $false; $global:GroupMembers = @(); $global:Rights = @()
Check 'Windows Home (no group): only the administrator may' ((How 'boss') -eq 'Admin' -and (How 'ann') -eq 'No' -and (How 'bob') -eq 'No')
Check 'the listener has no permission list of its own to begin with' ($null -eq $global:OwnSddl -and @(Get-ListenerSids).Count -eq 0)
Flip 'ann'
Check 'allowing an account gives it the right itself' ((How 'ann') -eq 'Right' -and $global:Rights -contains 'S-1-5-21-1-1002')
Check 'and a place on the listener''s list: the default list plus this account, with user access' ($global:OwnSddl -eq ($global:DefaultSddl + '(A;;CCWPCR;;;S-1-5-21-1-1002)'))
Check 'the rights this script gave are the ones that are not Administrators or the group' ((@(Get-DirectGrants) -join ',') -eq 'S-1-5-21-1-1002')
Flip 'bob'
Check 'a second account is added to the same list' ((How 'bob') -eq 'Right' -and $global:OwnSddl -eq ($global:DefaultSddl + '(A;;CCWPCR;;;S-1-5-21-1-1002)(A;;CCWPCR;;;S-1-5-21-1-1003)'))
Flip 'ann'
Check 'stopping one takes its right and its place away, and leaves the other' ((How 'ann') -eq 'No' -and (How 'bob') -eq 'Right' -and $global:OwnSddl -eq ($global:DefaultSddl + '(A;;CCWPCR;;;S-1-5-21-1-1003)'))
Flip 'bob'
Check 'with the last one gone the listener has no list of its own again' ((How 'bob') -eq 'No' -and $null -eq $global:OwnSddl -and @(Get-DirectGrants).Count -eq 0)
$global:Rights = @('S-1-5-21-1-1002')
Check 'the right alone is not enough: the account counts as not allowed' ((How 'ann') -eq 'No')
Flip 'ann'
Check 'and allowing it completes what is missing' ((How 'ann') -eq 'Right' -and @($global:Rights).Count -eq 1 -and (Get-ListenerSids) -contains 'S-1-5-21-1-1002')
Flip 'ann'

Microsoft.PowerShell.Utility\Write-Host 'X: what Windows Firewall allows (the rules are stand-ins)'
function Get-NetFirewallRule { param($Name, $DisplayName, $ErrorAction) $want = if ($DisplayName) { @('rdpwinst') } else { @($Name) }; return @($global:Rules | Where-Object { $want -contains $_.Name }) }
function FwRule([string]$name, [bool]$enabled) { [pscustomobject]@{ Name = $name; Enabled = $(if ($enabled) { 'True' } else { 'False' }) } }
function FwState($rules) { $global:Rules = @($rules); return (& $realFirewallState) }
$fw = FwState @()
Check 'no Remote Desktop rule of any kind (stock Windows Home): blocked, and said so' (-not $fw.Open -and $fw.Text -match 'no rule lets Remote Desktop in')
$fw = FwState @((FwRule $BuiltinFwRules[0] $true), (FwRule $BuiltinFwRules[1] $true))
Check 'Windows'' own rules on: allowed' ($fw.Open -and $fw.Text -match "Windows' own")
$fw = FwState @((FwRule $BuiltinFwRules[0] $false), (FwRule $BuiltinFwRules[1] $false))
Check 'Windows'' own rules there but off: blocked, and said so' (-not $fw.Open -and $fw.Text -match 'switched off')
$fw = FwState @((FwRule $OwnFwRules[0] $true), (FwRule $OwnFwRules[1] $true))
Check 'only this setup''s rules (Windows Home with it installed): allowed' ($fw.Open -and $fw.Text -match "this setup's own rules")
$fw = FwState @(FwRule 'rdpwinst' $true)
Check 'only the rules RDPWInst left: allowed' ($fw.Open -and $fw.Text -match 'RDPWInst')
Remove-Item function:Get-NetFirewallRule

Microsoft.PowerShell.Utility\Write-Host 'Y: downloading a release (GitHub is a stand-in)'
$payload = Join-Path $tmp 'payload'; New-Item -ItemType Directory -Force -Path (Join-Path $payload 'x64') | Out-Null
Copy-Item (Join-Path $static64 'TermWrap.dll') (Join-Path $payload 'x64\TermWrap.dll')
$zipSrc = Join-Path $tmp 'TermWrap-9.9.zip'; Compress-Archive -Path (Join-Path $payload '*') -DestinationPath $zipSrc
$hash = (Get-FileHash $zipSrc -Algorithm SHA256).Hash
function Get-ReleaseAssets([string]$Release) { $global:AskedAssets++; return $global:Assets }
function Invoke-WebRequest { param($Uri, $OutFile, [switch]$UseBasicParsing) $global:Urls += $Uri; if ($OutFile) { Copy-Item $zipSrc $OutFile } else { return [pscustomobject]@{ Content = $global:SumText } } }
function Asset([string]$name, [string]$sha = '') { [pscustomobject]@{ Name = $name; Sha256 = $(if ($sha) { $sha } else { $null }) } }
function Download([string]$zipName, $assets, [string]$sumText = '') {
    $script:ReleaseZip = $zipName; $global:Assets = @($assets); $global:SumText = $sumText; $global:Urls = @(); $global:AskedAssets = 0; $script:Threw = $null
    try { return (& $realGetRelease 'v9.9') } catch { $script:Threw = $_.Exception.Message }
}
$keepZip = $ReleaseZip; $keepRepo = $ReleaseRepo
$dir = Download 'TermWrap*.zip' @(Asset 'TermWrap-9.9.zip' $hash)
Check 'a zip with a version in its name is found by the pattern' ($null -eq $script:Threw -and ($global:Urls -join ' ') -match '/releases/download/v9\.9/TermWrap-9\.9\.zip$' -and (Test-Path (Join-Path $dir 'x64\TermWrap.dll')))
[void](Download 'TermWrap*.zip' @(Asset 'TermWrap-9.9.zip' ('0' * 64)))
Check 'GitHub''s own SHA-256 of the file is checked: a different file is refused' ($script:Threw -match 'does not match its published SHA-256')
$dir = Download 'TermWrap*.zip' @(Asset 'TermWrap-9.9.zip')
Check 'a release with no checksum at all is still installed (it came over HTTPS)' ($null -eq $script:Threw -and (Test-Path (Join-Path $dir 'x64\TermWrap.dll')) -and -not (($global:Urls -join ' ') -match 'sha256'))
$dir = Download 'TermWrap*.zip' @((Asset 'TermWrap-9.9.zip'), (Asset 'TermWrap-9.9.zip.sha256')) "$hash  TermWrap-9.9.zip"
Check 'a .sha256 file beside the zip is used when the release has one' ($null -eq $script:Threw -and ($global:Urls -join ' ') -match 'TermWrap-9\.9\.zip\.sha256')
[void](Download 'TermWrap*.zip' @((Asset 'TermWrap-9.9.zip'), (Asset 'TermWrap-9.9.zip.sha256')) ('1' * 64))
Check 'and a zip that does not match it is refused' ($script:Threw -match 'does not match its published SHA-256')
[void](Download 'TermWrap*.zip' @(Asset 'Source code.zip'))
Check 'a release without such a zip: said so' ($script:Threw -match 'has no file named like')
$dir = Download 'TermWrap-9.9.zip' @() "$hash  TermWrap-9.9.zip"
Check 'a fixed zip name needs no look at the release, and its .sha256 file is required' ($null -eq $script:Threw -and $global:AskedAssets -eq 0 -and ($global:Urls -join ' ') -match 'TermWrap-9\.9\.zip\.sha256')
[void](Download 'TermWrap-9.9.zip' @() 'not a checksum')
Check 'a fixed name with a bad .sha256 file is refused' ($script:Threw -match 'does not match its published SHA-256')
$script:ReleaseRepo = ''
[void](Download 'TermWrap*.zip' @(Asset 'TermWrap-9.9.zip' $hash))
Check 'no release address in the settings: said so, nothing is fetched' ($script:Threw -match 'has no release address' -and $global:Urls.Count -eq 0)
$script:ReleaseZip = $keepZip; $script:ReleaseRepo = $keepRepo
Remove-Downloads
Remove-Item function:Invoke-WebRequest, function:Get-ReleaseAssets
Check 'the folders of earlier installs to clean come from the settings, plus the install folder' (($WrapperDirs -contains $InstallDir) -and @($WrapperDirs | Where-Object { $_ -like '*\RDP Wrapper' }).Count -eq 1)
Check 'started from a file, that file is the script''s own copy' ((Get-OwnFile) -eq $Script)

Microsoft.PowerShell.Utility\Write-Host 'U: the question before a restart'
function Read-Host { return $global:Typed }
function Get-OtherSessionCount { return 0 }
function Test-InRdpSession { return $false }
function Ask([string]$typed) { $global:Typed = $typed; return (Confirm-Restart 'Installing') }
$script:Interactive = $true
Check 'YES, yes and Yes all mean yes' ((Ask 'YES') -and (Ask 'yes') -and (Ask ' Yes '))
Check 'anything else is a no' (-not (Ask 'y') -and -not (Ask '') -and -not (Ask 'yess') -and -not (Ask 'no'))
$script:Interactive = $false
Check 'an action from a script is not asked' ((Ask 'no') -eq $true)

Microsoft.PowerShell.Utility\Write-Host 'Z: Windows Home has no firewall rule for Remote Desktop: one is added only when asked for'
Run @{ FailRestarts = @(); Problem = $null; Edition = 'Core'; NoFwRules = $true } $static64
Check 'a new install without questions adds no rule' ($State.InstallOk -eq $true -and -not $global:Log.Contains('firewall'))
Run @{ FailRestarts = @(); Problem = $null; Edition = 'Core'; NoFwRules = $true; Firewall = 'Open' } $static64
Check '-Firewall Open adds it, once the engine runs' ($global:Log.IndexOf('firewall') -gt $global:Log.IndexOf('restart#1'))
Run @{ FailRestarts = @(); Problem = $null; Edition = 'Core'; NoFwRules = $true; OwnFwRule = $true } $static64
Check 'a rule that was asked for earlier stays over an install or update' ($global:Log.Contains('firewall'))
Run @{ FailRestarts = @(); Problem = $null; Edition = 'Core'; NoFwRules = $true; OwnFwRule = $true; Firewall = 'Closed' } $static64
Check '-Firewall Closed removes it' (-not $global:Log.Contains('firewall') -and $global:Log.Contains('firewall-removed'))
Run @{ FailRestarts = @(1); Problem = $null; Edition = 'Core'; NoFwRules = $true; Firewall = 'Open' } $static64
Check 'a failed install adds none' (-not $global:Log.Contains('firewall'))
$global:Log.Clear(); $global:Scenario = @{ NoFwRules = $true }
Switch-Firewall
Check 'Settings, 7 switches it on' ($global:Log.Contains('firewall'))
$global:Log.Clear(); $global:Scenario = @{ NoFwRules = $true; OwnFwRule = $true }
Switch-Firewall
Check 'and off again' (-not $global:Log.Contains('firewall') -and $global:Log.Contains('firewall-removed'))
$global:Answers = New-Object System.Collections.Queue
$keepReadLine = ${function:Read-Line}
function Read-Line([string]$Prompt) { if ($global:Answers.Count) { return [string]$global:Answers.Dequeue() }; return '' }
function Ask($answers) { $global:Answers.Clear(); foreach ($a in @($answers)) { $global:Answers.Enqueue($a) }; return (Read-YesNo 'Other computers?') }
Check 'the question takes y and YES for yes' ((Ask 'y') -and (Ask 'YES'))
Check 'n, no, and no answer at all are a no' (-not (Ask 'n') -and -not (Ask 'No') -and -not (Ask @()))
Check 'anything else is asked again' ((Ask @('maybe', 'y')) -and $global:Answers.Count -eq 0)
Set-Item function:Read-Line $keepReadLine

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
