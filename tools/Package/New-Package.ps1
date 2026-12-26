<#
    Builds the release zip: one zip for every architecture.

    -Parts  one or more folders that hold the dlls under their release names
            (TermWrap-x64.dll, UmWrap-x64.dll, EndpWrap-x64.dll, and the same for x86 and arm64).
            CI collects them from the x64 and the ARM64 build machines.
    -Out    where the zip, its .sha256, SetupMenu.cmd and SHA256SUMS.txt are written.

    The zip holds the nine dlls, SetupMenu.cmd, LICENSE and a short README.txt. Its name comes
    from the settings block of setup\SetupMenu.cmd (ReleaseZip), which is also where the script
    looks when it installs from the internet.

    Every dll is checked before it goes in: right architecture, no dll of its own to install
    (the static build), and for a release (-Version v1.2.3) a product version that is that tag. A missing or wrong file stops the packaging, unless -Architectures names
    fewer architectures (for a local trial without an ARM64 build).

    Run: powershell -ExecutionPolicy Bypass -File tools\Package\New-Package.ps1 -Parts <folders> -Out <folder>
#>
param(
    [Parameter(Mandatory)][string[]]$Parts,
    [Parameter(Mandatory)][string]$Out,
    [string[]]$Architectures = @('x64', 'x86', 'arm64'),
    [string]$Version,
    [string]$Repo
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
if (-not $Repo) { $Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }
$script = Join-Path $Repo 'setup\SetupMenu.cmd'
$text = [IO.File]::ReadAllText($script)
if ($text -notmatch "ReleaseZip\s*=\s*'([^']+)'") { throw 'ReleaseZip is not in the settings block of SetupMenu.cmd.' }
$zipName = $Matches[1]
if ($text -notmatch "ProductName\s*=\s*'([^']+)'") { throw 'ProductName is not in the settings block of SetupMenu.cmd.' }
$product = $Matches[1]
if ($text -notmatch "ReleaseRepo\s*=\s*'([^']+)'") { throw 'ReleaseRepo is not in the settings block of SetupMenu.cmd.' }
$releaseRepo = $Matches[1]

$machine = @{ x64 = 0x8664; x86 = 0x014C; arm64 = 0xAA64 }
function Get-PeMachine([string]$Path) {
    $b = [IO.File]::ReadAllBytes($Path)
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    return [int][BitConverter]::ToUInt16($b, $pe + 4)
}

$stage = Join-Path $Out 'zip'
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
$problems = @()
foreach ($arch in $Architectures) {
    foreach ($w in 'TermWrap', 'UmWrap', 'EndpWrap') {
        $name = "$w-$arch.dll"
        $found = $Parts | ForEach-Object { Join-Path $_ $name } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if (-not $found) { $problems += "$name is missing"; continue }
        $m = Get-PeMachine $found
        if ($m -ne $machine[$arch]) { $problems += ('{0} is machine type 0x{1:X4}, not {2}' -f $name, $m, $arch); continue }
        # (the build jobs check the import tables with dumpbin; this is a second look at the two
        # dlls a non-static build would need. The engine itself names msvcrt.dll, so not that one.)
        $imports = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($found))
        foreach ($dep in 'Zydis.dll', 'VCRUNTIME') {
            if ($imports.IndexOf($dep, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $problems += "$name needs $dep (not the static build)" }
        }
        # A release must be made of builds of exactly its tag: the dll's product version is what
        # the setup script later compares with the releases to decide about an update.
        if ($Version -match '^v\d[\w.-]*$') {
            $says = ([string](Get-Item -LiteralPath $found).VersionInfo.ProductVersion).Trim()
            if ($says -ne $Version) { $problems += "$name says it is '$says', not $Version (it was not built from the tag)" }
        }
        Copy-Item -LiteralPath $found -Destination (Join-Path $stage $name)
    }
}
if ($problems.Count) { throw "The package is not complete:`n  " + ($problems -join "`n  ") }

# A release (a version tag) gets its tag written into the script's settings block: that copy
# downloads the release it came with. Any other build keeps the empty value (the newest release).
$stamped = Join-Path $Out 'SetupMenu.cmd'
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$scriptText = $text
if ($Version -match '^v\d[\w.-]*$') {
    if ($scriptText -notmatch "ReleaseTag\s*=\s*''") { throw "ReleaseTag = '' is not in the settings block of SetupMenu.cmd." }
    $scriptText = [regex]::Replace($scriptText, "(ReleaseTag\s*=\s*)''", "`$1'$Version'", 1)
}
[IO.File]::WriteAllText($stamped, $scriptText, (New-Object Text.ASCIIEncoding))
Copy-Item -LiteralPath $stamped -Destination $stage
Copy-Item -LiteralPath (Join-Path $Repo 'LICENSE') -Destination (Join-Path $stage 'LICENSE.txt')
$ver = if ($Version) { " $Version" } else { '' }
$readme = @"
$product$ver
https://github.com/$releaseRepo

Unofficial. Not affiliated with Microsoft. Using more than one Remote Desktop session at a time on
Windows 10 or 11 is outside Microsoft's licence terms; that is your decision to make.

To install: double-click SetupMenu.cmd and choose "Install / repair". It asks for administrator
rights, picks the files for this computer (64-bit, 32-bit or ARM64) and restarts the Remote Desktop
service, which disconnects Remote Desktop sessions for about half a minute.

To remove it again: SetupMenu.cmd, "Uninstall". Windows goes back to how it was.

What is in this folder
  SetupMenu.cmd         the setup menu (status, install, settings, uninstall)
  TermWrap-<arch>.dll   the engine: several Remote Desktop sessions at once
  UmWrap-<arch>.dll     camera and USB redirection, for Home and Server editions
  EndpWrap-<arch>.dll   audio recording redirection, for Home and Server editions
  <arch> is x64 (most computers), x86 (32-bit Windows 10) or arm64. The menu installs only what
  this computer needs.

If an antivirus removes TermWrap.dll, the Remote Desktop service cannot start: sign in at the
computer itself and run "Uninstall" to get Remote Desktop back.
"@
[IO.File]::WriteAllText((Join-Path $stage 'README.txt'), ($readme -replace "`r?`n", "`r`n"), (New-Object Text.ASCIIEncoding))

$zip = Join-Path $Out $zipName
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip
$hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
[IO.File]::WriteAllText("$zip.sha256", "$hash  $zipName`n", (New-Object Text.ASCIIEncoding))
# SetupMenu.cmd (written above) is also published by itself: it is what "irm ... | iex" fetches
$sums = @(Get-ChildItem -LiteralPath $stage -File | Sort-Object Name) + @(Get-Item -LiteralPath $zip) |
    ForEach-Object { '{0}  {1}' -f (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash, $_.Name }
[IO.File]::WriteAllText((Join-Path $Out 'SHA256SUMS.txt'), (($sums -join "`n") + "`n"), (New-Object Text.ASCIIEncoding))
Remove-Item $stage -Recurse -Force

"Package: $zip ({0:N0} bytes)" -f (Get-Item $zip).Length
"SHA-256: $hash"
$sums | ForEach-Object { "  $_" }
