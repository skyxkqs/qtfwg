program AntiCheatService;

{$D-}
{$L-}
{$Y-}
{$O+}
{$W-}
{ 注意: 自 v2.3.0 起已删除 RTTI EXPLICIT 指令 (原 METHODS/PROPERTIES/FIELDS 全清空版)。
  该指令清空 RTTI 后, Vcl.Styles 的样式类注册机制失效,
  LoadFromResource 会抛 ECustomStyleException(其错误文本还是复用的假消息),
  皮肤静默失效、界面退回系统经典外观(直角细框 + 平涂灰底) —— 这正是
  "按钮样式跟测试程序不一样" 的真正根因。反调试改由 VMP 加壳承担。 }
{$WEAKLINKRTTI ON}

uses
  Winapi.Windows,
  System.SysUtils,
  Vcl.Forms,
  MainForm in 'MainForm.pas' {MainForm},
  QmScriptForm in 'QmScriptForm.pas',
  PackForm in 'PackForm.pas' {PackForm},
  uConfig in 'uConfig.pas',
  uApiClient in 'uApiClient.pas',
  uHttpServer in 'uHttpServer.pas',
  ActivateForm in 'ActivateForm.pas' {ActivateForm},
  uTheme in 'uTheme.pas';

{$R 'AntiCheatService.res' 'AntiCheatService.rc'}

var
  hMutex: THandle;
  IsRestart: Boolean;
  WaitCount: Integer;
begin
  { single instance guard: named mutex, already exists means program is running }
  IsRestart := FindCmdLineSwitch('restart', True);  { /restart = 自动更新重启 }
  hMutex := CreateMutex(nil, False, 'AntiCheatService_Actually_V1_0_Mutex');
  while (hMutex = 0) or (GetLastError = ERROR_ALREADY_EXISTS) do
  begin
    if not IsRestart then
    begin
      if hMutex <> 0 then CloseHandle(hMutex);
      MessageBox(0, '封挂网关已经在运行中, 请勿重复打开!', '提示', MB_ICONWARNING or MB_OK);
      Exit;
    end;
    { /restart: 旧进程还在退出中, 等它释放互斥体(最多15秒) }
    if hMutex <> 0 then CloseHandle(hMutex);
    Inc(WaitCount);
    if WaitCount > 30 then
    begin
      MessageBox(0, '等待旧网关退出超时, 请手动重新启动!', '提示', MB_ICONWARNING or MB_OK);
      Exit;
    end;
    Sleep(500);
    hMutex := CreateMutex(nil, False, 'AntiCheatService_Actually_V1_0_Mutex');
  end;

  { seed the RNG used by TAppConfig.GenerateAuthToken }
  Randomize;

  { 开启 DPI Awareness，防止 125%/150% 系统缩放下字体和控件被模糊拉伸
    （必须在 Application.Initialize 之前调用） }
  SetProcessDPIAware;

  { v2.2.8: 应用用户设置的界面字号缩放(用户反映字太小看不清)。
    必须在任何窗体创建之前生效 —— 各窗体的 BuildUI 按当前 FONT_SIZE_*
    常量算字体大小。Config 构造时已 Load, 此处直接读取当前值。 }
  SetUiFontScale(Config.UiFontScale);

  Application.Initialize;

  { 加载内嵌的 VCL Styles 皮肤 (Cyan Night)。
    必须在 CreateForm 之前调用 —— 皮肤要在窗体创建前就位,
    VCL 才会在控件首次绘制时走皮肤管线。加载失败会退回系统默认主题,
    不影响程序功能。 }
  LoadEmbeddedStyle;

  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TMainForm, frmMain);
  Application.Run;

  { release mutex on exit }
  if hMutex <> 0 then
  begin
    ReleaseMutex(hMutex);
    CloseHandle(hMutex);
  end;
end.
