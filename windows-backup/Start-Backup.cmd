@echo off
rem Double-click this. It asks for administrator rights, then starts the backup.
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile -NoExit -ExecutionPolicy Bypass -File \"%~dp0Backup.ps1\"'"
if errorlevel 1 pause
