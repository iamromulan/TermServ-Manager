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

Microsoft.PowerShell.Utility\Write-Host 'Q: versions'
Check 'v1.2.3 is newer than v1.2.2' ((Compare-Version 'v1.2.3' 'v1.2.2') -eq 1)
Check 'numbers are compared as numbers: v0.10.0 is newer than v0.9.0' ((Compare-Version 'v0.10.0' 'v0.9.0') -eq 1)
Check 'a pre-release is older than its release' ((Compare-Version 'v0.8.0-pre.1' 'v0.8.0') -eq -1)
Check 'pre.2 is newer than pre.1, and pre.10 than pre.9' ((Compare-Version 'v0.8.0-pre.2' 'v0.8.0-pre.1') -eq 1 -and (Compare-Version 'v0.8.0-pre.10' 'v0.8.0-pre.9') -eq 1)
Check 'a release is newer than a pre-release of an earlier version' ((Compare-Version 'v0.8.0' 'v0.7.9-pre.5') -eq 1)
Check 'the same version is the same; v0.7 counts as v0.7.0' ((Compare-Version 'v0.8.0' 'v0.8.0') -eq 0 -and (Compare-Version 'v0.7' 'v0.7.0') -eq 0)
Check 'a name that is no version cannot be compared' ($null -eq (Compare-Version 'Unknown' 'v0.8.0') -and $null -eq (Compare-Version 'v0.8.0' 'nightly'))
$v = Get-DllVersion (Join-Path $static64 'TermWrap.dll')
# Built from a tag it is that tag; otherwise "v1.2.3-4-gabcdef12", or "Unknown" where the build
# had no tags to look at (a branch build in CI)
Check 'a built dll says what it was built from, and the commit' (($v.Tag -match '^v\d' -or $v.Tag -eq 'Unknown') -and $v.Commit -match '^[0-9a-f]{8}$')
Check 'and when it was built' ($v.Built -is [DateTime] -and $v.Built -gt [DateTime]::UtcNow.AddYears(-1) -and $v.Built -le [DateTime]::UtcNow.AddDays(1))
Check 'the name of a development build is not a version' ($null -eq (ConvertTo-Version 'v0.8.0-3-gabcdef12') -and $null -eq (ConvertTo-Version 'v0.8.0-pre.1-12-g0123abcd') -and $null -ne (ConvertTo-Version 'v0.8.0-pre.1'))
$t = New-Object DateTime 2026, 12, 25, 20, 27, 40, ([DateTimeKind]::Utc)
Check 'dates from GitHub are read as UTC, in both forms it uses' ((ConvertTo-UtcDate '2026-12-25T20:27:40Z') -eq $t -and (ConvertTo-UtcDate 'Fri, 25 Dec 2026 20:27:40 GMT') -eq $t -and $null -eq (ConvertTo-UtcDate '') -and $null -eq (ConvertTo-UtcDate 'soon'))
Check 'a missing dll has no version' ($null -eq (Get-DllVersion (Join-Path $tmp 'nothing.dll')))

Microsoft.PowerShell.Utility\Write-Host 'R: is there an update?'
function Get-ReleaseTags { $global:Asked++; return $global:Releases }
function Day([string]$d) { if ($d) { return [DateTime]::SpecifyKind([DateTime]::ParseExact($d, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture), [DateTimeKind]::Utc) } }
function Get-InstalledVersion { if ($global:Installed) { [pscustomobject]@{ Tag = $global:Installed; Commit = '0badc0de'; Built = (Day $global:Built); IsRelease = [bool](ConvertTo-Version $global:Installed) } } }
function Rel([string]$t, [bool]$pre = $false, [string]$published = '') { [pscustomobject]@{ Tag = $t; Pre = $pre; Published = (Day $published) } }
function State([string]$installed, $releases, [string]$built = '') { $global:Installed = $installed; $global:Built = $built; $global:Releases = @($releases); $global:Asked = 0; return Get-UpdateState }
$s = State '' @(Rel 'v0.8.0')
Check 'nothing installed: says so, and does not ask GitHub' ($s.Result -eq 'NotInstalled' -and $global:Asked -eq 0)
$s = State 'v0.8.0-pre.1' @((Rel 'v0.8.0-pre.1' $true), (Rel 'v0.8.0-pre.2' $true))
Check 'on a pre-release, a newer pre-release is an update' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.8.0-pre.2')
$s = State 'v0.8.0-pre.2' @((Rel 'v0.8.0-pre.1' $true), (Rel 'v0.8.0-pre.2' $true))
Check 'on the newest pre-release: up to date' ($s.Result -eq 'UpToDate')
$s = State 'v0.8.0-pre.2' @((Rel 'v0.8.0-pre.2' $true), (Rel 'v0.8.0'))
Check 'on a pre-release, its full release is an update' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.8.0')
$s = State 'v0.8.0' @((Rel 'v0.8.0'), (Rel 'v0.9.0-pre.1' $true))
Check 'on a full release, a pre-release is named but is not the update' ($s.Result -eq 'UpToDate' -and $s.NewerPre -eq 'v0.9.0-pre.1')
$s = State 'v0.8.0' @((Rel 'v0.8.1'), (Rel 'v0.10.0'), (Rel 'v0.9.0'), (Rel 'v0.8.0'), (Rel 'not-a-version'))
Check 'the highest version wins, wherever it is in the list' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.10.0' -and -not $s.NewerPre)
$s = State 'v0.9.0' @((Rel 'v0.8.0'), (Rel 'v0.8.1'))
Check 'an install newer than every release is left alone' ($s.Result -eq 'UpToDate')
$s = State 'v0.7' @((Rel 'v0.8.0-pre.1' $true))
Check 'no full release yet: says so and names the pre-release' ($s.Result -eq 'NoRelease' -and $s.NewerPre -eq 'v0.8.0-pre.1')
$s = State 'v0.9.0' @((Rel 'v0.9.0' $false '2026-03-01')) '2026-01-01'
Check 'a build of a release is compared by version, whatever the dates say' ($s.Result -eq 'UpToDate')

Microsoft.PowerShell.Utility\Write-Host 'T: a development build is compared by date, not by number'
$s = State 'v0.7-34-g45e86244' @((Rel 'v0.8.0' $false '2026-07-01')) '2026-06-01'
Check 'built before the newest release was published: the release is newer' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.8.0' -and -not $s.IsRelease)
$s = State 'v0.7-34-g45e86244' @((Rel 'v0.8.0' $false '2026-07-01')) '2026-08-01'
Check 'built after it: nothing newer' ($s.Result -eq 'UpToDate')
$s = State 'v0.9.0-3-gabcdef12' @((Rel 'v0.8.0' $false '2026-07-01')) '2026-06-01'
Check 'the number in its name does not count: an older build named after a higher tag still gets the release' ($s.Result -eq 'Newer' -and $s.Newest -eq 'v0.8.0')
$s = State 'v0.8.0-3-gabcdef12' @((Rel 'v0.8.0' $false '2026-07-01'), (Rel 'v0.9.0' $false '2026-09-01'), (Rel 'v0.8.1' $false '2026-10-01')) '2026-09-15'
Check 'it is compared with the highest release, not the one published last' ($s.Result -eq 'UpToDate' -and $s.Newest -eq 'v0.9.0')
$s = State 'Unknown' @((Rel 'v0.8.0' $false '2026-07-01')) '2026-06-01'
Check 'a build that names no tag at all is a development build too' ($s.Result -eq 'Newer' -and -not $s.IsRelease)
$s = State 'v0.8.0-3-gabcdef12' @((Rel 'v0.8.0' $false '2026-07-01'))
Check 'a build without a date: cannot be told' ($s.Result -eq 'Unknown' -and $s.Newest -eq 'v0.8.0')
$s = State 'v0.8.0-3-gabcdef12' @((Rel 'v0.8.0')) '2026-06-01'
Check 'a release without a date: cannot be told' ($s.Result -eq 'Unknown')
$s = State 'v0.8.0-3-gabcdef12' @((Rel 'v0.8.0-pre.1' $true '2026-07-01')) '2026-06-01'
Check 'only a pre-release exists: no release to move to, the pre-release is named' ($s.Result -eq 'NoRelease' -and $s.NewerPre -eq 'v0.8.0-pre.1')
$s = State 'v0.8.0-3-gabcdef12' @((Rel 'v0.8.0' $false '2026-07-01'), (Rel 'v0.9.0-pre.1' $true '2026-07-15')) '2026-08-01'
Check 'a pre-release older than the build is not named' ($s.Result -eq 'UpToDate' -and -not $s.NewerPre)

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
Set-FakeRelease 0
$global:HasUm = $true; $global:HasEndp = $false
[void](State 'v0.8.0-pre.1' @((Rel 'v0.8.0-pre.1' $true), (Rel 'v0.8.0-pre.2' $true)))
Main 'Update'
Check 'the newer release is fetched' ($global:Fetched -eq 'v0.8.0-pre.2')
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
[void](State 'v0.8.0-pre.2' @((Rel 'v0.8.0-pre.1' $true), (Rel 'v0.8.0-pre.2' $true)))
Main 'Update'
Check 'already the newest: nothing is fetched, and that is a success' ($null -eq $global:Fetched -and $State.ExitCode -eq 0)
Main 'Update' 'v0.8.0-pre.1'
Check 'a release named with -Tag is installed even when it is older' ($global:Fetched -eq 'v0.8.0-pre.1' -and $State.InstallOk -eq $true -and $State.ExitCode -eq 0)
[void](State 'v0.7-34-g45e86244' @((Rel 'v0.8.0' $false '2026-07-01')) '2026-06-01')
Main 'Update'
Check 'a development build older than the release is updated to it' ($global:Fetched -eq 'v0.8.0' -and $State.ExitCode -eq 0)
Main 'CheckUpdate'
Check 'and CheckUpdate says so (exit code 2)' ($State.ExitCode -eq 2)
[void](State 'v0.7-34-g45e86244' @((Rel 'v0.8.0' $false '2026-07-01')) '2026-08-01')
Main 'Update'
Check 'a development build newer than the release is left alone' ($null -eq $global:Fetched -and $State.ExitCode -eq 0)
[void](State 'v0.7-34-g45e86244' @((Rel 'v0.8.0')) '2026-06-01')
Main 'Update'
Check 'when it cannot be told which is newer, nothing is replaced without -Tag' ($null -eq $global:Fetched -and $State.ExitCode -eq 2)
[void](State '' @((Rel 'v0.8.0')))
Main 'Update'
Check 'not installed: Update refuses' ($null -eq $global:Fetched -and $State.ExitCode -eq 1)
Main 'Update' 'v0.8.0'
Check 'not installed: Update -Tag refuses too' ($null -eq $global:Fetched -and $State.ExitCode -eq 1)
function Test-Admin { return $false }
[void](State 'v0.8.0-pre.1' @((Rel 'v0.8.0-pre.1' $true), (Rel 'v0.8.0-pre.2' $true)))
Main 'CheckUpdate'
Check 'CheckUpdate needs no administrator rights; exit code 2 means an update is available' ($State.ExitCode -eq 2 -and $null -eq $global:Fetched)
[void](State 'v0.8.0-pre.2' @((Rel 'v0.8.0-pre.2' $true)))
Main 'CheckUpdate'
Check 'CheckUpdate: exit code 0 when up to date' ($State.ExitCode -eq 0)
function Get-ReleaseTags { throw 'no network' }
Main 'CheckUpdate'
Check 'CheckUpdate: GitHub cannot be reached is a failure, not "up to date"' ($State.ExitCode -eq 1)
$script:Action = 'Status'; $script:AskedTag = ''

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
