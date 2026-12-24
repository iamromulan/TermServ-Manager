@echo off
rem Double-click to open the TermWrap setup menu. It asks for administrator rights by itself.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0TermWrap-Setup.ps1" %*
