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

- **32-bit Windows 10**: all three are run as 32-bit code against real 32-bit files from Microsoft on every push (1809, which LTSC 2019 uses, and the 2004 to 22H2 family). Every patch is found. None of them has been run on a live 32-bit system, and the setup menu does not install on 32-bit Windows yet.
- **ARM64**: built and run on a Windows 11 ARM machine on every push. There the engine and UmWrap are installed into the real services and report every patch as applied, and EndpWrap is loaded into an ARM64 and an x64 application. All six engine patches are found on Windows 10 ARM (19041) and on Windows 11 21H2, 22H2/23H2 and 24H2.

## Install

There are no releases yet. Either build the DLLs yourself ([Building](#building)), or download the build attached to the newest green run of [Build and test](https://github.com/iamromulan/TermServ-Manager/actions/workflows/build.yml) (you need to be signed in to GitHub). Unzip it and use the `x64-static` folder, which holds the DLLs together with the setup files. Then:

1. Sign in at the computer itself if you can (the console, not a Remote Desktop session).
2. Double-click `TermServ-Setup.cmd` (in the repo it is in the `setup` folder). It asks for administrator rights and shows a menu:

   ```
   1) Status
   2) Install / repair
   3) Settings
   4) Uninstall
   5) Exit
   ```

3. Choose **2**. It asks you to type `YES`, because the Remote Desktop service restarts and every Remote Desktop session is disconnected for about half a minute. Programs in those sessions keep running.

What Install does:

- Removes any earlier RDP Wrapper, TermWrap or TermServ Manager install first, with a backup in `%ProgramData%\TermServ-Manager\backups`.
- Copies the DLLs to `%ProgramFiles%\TermServ-Manager` and points the Remote Desktop service at them. No reboot.
- Checks that the engine is loaded and that Remote Desktop is listening. If not, it puts the stock Windows service back by itself, so a failed install leaves normal single-session Remote Desktop, not a dead one.

**Uninstall** (option 4) goes back to stock Windows. It never turns Remote Desktop off.

**Settings** (option 3) switches Remote Desktop, one session per user, Network Level Authentication and device redirection on or off. Settings controlled by Group Policy are shown as locked.

From a script, the same actions run without questions:

```
powershell -ExecutionPolicy Bypass -File setup\TermServ-Setup.ps1 -Action Status
powershell -ExecutionPolicy Bypass -File setup\TermServ-Setup.ps1 -Action Install
powershell -ExecutionPolicy Bypass -File setup\TermServ-Setup.ps1 -Action Uninstall
```

Good to know:

- The setup menu installs on 64-bit Windows 10 and 11 (x64 and ARM64). 32-bit Windows 10 is built and tested, but the menu does not install on it yet.
- After a Windows update, run option 1. The "Engine report" line says whether every patch was still found in the new `termsrv.dll`; the same report is in Event Viewer under Windows Logs, Application, source `TermWrap`.
- Antivirus products sometimes flag Remote Desktop wrappers. If one removes `TermWrap.dll`, the Remote Desktop service cannot start: sign in at the console and run Uninstall to get stock Remote Desktop back.
- Using more than one session at a time on Windows 10 or 11 is outside Microsoft's licence terms. That is your decision to make.

## Project status

**Early, but usable.** The engine is [TermWrap v0.7](https://github.com/llccd/TermWrap/releases/tag/v0.7) with its full history, plus the changes made here. What is still missing is the part that gives the project its name: the background service and the GUI.

Working today:

- **The engine**: TermWrap's runtime patch search in `termsrv.dll`, with UmWrap (camera and USB redirection) and EndpWrap (audio recording redirection) for Home and Server editions. All three exist for x64, 32-bit and ARM64 Windows.
- **Failing safely**: a missing pattern, a fault while patching or running out of memory leaves Remote Desktop running as stock Windows instead of crashing it.
- **A setup menu**: install, repair, settings and uninstall from one numbered menu. Every install starts from stock, and a failed install goes back to stock by itself.
- **A static build**: one DLL with Zydis and the C runtime built in, so there is no `Zydis.dll` and no Visual C++ Redistributable to install.
- **Patches that do not depend on the compiler's choice of registers**: where a Windows update makes the compiler pick different registers, the engine builds the change for them instead of giving up.
- **A report of what it did**: every time the Remote Desktop service starts, the engine writes to the Windows Event Log which patches it applied, and for any it missed, why. UmWrap does the same when its service starts. EndpWrap, which runs inside every application that uses audio, writes only when its patch failed. The setup menu shows the engine's and UmWrap's reports.
- **Automatic checks**: every push is built for x64, 32-bit and ARM64 and tested against 50 pinned builds of the Windows files it patches, and a scheduled job checks current Windows builds (see [Compatibility](#compatibility)).

Planned, roughly in this order:

1. Releases, once the core is finished: a single installer you download and run on a fresh Windows system (an `.exe`; a zip with the files and the setup menu as the fallback). It installs to `%ProgramFiles%\TermServ-Manager`.
2. A Windows service that watches the engine, repairs the `ServiceDll` setting and falls back to stock when something is wrong.
3. A pre-reboot check: test a `termsrv.dll` that Windows Update has staged before it goes live.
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
| `setup/` | The setup menu: `TermServ-Setup.cmd` and `.ps1` (TermServ Manager's names), on top of `TermWrap-Setup.ps1` (the script shared with upstream TermWrap). |
| `tests/` | `Setup-Tests.ps1` (setup script, with the registry and service calls mocked), `Patch-Regression.ps1` (patched bytes against the known builds listed in `tests/corpus`, for all three wrappers and architectures), `Matcher-Tests.cpp` (about 2,000 generated code shapes for the register-independent patches) and `Load-Check.ps1` (the built EndpWrap loaded into 64-bit and 32-bit processes). These are safe to run anywhere. `Arm64-Check.ps1` is the same for an ARM64 machine. `Live-Install.ps1` installs into the real Remote Desktop service and is for throwaway machines only. |
| `Static.props` | Settings for the optional static build. |
| `tools/Compatibility/` | The scheduled compatibility check that writes `COMPATIBILITY.md` and the table above. |
| `tools/PatchCheck/` | `patchdiff`: shows exactly which bytes a wrapper changes in a DLL, without touching the running system. `loaddiff`: loads a built wrapper into a real process and shows what it changed there. |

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
