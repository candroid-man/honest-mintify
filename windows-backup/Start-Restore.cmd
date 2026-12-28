@echo off
rem Run this on the freshly installed Windows, signed in as the customer. No administrator rights needed.
powershell.exe -NoProfile -NoExit -ExecutionPolicy Bypass -File "%~dp0Restore-Windows.ps1"
