@echo off
rem Double-click to open the TermServ Manager setup menu. It asks for administrator rights by itself.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0TermServ-Setup.ps1" %*
