@echo off
chcp 65001 >nul
setlocal EnableDelayedExpansion
title YAseen ERP

echo ==========================================
echo   بدء تشغيل YAseen ERP
echo ==========================================

set "ROOT=%~dp0"
set "SERVER_BAT=%ROOT%start_server.bat"
set "PORT=8000"

if not exist "%SERVER_BAT%" (
    echo [خطأ] لم يتم العثور على start_server.bat بجانب هذا الملف.
    echo        المسار المتوقع: %SERVER_BAT%
    pause
    exit /b 1
)

rem التحقق من أن الخادم يعمل مسبقاً على المنفذ المطلوب
netstat -an | findstr ":%PORT% " | findstr "LISTENING" >nul 2>&1
if !ERRORLEVEL! EQU 0 (
    echo الخادم يعمل مسبقاً على المنفذ %PORT%
    goto RUN_APP
)

echo تشغيل خادم الواجهة الخلفية ...
cd /d "%ROOT%"
start "YAseen ERP Backend" /MIN cmd /c call "%SERVER_BAT%"

echo انتظار تهيئة الخادم ...
set /a attempts=0
:WAITLOOP
set /a attempts+=1
timeout /t 5 /nobreak >nul
netstat -an | findstr ":%PORT% " | findstr "LISTENING" >nul 2>&1
if !ERRORLEVEL! EQU 0 (
    echo تم تشغيل الخادم بنجاح.
    goto RUN_APP
)
if !attempts! LSS 12 goto WAITLOOP

echo [خطأ] فشل تشغيل الخادم بعد !attempts! محاولات.
echo        شغّل start_server.bat يدوياً لعرض تفاصيل الخطأ.
pause
exit /b 1

:RUN_APP
echo.
echo تشغيل تطبيق سطح المكتب ...

rem البحث عن ملف التشغيل التنفيذي في مسارات البناء المعتادة
set "EXE="
for %%P in (
    "%ROOT%frontend\build\windows\x64\runner\Release\ya_seen_erp_flutter.exe"
    "%ROOT%frontend\build\windows\x64\runner\Debug\ya_seen_erp_flutter.exe"
    "%ROOT%frontend\build\windows\runner\Release\ya_seen_erp_flutter.exe"
    "%ROOT%frontend\build\windows\runner\Debug\ya_seen_erp_flutter.exe"
) do (
    if not defined EXE if exist "%%~P" set "EXE=%%~P"
)

if not defined EXE (
    echo [تنبيه] لم يتم العثور على تطبيق سطح المكتب المبني.
    echo         الواجهة الخلفية تعمل على المنفذ %PORT%.
    echo         لبناء التطبيق: cd frontend ^&^& flutter build windows --release
    echo.
    pause
    exit /b 0
)

start "" "%EXE%"

echo.
echo تم. يجب أن يفتح التطبيق الآن.
timeout /t 3 /nobreak >nul
endlocal
