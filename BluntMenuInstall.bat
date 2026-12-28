@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0SEND-TO-PS5.ps1" %*
pause
