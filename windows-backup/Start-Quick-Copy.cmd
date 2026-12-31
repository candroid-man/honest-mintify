@echo off
rem Double-click this. It asks for administrator rights, then copies only the main folders, without checking them.
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile -NoExit -ExecutionPolicy Bypass -File \"%~dp0Backup.ps1\" -Quick'"
if errorlevel 1 pause
