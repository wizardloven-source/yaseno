@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

set PYTHONIOENCODING=utf-8
set PYTHONUTF8=1

rem تحديد مفسّر بايثون: البيئة الافتراضية أولاً ثم بايثون النظام
set "PY="
if exist "%~dp0.venv\Scripts\python.exe" set "PY=%~dp0.venv\Scripts\python.exe"
if not defined PY if exist "%~dp0venv\Scripts\python.exe" set "PY=%~dp0venv\Scripts\python.exe"
if not defined PY (
    where python >nul 2>nul && set "PY=python"
)
if not defined PY (
    if exist "%LOCALAPPDATA%\Programs\Python\Python310\python.exe" (
        set "PY=%LOCALAPPDATA%\Programs\Python\Python310\python.exe"
    )
)
if not defined PY (
    echo [خطأ] لم يتم العثور على بايثون. ثبّت Python 3.10 أو أنشئ بيئة .venv بجانب هذا الملف.
    pause
    exit /b 1
)

echo [YAseen ERP] تشغيل الخادم على المنفذ 8000 ...
echo [YAseen ERP] المفسّر: %PY%
"%PY%" -m uvicorn api:app --host 0.0.0.0 --port 8000

if errorlevel 1 (
    echo.
    echo [خطأ] فشل تشغيل الخادم. راجع الرسائل أعلاه.
    pause
)
endlocal
