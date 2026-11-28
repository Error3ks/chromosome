@echo off
if not exist "%~dp0Luma.ps1" (
    echo Extract the whole Chromosome ZIP before running this file.
    pause
    exit /b 1
)
start "" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0Luma.ps1"
if errorlevel 1 (
    echo Windows could not start PowerShell.
    pause
    exit /b 1
)
