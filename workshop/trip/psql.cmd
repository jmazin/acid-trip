@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0psql.ps1" %*
exit /b %errorlevel%
