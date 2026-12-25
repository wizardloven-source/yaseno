@echo off
setlocal
rem build_exe.bat - يبني الـ exe الواحد (Launcher) عبر PyInstaller.
rem
rem ⚠️ قاعدة أمان: هذا السكربت لا يحذف مجلد dist بالكامل أبداً،
rem لأن حزمة التوزيع dist\YAseen_ERP_Release تعيش داخله ومعه مجلد
rem data\ المعزول. البناء يذهب إلى مجلد مؤقت dist\_launcher_build
rem ثم يُنسخ منه الـ exe فقط، فلا تُمحى أي بيانات عملاء.
cd /d "%~dp0"

rem ---------------------------------------------------------------------------
rem اكتشاف بايثون بشكل محمول: لا مسار مستخدم مثبّت في السكربت.
rem الترتيب: YASEEN_PYTHON ثم ما يعرفه مشغّل py ثم PATH.
rem ---------------------------------------------------------------------------
set EXE_NAME="YAseen ERP.exe"
set STAGE=dist\_launcher_build
set PYTHON=

if defined YASEEN_PYTHON (
    if exist "%YASEEN_PYTHON%" set PYTHON=%YASEEN_PYTHON%
)

if not defined PYTHON (
    for /f "delims=" %%P in ('py -0p 2^>nul ^| findstr /i "python.exe"') do (
        if not defined PYTHON (
            for /f "tokens=* delims= " %%Q in ("%%P") do (
                for %%R in (%%Q) do (
                    if /i "%%~nxR"=="python.exe" if not defined PYTHON set PYTHON=%%R
                )
            )
        )
    )
)

if not defined PYTHON (
    for %%P in (python.exe) do if not defined PYTHON set PYTHON=%%~$PATH:P
)

if not defined PYTHON (
    echo لم يُعثر على مفسّر بايثون.
    echo.
    echo الحل: ثبّت Python 3.10+ أو عيّن المسار يدوياً:
    echo    set YASEEN_PYTHON=C:\Path\To\python.exe
    pause
    exit /b 1
)

echo [0/3] المفسّر: %PYTHON%

rem التحقق من أن المفسّر يحتوي uvicorn قبل البناء
"%PYTHON%" -c "import uvicorn" >nul 2>&1
if errorlevel 1 (
    echo تحذير: هذا المفسّر لا يحتوي uvicorn.
    echo   المشغّل الناتج لن يجد مفسّراً صالحاً على هذا الجهاز.
    echo   نفّذ: "%PYTHON%" -m pip install -r requirements.txt
    echo.
)

echo [1/3] تثبيت PyInstaller...
"%PYTHON%" -m pip install --upgrade pyinstaller
if errorlevel 1 (
    echo فشل تثبيت PyInstaller.
    pause
    exit /b 1
)

echo [2/3] بناء الـ launcher...
rem نظّف مخلفات البناء فقط — لا تمسّ dist\YAseen_ERP_Release
if exist build rmdir /s /q build
if exist "%STAGE%" rmdir /s /q "%STAGE%"

"%PYTHON%" -m PyInstaller --onefile --windowed --clean --noconfirm ^
    --name "YAseenERP_Launcher" ^
    --distpath "%STAGE%" ^
    --workpath build ^
    launcher.py
if errorlevel 1 (
    echo فشل بناء الـ launcher.
    pause
    exit /b 1
)

echo [3/3] نسخ الـ exe إلى جذر المشروع...
copy /y "%STAGE%\YAseenERP_Launcher.exe" "%EXE_NAME%" >nul
if errorlevel 1 (
    echo فشل نسخ الـ exe.
    pause
    exit /b 1
)

rem حدّث نسخة dist العلوية أيضاً (الموجودة أصلاً، بلا حذف مجلد التوزيع)
if exist dist copy /y "%STAGE%\YAseenERP_Launcher.exe" "dist\YAseenERP_Launcher.exe" >nul

if exist "%STAGE%" rmdir /s /q "%STAGE%"

echo.
echo تم بنجاح: %EXE_NAME%
pause
endlocal
