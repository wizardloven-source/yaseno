@echo off
set PATH=C:\Program Files\Git\cmd;C:\bin;%PATH%
cd /d "%~dp0"
flutter build windows --release
echo BUILD RESULT: %ERRORLEVEL%
