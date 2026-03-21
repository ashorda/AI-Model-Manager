#ifndef MyAppName
  #define MyAppName "模型控制中心"
#endif
#ifndef MyAppVersion
  #define MyAppVersion "2.0.4"
#endif
#ifndef MyAppPublisher
  #define MyAppPublisher "Codex"
#endif
#ifndef MyAppExeName
  #define MyAppExeName "ModelControlCenter.exe"
#endif

[Setup]
AppId={{C0D4D808-4B47-4B74-AF63-6A6B6DF0CC01}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={localappdata}\ModelControlCenter
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=ModelControlCenter-Setup
Compression=lzma
SolidCompression=yes
WizardStyle=modern
SetupIconFile=C:\Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\WindowsBackup\Assets\WindowsBackup.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
InfoBeforeFile=install-notes.txt

[Languages]
Name: "chinesesimp"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加任务:"

[Dirs]
Name: "{app}\data"
Name: "{app}\comfyui-docker"
Name: "{app}\vllm-openwebui"

[Files]
Source: "..\ModelControlCenter\ModelControlCenter.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\ModelControlCenter\ModelControlCenter.exe.config"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\ModelControlCenter\model-control-center.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\ModelControlCenter\model-control-center-core.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\ModelControlCenter\model-control-center.xaml"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\ModelControlCenter\README.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\comfyui-docker\*"; DestDir: "{app}\comfyui-docker"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\vllm-openwebui\*"; DestDir: "{app}\vllm-openwebui"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "启动 {#MyAppName}"; Flags: nowait postinstall skipifsilent

[Code]
var
  CreateDirButton: TNewButton;

procedure CreateDirButtonClick(Sender: TObject);
var
  TargetDir: string;
begin
  TargetDir := Trim(WizardForm.DirEdit.Text);
  if TargetDir = '' then
  begin
    MsgBox('请先输入或选择一个安装路径。', mbInformation, MB_OK);
    Exit;
  end;

  if DirExists(TargetDir) then
  begin
    MsgBox('该文件夹已经存在，可以直接使用。', mbInformation, MB_OK);
    Exit;
  end;

  if ForceDirectories(TargetDir) then
    MsgBox('已创建文件夹：' + TargetDir, mbInformation, MB_OK)
  else
    MsgBox('创建文件夹失败，请检查路径是否有效。', mbError, MB_OK);
end;

procedure InitializeWizard;
begin
  CreateDirButton := TNewButton.Create(WizardForm.SelectDirPage);
  CreateDirButton.Parent := WizardForm.DirBrowseButton.Parent;
  CreateDirButton.Caption := '新建文件夹';
  CreateDirButton.Width := ScaleX(96);
  CreateDirButton.Height := WizardForm.DirBrowseButton.Height;
  CreateDirButton.Left := WizardForm.DirBrowseButton.Left - CreateDirButton.Width - ScaleX(8);
  CreateDirButton.Top := WizardForm.DirBrowseButton.Top;
  CreateDirButton.Anchors := [akTop, akRight];
  CreateDirButton.OnClick := @CreateDirButtonClick;
end;
