@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul
title ShuiNext - 5060 Ti
echo ShuiNext - LCCC base - 5.39M Transformer
echo First launch needs internet. Keep this window open.
call "%~dp0run_windows.cmd" --auto
set "RESULT=%ERRORLEVEL%"
if "%RESULT%"=="0" echo Done. Copy work\stage1.pt and work\stage2.pt to your Mac.
pause
exit /b %RESULT%
