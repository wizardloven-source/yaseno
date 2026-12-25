; =============================================================================
;  YAseen ERP — مثبّت النسخة الكاملة لسطح مكتب ويندوز
; =============================================================================
;
;  يُبنى بواسطة: tools\build_installer.py
;  يتطلّب: Inno Setup 6 أو 7 (ISCC.exe)
;
;  فلسفة هذا الملف:
;    1) كل ما يحتاجه العميل مضمَّن — بلا تنزيل أثناء التثبيت. جهاز بلا
;       إنترنت وبلا Python يجب أن يعمل.
;    2) التثبيت في Program Files (يتطلّب مسؤول) لأن البرنامج خدمات
;       نظامية: خدمة PostgreSQL وأدواتها.
;    3) بيانات العميل في ProgramData — لا تُحذف عند إلغاء التثبيت.
;       حذف بيانات محاسبية بضغطة زر سلوك كارثي لا نتسبّب به.
;    4) لا مفاتيح سرّية في الحزمة: .env يُولَّد على جهاز العميل أول
;       تشغيل بقيم عشوائية فريدة (launcher.py: bootstrap_env_from_template).
;
; =============================================================================

#define AppName        "YAseen ERP"
#define AppNameLatin   "YAseenERP"
#define AppVersion     "3.0.0"
#define AppPublisher   "YAseen"
#define AppExeName     "YAseen ERP.exe"

; معرّف ثابت لا يتغيّر أبداً: يربط الترقيات بنفس المنتج، وبدونه تتكدّس
; نسخ متعددة في «إضافة/إزالة البرامج». أي تغيير هنا = منتج جديد للويندوز.
#define AppId          "{{8F3A2C71-4D6B-4E92-9A15-7C2BE4F80D63}"
; معرّف منفصل للدالة المساعدة (PSQL) لتفادي تضارب الترقيات
#define PSQLId         "{{8F3A2C71-4D6B-4E92-9A15-7C2BE4F80D64}"

; ---------------------------------------------------------------- إعدادات عامة
[Setup]
AppId={#AppId}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
VersionInfoVersion={#AppVersion}

; Program Files تلقائياً (64-بت إن أمكن)
DefaultDirName={autopf}\{#AppNameLatin}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
AllowNoIcons=yes

; صفحة اختيار المجلد **ظاهرة دائماً**: العميل يختار القرص الذي يريد
; (C: أو D: أو أي مسار يملك صلاحية الكتابة عليه). لا إجبار على D:\ ولا
; على Program Files. `UsePreviousAppDir=yes` (أدناه في قسم الإخراج) يجعل
; الترقية تقترح مجلد التثبيت السابق تلقائياً.
DisableDirPage=no

; يتطلّب مسؤولاً: خدمة PostgreSQL وكتابة Program Files
PrivilegesRequired=admin
; commandline يسمح بـ /CURRENTUSER للعملاء الذين لا يملكون صلاحية مسؤول
; (تثبيت لكل مستخدم في %LOCALAPPDATA%\Programs، بلا خدمة PostgreSQL
; نظامية — تُدار القاعدة حينها بحساب المستخدم). dialog يعرض الاختيار.
PrivilegesRequiredOverridesAllowed=dialog commandline

; مضغوط بقوة (lzma2/max) — الحزمة ~600 م.ب غير مضغوطة
Compression=lzma2/max
SolidCompression=yes
LZMAUseSeparateProcess=yes

; هندسة إخراج 64-بت (المفسّر والبيئة كلها x64)
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

; ويندوز 10+ فقط: التطبيق يعتمد WebView/Flutter الحديث
MinVersion=10.0

WizardStyle=modern
ShowLanguageDialog=no
DisableWelcomePage=no

; لا نسمح بتثبيت فوق نسخة تعمل: الملفات مقفلة فيفشل النسخ بنصف حالة
CloseApplications=yes
RestartApplications=no
CloseApplicationsFilter=*.exe,*.dll

; المظهر — أيقونة المشروع الحقيقية (وليست الـ exe، فالمترجم يرفضه)
SetupIconFile=..\frontend\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
UninstallDisplayName={#AppName} {#AppVersion}

; توقيع الكود: يُملأ لاحقاً حين يتوفّر شهادة. تركه فارغاً صحيح الآن
; (تعليق لا خطأ) ويسهل تفعيله دون تعديل بقية الملف.
;SignTool=signtool sign /a /fd sha256 /tr http://timestamp.digicert.com /td sha256 $f

; مجلد الإخراج والاسم
OutputDir=..\dist
OutputBaseFilename=YAseen_ERP_Setup_{#AppVersion}_x64
UsePreviousAppDir=yes

; ------------------------------------------------------------------ كائن التطبيق
; يمنع تشغيل المثبّت مرتين، ويمنع الترقية أثناء عمل البرنامج
AppMutex=Global\YAseenERP_Launcher_Mutex,Global\YAseenERP_App_Mutex

[Languages]
Name: "arabic"; MessagesFile: "compiler:Languages\Arabic.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; \
    GroupDescription: "{cm:AdditionalIcons}"; Flags: checkedonce
Name: "quicklaunchicon"; Description: "{cm:CreateQuickLaunchIcon}"; \
    GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked; OnlyBelowVersion: 6.3

; ------------------------------------------------------------------- الملفات
[Files]
; --- البرنامج: كل شيء من الحزمة التحضيرية ---
; excludeflags يحذف ما لا يجوز شحنه (أسرار) وما لا فائدة منه (__pycache__).
Source: "..\dist\YAseen_ERP_Release\*"; DestDir: "{app}"; \
    Flags: ignoreversion recursesubdirs createallsubdirs; \
    Excludes: "*.pyc,*.pyo,__pycache__\*,.env,.jwt_secret,.env.local,.env.production,server_error.log,launcher.log,*.log,*.part,*.db,*.db-journal,*.db-wal,*.db-shm,*.sqlite3,logs\*"

; --- مثبّت VC++ Redistributable: مضمَّن كي لا يحتاج العميل إنترنت ---
; يُشغَّل في [Run] أدناه، ووجوده شرط لعمل psycopg (يعتمد msvcp140.dll).
Source: "..\dist\YAseen_ERP_Release\VC_redist.x64.exe"; DestDir: "{tmp}"; \
    Flags: deleteafterinstall; Check: VCRedistNeeded

; --- مثبّت PostgreSQL 15: مضمَّن اختيارياً (396 م.ب) ---
; يُشغَّل صامتاً من المشغّل إن احتاجه الجهاز؛ وجوده هنا يجعل التثبيت
; بلا إنترنت ممكناً بالكامل. علامة skipifsourcedoesntexist ضرورية:
; البناء السريع بلا الملف يجب أن ينجح، ويعتمد البرنامج عندها على
; التنزيل التلقائي (مسار G).
Source: "..\dist\YAseen_ERP_Release\postgresql-15-windows-x64.exe"; DestDir: "{app}\installer"; \
    Flags: ignoreversion skipifsourcedoesntexist

; --------------------------------------------------------------- الاختصارات
; ------------------------------------------------------------------ المجلدات
[Dirs]
; البرنامج كلّه يعمل بحساب المستخدم العادي (لا خدمات)، لكنه يكتب في
; {app} وقت التشغيل: .env (أسرار مولَّدة)، launcher.log، server_error.log،
; ومجلد data\ (قاعدة SQLite المحلية وملفات الرفع والنسخ الاحتياطية).
; Program Files للقراءة فقط للأدمن افتراضياً. بدون هذه الأسطر يفشل
; البرنامج على أول كتابة برسالة PermissionError غامضة تظهر للمستخدم
; كـ«فشل تشغيل» بلا سبب مفهوم.
Name: "{app}"; Permissions: users-modify
Name: "{app}\data"; Permissions: users-modify
Name: "{app}\logs"; Permissions: users-modify
Name: "{app}\installer"; Permissions: users-modify
; ملاحظة معمارية: data\ داخل {app} لا في ProgramData لأنه مسار واحد
; للنسخ الاحتياطي والاستعادة. البديل النظامي {commonappdata}\YAseenERP\data
; مع YASEEN_DATA_DIR يعقّد الترحيل؛ وlauncher.py يحوي شبكة أمان:
; runtime_dir() ينتقل تلقائياً إلى ProgramData إن كان {app} غير قابل للكتابة.

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExeName}"; \
    WorkingDir: "{app}"
Name: "{group}\{cm:UninstallProgram,{#AppName}}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; \
    WorkingDir: "{app}"; Tasks: desktopicon
Name: "{userappdata}\Microsoft\Internet Explorer\Quick Launch\{#AppName}"; \
    Filename: "{app}\{#AppExeName}"; WorkingDir: "{app}"; \
    Tasks: quicklaunchicon

; ------------------------------------------------------------------ التشغيل
[Run]
; VC++ أولاً: بدونه لا يستورد Python حزمة psycopg (رسالة DLL غامضة).
Filename: "{tmp}\VC_redist.x64.exe"; \
    Parameters: "/install /quiet /norestart"; \
    StatusMsg: "تثبيت مكوّنات التشغيل Microsoft Visual C++ ..."; \
    Flags: waituntilterminated; Check: VCRedistNeeded; \
    AfterInstall: RecordVCRedistInstalled

; البرنامج نفسه بعد انتهاء التثبيت (اختياري للمستخدم)
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#AppName}}"; \
    Flags: nowait postinstall skipifsilent

; ------------------------------------------------------------------ الإزالة
[UninstallDelete]
; ملفات يولّدها التشغيل ولا تخصّ المثبّت. ملاحظة: {app} يُحذف تلقائياً،
; لكن نضيف السجلات صراحةً لأن المستخدم قد يعيد التثبيت في نفس المجلد.
Type: files; Name: "{app}\launcher.log"
Type: files; Name: "{app}\server_error.log"

; ملاحظة مقصودة: لا يوجد أي سطر يحذف {commonappdata}\YAseenERP أو
; {commonappdata}\YAseenERP\data. إلغاء التثبيت لا يمسّ بيانات العميل.
; من يريد الحذف الكامل يحذف المجلد يدوياً بعد أخذ نسخة احتياطية.

; ------------------------------------------------------------------ الشيفرة
[Code]
var
  VCRedistWasMissing: Boolean;

{
  هل نحتاج تثبيت VC++ Redistributable؟

  نقرأ مفتاح التسجيل الرسمي الذي يكتبه مثبّت مايكروسوفت. القيمة Installed=1
  تعني وجود نسخة سليمة. نفحص الفرعين (64-بت الأصلي وWOW6432Node) لأن
  بعض النسخ القديمة سجّلت في الفرع الثاني فقط.

  يُستدعى مرتين: في [Files] (هل نضمّن الملف؟) وفي [Run] (هل نشغّله؟).
  يحفظ النتيجة في VCRedistWasMissing حتى يتّسق القراران.
}
function VCRedistNeeded: Boolean;
var
  Installed: Cardinal;
begin
  VCRedistWasMissing := True;

  if RegQueryDWordValue(HKLM64, 'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64',
                        'Installed', Installed) then
    if Installed = 1 then
    begin
      VCRedistWasMissing := False;
      Result := False;
      Exit;
    end;

  if RegQueryDWordValue(HKLM32, 'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64',
                        'Installed', Installed) then
    if Installed = 1 then
    begin
      VCRedistWasMissing := False;
      Result := False;
      Exit;
    end;

  Result := True;
end;

{
  تسجيل أن VC++ نُصّب في هذه الجلسة، لتحسين نص شاشة النهاية فقط.
}
procedure RecordVCRedistInstalled;
begin
  VCRedistWasMissing := False;
end;

{
  تحقّق قبل التثبيت: مساحة القرص والصلاحيات.

  600 م.ب غير مضغوطة + مساحة مؤقتة للفك (نحتاج ~1.5 جيجابايت حرة).
  رفض التثبيت الآن برسالة عربية واضحة أفضل من فشل نصف الطريق.
}
function InitializeSetup: Boolean;
var
  FreeMB: Cardinal;
  Msg: String;
begin
  Result := True;

  if GetSpaceOnDisk(ExpandConstant('{sd}\'), True, FreeMB, FreeMB) then
    if FreeMB < 2048 then
    begin
      Msg := 'المساحة الحرة على القرص غير كافية.' + #13#10 + #13#10 +
             'المتاح: ' + IntToStr(FreeMB) + ' م.ب' + #13#10 +
             'المطلوب: 2048 م.ب على الأقل' + #13#10 + #13#10 +
             'أفرغ مساحة ثم أعد المحاولة.';
      MsgBox(Msg, mbError, MB_OK);
      Result := False;
      Exit;
    end;
end;

{
  نص شاشة النهاية: نخبر العميل بما سيحدث عند أول تشغيل، لأن التنزيل
  والتثبيت الصامت لـ PostgreSQL يستغرق دقائق وقد يظنها تعليقاً.
}
function UpdateReadyMemo(Space, NewLine, MemoUserInfoInfo, MemoDirInfo,
  MemoTypeInfo, MemoComponentsInfo, MemoGroupInfo, MemoTasksInfo: String): String;
begin
  Result := MemoDirInfo + NewLine + NewLine + MemoTasksInfo;

  if VCRedistWasMissing then
    Result := Result + NewLine + NewLine +
      'سيُثبَّت مكوّن Microsoft Visual C++ المطلوب (خطوة إضافية).';

  Result := Result + NewLine + NewLine +
    'ملاحظة مهمة:' + NewLine +
    'عند أول تشغيل سيهيّئ البرنامج قاعدة بيانات PostgreSQL تلقائياً.' +
    NewLine + 'قد تستغرق هذه الخطوة عدة دقائق — لا تُغلق النافذة.';
end;

{
  هل يمكن الكتابة فعلاً في المجلد المختار؟

  البرنامج يكتب وقت التشغيل: .env (أسرار مولَّدة)، launcher.log،
  وملفات بيانات. مجلد للقراءة فقط (أو محمي بصلاحيات) يعني رسالة فشل
  غامضة عند أول تشغيل، فنمنع الاختيار هنا برسالة مفهومة.

  الاختبار: ننشئ ملفاً مؤقتاً ونحذفه. إن فشل الإنشاء فالمجلد غير قابل
  للكتابة. لا نمنع التثبيت في Program Files: قسم [Dirs] يمنح users-modify
  على مجلد التثبيت نفسه، والقرار النهائي للمخوّل (admin).
}
function DirIsWritable(const Dir: String): Boolean;
var
  Probe: String;
begin
  Probe := AddBackslash(Dir) + '.yaseen_write_probe.tmp';
  Result := SaveStringToFile(Probe, 'probe', False);
  if Result then
    DeleteFile(Probe);
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  Dir: String;
  Msg: String;
begin
  Result := True;
  if CurPageID <> wpSelectDir then
    Exit;

  Dir := WizardForm.DirEdit.Text;
  if Dir = '' then
    Exit;

  { المسار الموجود يجب أن يقبل الكتابة. غير الموجود يُنشئه المثبّت
    نفسه بحقوق المسؤول ثم يمنح users-modify. }
  if DirExists(Dir) and not DirIsWritable(Dir) then
  begin
    Msg := 'المجلد المختار غير قابل للكتابة:' + #13#10 + Dir + #13#10 + #13#10 +
           'اختر مجلداً آخر تملك صلاحية الكتابة عليه (مثلاً داخل ' +
           'C:\Program Files أو على القرص D:).';
    MsgBox(Msg, mbError, MB_OK);
    Result := False;
  end;
end;
