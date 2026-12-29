; 睡睡输入法 Windows 原生版安装脚本（Inno Setup 6）
; 支持 TSF DLL 占用热替换（restartreplace）、自动注册中文(简体) TSF Profile 与开机启动

#define MyAppName "睡睡输入法"
#define MyAppVersion "1.0.0"
#define MyAppPublisher "ShuiShuiInput"
#define MyAppExeName "ShuiShuiServer.exe"

[Setup]
AppId={{8E47C2A1-5F3B-4B9E-9A14-2D8F6E01A5C1}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\ShuiShuiInput
DefaultGroupName={#MyAppName}
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin
Compression=lzma2/ultra64
SolidCompression=yes
OutputDir=..\dist
OutputBaseFilename=ShuiShuiInput-Windows-x64-Setup
WizardStyle=modern

[Languages]
Name: "chinesesimplified"; MessagesFile: "compiler:Default.isl"

[Files]
; 薄 TSF COM DLL：regserver 自动调用 DllRegisterServer，restartreplace 解决升级时被宿主占用的经典问题
Source: "..\stage\ShuiShuiTSF.dll"; DestDir: "{app}"; Flags: ignoreversion regserver restartreplace uninsrestartdelete
; 常驻后台服务与 Direct2D 候选窗
Source: "..\stage\ShuiShuiServer.exe"; DestDir: "{app}"; Flags: ignoreversion restartreplace
; librime 运行时（若 stage 中存在）
Source: "..\stage\rime.dll"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "..\stage\*.dll"; DestDir: "{app}"; Excludes: "ShuiShuiTSF.dll,rime.dll"; Flags: ignoreversion skipifsourcedoesntexist
; 直接复用仓库的 Resources/RimeData（零配置全拼、四双拼、86 五笔、万象语法模型）
Source: "..\..\Resources\RimeData\*"; DestDir: "{app}\RimeData"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\睡睡输入法设置"; Filename: "{app}\{#MyAppExeName}"; Parameters: "--settings"

[Registry]
; 开机自启后台服务（托盘 + Direct2D 渲染 + Rime 引擎）
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "ShuiShuiInputServer"; ValueData: """{app}\{#MyAppExeName}"""; Flags: uninsdeletevalue

[Run]
Filename: "{app}\{#MyAppExeName}"; Parameters: "--settings"; Description: "启动睡睡输入法并打开设置面板"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "taskkill"; Parameters: "/F /IM {#MyAppExeName}"; Flags: runhidden; RunOnceId: "KillShuiShuiServer"
