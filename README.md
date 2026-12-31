# TermServ Manager

Several people signed in to one Windows 10 or 11 computer over Remote Desktop at the same time, each with their own desktop.

Windows 10 and 11 normally allow one Remote Desktop session: a second person signing in pushes the first one out. TermServ Manager removes that limit. It is built on [llccd/TermWrap](https://github.com/llccd/TermWrap), which changes the Remote Desktop service in memory each time it starts. Nothing on disk is modified, and there is no table of offsets to keep up to date after every Windows update.

> **Unofficial.** Not affiliated with or endorsed by Microsoft. "Windows" and "Remote Desktop" are Microsoft trademarks. Using more than one Remote Desktop session at a time on Windows 10 or 11 is outside Microsoft's licence terms. Whether to do that is your decision.

[![Build and test](https://github.com/iamromulan/TermServ-Manager/actions/workflows/build.yml/badge.svg)](https://github.com/iamromulan/TermServ-Manager/actions/workflows/build.yml)
[![Compatibility check](https://github.com/iamromulan/TermServ-Manager/actions/workflows/compatibility.yml/badge.svg)](https://github.com/iamromulan/TermServ-Manager/actions/workflows/compatibility.yml)
[![Latest release](https://img.shields.io/github/v/release/iamromulan/TermServ-Manager)](https://github.com/iamromulan/TermServ-Manager/releases/latest)

**Current version: [v0.8](https://github.com/iamromulan/TermServ-Manager/releases/tag/v0.8), the first release.** The engine and the setup are finished and tested. The background service and the GUI that give the project its name are not built yet ([what is planned](#what-is-planned)).

## What you get

- **Several Remote Desktop sessions at once** on Windows 10 and 11: x64, 32-bit and ARM64.
- **No offsets to maintain.** The engine finds the places to change by itself every time the Remote Desktop service starts, so most Windows updates need nothing from you.
- **Windows Home too.** Home has no Remote Desktop host, no firewall rule for it and no way to let a standard account sign in remotely. The setup supplies all three; the firewall rule only when you ask for it.
- **Camera, USB and audio recording redirection on Home and Server editions**, which leave those out. Pro and Enterprise have them already.
- **It fails safely.** If the engine cannot find or apply a change, Remote Desktop keeps working the way stock Windows does, with one session. It does not crash the service.
- **It tells you what it did.** Every start writes a short report to the Windows Event Log, and the setup menu shows it.
- **It updates when you ask.** The setup menu looks for a newer release and installs it over the old one.
- **One small download.** A 1.2 MB zip with one setup file. Nothing else to install: no runtime, no extra DLLs.

## Install

**From the internet.** Open PowerShell and paste:

```
irm https://github.com/iamromulan/TermServ-Manager/releases/latest/download/SetupMenu.cmd | iex
```

It asks for administrator rights, downloads `TermServ-Manager.zip` from the same release, checks its SHA-256 and opens the setup menu.

**Without the internet.** Download `TermServ-Manager.zip` from [Releases](https://github.com/iamromulan/TermServ-Manager/releases), unpack it and double-click `SetupMenu.cmd`.

Either way:

1. Sign in at the computer itself if you can (the console, not a Remote Desktop session).
2. The menu shows what is installed now and the main settings, in colour: green is good, yellow wants a look, red has failed.

   ```
   1) Status
   2) Install / repair
   3) Settings
   4) Uninstall
   5) Update
   6) Exit
   ```

3. Choose **2**. It says what it will install and asks you to type `YES`, because the Remote Desktop service restarts and every Remote Desktop session is disconnected for about half a minute. Programs in those sessions keep running.

The zip holds the files for every architecture. The setup installs the ones this computer needs.

What Install does:

- Removes any earlier RDP Wrapper, TermWrap or TermServ Manager install first, with a backup in `%ProgramData%\TermServ-Manager\backups`.
- Copies the engine to `%ProgramFiles%\TermServ-Manager` and points the Remote Desktop service at it. No reboot. `SetupMenu.cmd` is copied there too, so the menu is still at hand after the download is deleted.
- On Home and Server editions it also installs UmWrap (camera and USB redirection) and EndpWrap (audio recording redirection). EndpWrap is copied into the Windows system folder, because Windows loads it by name; Uninstall removes it again.
- Windows Home has no firewall rule for Remote Desktop, so there Remote Desktop works from the computer itself only. The menu asks during Install whether other computers should be able to connect, and adds two rules of its own only when you say yes. Settings, "Connections from other computers" switches them later, and Uninstall removes them. On the other editions it leaves the firewall alone.
- Checks that the engine is loaded and that Remote Desktop is listening. If not, it puts the stock Windows service back by itself, so a failed install leaves normal single-session Remote Desktop, not a dead one.

**Uninstall** (option 4) goes back to stock Windows. It never turns Remote Desktop off.

**Settings** (option 3) switches Remote Desktop, one session per user, Network Level Authentication and device redirection on or off. Settings controlled by Group Policy are shown as locked. It also has **Who may sign in over Remote Desktop**: the accounts of the computer, each allowed or not. Administrators always are. Allowing another account puts it in the "Remote Desktop Users" group; Windows Home has no such group, so there the account is given what that group would give it.

From a script or a command line, the same actions run without questions:

```
SetupMenu.cmd -Action Status
SetupMenu.cmd -Action Install
SetupMenu.cmd -Action Update
SetupMenu.cmd -Action Uninstall
```

`-Extras All` installs UmWrap and EndpWrap on any edition and `-Extras None` on none. `-Source 'C:\some folder'` takes the DLLs from that folder. `-Firewall Open` adds the firewall rule on Windows Home and `-Firewall Closed` removes it; without it nothing changes, and a new install adds none.

To check a download: the SHA-256 of the zip is on its release page, and each release carries a build record you can verify with `gh attestation verify TermServ-Manager.zip --repo iamromulan/TermServ-Manager`.

## Updating TermServ Manager

Every file says what it is. Each DLL of a release carries the release tag as its product version (right-click, Properties, Details) and the commit it was built from, and `SetupMenu.cmd` carries the tag of the release it came with. The setup menu and the Status page show the installed version.

A build that is not a release (one you built yourself, or a test build) is a **development build**. It says so: its product version is not a release tag but how far it is from one, for example `v0.8-7-g306b5f12`. Development builds are outside the release numbering.

**Update** (option 5) asks GitHub which releases exist and compares the latest with what is installed. If there is a newer one, it asks first, then downloads it, checks its SHA-256 and lets the new release's own `SetupMenu.cmd` install it over the old one. UmWrap and EndpWrap stay installed if they were, and are not added if they were not. Like Install, it restarts the Remote Desktop service, so Remote Desktop sessions are disconnected for a moment.

What counts as newer is decided by date, for every build: **the latest release is newer when it was published after the build you have installed was made**, and not otherwise. That goes for a release and for a development build alike; the version number plays no part, and neither does whether a release is marked as a pre-release. The latest release is simply the one published last. If it is the one you have, you are up to date.

Nothing checks or updates by itself. That comes with the service and the tray icon.

From a script:

```
SetupMenu.cmd -Action CheckUpdate
SetupMenu.cmd -Action Update
SetupMenu.cmd -Action Update -Tag v0.8
```

`CheckUpdate` only looks: it changes nothing, needs no administrator rights, and ends with exit code 2 when an update is available and 0 when not. `Update` installs the latest release if it is newer and does nothing otherwise. `Update -Tag` installs exactly that release, whatever is installed now, so it also goes back to an older one.

**Coming from a pre-release** (both are withdrawn): v0.8.0-pre.2 finds this release with its own Update option. v0.8.0-pre.1 has no Update option: run the install command above and choose Install, which replaces whatever is there.

## After a Windows update

A Windows update can replace `termsrv.dll`, the file the engine works on. Usually the engine finds its places again and nothing changes for you. To be sure, run `SetupMenu.cmd` and look at the "Engine report" line, or open Event Viewer, Windows Logs, Application, source `TermWrap`:

| Event | Meaning |
|---|---|
| 1 | Every change was applied. Several sessions work. |
| 2 | Some changes were not found. The report names each one and why. Remote Desktop works, but some of what TermServ Manager adds may not. |
| 3 | The search failed and nothing was changed. Remote Desktop works as stock Windows. |
| 11, 12, 13 | The same three for UmWrap (camera and USB redirection). |
| 22, 23 | EndpWrap (audio recording redirection) could not apply its change. It writes nothing when all is well. |

If a new Windows build breaks something, the table under [Compatibility](#compatibility) usually shows it first, because Insider builds are checked ahead of release. Please [open an issue](https://github.com/iamromulan/TermServ-Manager/issues) with the report text and the `termsrv.dll` version from the Status page.

## If something goes wrong

- **Remote Desktop stopped working after an install.** The setup puts stock Windows back by itself when its own checks fail. If you ever need to do it by hand, sign in at the computer and run `SetupMenu.cmd`, option 4.
- **An antivirus removed `TermWrap.dll`.** Antivirus products sometimes flag Remote Desktop wrappers. Without the file the Remote Desktop service cannot start: sign in at the computer and run Uninstall to get stock Remote Desktop back, then decide whether to allow the file. Microsoft Defender has not flagged it in testing.
- **Someone cannot sign in: "not authorized for remote login".** Only administrators and accounts you have allowed may sign in over Remote Desktop. Allow the account under Settings, "Who may sign in over Remote Desktop". On Windows Home this is the only place to do it.
- **It is installed, but other computers cannot connect.** The Status page has a "Windows Firewall" line that says whether Remote Desktop is let in. On Windows Home there is no rule until you ask for one: Settings, "Connections from other computers". On the other editions switching Remote Desktop on under Settings enables Windows' own.
- **A second sign-in takes over the first.** Check the Status page: the engine report should say every change was applied. Then check Settings: "One session per user" ON means the *same account* signing in again takes over its own session; different accounts each get their own.

## Compatibility

Does the engine find its changes in current Windows builds? A scheduled job checks and keeps this table up to date.

<!-- compatibility:start -->
| Channel | Status |
|---|---|
| Released Windows 10 and 11 | ✅ 10 of 10 checked builds: all patches found |
| Insider Preview | ✅ 4 of 4 checked builds: all patches found. 3 more could not be checked |

Details per build: [COMPATIBILITY.md](COMPATIBILITY.md). This table is updated by a scheduled check; "found" means the patch search succeeded on that build's `termsrv.dll`, not that it was tested live.
<!-- compatibility:end -->

That table is for 64-bit (x64) Windows. The 32-bit and ARM64 files are checked on every change against the Windows builds listed under [How it is tested](#how-it-is-tested).

## How it is tested

What is proven, and what is not, as of v0.8:

| | x64 | 32-bit | ARM64 |
|---|---|---|---|
| Changes found in pinned Windows files, on every change | 24 builds, Windows 10 1809 to Insider | 11 builds, Windows 10 1809 onward | 15 builds, Windows 10 to Windows 11 24H2 |
| Installed from the release zip on a real Windows, then uninstalled | Every change and every release: Windows Server 2025. By hand with v0.8: Windows 11 Home, 2026-12-27 | By hand with v0.8: Windows 10 LTSC 2021, 2026-12-27 | Every change and every release: Windows 11 |
| Installed by the setup downloading the release itself | Every release | By hand with v0.8, 2026-12-27 | Every release |
| Updated in place with `-Action Update` | Every release (to itself). By hand: Windows 11 Home, 2026-12-27 | By hand, 2026-12-27: an older build found a newer release and updated to it; v0.8 to itself | Every release (to itself) |
| Two different users signed in over Remote Desktop at once | Yes, 2026-12-26: Windows 11 Home, an administrator and a standard account (a build two days before v0.8) | Yes, 2026-12-25 (the first pre-release) | Not yet shown by a test |
| The menu itself, driven like a person would (answers fed in) | Windows 11 Home, 2026-12-26: settings, who may sign in, uninstall | Yes, 2026-12-26: install, settings, repair, update, uninstall | Not yet |
| In daily use | A Windows 11 Enterprise server since 2026-12-20 | No | No |

Notes:

- **The pinned builds** are 50 real copies of `termsrv.dll`, `umrdp.dll` and `rdpendp.dll`, downloaded from Microsoft on each run. For each one the test knows exactly which bytes should change.
- **The real installs** check the things only a running Windows can show: the Remote Desktop service starts with the engine loaded, the engine reports every change applied from inside the service, UmWrap does the same inside its service, EndpWrap loads into 64-bit and 32-bit programs, and Uninstall leaves nothing behind.
- **The two-user tests.** On stock 32-bit Windows 10 the second user was turned away; with TermServ Manager both stayed signed in. Stock Windows 11 Home accepts no Remote Desktop connection at all; with TermServ Manager two users were signed in at once, the second one a standard account allowed through the Settings menu. The Home test ran on a customised Windows 11 25H2 image (its Windows files carry valid Microsoft signatures), not on an untouched Microsoft image.

Not tested yet: recording audio, or using a camera or USB device, through a session (the changes that allow it are applied and checked, the devices themselves are not); two remote users at once on ARM64; Windows 10 1809 32-bit on a real machine.

## What is planned

Roughly in this order:

1. A Windows service that watches the engine, repairs its setting if Windows resets it, and falls back to stock when something is wrong.
2. A check before you reboot: test a `termsrv.dll` that Windows Update has staged, before it goes live.
3. An automatic check for a newer release (today the setup menu checks when you ask it to).
4. One GUI with a tray icon: status, sessions, settings, logs, install and uninstall.

The aims behind it:

- **Self-contained.** No ini file, no offset downloads, no symbol servers, no third-party download sites. Everything is built from the source in this repository and needs nothing beyond what ships with Windows.
- **One app.** A service that keeps several sessions working, plus one GUI and tray icon to install it, watch it and configure it.
- **Fails loudly.** If a Windows update changes `termsrv.dll` in a way the engine cannot handle, say so clearly, ideally before the reboot.

## How it works

Three small DLLs, each standing in front of one part of Windows:

- **TermWrap** is loaded by the Remote Desktop service in place of `termsrv.dll`. It loads the real `termsrv.dll`, searches it for six places (the session limit, the one-session-per-user rule, a licence type check, a check on which kinds of connection are allowed, the device redirection settings and a set of licensing flags), and changes them in memory. It finds them by the names Windows keeps in the file for its own logging, not by fixed addresses. It first finds everything, then applies everything, and reads each change back.
- **UmWrap** does the same for `umrdp.dll`, which decides whether camera and USB redirection are allowed.
- **EndpWrap** does it for `rdpendp.dll`, which decides whether audio recording redirection is allowed. Windows loads this one into every program that uses remote audio, so it is built to stay out of the way. On ARM64 it is a single file that loads into both ARM64 and x64 programs.

The setup changes a few registry values to put them in place and changes them back on Uninstall. No Windows file is modified on disk, so the files keep their Microsoft signatures.

## Working with upstream TermWrap

The engine is [TermWrap v0.7](https://github.com/llccd/TermWrap/releases/tag/v0.7) with its full history, plus the changes made here. Improvements to it are meant to go back to [llccd/TermWrap](https://github.com/llccd/TermWrap), not to stay here.

- The [`core-only`](https://github.com/iamromulan/TermServ-Manager/tree/core-only) branch is upstream's `master` plus only the changes that make sense for TermWrap itself: the safety fixes, the reports, the 32-bit and ARM64 work, the static build and the setup file. It keeps upstream's layout, style and build targets.
- `main` is `core-only` plus what is specific to TermServ Manager: its name and install folder, the tests, the automatic checks, the releases, and later the service and GUI.
- Engine and setup changes are written on `core-only` first and offered upstream in a pull request ([#17](https://github.com/llccd/TermWrap/pull/17)), as a clean series of commits with the same content.

## Building

Requires Visual Studio 2022 (toolset v143) with the *Desktop development with C++* workload.

```
git clone --recursive https://github.com/iamromulan/TermServ-Manager.git
```

**x64.** From an *x64 Native Tools Command Prompt for VS 2022*, in the repository folder:

```
msbuild zydis\msvc\Zydis.sln /p:Configuration="Release MD DLL" /p:Platform=X64
msbuild TermWrap.sln /p:Configuration=Release /p:Platform=x64
```

That is upstream TermWrap's normal build: `x64\Release\TermWrap.dll`, which needs `Zydis.dll` (from `zydis\msvc\bin\ReleaseX64`) and the Visual C++ Redistributable.

**The static build**, which is what releases use. Run these two as well. The result in `x64\ReleaseStatic\` has Zydis and the C runtime built in, so each DLL stands alone:

```
msbuild zydis\msvc\zydis\Zydis.vcxproj /p:Configuration="Release MT" /p:Platform=x64 /p:OutDir=..\bin\ReleaseX64MT\
msbuild TermWrap.sln /p:Configuration=Release /p:Platform=x64 /p:StaticZydis=true
```

**32-bit.** The same four commands with `X86` for Zydis.sln, `Win32` for the other three, and `ReleaseX86MT` as the folder. The output is in `Release\` and `ReleaseStatic\`.

**ARM64.** On an ARM64 machine, or with the ARM64 build tools installed. These projects do not use Zydis:

```
powershell -ExecutionPolicy Bypass -File TermWrap\gen_version.ps1 -OutPath TermWrap\version.h
msbuild TermWrapARM64\TermWrapARM64.vcxproj /p:Configuration=Release /p:Platform=ARM64 /p:SolutionDir=%CD%\ /p:StaticZydis=true
msbuild UmWrapARM64\UmWrapARM64.vcxproj /p:Configuration=Release /p:Platform=ARM64 /p:SolutionDir=%CD%\ /p:StaticZydis=true
msbuild EndpWrapARM64\EndpWrapARM64.vcxproj /p:Configuration=Release /p:Platform=ARM64EC /p:SolutionDir=%CD%\ /p:StaticZydis=true
```

`setup\SetupMenu.cmd` run from the repository installs from these build folders, the static build first.

**Tests** that are safe on any machine, after the x64 and 32-bit builds:

```
powershell -ExecutionPolicy Bypass -File tests\Setup-Tests.ps1
powershell -ExecutionPolicy Bypass -File tests\Patch-Regression.ps1
powershell -ExecutionPolicy Bypass -File tests\Load-Check.ps1
```

## What's in the repo

| Path | What it is |
|---|---|
| `TermWrap/` | The engine: the DLL loaded by the Remote Desktop service (x86/x64). It finds and applies the `termsrv.dll` changes at runtime. |
| `TermWrapARM64/` | The same for ARM64. |
| `UmWrap/`, `UmWrapARM64/` | Wrapper for `UmRdpService` that turns on camera and USB redirection on Home and Server editions. |
| `EndpWrap/`, `EndpWrapARM64/` | Wrapper for `rdpendp.dll` that turns on audio recording redirection on Home and Server editions. The ARM64 one is a single ARM64X file that loads into both ARM64 and x64 programs. |
| `TermWrapTest/`, `UmWrapTest/` | Upstream's test harnesses. |
| `zydis/` | [Zydis](https://github.com/zyantific/zydis) disassembler (git submodule). |
| `setup/` | `SetupMenu.cmd`, the setup menu: one file that is both a `.cmd` to double-click and a PowerShell script. The same file is on `core-only` with TermWrap's names in its settings block. |
| `tests/` | `Setup-Tests.ps1` (the setup: installing, updating by date, the firewall, who may sign in, with the registry, services, system folders, accounts and GitHub replaced by stand-ins), `Patch-Regression.ps1` (changed bytes against the builds pinned in `tests/corpus`, for all three wrappers and architectures), `Matcher-Tests.cpp` (about 2,000 generated code shapes for the register-independent changes), `Load-Check.ps1` (the built EndpWrap loaded into 64-bit and 32-bit processes), `Arm64-Check.ps1` (the same checks on an ARM64 machine). `Live-Install.ps1` runs `SetupMenu.cmd` for real, against the Remote Desktop service, and is for throwaway machines only. |
| `Static.props` | Settings for the static build. |
| `tools/Compatibility/` | The scheduled compatibility check that writes `COMPATIBILITY.md` and the table above. |
| `tools/PatchCheck/` | `Build-PatchCheck.ps1` builds `patchdiff` for the compatibility check. `patchdiff`: shows exactly which bytes a wrapper changes in a DLL, without touching the running system. `loaddiff`: loads a built wrapper into a real process and shows what it changed there. |
| `tools/Package/` | `New-Package.ps1`: puts the release zip together from what the build machines produced. |
| `.github/workflows/` | `build.yml`: build, test, package, install from the package, and for a version tag publish the release and install it once more from the internet. `compatibility.yml`: the scheduled check. |

## Contributors

- [iamromulan](https://github.com/iamromulan): TermServ Manager
- [llccd](https://github.com/llccd): TermWrap, the engine this is built on
- bobo and [Black-Seraph](https://github.com/Black-Seraph): TermWrap

## Credits

TermServ Manager stands on the work of many people:

- **[llccd](https://github.com/llccd)**: author of [TermWrap](https://github.com/llccd/TermWrap), the engine this project is built on, and of [RDPWrapOffsetFinder](https://github.com/llccd/RDPWrapOffsetFinder), whose offset-search approach TermWrap builds in. Without TermWrap this project would not exist.
- **TermWrap contributors**: [Black-Seraph](https://github.com/Black-Seraph) (also of [DuoStream](https://github.com/DuoStream/Duo)) and bobo.
- **[Zydis](https://github.com/zyantific/zydis) / [Zycore](https://github.com/zyantific/zycore-c)** by Florian Bernd and Joel Höner ([zyantific](https://github.com/zyantific)): the x86/x64 disassembler TermWrap uses to locate the places to change. MIT licensed.
- **[Stas'M / binarymaster](https://github.com/stascorp/rdpwrap)**: creator of the original **RDP Wrapper Library**, which started it all. Thanks also to **Fusix** for its C++ port.
- **[asmtron](https://github.com/asmtron/rdpwrap)**: kept RDP Wrapper alive for years with ini updates, autoupdate and autogeneration.
- **[sebaxakerhtc](https://github.com/sebaxakerhtc/rdpwrap.ini)**, **affinityv** and the community who maintain `rdpwrap.ini` offsets for every new Windows build.
- **[Winbindex](https://winbindex.m417z.com/)** by m417z: the index of Windows files the compatibility check uses to learn which `termsrv.dll` builds exist.

## License

[MIT](LICENSE), the same as TermWrap. Zydis and Zycore keep their own MIT licences in their submodules.
