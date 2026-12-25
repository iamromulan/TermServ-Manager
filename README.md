# TermServ Manager

**Unofficial** multi-session RDP for Windows 10/11, built on [llccd/TermWrap](https://github.com/llccd/TermWrap). It patches `termsrv.dll` in memory at runtime, with no ini file and no offset tables, and is growing into a background service with a single GUI and a tray app.

> Not affiliated with or endorsed by Microsoft. "Windows" and "Remote Desktop" are Microsoft trademarks. Allowing several concurrent RDP sessions on a client edition of Windows may not be permitted by your Windows licence. Check your own licensing before you deploy this.

## Compatibility

Does the engine find its patches in current Windows builds? A scheduled job checks and keeps this table up to date.

[![Compatibility check](https://github.com/iamromulan/TermServ-Manager/actions/workflows/compatibility.yml/badge.svg)](https://github.com/iamromulan/TermServ-Manager/actions/workflows/compatibility.yml)
[![Build and test](https://github.com/iamromulan/TermServ-Manager/actions/workflows/build.yml/badge.svg)](https://github.com/iamromulan/TermServ-Manager/actions/workflows/build.yml)

<!-- compatibility:start -->
| Channel | Status |
|---|---|
| Released Windows 10 and 11 | ✅ 10 of 10 checked builds: all patches found |
| Insider Preview | ✅ 3 of 3 checked builds: all patches found. 5 more could not be checked |

Details per build: [COMPATIBILITY.md](COMPATIBILITY.md). This table is updated by a scheduled check; "found" means the patch search succeeded on that build's `termsrv.dll`, not that it was tested live.
<!-- compatibility:end -->

The table above is for 64-bit (x64) Windows. The engine, UmWrap and EndpWrap are also built and tested for two other architectures:

- **32-bit Windows 10**: all three are run as 32-bit code against real 32-bit files from Microsoft on every push (1809, which LTSC 2019 uses, and the 2004 to 22H2 family). Every patch is found. None of them has been run on a live 32-bit system yet.
- **ARM64**: built and run on a Windows 11 ARM machine on every push. There the release zip is installed for real: the engine and UmWrap run inside their services and report every patch as applied, and EndpWrap is loaded into ARM64, x64 and 32-bit programs. All six engine patches are found on Windows 10 ARM (19041) and on Windows 11 21H2, 22H2/23H2 and 24H2.

## Install

A release is one zip, `TermServ-Manager.zip`, with the files for every architecture (x64, 32-bit and ARM64) and one setup file, `SetupMenu.cmd`. The setup installs what the computer needs.

**From the internet.** Open PowerShell and paste:

```
irm https://github.com/iamromulan/TermServ-Manager/releases/latest/download/SetupMenu.cmd | iex
```

It asks for administrator rights, downloads the zip of the newest release, checks its SHA-256 and opens the setup menu. That address always gives the newest full release. A pre-release has its own command, shown on its page under [Releases](https://github.com/iamromulan/TermServ-Manager/releases).

**Without the internet.** Download `TermServ-Manager.zip` from [Releases](https://github.com/iamromulan/TermServ-Manager/releases), unpack it and double-click `SetupMenu.cmd`.

Then:

1. Sign in at the computer itself if you can (the console, not a Remote Desktop session).
2. The menu shows what is installed now and the main settings:

   ```
   1) Status
   2) Install / repair
   3) Settings
   4) Uninstall
   5) Exit
   ```

3. Choose **2**. It says what it will install and asks you to type `YES`, because the Remote Desktop service restarts and every Remote Desktop session is disconnected for about half a minute. Programs in those sessions keep running.

What Install does:

- Removes any earlier RDP Wrapper, TermWrap or TermServ Manager install first, with a backup in `%ProgramData%\TermServ-Manager\backups`.
- Copies the engine for this computer's architecture to `%ProgramFiles%\TermServ-Manager` and points the Remote Desktop service at it. No reboot. `SetupMenu.cmd` is copied there too, so the menu is still at hand after the download is deleted.
- On Home and Server editions it also installs UmWrap (camera and USB redirection) and EndpWrap (audio recording redirection), which add what those editions leave out. Pro and Enterprise have these features already.
- Checks that the engine is loaded and that Remote Desktop is listening. If not, it puts the stock Windows service back by itself, so a failed install leaves normal single-session Remote Desktop, not a dead one.

**Uninstall** (option 4) goes back to stock Windows. It never turns Remote Desktop off.

**Settings** (option 3) switches Remote Desktop, one session per user, Network Level Authentication and device redirection on or off. Settings controlled by Group Policy are shown as locked.

From a script or a command line, the same actions run without questions:

```
SetupMenu.cmd -Action Status
SetupMenu.cmd -Action Install
SetupMenu.cmd -Action Uninstall
```

`-Extras All` installs UmWrap and EndpWrap on any edition and `-Extras None` on none. `-Source 'C:\some folder'` takes the DLLs from that folder.

Good to know:

- It installs on Windows 10 and 11, x64, ARM64 and 32-bit. Every release is installed and uninstalled from its own zip on an x64 and an ARM64 machine before it is published. The 32-bit install has not been run on a real 32-bit Windows yet.
- After a Windows update, run option 1. The "Engine report" line says whether every patch was still found in the new `termsrv.dll`; the same report is in Event Viewer under Windows Logs, Application, source `TermWrap`.
- Antivirus products sometimes flag Remote Desktop wrappers. If one removes `TermWrap.dll`, the Remote Desktop service cannot start: sign in at the console and run Uninstall to get stock Remote Desktop back.
- Using more than one session at a time on Windows 10 or 11 is outside Microsoft's licence terms. That is your decision to make.

## Project status

**Early, but usable.** The engine is [TermWrap v0.7](https://github.com/llccd/TermWrap/releases/tag/v0.7) with its full history, plus the changes made here. What is still missing is the part that gives the project its name: the background service and the GUI.

Working today:

- **The engine**: TermWrap's runtime patch search in `termsrv.dll`, with UmWrap (camera and USB redirection) and EndpWrap (audio recording redirection) for Home and Server editions. All three exist for x64, 32-bit and ARM64 Windows.
- **Failing safely**: a missing pattern, a fault while patching or running out of memory leaves Remote Desktop running as stock Windows instead of crashing it.
- **A setup menu in one file**: install, repair, settings and uninstall from one numbered menu. It picks the files for the computer's architecture and edition, and can fetch the release itself. Every install starts from stock, and a failed install goes back to stock by itself.
- **Releases**: one zip for every architecture, built by the automatic checks when a version is tagged, and installed from that very zip on x64 and ARM64 machines before it is published.
- **A static build**: one DLL with Zydis and the C runtime built in, so there is no `Zydis.dll` and no Visual C++ Redistributable to install.
- **Patches that do not depend on the compiler's choice of registers**: where a Windows update makes the compiler pick different registers, the engine builds the change for them instead of giving up.
- **A report of what it did**: every time the Remote Desktop service starts, the engine writes to the Windows Event Log which patches it applied, and for any it missed, why. UmWrap does the same when its service starts. EndpWrap, which runs inside every application that uses audio, writes only when its patch failed. The setup menu shows the engine's and UmWrap's reports.
- **Automatic checks**: every push is built for x64, 32-bit and ARM64 and tested against 50 pinned builds of the Windows files it patches, and a scheduled job checks current Windows builds (see [Compatibility](#compatibility)).

Planned, roughly in this order:

1. A Windows service that watches the engine, repairs the `ServiceDll` setting and falls back to stock when something is wrong.
2. A pre-reboot check: test a `termsrv.dll` that Windows Update has staged before it goes live.
3. A check for a newer release.
4. One GUI with a tray icon: status, sessions, settings, logs, install and uninstall.

## Goals

- **Self-contained.** No ini file, no offset downloads, no symbol servers and no third-party download sites. Everything is built from source in this repo, and it needs nothing beyond what ships with Windows.
- **One app.** A Windows service that keeps multi-session working, plus a single GUI and tray icon to install it, watch it and configure it.
- **Fails loudly.** If a Windows update changes `termsrv.dll` in a way the engine can't handle, say so clearly, ideally before the reboot.

## Working with upstream TermWrap

Improvements to the engine are meant to go back to [llccd/TermWrap](https://github.com/llccd/TermWrap), not to stay here.

- The [`core-only`](https://github.com/iamromulan/TermServ-Manager/tree/core-only) branch is upstream's `master` plus only the changes that make sense for TermWrap itself: the safety fixes, the static build and the setup script. It keeps upstream's layout, style and build targets.
- `main` is `core-only` plus what is specific to TermServ Manager (its name and install folder, tests, CI, and later the service and GUI).
- Engine changes are written on `core-only` first and offered upstream as pull requests ([#17](https://github.com/llccd/TermWrap/pull/17) is the first).

## Building

Requires Visual Studio 2022 (toolset v143) with the *Desktop development with C++* workload.

```
git clone --recursive https://github.com/iamromulan/TermServ-Manager.git
```

From an *x64 Native Tools Command Prompt for VS 2022*, in the repo folder:

```
msbuild zydis\msvc\Zydis.sln /p:Configuration="Release MD DLL" /p:Platform=X64
msbuild TermWrap.sln /p:Configuration=Release /p:Platform=x64
```

That is upstream TermWrap's normal build: `x64\Release\TermWrap.dll`, which needs `Zydis.dll` (from `zydis\msvc\bin\ReleaseX64`) and the Visual C++ Redistributable.

**Recommended: the static build.** Run these two as well. The result in `x64\ReleaseStatic\` has Zydis and the C runtime built in, so it is one DLL with nothing else to install:

```
msbuild zydis\msvc\zydis\Zydis.vcxproj /p:Configuration="Release MT" /p:Platform=x64 /p:OutDir=..\bin\ReleaseX64MT\
msbuild TermWrap.sln /p:Configuration=Release /p:Platform=x64 /p:StaticZydis=true
```

The setup menu uses the static build when it exists, and the normal one otherwise. You can also do both builds from Visual Studio: **Release MD DLL** in `zydis\msvc\Zydis.sln`, then **Release** in `TermWrap.sln`.

## What's in the repo

| Path | What it is |
|---|---|
| `TermWrap/` | The main wrapper DLL loaded by TermService (x86/x64). It finds and applies the `termsrv.dll` patches at runtime. |
| `TermWrapARM64/` | The same wrapper for ARM64. |
| `UmWrap/`, `UmWrapARM64/` | Wrapper for `UmRdpService` that turns on camera and USB redirection on Home and Server editions (x86/x64, and ARM64). |
| `EndpWrap/`, `EndpWrapARM64/` | Wrapper for `rdpendp.dll` that turns on audio recording redirection on Home and Server editions (x86/x64, and ARM64). The ARM64 one is a single ARM64X file that loads into both ARM64 and x64 applications. |
| `TermWrapTest/`, `UmWrapTest/` | Test harnesses. |
| `zydis/` | [Zydis](https://github.com/zyantific/zydis) disassembler (git submodule). |
| `setup/` | `SetupMenu.cmd`, the setup menu: one file that is both a `.cmd` to double-click and a PowerShell script. The same file is on `core-only` with TermWrap's names in its settings block. |
| `tests/` | `Setup-Tests.ps1` (setup script, with the registry and service calls mocked), `Patch-Regression.ps1` (patched bytes against the known builds listed in `tests/corpus`, for all three wrappers and architectures), `Matcher-Tests.cpp` (about 2,000 generated code shapes for the register-independent patches) and `Load-Check.ps1` (the built EndpWrap loaded into 64-bit and 32-bit processes). These are safe to run anywhere. `Arm64-Check.ps1` is the same for an ARM64 machine. `Live-Install.ps1` runs `SetupMenu.cmd` for real, against the Remote Desktop service, and is for throwaway machines only. |
| `Static.props` | Settings for the optional static build. |
| `tools/Compatibility/` | The scheduled compatibility check that writes `COMPATIBILITY.md` and the table above. |
| `tools/PatchCheck/` | `patchdiff`: shows exactly which bytes a wrapper changes in a DLL, without touching the running system. `loaddiff`: loads a built wrapper into a real process and shows what it changed there. |
| `tools/Package/` | `New-Package.ps1`: puts the release zip together from what the build machines produced. |

## Credits

TermServ Manager stands on the work of many people:

- **[llccd](https://github.com/llccd)**: author of [TermWrap](https://github.com/llccd/TermWrap), the engine this project is built on, and of [RDPWrapOffsetFinder](https://github.com/llccd/RDPWrapOffsetFinder), whose offset-search approach TermWrap builds in. Without TermWrap this project would not exist.
- **TermWrap contributors**: [Black-Seraph](https://github.com/Black-Seraph) (also of [DuoStream](https://github.com/DuoStream/Duo)) and bobo.
- **[Zydis](https://github.com/zyantific/zydis) / [Zycore](https://github.com/zyantific/zycore-c)** by Florian Bernd and Joel Höner ([zyantific](https://github.com/zyantific)): the x86/x64 disassembler TermWrap uses to locate patch points. MIT licensed.
- **[Stas'M / binarymaster](https://github.com/stascorp/rdpwrap)**: creator of the original **RDP Wrapper Library**, which started it all. Thanks also to **Fusix** for its C++ port.
- **[asmtron](https://github.com/asmtron/rdpwrap)**: kept RDP Wrapper alive for years with ini updates, autoupdate and autogeneration.
- **[sebaxakerhtc](https://github.com/sebaxakerhtc/rdpwrap.ini)**, **affinityv** and the community who maintain `rdpwrap.ini` offsets for every new Windows build.
- **[Winbindex](https://winbindex.m417z.com/)** by m417z: the index of Windows files the compatibility check uses to learn which `termsrv.dll` builds exist.

## License

[MIT](LICENSE), the same as TermWrap. Zydis and Zycore keep their own MIT licences in their submodules.
