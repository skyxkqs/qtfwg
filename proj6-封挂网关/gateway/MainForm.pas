unit MainForm;

interface

uses
  Winapi.Windows, Winapi.Messages, Winapi.ShellAPI, System.SysUtils, System.NetEncoding,
  System.Classes, System.UITypes,
  Vcl.Controls, Vcl.Forms, Vcl.Dialogs, Vcl.ComCtrls, Vcl.StdCtrls,
  Vcl.ExtCtrls, Vcl.ImgList, Vcl.Menus, Vcl.Graphics, Vcl.Clipbrd, System.StrUtils,
  System.Generics.Collections,
  System.Net.HttpClient,
  Winapi.UxTheme,
  uConfig, uApiClient, uHttpServer, PackForm, ActivateForm,
  uPluginGenerator, uTheme, uCrypto;

type
  TMainForm = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure FormDestroy(Sender: TObject);
    procedure FormResize(Sender: TObject);
    procedure FormShow(Sender: TObject);
    function GetPublicIP: string;
    procedure AutoDetectServerIP;
    { 拖动窗口时暂停跑马灯，避免重绘叠加卡顿 }
    procedure WMEnterSizeMove(var Message: TMessage); message WM_ENTERSIZEMOVE;
    procedure WMExitSizeMove(var Message: TMessage); message WM_EXITSIZEMOVE;
    { RDP 会话切换时暂停定时器，防止窗口句柄重建期间 AV }
    procedure WMWTSSessionChange(var Message: TMessage); message WM_WTSSESSION_CHANGE;
    procedure WMDisplayChange(var Message: TMessage); message WM_DISPLAYCHANGE;
    { 系统关机/注销: 直接放行关闭, 不弹隐藏询问 }
    procedure WMQueryEndSession(var Message: TMessage); message WM_QUERYENDSESSION;
  private
    FWTSPaused: Boolean;
    FWTSResumeTimer: TTimer;
    { v1.5.2 托盘防误关: 点X弹窗(默认隐藏到托盘), 托盘图标双击/菜单恢复, 菜单退出才真关 }
    FTrayIcon: TTrayIcon;
    FTrayMenu: TPopupMenu;
    FRealExit: Boolean;
    FTrayHinted: Boolean;
    { controls }
    PageControl: TPageControl;
    TabOnline: TTabSheet;
    TabDetection: TTabSheet;
    TabScreenshot: TTabSheet;
    TabBanHistory: TTabSheet;
    TabBanList: TTabSheet;
    TabWhitelist: TTabSheet;
    TabM2Log: TTabSheet;
    StatusBar: TStatusBar;
    TimerRefresh: TTimer;
    TimerSyncSig: TTimer;
    { --- Top Banner Advert (banner_top) --- }
    pnlAdvert: TPanel;
    lblAdvert: TLabel;
    shpAccent: TShape;
    { --- ToolBar --- }
    ToolBar: TPanel;
    btnPack: TButton;
    btnActivate: TButton;
    btnSyncSig: TButton;
    btnToken: TButton;
    btnM2Allow: TButton;
    btnCheckUpdate: TButton;
btnAbout: TButton;
    { v2.2.8: 界面字号缩放按钮(用户反映字太小看不清) }
    btnScale: TButton;
    { v1.4.1 检测升级对话框控件 }
    FUpdDlg: TForm;
    FUpdRemote: TLabel;
    FUpdNote: TLabel;
    FUpdProgress: TProgressBar;
    FUpdGo: TButton;
    FUpdInfo: TUpdateInfo;
    FUpdBusy: Boolean;
    FUpdApplied: Boolean;
    FUpdDiag: TLabel;      { v1.0.3 下载失败诊断: 实际MD5/期望MD5/文件大小 }
    FUpdLocalMD5: string;   { 下载后实际文件MD5(小写) }
    FUpdDLSize: Integer;    { 下载到的文件大小 }
    { --- Right Sidebar Advert (gw_sidebar) --- }
    pnlSideAd: TPanel;
    pnlSideCard1: TPanel;
    lblSideCard1Title: TLabel;
    lblSideCard1Body: TLabel;
    pnlSideCard2: TPanel;
    lblSideCard2Title: TLabel;
    lblSideCard2Body: TLabel;
    pnlSideCard3: TPanel;
    lblSideCard3Title: TLabel;
    lblSideCard3Body: TLabel;
    pnlSideCard4: TPanel;
    lblSideCard4Title: TLabel;
    lblSideCard4Body: TLabel;
    pnlSideCard5: TPanel;
    lblSideCard5Title: TLabel;
    lblSideCard5Body: TLabel;
    { --- Advert timers & cache --- }
    FAdvertTimer: TTimer;
    FStartTimer: TTimer;
    FUpdTimer: TTimer;    { v1.4.1 在线更新轮询(10分钟) }
    FAdvertLoaded: Boolean;
    FUpdProgTimer: TTimer;
    FUpdNeedFinish: Boolean;
    FUpdDownloadOK: Boolean;
    FUpdActualMD5: string;
    FUpdActualSize: Int64;
    FUpdVerifying: Boolean;
    FUpdBytes: Integer;      { 下载线程实时报告的字节数(回调写入) }
    FUpdSpin: Integer;      { 旋转动画计数器 }
    FUpdChecked: Boolean;     { 后台检查更新已完成(无Queue, 字段直接写) }
    FUpdStage: (usChecking, usDownloading, usDone);  { 检查中/下载中/完成 }
    FUpdCheckStart: TDateTime;   { 检查开始时刻(看门狗用) }
    FForceUpdating: Boolean;   { 强制更新下载中标志(防重复触发) }
    FNewVerAvailable: Integer; { >0 = 有可用新版本号(状态栏提示用) }
    FTemplateVer: string;          { 客户端模板(AntiCheatPlug_template.dll)本地版本文本 }
    FTemplateUpdateAvail: Boolean; { 后台有更新的客户端模板可用 }
    FTemplateChecking: Boolean;    { 模板更新检查线程防重入 }
    FAdBannerCache: TStringList;   { banner_top lines }
    FAdSideCache: TStringList;     { gw_sidebar: title|body pairs }
    FAdCacheLock: TRTLCriticalSection;
    { online clients }
    lvOnline: TListView;
    pnlOnlineTop: TPanel;
    btnRefreshOnline: TButton;
    btnScreenshot: TButton;
    btnKick: TButton;
    btnBan: TButton;
    lblOnlineCount: TLabel;
    pmOnline: TPopupMenu;
    miScreenshot: TMenuItem;
    miProcList: TMenuItem;
    miIpWhite: TMenuItem;
    miIpBlack: TMenuItem;
    miMacWhite: TMenuItem;
    miMacBlack: TMenuItem;
    { detection log }
    lvDetection: TListView;
    pnlDetTop: TPanel;
    btnRefreshDet: TButton;
    btnExportCsv: TButton;
    btnClearDet: TButton;
    { screenshot }
    imgShot: TImage;
    { ban history }
    lvBanHistory: TListView;
    { ban list }
    lvBanList: TListView;
    pnlBanTop: TPanel;
    btnAddBan: TButton;
    btnDelBan: TButton;
    lvWhitelist: TListView;
    pnlWhiteTop: TPanel;
    btnDelWhite: TButton;
    { M2 interaction log }
    mmoM2Log: TMemo;
    pnlM2LogTop: TPanel;
    btnClearM2Log: TButton;
    { fields }
    FServer: TAntiCheatServer;
    FApi: TApiClient;
    FSignatures: TList<TSignatureItem>;
    FCurrentSigVersion: Integer;
    FActivated: Boolean;
    FClientItemMap: TDictionary<string, TListItem>;
    FLastSyncError: string;
    { Async "view process list" target key (server|character).
      Set when the admin right-clicks → RequestProcList queued; cleared when
      OnProcListReceived fires.  We match the target so concurrent requests
      show the right dialog (not another character's list). }
    FProcListPendingKey: string;
    FProcListRequestTime: TDateTime;
    { methods }
    procedure SuspendTimersForSessionChange;
    procedure OnWTSResumeTimer(Sender: TObject);
    procedure HandleAppException(Sender: TObject; E: Exception);
    procedure ServerProcListReceived(Sender: TObject; const AServer, ACharacter,
      AProcessList: string; AProcessCount: Integer);
    procedure InitAdCaches;
    procedure FreeAdCaches;
    procedure LoadAdvert;
    procedure LoadAdvertByPosition(const Position: string; OutList: TStringList);
    procedure RenderBannerAd;
    procedure RenderSideAd;
    procedure AdjustSideCardCount;  { 根据窗体高度自动显示4/5个卡片: 小窗口4, 全屏5 }
    procedure OnAdvertTimer(Sender: TObject);
    procedure OnUpdateTimer(Sender: TObject);
    procedure OnStartTimer(Sender: TObject);
    procedure BuildSideAd;
    function GenerateMachineCode: string;
    function DecStr(const Data: array of Byte): AnsiString;
    { v1.5.2 托盘防误关 }
    procedure BuildTrayIcon;
    procedure TrayIconClick(Sender: TObject);
    procedure TrayRestoreClick(Sender: TObject);
    procedure TrayExitClick(Sender: TObject);
    procedure HideToTray;
    procedure RestoreFromTray;
    function AskHideOrExit: TModalResult;
    procedure BuildUI;
    procedure BuildOnlineTab;
    procedure BuildDetectionTab;
    procedure BuildScreenshotTab;
    procedure BuildBanHistoryTab;
    procedure BuildBanListTab;
    procedure BuildWhitelistTab;
    procedure BuildM2LogTab;
    procedure FixListViewLastColumn(LV: TListView);
    procedure RefreshOnlineList;
    procedure RefreshDetectionList;
    procedure RefreshBanList;
    procedure RefreshBanHistory;
    procedure SaveBlackList;
    procedure LoadBlackList;
    procedure RefreshWhitelistList;
    procedure TimerRefreshTimer(Sender: TObject);
    procedure TimerSyncSigTimer(Sender: TObject);
    procedure btnRefreshOnlineClick(Sender: TObject);
    procedure btnKickClick(Sender: TObject);
    procedure btnBanClick(Sender: TObject);
    procedure btnScreenshotClick(Sender: TObject);
    procedure btnClearDetClick(Sender: TObject);
    procedure btnExportCsvClick(Sender: TObject);
    procedure btnAddBanClick(Sender: TObject);
    procedure btnDelBanClick(Sender: TObject);
    procedure btnDelWhiteClick(Sender: TObject);
    procedure btnPackClick(Sender: TObject);
    procedure btnActivateClick(Sender: TObject);
    procedure btnSyncSigClick(Sender: TObject);
    procedure btnTokenClick(Sender: TObject);
    procedure btnM2AllowClick(Sender: TObject);
    procedure btnCheckUpdateClick(Sender: TObject);
procedure btnAboutClick(Sender: TObject);
    { v2.2.8: 界面字号缩放设置(弹出选择 标准/大/特大) }
    procedure btnScaleClick(Sender: TObject);
    { v2.2.8: 缩放档位按钮点击 —— 把自身 Tag 写进宿主窗体 Tag 再关窗 }
    procedure ScaleGainBtnClick(Sender: TObject);
    procedure ShowUpdateDialog;
    procedure OnUpdateProgTimer(Sender: TObject);
    procedure FUpdGoClick(Sender: TObject);
    procedure FUpdCloseClick(Sender: TObject);
    procedure UpdDlgClose(Sender: TObject; var Action: TCloseAction);
    procedure ForceAutoUpdate(const Info: TUpdateInfo);
    procedure CheckUpdateSilent;
    function ApplyGatewayUpdate(const Info: TUpdateInfo): Boolean;
    function IsValidIPv4(const S: string): Boolean;
    procedure pmOnlineClick(Sender: TObject);
    procedure OnServerClientChange(Sender: TObject; Count: Integer);
    procedure OnServerDetection(Sender: TObject; Log: TDetectionLog);
    procedure OnServerM2Log(Sender: TObject; const Line: string);
    procedure AppendM2Log(const Line: string);
    procedure btnClearM2LogClick(Sender: TObject);
    procedure DoSyncClientChange;
    procedure DoSyncDetection(const Rule, CharName: string);
    procedure UpdateStatusBar;
    procedure CheckTemplateUpdateAsync;
    { 模板更新完成(PackForm 通知)后: 立即重读本地版本号 + 比对本地下载好的MD5, 清掉状态栏"(有更新)" }
    procedure TemplateUpdateCompleted(Sender: TObject; const ARemoteMD5: string);
    procedure LogMsg(const Msg: string);
    procedure LogDbg(const Msg: string);
    function GetSelectedClient(var Server, Character: string): Boolean;
    procedure UpdateActivateButton;
    procedure SyncSignatures;
    { v2.0.1: 释放FSignatures全部对象再Clear —— TList非OwnsObjects,
      直接Clear是确定性泄漏(每次特征库同步漏一批TSignatureItem) }
    procedure ReleaseSignatures;
    function StartupCDKCheck: Boolean;
    function BuildSignaturesJson: string;
    procedure SaveSignaturesToCache;
    procedure LoadSignaturesFromCache;
  public
    { v2.2 P0-1: 轮换客户端部署令牌并立即吊销存量会话(激活界面调用) }
    procedure RotateClientTokenNow;
  end;

var
  frmMain: TMainForm;

implementation

uses
  System.JSON, System.DateUtils, System.Hash, System.RegularExpressions, uAntiDebug;

{$R *.dfm}

{ WTS session notification API (avoid full Winapi.WtsApi32 dependency) }
function WTSRegisterSessionNotification(hwnd: HWND; dwFlags: DWORD): BOOL; stdcall; external 'wtsapi32.dll';
function WTSUnRegisterSessionNotification(hwnd: HWND): BOOL; stdcall; external 'wtsapi32.dll';
const
  NOTIFY_FOR_THIS_SESSION = 0;
  WTS_CONSOLE_CONNECT     = 1;
  WTS_CONSOLE_DISCONNECT  = 2;
  WTS_REMOTE_CONNECT      = 3;
  WTS_REMOTE_DISCONNECT   = 4;
  WTS_SESSION_LOCK        = 7;
  WTS_SESSION_UNLOCK      = 8;

{ local signature cache key (prevents clients from reading gateway cache directly) }
const
  { AES-256-CBC 固化密钥(32字节): 特征缓存加密, 反编译者即使拿到乱码也需此密钥还原 }
  SIG_AES_KEY: array[0..31] of Byte = ($D0, $0A, $2F, $E5, $53, $E2, $C3, $9A, $5F, $62, $9E, $B2, $68, $06, $F7, $44, $06, $9E, $88, $5A, $E8, $24, $4D, $01, $2B, $97, $66, $40, $84, $28, $19, $BE);
  SIG_CACHE_MAGIC: array[0..3] of Byte = ($53, $49, $47, $44); { 'SIGD' }
  { verbose log switch: True=output routine flow logs ([AD] polling/[SIG] sync success etc., very chatty);
    False=only errors/warnings. Set True and recompile when debugging protocol issues }
  LOG_VERBOSE = False;

{ user data directory: C:\Users\<user>\AppData\Local\AntiCheatGateway\
  Signature cache stored here, not in EXE directory (avoids exposure to server directory visitors,
  and prevents cache write failures when EXE is placed in restricted directories like Program Files).
  Falls back to EXE directory when environment variables are missing. }
function GetUserDataDir: string;
begin
  { v2.0.2: 特征缓存统一到程序目录 data\ (GetDataDir 自带旧文件迁移,
    含旧 LOCALAPPDATA\AntiCheatGateway 缓存与拼接bug产物)。
    返回值带末尾反斜杠, 调用方直接 + 文件名。 }
  Result := GetDataDir;
end;

{ v2.2 P0-1: 轮换客户端部署令牌并立即吊销存量会话。
  轮换后所有旧插件无法注册新会话(旧令牌403), 需重新打包下发 }
procedure TMainForm.RotateClientTokenNow;
begin
  Config.RegenerateClientToken;
  if FServer <> nil then
  begin
    FServer.SetClientToken(Config.ClientToken);
    FServer.RevokeClientSessions;
  end;
  AppendM2Log('[Security] client token rotated: gen=' + IntToStr(Config.ClientTokenGen) +
    ' (all distributed plugins must be repacked)');
end;

{ v2.0.36: 特征缓存目录迁移到 %LOCALAPPDATA%\AntiCheatGateway\ (不再用 data\) }
function GetSigCacheDir: string;
var
  LocalAppData: string;
begin
  Result := GetDataDir;
  try
    LocalAppData := GetEnvironmentVariable('LOCALAPPDATA');
    if LocalAppData <> '' then
    begin
      Result := IncludeTrailingPathDelimiter(LocalAppData) + 'AntiCheatGateway\' + PathDelim;
      if not DirectoryExists(Result) then
        ForceDirectories(Result);
    end;
  except
    { 目录创建失败: 回退 data\ 兜底, 不崩 }
    Result := GetDataDir;
  end;
end;

{ log sanitization: replace PHP gateway URL/hostname appearing in messages with placeholders.
  Network exception E.Message (e.g. DNS resolution failure) may contain hostname, which would end up in gateway.log without processing }
function SanitizeNetMsg(const S: string): string;
var
  U, Host: string;
  P: Integer;
begin
  Result := S;
  U := Config.GatewayURL;
  if (U <> '') and ContainsText(Result, U) then
    Result := StringReplace(Result, U, '[PHPGateway]', [rfReplaceAll, rfIgnoreCase]);
  { extract hostname (DNS errors only contain hostname without full URL) }
  Host := U;
  P := Pos('://', Host);
  if P > 0 then
    Delete(Host, 1, P + 2);
  P := Pos('/', Host);
  if P > 0 then
    Delete(Host, P, MaxInt);
  P := Pos(':', Host);
  if P > 0 then
    Delete(Host, P, MaxInt);
  if (Length(Host) > 3) and ContainsText(Result, Host) then
    Result := StringReplace(Result, Host, '[PHPGateway]', [rfReplaceAll, rfIgnoreCase]);
end;

{ TMainForm }

procedure TMainForm.FormCreate(Sender: TObject);
var
  DbgName: string;
begin
  { v2.2.1: 显式加载 exe 内嵌主图标(rc 里 MAINICON ICON "app.ico")。
    原因: MainForm.dfm 未写 Icon 属性, 代码也从不设 Application.Icon,
    图标完全依赖 IDE/MSBuild 的 dproj(DCC_IconFile/Icon_MainIcon)注入 ->
    用命令行 dcc32 编译时不生效 -> 标题栏/任务栏/托盘显示系统默认空白图标。
    用资源名(而非序号1)加载: VMP 加壳可能打乱资源序号, 具名更稳。 }
  Self.Icon.LoadFromResourceName(HInstance, 'MAINICON');
  Application.Icon.Assign(Self.Icon);
  Self.OnResize := FormResize;
  Self.OnCloseQuery := FormCloseQuery;
  { v1.5.2 托盘防误关 }
  BuildTrayIcon;
  { 注册 WTS 会话通知: RDP 断连/重连时暂停定时器, 防止窗口句柄重建期间 AV }
  FWTSPaused := False;
  try
    WTSRegisterSessionNotification(Self.Handle, NOTIFY_FOR_THIS_SESSION);
  except
  end;
  { 全局异常处理器: RDP 切换时 VCL DoubleBuffered 位图可能 AV, 拦截不弹框 }
  Application.OnException := HandleAppException;
  Self.OnShow := FormShow;
  Caption := '擎天反外挂封挂网关';
  SkinLog('TMainForm.FormCreate begin, skin=' + BoolToStr(IsSkinActive, True));
  { Widen window to fit right sidebar (240px), also grow height slightly for footer banner }
  Width := 1260;
  Height := 760;
  Position := poScreenCenter;
  { 皮肤模式: 窗体不设 Color, 由 Emerald Light Slate 皮肤绘制窗体底与渐变。
    窗体一旦设了自定义 Color, 其内所有按钮/页签/输入框会整体退回
    系统经典主题绘制 —— 这是"按钮样式跟测试程序不一样"的根本原因。 }
  Font.Name := FONT_UI;
  DoubleBuffered := True;
  AutoScroll := False;  { 禁用窗体级滚动条，侧栏空间不够时靠 AdjustSideCardCount 自动隐藏第5张卡片 }

  { v1.4.1 自更新支持: /restart=强制更新自动重启(等旧进程释放端口); 清理残留旧版 }
  if FindCmdLineSwitch('restart') then
    Sleep(1500);
  DeleteFile(ParamStr(0) + '.old');

  { Advert cache + lock (must be created before BuildUI / LoadAdvert) }
  InitAdCaches;

  { Anti-debug detection: log only, do not block (avoid false positives) }
  try
    DbgName := DetectDebugger;
  except
    DbgName := '';
  end;
  if DbgName <> '' then
  begin
    LogMsg('[Security] Debugger detected: ' + DbgName);
  end;

  FSignatures := TList<TSignatureItem>.Create;
  FCurrentSigVersion := Config.SigVersion;
  FActivated := Config.Activated;

  { init machine code on first run }
  if Config.MachineCode = '' then
  begin
    Config.MachineCode := GenerateMachineCode;
    Config.Save;
  end;

  LoadSignaturesFromCache;
  { v2.0.36: 清理旧 XOR 缓存(data\), 已迁移到 LOCALAPPDATA\|AntiCheatGateway }
  try
    if FileExists(GetDataDir + 'signatures.dat') then
      DeleteFile(GetDataDir + 'signatures.dat');
  except
  end;
  BuildUI;

  { whitelist tab hidden for now (not in use) }
  if TabWhitelist <> nil then
    TabWhitelist.TabVisible := False;

  { advert delayed load via FStartTimer 500ms, avoids OnShow/dfm binding conflicts }
  FAdvertLoaded := False;
  FStartTimer := TTimer.Create(Self);
  FStartTimer.Interval := 500;
  FStartTimer.OnTimer := OnStartTimer;
  FStartTimer.Enabled := True;

  { v1.4.1 在线更新轮询: 每1小时检查一次网关新版本(强制更新自动安装重启) }
  FUpdTimer := TTimer.Create(Self);
  { candidate-to-PHP cadence: 10 minutes (v2.1.6). }
  FUpdTimer.Interval := 10 * 60 * 1000;
  FUpdTimer.OnTimer := OnUpdateTimer;
  FUpdTimer.Enabled := True;

  FAdvertTimer := TTimer.Create(Self);
  { 3-minute advert refresh + node heartbeat interval }
  FAdvertTimer.Interval := 180000;
  FAdvertTimer.OnTimer := OnAdvertTimer;
  FAdvertTimer.Enabled := True;

  { online list item map }
  FClientItemMap := TDictionary<string, TListItem>.Create;

  UpdateActivateButton;

  FServer := TAntiCheatServer.Create(Config.ListenPort);
  FServer.OnClientChange := OnServerClientChange;
  FServer.OnDetection := OnServerDetection;
  FServer.OnM2Log := OnServerM2Log;
  FServer.OnProcListReceived := ServerProcListReceived;
  FProcListPendingKey := '';

  LoadBlackList;  { load ban list from file }

  FApi := TApiClient.Create(Config.GatewayURL, Config.GatewayRelayURL, Config.GatewayRelay2URL);

  { Configure anti-cheat server's advert forwarding credentials (used by /v1/gw/adverts and /v1/gw/m2panel) }
  FServer.SetGatewayForward(Config.GatewayURL, Config.CDK, Config.MachineCode);
  FServer.SetCustomerKey(Config.CustomerKey);

  if FActivated then
  begin
    { set API credentials (ts/cdk envelope) and gateway token before any sync }
    FApi.SetCredentials(Config.CDK, Config.MachineCode);
    FApi.CustomerKey := Config.CustomerKey;
    FServer.SetAuthToken(Config.AuthToken);
    { v2.2 P0-1: 客户端部署令牌(与 M2 令牌分离) }
    FServer.SetClientToken(Config.ClientToken);

    { v1.4.1: 恢复动态信任公钥链并向PHP同步(轮换私钥后客户端自动获得新公钥) }
    FApi.LoadTrustedKeysFromConfig;
    FApi.SyncPubKeys;

    { online CDK recheck on startup: do not start service if PHP explicitly rejects (suspended/expired/disabled) }
    if not StartupCDKCheck then
    begin
      StatusBar.Panels[0].Text := '状态: CDK已被暂停';
      TimerSyncSig.Enabled := False;
    end
    else
    begin
      { v1.4.1 启动静默检查更新(有新版仅在按钮上标注) }
      CheckUpdateSilent;
      if FServer.Start then
    begin
      StatusBar.Panels[0].Text := '状态: 运行中';
      // on startup load signatures from local cache first
      if FSignatures.Count = 0 then
        LoadSignaturesFromCache;
      // push to HTTP server
      if FSignatures.Count > 0 then
        FServer.SetSignatures(BuildSignaturesJson, FCurrentSigVersion);
      UpdateStatusBar;
      // async sync from PHP
      SyncSignatures;
    end
    else
    begin
      StatusBar.Panels[0].Text := '状态: 启动失败(端口被占用)';
    end;
    end;   { closes the v1.4.1 else-begin }
  end
  else
  begin
    StatusBar.Panels[0].Text := '状态: 未启动';
  end;

  TimerRefresh.Enabled := True;
  TimerSyncSig.Enabled := FActivated and FServer.Active;  { stop polling if recheck or start failed }
  UpdateStatusBar;

  { auto-detect local public IP and save to ServerIP }
  AutoDetectServerIP;
end;

procedure TMainForm.FormDestroy(Sender: TObject);
begin
  { 0. unregister WTS notification }
  try
    WTSUnRegisterSessionNotification(Self.Handle);
  except
  end;

  { 0.1 stop WTS resume timer }
  if FWTSResumeTimer <> nil then begin
    FWTSResumeTimer.Enabled := False;
    FWTSResumeTimer.Free;
    FWTSResumeTimer := nil;
  end;

  { 1. stop and free timers first, prevents released-control callbacks (AV) }
  if TimerRefresh <> nil then
  begin
    TimerRefresh.Enabled := False;
    TimerRefresh.Free;
    TimerRefresh := nil;
  end;
  if TimerSyncSig <> nil then
  begin
    TimerSyncSig.Enabled := False;
    TimerSyncSig.Free;
    TimerSyncSig := nil;
  end;
  if FStartTimer <> nil then begin FStartTimer.Enabled := False; FStartTimer.Free; FStartTimer := nil; end;
  if FAdvertTimer <> nil then begin FAdvertTimer.Enabled := False; FAdvertTimer.Free; FAdvertTimer := nil; end;
  if FUpdTimer <> nil then begin FUpdTimer.Enabled := False; FUpdTimer.Free; FUpdTimer := nil; end;
  if FUpdProgTimer <> nil then begin FUpdProgTimer.Enabled := False; FUpdProgTimer.Free; FUpdProgTimer := nil; end;

  { 2. stop then free server (stop first, then free) }
  if FServer <> nil then
  begin
    FServer.OnClientChange := nil;  { disconnect events to avoid callbacks during free }
    FServer.OnDetection := nil;
    FServer.OnM2Log := nil;
    FServer.OnProcListReceived := nil;  { v1.4.2: 原漏置空 — HandleProcList的Queue闭包捕获Evt+Self, Free后执行=野指针 }
    SaveBlackList;  { save ban list to file }
    FServer.Stop;
    { v1.4.2: Stop后Indy线程可能刚Queue了闭包, Free前排干主线程队列
      (此刻窗体/控件均存活, RefreshOnlineList的FServer=nil守卫兜底) }
    CheckSynchronize;
    FServer.Free;
    FServer := nil;
  end;

  { 3. free API client }
  if FApi <> nil then
  begin
    FApi.Free;
    FApi := nil;
  end;

  { 4. free signature list (v2.0.1: 先释放对象再销毁列表, 修复退出泄漏) }
  if FSignatures <> nil then
  begin
    ReleaseSignatures;
    FSignatures.Free;
    FSignatures := nil;
  end;

  { 5. free client item map (only the dictionary, not ListItems owned by lvOnline) }
  if FClientItemMap <> nil then
  begin
    FClientItemMap.Clear;
    FClientItemMap.Free;
    FClientItemMap := nil;
  end;

  { 6. free advert caches }
  FreeAdCaches;
end;

{ =============== v1.5.2 托盘防误关 =============== }

procedure TMainForm.BuildTrayIcon;
var
  mi: TMenuItem;
begin
  FRealExit := False;
  FTrayHinted := False;
  FTrayMenu := TPopupMenu.Create(Self);
  mi := TMenuItem.Create(FTrayMenu);
  mi.Caption := '打开主界面';
  mi.OnClick := TrayRestoreClick;
  FTrayMenu.Items.Add(mi);
  mi := TMenuItem.Create(FTrayMenu);
  mi.Caption := '-';
  FTrayMenu.Items.Add(mi);
  mi := TMenuItem.Create(FTrayMenu);
  mi.Caption := '退出网关';
  mi.OnClick := TrayExitClick;
  FTrayMenu.Items.Add(mi);

  FTrayIcon := TTrayIcon.Create(Self);
  FTrayIcon.Icon := Application.Icon;
  FTrayIcon.Hint := '擎天封挂网关 - 双击打开主界面, 右键更多';
  FTrayIcon.PopupMenu := FTrayMenu;
  FTrayIcon.OnClick := TrayIconClick;
  FTrayIcon.Visible := False;  { 仅隐藏到托盘时才点亮 }
end;

procedure TMainForm.TrayIconClick(Sender: TObject);
begin
  if not Visible then RestoreFromTray;
end;

procedure TMainForm.TrayRestoreClick(Sender: TObject);
begin
  if not Visible then RestoreFromTray;
end;

procedure TMainForm.TrayExitClick(Sender: TObject);
begin
  FRealExit := True;
  PostMessage(Handle, WM_CLOSE, 0, 0);  { 走标准 OnCloseQuery/OnClose 优雅关闭 }
end;

procedure TMainForm.HideToTray;
begin
  FTrayIcon.Visible := True;
  Hide;
  if not FTrayHinted then
  begin
    FTrayIcon.BalloonTitle := '网关已最小化到托盘';
    FTrayIcon.BalloonHint := '仍在正常提供服务。双击托盘图标打开主界面, 右键图标可退出。';
    FTrayIcon.BalloonTimeout := 4000;
    FTrayIcon.ShowBalloonHint;
    FTrayHinted := True;  { 气泡只提示一次, 之后安静 }
  end;
end;

procedure TMainForm.RestoreFromTray;
begin
  FTrayIcon.Visible := False;
  Application.Restore;
  Show;
  WindowState := wsNormal;
  BringToFront;
end;

{ 点X弹窗: 0隐藏/退出二选一, Esc=取消留在原界面。
  返回 mrYes=隐藏到托盘 / mrNo=退出程序 / mrCancel=取消 }
function TMainForm.AskHideOrExit: TModalResult;
var
  dlg: TForm;
  b: TButton;
begin
  Result := mrCancel;
  dlg := CreateMessageDialog(
    '关闭网关将断开所有在线客户端的校验服务。' + #13#10#13#10 +
    '要隐藏到托盘继续运行，还是退出程序？',
    mtConfirmation, [mbYes, mbNo, mbCancel], mbYes);
  try
    dlg.Caption := '擎天封挂网关';
    b := dlg.FindComponent('Yes') as TButton;
    if b <> nil then b.Caption := '隐藏到托盘(&H)';
    b := dlg.FindComponent('No') as TButton;
    if b <> nil then b.Caption := '退出程序(&E)';
    b := dlg.FindComponent('Cancel') as TButton;
    if b <> nil then b.Caption := '取消';
    Result := dlg.ShowModal;
  finally
    dlg.Free;
  end;
end;

procedure TMainForm.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
var
  r: TModalResult;
begin
  { 放行路径: 托盘菜单退出 / 系统关机(WM_QUERYENDSESSION) / 窗口隐藏中的系统级关闭 }
  if FRealExit or (not Visible) then
  begin
    CanClose := True;
    Exit;
  end;
  { 用户点X(窗口可见): 弹窗询问, 不直接关闭 }
  CanClose := False;
  r := AskHideOrExit;
  if r = mrYes then
    HideToTray
  else if r = mrNo then
  begin
    FRealExit := True;   { 先置位再重入Close, 否则OnCloseQuery会再次弹窗死循环 }
    PostMessage(Handle, WM_CLOSE, 0, 0);
  end;
end;

procedure TMainForm.WMQueryEndSession(var Message: TMessage);
begin
  FRealExit := True;  { 系统关机/注销: 跳过弹窗直接放行 }
  Message.Result := 1;
end;

procedure TMainForm.FormClose(Sender: TObject; var Action: TCloseAction);
begin
  Action := caFree;
  { 兜底退出: 优雅关闭(Stop/Free/Indy线程收尾)偶发卡住会残留进程, 导致无法替换EXE。
    由独立线程超时后强制结束进程; 正常退出(几秒内完成)不受影响。 }
  TThread.CreateAnonymousThread(
    procedure
    begin
      Sleep(5000);
      ExitProcess(0);
    end
  ).Start;
end;

{ =============== RDP 会话切换保护 =============== }

procedure TMainForm.HandleAppException(Sender: TObject; E: Exception);
var
  SL: TStringList;
  LogPath: string;
begin
  if (E is EAccessViolation) then
  begin
    { RDP 切换分辨率时 VCL 内部 DoubleBuffered 位图 AV, 记录日志不弹框 }
    try
      LogPath := ExtractFilePath(ParamStr(0)) + 'gateway_error.log';
      SL := TStringList.Create;
      try
        { #8a 修复: 先载入历史 -> 只追加一次 -> 统一裁剪到 1000 行。
          原实现"先判上限再载入"(上限永不触发) 且把同一条消息写了两遍 }
        if FileExists(LogPath) then
          SL.LoadFromFile(LogPath);
        SL.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) +
          '  AV suppressed: ' + E.Message);
        while SL.Count > 1000 do
          SL.Delete(0);
        SL.SaveToFile(LogPath);
      finally
        SL.Free;
      end;
    except
    end;
    Exit;
  end;
  { 其他异常正常弹框 }
  Application.ShowException(E);
end;

procedure TMainForm.SuspendTimersForSessionChange;
begin
  { 仅做一次性标记: 不在会话/分辨率切换时停定时器。
    依赖全局异常抑制来吞掉重绘期间的瞬时 AV, 心跳永不卡死。 }
  FWTSPaused := True;
  if FWTSResumeTimer = nil then
    FWTSResumeTimer := TTimer.Create(Self);
  FWTSResumeTimer.Interval := 3000;
  FWTSResumeTimer.OnTimer := OnWTSResumeTimer;
  FWTSResumeTimer.Enabled := True;
end;

procedure TMainForm.OnWTSResumeTimer(Sender: TObject);
begin
  if not FWTSPaused then Exit;
  FWTSPaused := False;

  if FWTSResumeTimer <> nil then
  begin
    FWTSResumeTimer.Enabled := False;
    FWTSResumeTimer.Free;
    FWTSResumeTimer := nil;
  end;

  { 全局重绘一次, 让 VCL 以新分辨率重建双缓冲位图 }
  try
    Realign;
    Repaint;
  except
  end;
end;

procedure TMainForm.WMWTSSessionChange(var Message: TMessage);
begin
  inherited;
  case Message.WParam of
    WTS_CONSOLE_DISCONNECT, WTS_REMOTE_DISCONNECT,
    WTS_SESSION_LOCK, WTS_SESSION_UNLOCK,
    WTS_CONSOLE_CONNECT, WTS_REMOTE_CONNECT:
      SuspendTimersForSessionChange;
  end;
end;

procedure TMainForm.WMDisplayChange(var Message: TMessage);
begin
  inherited;
  { 分辨率变更: 只标记并延时重绘一次, 不暂停任何定时器 }
  SuspendTimersForSessionChange;
end;

{ 窗体大小变化时动态调整所有 ListView 最后一列宽度，确保网格线对齐到右边 }
procedure TMainForm.FormResize(Sender: TObject);
begin
  if FWTSPaused then Exit;
  FixListViewLastColumn(lvOnline);
  FixListViewLastColumn(lvDetection);
  FixListViewLastColumn(lvBanHistory);
  FixListViewLastColumn(lvBanList);
  FixListViewLastColumn(lvWhitelist);

  { "反挂在网关在线: X"标签动态靠右对齐（避免 akRight Anchor 和 ScaleBy 冲突导致被按钮遮挡） }
  if Assigned(pnlOnlineTop) and Assigned(lblOnlineCount) then
  begin
    lblOnlineCount.Left := pnlOnlineTop.ClientWidth - lblOnlineCount.Width - 16;
    lblOnlineCount.Top := (pnlOnlineTop.ClientHeight - lblOnlineCount.Height) div 2;
  end;

  { 窗体尺寸变化时, 根据高度动态调整侧栏卡片数量 (小窗口4个, 全屏5个) }
  AdjustSideCardCount;
end;

{ 窗体完全显示后再调一次列宽，确保 ClientWidth 已正确计算 }
procedure TMainForm.FormShow(Sender: TObject);
begin
  FixListViewLastColumn(lvOnline);
  FixListViewLastColumn(lvDetection);
  FixListViewLastColumn(lvBanHistory);
  FixListViewLastColumn(lvBanList);
  FixListViewLastColumn(lvWhitelist);

  { "反挂在网关在线: X"标签首次显示后靠右对齐 }
  if Assigned(pnlOnlineTop) and Assigned(lblOnlineCount) then
  begin
    lblOnlineCount.Left := pnlOnlineTop.ClientWidth - lblOnlineCount.Width - 16;
    lblOnlineCount.Top := (pnlOnlineTop.ClientHeight - lblOnlineCount.Height) div 2;
  end;

  { 首次显示后, ClientHeight 已稳定, 决定显示 4 个还是 5 个卡片 }
  AdjustSideCardCount;
  { 异步查一次客户端模板是否有更新(不阻塞 UI) }
  CheckTemplateUpdateAsync;
end;

procedure TMainForm.BuildUI;
var
  pnlContent: TPanel;
  { v2.2.8: 界面缩放百分比, 用于按比例放大横幅/工具栏/广告卡片尺寸 }
  S: Integer;
begin
  S := GetUiFontScale;
  { =============== 1. Top Banner Advert (banner_top) - 深色科技风 =============== }
  pnlAdvert := TPanel.Create(Self);
  pnlAdvert.Parent := Self;
  pnlAdvert.Align := alTop;
  { v2.2.8: 横幅高度随界面缩放同步放大, 否则放大字号后文字被裁 }
  pnlAdvert.Height := 50 * S div 100;
  pnlAdvert.BevelOuter := bvNone;
  { 横幅是纯装饰区(内部无 TButton/TEdit 等可托管控件),
    保留自定义配色不会影响皮肤对其它控件的接管。
    关键: 必须从 StyleElements 移除 seClient —— 否则皮肤会接管面板客户区,
    把我们设的 Color 覆盖成皮肤白底(这就是设了 Color 却仍显示白色的原因)。
    StyleElements 默认含 seClient, 要去掉它才能让自绘底色生效。 }
  pnlAdvert.StyleElements := [seFont, seBorder];
  pnlAdvert.ParentColor := False;
  pnlAdvert.Color := CLR_BG_DARKEST;
  pnlAdvert.Visible := True;
  pnlAdvert.Font.Name := FONT_UI;
  pnlAdvert.DoubleBuffered := True;

  { 顶部强调色装饰线 }
  shpAccent := TShape.Create(Self);
  shpAccent.Parent := pnlAdvert;
  shpAccent.Align := alBottom;
  shpAccent.Height := 2;
  shpAccent.Brush.Color := CLR_ACCENT;
  shpAccent.Brush.Style := bsSolid;
  shpAccent.Pen.Style := psClear;

  lblAdvert := TLabel.Create(Self);
  lblAdvert.Parent := pnlAdvert;
  { v2.2.8: 高度随缩放放大(原 20px 装不下放大后的字), 垂直居中 }
  lblAdvert.SetBounds(16, 16 * S div 100,
    1200, 22 * S div 100);
  lblAdvert.Anchors := [akLeft, akTop, akRight];
  lblAdvert.Font.Name := FONT_UI;
  lblAdvert.Font.Size := FONT_SIZE_MD;
  lblAdvert.Font.Style := [fsBold];
  lblAdvert.Font.Color := CLR_TEXT_ACCENT;
  lblAdvert.Caption := '广告位招租';

  { =============== 2. ToolBar (深色工具栏) =============== }
  ToolBar := TPanel.Create(Self);
  ToolBar.Parent := Self;
  ToolBar.Align := alTop;
  { v2.2.8: 工具栏高度随缩放, 否则放大字号后按钮文字被切 }
  ToolBar.Height := 60 * S div 100;
  ToolBar.BevelOuter := bvNone;
  { 关键修复: 工具栏曾是 ParentColor=False + Color=深色, 导致其上的
    7 个按钮(打包插件/同步特征库/网关令牌/M2白名单/激活CDK/检测升级/关于)
    整体退回系统经典主题绘制 —— 就是"按钮样式跟测试程序不一样"的根因。
    皮肤模式下容器必须保持未修改状态, 按钮才会走皮肤管线。 }
  ToolBar.ParentBackground := True;
  ToolBar.ParentColor := True;
  ToolBar.DoubleBuffered := True;

  { v2.2.8: 工具栏按钮坐标/尺寸按界面缩放统一放大。
    S = 缩放百分比; 下方所有 SetBounds 的基准值 ×S/100。 }

  btnPack := TButton.Create(ToolBar);
  btnPack.Parent := ToolBar;
  btnPack.SetBounds(16 * S div 100, 14 * S div 100, 110 * S div 100, 34 * S div 100);
  btnPack.Caption := '打包插件';
  ApplyButtonSmall(btnPack, CLR_BTN_PRIMARY);
  btnPack.OnClick := btnPackClick;

  btnSyncSig := TButton.Create(ToolBar);
  btnSyncSig.Parent := ToolBar;
  btnSyncSig.SetBounds(136 * S div 100, 14 * S div 100, 110 * S div 100, 34 * S div 100);
  btnSyncSig.Caption := '同步特征库';
  ApplyButtonSmall(btnSyncSig, CLR_BTN_SUCCESS);
  btnSyncSig.OnClick := btnSyncSigClick;

  { Token button: must match token configured in M2 plugin }
  btnToken := TButton.Create(ToolBar);
  btnToken.Parent := ToolBar;
  btnToken.SetBounds(256 * S div 100, 14 * S div 100, 110 * S div 100, 34 * S div 100);
  btnToken.Caption := '网关令牌';
  ApplyButtonSmall(btnToken, CLR_BTN_WARN);
  btnToken.OnClick := btnTokenClick;

  { M2 source whitelist button: edits m2_allow.txt (one IP per line) }
  btnM2Allow := TButton.Create(ToolBar);
  btnM2Allow.Parent := ToolBar;
  btnM2Allow.SetBounds(376 * S div 100, 14 * S div 100, 110 * S div 100, 34 * S div 100);
  btnM2Allow.Caption := 'M2白名单';
  ApplyButtonSmall(btnM2Allow, CLR_BTN_GRAY);
  btnM2Allow.OnClick := btnM2AllowClick;

  btnActivate := TButton.Create(ToolBar);
  btnActivate.Parent := ToolBar;
  btnActivate.SetBounds(496 * S div 100, 14 * S div 100, 130 * S div 100, 34 * S div 100);
  btnActivate.Caption := '激活CDK';
  ApplyButtonSmall(btnActivate, CLR_BTN_DANGER);
  btnActivate.OnClick := btnActivateClick;

  { v1.4.1 在线更新: 检测升级按钮(点击弹出本地/网关版本对比对话框) }
  btnCheckUpdate := TButton.Create(ToolBar);
  btnCheckUpdate.Parent := ToolBar;
  btnCheckUpdate.SetBounds(636 * S div 100, 14 * S div 100, 110 * S div 100, 34 * S div 100);
  btnCheckUpdate.Caption := '检测升级';
  ApplyButtonSmall(btnCheckUpdate, CLR_BTN_SUCCESS);
  { About }
  btnAbout := TButton.Create(ToolBar);
  btnAbout.Parent := ToolBar;
  btnAbout.SetBounds(752 * S div 100, 14 * S div 100, 90 * S div 100, 34 * S div 100);
  btnAbout.Caption := '关于';
  btnAbout.OnClick := btnAboutClick;
  btnCheckUpdate.OnClick := btnCheckUpdateClick;

  { v2.2.8: 界面字号缩放(靠右锚定, 随窗口宽度浮动)。
    用户反映默认字号太小看不清, 点此选择 标准/大/特大 并重启生效。 }
  btnScale := TButton.Create(ToolBar);
  btnScale.Parent := ToolBar;
  btnScale.Anchors := [akTop, akRight];
  btnScale.SetBounds(ToolBar.Width - 106 * S div 100, 14 * S div 100,
    90 * S div 100, 34 * S div 100);
  btnScale.Caption := '界面缩放';
  ApplyButtonSmall(btnScale, CLR_BTN_GRAY);
  btnScale.OnClick := btnScaleClick;

  { 工具栏底部分隔线 }
  with TShape.Create(Self) do
  begin
    Parent := ToolBar;
    Align := alBottom;
    Height := 1;
    Brush.Color := CLR_BORDER;
    Brush.Style := bsSolid;
    Pen.Style := psClear;
  end;

  { =============== 3. StatusBar (placed before footer ad so footer sits above it) =============== }
  { 客户端模板本地版本文本: 状态栏与"打包插件"共用 uConfig.QueryLocalTemplateVersion }
  FTemplateVer := QueryLocalTemplateVersion(ExtractFilePath(ParamStr(0)) + 'AntiCheatPlug_template.dll');
  if FTemplateVer = '' then FTemplateVer := '未知';
  StatusBar := TStatusBar.Create(Self);
  StatusBar.Parent := Self;
  StatusBar.SimplePanel := False;
  StatusBar.Height := 28;
  StatusBar.Panels.Add;
  StatusBar.Panels.Add;
  StatusBar.Panels.Add;
  StatusBar.Panels.Add;
  StatusBar.Panels.Add;
  StatusBar.Panels[0].Width := 240;
  StatusBar.Panels[1].Width := 130;
  StatusBar.Panels[2].Width := 110;
  StatusBar.Panels[3].Width := 260;
  StatusBar.Panels[4].Width := 340;
  StatusBar.Panels[0].Text := '状态: 未启动';
  StatusBar.Panels[1].Text := '端口: ' + IntToStr(Config.ListenPort);
  StatusBar.Panels[2].Text := '客户端: 0';
  StatusBar.Panels[3].Text := '特征库: 未加载';
  StatusBar.Panels[4].Text := '网关版本 ' + GATEWAY_APP_VERSION_TEXT + ' | 插件模板 ' + FTemplateVer;
  ApplyStatusBarStyle(StatusBar);

  { =============== 4. Right Sidebar Advert (alRight) - MUST be created before alClient! =============== }
  BuildSideAd;

  { =============== 6. Content container: PageControl (alClient) - fills remaining space =============== }
  pnlContent := TPanel.Create(Self);
  pnlContent.Parent := Self;
  pnlContent.Name := 'pnlContent';
  pnlContent.Align := alClient;
  pnlContent.BevelOuter := bvNone;
  { 关键修复: 内容区曾是 ParentColor=False + Color=深色, 导致 PageControl
    及其所有页签内的控件不被皮肤托管。 }
  pnlContent.ParentBackground := True;
  pnlContent.ParentColor := True;
  pnlContent.DoubleBuffered := True;

  { --- PageControl occupies remaining space --- }
  PageControl := TPageControl.Create(Self);
  PageControl.Parent := pnlContent;
  PageControl.Align := alClient;
  PageControl.Style := tsTabs;
  ApplyPageControlStyle(PageControl);

  TabOnline := TTabSheet.Create(PageControl);
  TabOnline.Caption := '在线客户端';
  TabOnline.PageControl := PageControl;

  TabDetection := TTabSheet.Create(PageControl);
  TabDetection.Caption := '检测日志';
  TabDetection.PageControl := PageControl;

  TabScreenshot := TTabSheet.Create(PageControl);
  TabScreenshot.Caption := '屏幕截图';
  TabScreenshot.PageControl := PageControl;
  TabScreenshot.TabVisible := False;  { screenshots saved to disk, open via folder }

  TabBanHistory := TTabSheet.Create(PageControl);
  TabBanHistory.Caption := '封禁历史';
  TabBanHistory.PageControl := PageControl;

  TabBanList := TTabSheet.Create(PageControl);
  TabBanList.Caption := '封禁列表';
  TabBanList.PageControl := PageControl;

  TabWhitelist := TTabSheet.Create(PageControl);
  TabWhitelist.Caption := '白名单';
  TabWhitelist.PageControl := PageControl;

  TabM2Log := TTabSheet.Create(PageControl);
  TabM2Log.Caption := 'M2交互日志';
  TabM2Log.PageControl := PageControl;

  { timers }
  TimerRefresh := TTimer.Create(Self);
  TimerRefresh.Interval := 15000;   { v2.1.2: 界面刷新/心跳 30s→15s }
  TimerRefresh.OnTimer := TimerRefreshTimer;
  TimerRefresh.Enabled := False;

  TimerSyncSig := TTimer.Create(Self);
  TimerSyncSig.Interval := 300000; // sync from PHP every 5 minutes
  TimerSyncSig.OnTimer := TimerSyncSigTimer;
  TimerSyncSig.Enabled := False;

  BuildOnlineTab;
  BuildDetectionTab;
  BuildScreenshotTab;
  BuildBanHistoryTab;
  BuildBanListTab;
  BuildWhitelistTab;
  BuildM2LogTab;

  { Apply dark tech styling to all listviews }
  ApplyListViewStyle(lvOnline);
  ApplyListViewStyle(lvDetection);
  ApplyListViewStyle(lvBanHistory);
  ApplyListViewStyle(lvBanList);
  ApplyListViewStyle(lvWhitelist);

  { 手动调整最后一列宽度，确保网格线对齐（Width=-2 在某些版本不生效） }
  FixListViewLastColumn(lvOnline);
  FixListViewLastColumn(lvDetection);
  FixListViewLastColumn(lvBanHistory);
  FixListViewLastColumn(lvBanList);
  FixListViewLastColumn(lvWhitelist);

  { === DPI 自适应缩放（整个窗体统一处理，所有控件只缩放一次） ===
    设计尺寸基于 96PPI（100% 缩放），系统是 125%/150%/200% 时整体等比放大。
    Vcl.Forms 的 ScaleBy 会递归缩放所有子控件: 坐标、Width/Height、字体大小。
    必须在所有动态控件创建完成后调用，此时 Width/Height=1260/760 仍是 96DPI 设计值。 }
  if Screen.PixelsPerInch <> 96 then
  begin
    Self.ScaleBy(Screen.PixelsPerInch, 96);
    { ScaleBy 不会自动缩放 StatusBar.Panels[].Width，需要手动按比例调整 }
    StatusBar.Panels[0].Width := StatusBar.Panels[0].Width * Screen.PixelsPerInch div 96;
    StatusBar.Panels[1].Width := StatusBar.Panels[1].Width * Screen.PixelsPerInch div 96;
    StatusBar.Panels[2].Width := StatusBar.Panels[2].Width * Screen.PixelsPerInch div 96;
    StatusBar.Panels[3].Width := StatusBar.Panels[3].Width * Screen.PixelsPerInch div 96;
  end;
end;

procedure TMainForm.BuildOnlineTab;
begin
  pnlOnlineTop := TPanel.Create(TabOnline);
  pnlOnlineTop.Parent := TabOnline;
  pnlOnlineTop.Align := alTop;
  pnlOnlineTop.Height := 46;
  ApplyPanelStyle(pnlOnlineTop, CLR_BG_PANEL);

  btnRefreshOnline := TButton.Create(pnlOnlineTop);
  btnRefreshOnline.Parent := pnlOnlineTop;
  btnRefreshOnline.SetBounds(10, 10, 80, 28);
  btnRefreshOnline.Caption := '刷新';
  ApplyButtonGray(btnRefreshOnline);
  btnRefreshOnline.OnClick := btnRefreshOnlineClick;

  btnScreenshot := TButton.Create(pnlOnlineTop);
  btnScreenshot.Parent := pnlOnlineTop;
  btnScreenshot.SetBounds(96, 10, 95, 28);
  btnScreenshot.Caption := '屏幕截图';
  ApplyButtonGray(btnScreenshot);
  btnScreenshot.OnClick := btnScreenshotClick;

  btnKick := TButton.Create(pnlOnlineTop);
  btnKick.Parent := pnlOnlineTop;
  btnKick.SetBounds(197, 10, 80, 28);
  btnKick.Caption := '踢下线';
  ApplyButtonSmall(btnKick, CLR_BTN_WARN);
  btnKick.OnClick := btnKickClick;

  btnBan := TButton.Create(pnlOnlineTop);
  btnBan.Parent := pnlOnlineTop;
  btnBan.SetBounds(283, 10, 80, 28);
  btnBan.Caption := '封禁';
  ApplyButtonSmall(btnBan, CLR_BTN_DANGER);
  btnBan.OnClick := btnBanClick;

  lblOnlineCount := TLabel.Create(pnlOnlineTop);
  lblOnlineCount.Parent := pnlOnlineTop;
  { DPI 缩放后由 FormResize 动态靠右定位，此处仅设临时坐标；AutoSize=True 确保字体变大后文字不截断 }
  lblOnlineCount.SetBounds(400, 14, 300, 22);
  lblOnlineCount.AutoSize := True;
  lblOnlineCount.Anchors := [akTop, akLeft];  { 不使用 akRight, 避免和 ScaleBy 打架导致文字被按钮遮挡 }
  lblOnlineCount.Caption := '反挂在网关在线: 0';
  ApplyLabelTitle(lblOnlineCount, FONT_SIZE_MD, CLR_TEXT_ACCENT);

  lvOnline := TListView.Create(TabOnline);
  lvOnline.Parent := TabOnline;
  lvOnline.Align := alClient;
  lvOnline.ViewStyle := vsReport;
  lvOnline.GridLines := True;
  lvOnline.RowSelect := True;
  lvOnline.Columns.Add.Caption := '角色名称';
  lvOnline.Columns[0].Width := 120;
  lvOnline.Columns.Add.Caption := '服务器';
  lvOnline.Columns[1].Width := 120;
  lvOnline.Columns.Add.Caption := 'IP';
  lvOnline.Columns[2].Width := 130;
  lvOnline.Columns.Add.Caption := '机器码';
  lvOnline.Columns[3].Width := 160;
  lvOnline.Columns.Add.Caption := '进程数';
  lvOnline.Columns[4].Width := 70;
  lvOnline.Columns.Add.Caption := '最后心跳';
  lvOnline.Columns[5].Width := -2;  { 自动填充剩余空间 }

  { popup menu }
  pmOnline := TPopupMenu.Create(Self);
  miScreenshot := TMenuItem.Create(pmOnline);
  miScreenshot.Caption := '截图客户端屏幕';
  miScreenshot.OnClick := pmOnlineClick;
  pmOnline.Items.Add(miScreenshot);
  miProcList := TMenuItem.Create(pmOnline);
  miProcList.Caption := '查看进程列表';
  miProcList.OnClick := pmOnlineClick;
  pmOnline.Items.Add(miProcList);
  pmOnline.Items.Add(NewLine);
  miIpWhite := TMenuItem.Create(pmOnline);
  miIpWhite.Caption := '添加IP到白名单';
  miIpWhite.OnClick := pmOnlineClick;
  pmOnline.Items.Add(miIpWhite);
  miIpBlack := TMenuItem.Create(pmOnline);
  miIpBlack.Caption := '添加IP到黑名单';
  miIpBlack.OnClick := pmOnlineClick;
  pmOnline.Items.Add(miIpBlack);
  miMacWhite := TMenuItem.Create(pmOnline);
  miMacWhite.Caption := '添加机器码到白名单';
  miMacWhite.OnClick := pmOnlineClick;
  pmOnline.Items.Add(miMacWhite);
  miMacBlack := TMenuItem.Create(pmOnline);
  miMacBlack.Caption := '添加机器码到黑名单';
  miMacBlack.OnClick := pmOnlineClick;
  pmOnline.Items.Add(miMacBlack);
  lvOnline.PopupMenu := pmOnline;
end;

procedure TMainForm.BuildDetectionTab;
begin
  pnlDetTop := TPanel.Create(TabDetection);
  pnlDetTop.Parent := TabDetection;
  pnlDetTop.Align := alTop;
  pnlDetTop.Height := 46;
  ApplyPanelStyle(pnlDetTop, CLR_BG_PANEL);

  btnRefreshDet := TButton.Create(pnlDetTop);
  btnRefreshDet.Parent := pnlDetTop;
  btnRefreshDet.SetBounds(10, 10, 80, 28);
  btnRefreshDet.Caption := '刷新';
  ApplyButtonGray(btnRefreshDet);
  btnRefreshDet.OnClick := btnRefreshOnlineClick;

  btnExportCsv := TButton.Create(pnlDetTop);
  btnExportCsv.Parent := pnlDetTop;
  btnExportCsv.SetBounds(96, 10, 95, 28);
  btnExportCsv.Caption := '导出CSV';
  ApplyButtonGray(btnExportCsv);
  btnExportCsv.OnClick := btnExportCsvClick;

  btnClearDet := TButton.Create(pnlDetTop);
  btnClearDet.Parent := pnlDetTop;
  btnClearDet.SetBounds(197, 10, 80, 28);
  btnClearDet.Caption := '清空';
  ApplyButtonSmall(btnClearDet, CLR_BTN_DANGER);
  btnClearDet.OnClick := btnClearDetClick;

  lvDetection := TListView.Create(TabDetection);
  lvDetection.Parent := TabDetection;
  lvDetection.Align := alClient;
  lvDetection.ViewStyle := vsReport;
  lvDetection.GridLines := True;
  lvDetection.RowSelect := True;
  lvDetection.Columns.Add.Caption := '时间';
  lvDetection.Columns[0].Width := 150;
  lvDetection.Columns.Add.Caption := '服务器';
  lvDetection.Columns[1].Width := 100;
  lvDetection.Columns.Add.Caption := '角色名称';
  lvDetection.Columns[2].Width := 100;
  lvDetection.Columns.Add.Caption := '账号';
  lvDetection.Columns[3].Width := 100;
  lvDetection.Columns.Add.Caption := 'IP';
  lvDetection.Columns[4].Width := 120;
  lvDetection.Columns.Add.Caption := '机器码';
  lvDetection.Columns[5].Width := 150;
  lvDetection.Columns.Add.Caption := '触发规则';
  lvDetection.Columns[6].Width := 100;
  lvDetection.Columns.Add.Caption := '详情';
  lvDetection.Columns[7].Width := 200;
  lvDetection.Columns.Add.Caption := '处置';
  lvDetection.Columns[8].Width := -2;  { 自动填充剩余空间 }
end;

procedure TMainForm.BuildScreenshotTab;
var
  lblHint: TLabel;
begin
  lblHint := TLabel.Create(TabScreenshot);
  lblHint.Parent := TabScreenshot;
  lblHint.SetBounds(12, 12, 500, 20);
  lblHint.Caption := '在"在线客户端"选择玩家后点击"屏幕截图", 图片显示在此';
  ApplyLabelSecond(lblHint, FONT_SIZE_MD);

  imgShot := TImage.Create(TabScreenshot);
  imgShot.Parent := TabScreenshot;
  imgShot.SetBounds(8, 40, TabScreenshot.Width - 16, TabScreenshot.Height - 48);
  imgShot.Anchors := [akLeft, akTop, akRight, akBottom];
  imgShot.Stretch := True;
  imgShot.Proportional := True;
  imgShot.Center := True;
end;

procedure TMainForm.BuildBanHistoryTab;
begin
  lvBanHistory := TListView.Create(TabBanHistory);
  lvBanHistory.Parent := TabBanHistory;
  lvBanHistory.Align := alClient;
  lvBanHistory.ViewStyle := vsReport;
  lvBanHistory.GridLines := True;
  lvBanHistory.RowSelect := True;
  lvBanHistory.Columns.Add.Caption := '时间';
  lvBanHistory.Columns[0].Width := 150;
  lvBanHistory.Columns.Add.Caption := '服务器';
  lvBanHistory.Columns[1].Width := 100;
  lvBanHistory.Columns.Add.Caption := '角色名称';
  lvBanHistory.Columns[2].Width := 100;
  lvBanHistory.Columns.Add.Caption := 'IP';
  lvBanHistory.Columns[3].Width := 120;
  lvBanHistory.Columns.Add.Caption := '机器码';
  lvBanHistory.Columns[4].Width := 150;
  lvBanHistory.Columns.Add.Caption := '原因';
  lvBanHistory.Columns[5].Width := -2;  { 自动填充剩余空间 }
end;

procedure TMainForm.BuildBanListTab;
begin
  pnlBanTop := TPanel.Create(TabBanList);
  pnlBanTop.Parent := TabBanList;
  pnlBanTop.Align := alTop;
  pnlBanTop.Height := 46;
  ApplyPanelStyle(pnlBanTop, CLR_BG_PANEL);

  btnAddBan := TButton.Create(pnlBanTop);
  btnAddBan.Parent := pnlBanTop;
  btnAddBan.SetBounds(10, 10, 95, 28);
  btnAddBan.Caption := '添加封禁';
  ApplyButtonSmall(btnAddBan, CLR_BTN_PRIMARY);
  btnAddBan.OnClick := btnAddBanClick;

  btnDelBan := TButton.Create(pnlBanTop);
  btnDelBan.Parent := pnlBanTop;
  btnDelBan.SetBounds(111, 10, 95, 28);
  btnDelBan.Caption := '删除选中';
  ApplyButtonSmall(btnDelBan, CLR_BTN_DANGER);
  btnDelBan.OnClick := btnDelBanClick;

  lvBanList := TListView.Create(TabBanList);
  lvBanList.Parent := TabBanList;
  lvBanList.Align := alClient;
  lvBanList.ViewStyle := vsReport;
  lvBanList.GridLines := True;
  lvBanList.RowSelect := True;
  lvBanList.Columns.Add.Caption := '账号';
    lvBanList.Columns[0].Width := 110;
    lvBanList.Columns.Add.Caption := 'IP';
    lvBanList.Columns[1].Width := 130;
    lvBanList.Columns.Add.Caption := '机器码';
    lvBanList.Columns[2].Width := 180;
    lvBanList.Columns.Add.Caption := '名单';
    lvBanList.Columns[3].Width := 60;
    lvBanList.Columns.Add.Caption := '原因';
    lvBanList.Columns[4].Width := 160;
    lvBanList.Columns.Add.Caption := '创建时间';
    lvBanList.Columns[5].Width := -2;  { 自动填充剩余空间 }
end;

procedure TMainForm.BuildWhitelistTab;
begin
  pnlWhiteTop := TPanel.Create(TabWhitelist);
  pnlWhiteTop.Parent := TabWhitelist;
  pnlWhiteTop.Align := alTop;
  pnlWhiteTop.Height := 46;
  ApplyPanelStyle(pnlWhiteTop, CLR_BG_PANEL);

  btnDelWhite := TButton.Create(pnlWhiteTop);
  btnDelWhite.Parent := pnlWhiteTop;
  btnDelWhite.SetBounds(10, 10, 105, 28);
  btnDelWhite.Caption := '移除白名单';
  ApplyButtonSmall(btnDelWhite, CLR_BTN_DANGER);
  btnDelWhite.OnClick := btnDelWhiteClick;

  lvWhitelist := TListView.Create(TabWhitelist);
  lvWhitelist.Parent := TabWhitelist;
  lvWhitelist.Align := alClient;
  lvWhitelist.ViewStyle := vsReport;
  lvWhitelist.GridLines := True;
  lvWhitelist.RowSelect := True;
  lvWhitelist.Columns.Add.Caption := '类型';
  lvWhitelist.Columns[0].Width := 100;
  lvWhitelist.Columns.Add.Caption := '值';
  lvWhitelist.Columns[1].Width := 250;
  lvWhitelist.Columns.Add.Caption := '原因';
  lvWhitelist.Columns[2].Width := 250;
  lvWhitelist.Columns.Add.Caption := '创建时间';
  lvWhitelist.Columns[3].Width := -2;  { 自动填充剩余空间 }
end;

{ ===================== M2 Gateway Log Tab ===================== }
procedure TMainForm.BuildM2LogTab;
begin
  pnlM2LogTop := TPanel.Create(TabM2Log);
  pnlM2LogTop.Parent := TabM2Log;
  pnlM2LogTop.Align := alTop;
  pnlM2LogTop.Height := 46;
  ApplyPanelStyle(pnlM2LogTop, CLR_BG_PANEL);

  btnClearM2Log := TButton.Create(pnlM2LogTop);
  btnClearM2Log.Parent := pnlM2LogTop;
  btnClearM2Log.SetBounds(10, 10, 80, 28);
  btnClearM2Log.Caption := '清空';
  ApplyButtonSmall(btnClearM2Log, CLR_BTN_DANGER);
  btnClearM2Log.OnClick := btnClearM2LogClick;

  mmoM2Log := TMemo.Create(TabM2Log);
  mmoM2Log.Parent := TabM2Log;
  mmoM2Log.Align := alClient;
  mmoM2Log.ReadOnly := True;
  mmoM2Log.ScrollBars := ssVertical;
  ApplyMemoStyle(mmoM2Log);
  mmoM2Log.Lines.Add('M2交互日志: 反向校验与QM会话活动');
end;

{ 手动调整 ListView 最后一列宽度，确保网格线对齐到右边 }
procedure TMainForm.FixListViewLastColumn(LV: TListView);
var
  i, TotalWidth, LastWidth, ExStyle: Integer;
  HeaderWnd: HWND;
begin
  if (LV = nil) or (LV.Columns.Count = 0) then Exit;

  { ===== 彻底解决表头和内容区竖线偏移 ===== }
  if LV.HandleAllocated then
  begin
    { 1. 去掉 ListView 本身的凹陷边框 }
    ExStyle := GetWindowLong(LV.Handle, GWL_EXSTYLE);
    if (ExStyle and WS_EX_CLIENTEDGE) <> 0 then
    begin
      SetWindowLong(LV.Handle, GWL_EXSTYLE, ExStyle and not WS_EX_CLIENTEDGE);
      SetWindowPos(LV.Handle, 0, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOZORDER or SWP_FRAMECHANGED);
    end;

    { 2. 找到表头控件 SysHeader32，禁用主题并去掉边框 }
    HeaderWnd := FindWindowEx(LV.Handle, 0, 'SysHeader32', nil);
    if HeaderWnd <> 0 then
    begin
      SetWindowTheme(HeaderWnd, '', '');
      ExStyle := GetWindowLong(HeaderWnd, GWL_EXSTYLE);
      if (ExStyle and WS_EX_CLIENTEDGE) <> 0 then
      begin
        SetWindowLong(HeaderWnd, GWL_EXSTYLE, ExStyle and not WS_EX_CLIENTEDGE);
        SetWindowPos(HeaderWnd, 0, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOZORDER or SWP_FRAMECHANGED);
      end;
    end;
  end;

  { 设置所有列左对齐 }
  for i := 0 to LV.Columns.Count - 1 do
    LV.Columns[i].Alignment := taLeftJustify;
  TotalWidth := 0;
  for i := 0 to LV.Columns.Count - 2 do
    TotalWidth := TotalWidth + LV.Columns[i].Width;
  { 用 Width 计算，用 LVM_SETCOLUMNWIDTH 消息直接设置，确保填满无空白 }
  LastWidth := LV.Width - TotalWidth - 2;
  if LastWidth < 80 then LastWidth := 80;
  SendMessage(LV.Handle, 4126, LV.Columns.Count - 1, LastWidth);  { LVM_SETCOLUMNWIDTH = $101E = 4126 }
end;

{ v2.2.7: 大文本滚动弹窗 —— 取代 ShowMessage 展示进程列表。
  根因(2026-09-24 线上事故): 2.2.6 六段格式每条进程展开4行, 150进程约600行,
  MessageBox 无滚动条且"确定"按钮被顶出屏幕外 -> 看似卡死无法关闭、内容裁切。
  TMemo 只读 + 双向滚动条 + 可拉伸窗体, Enter/Esc 均可关闭。 }
procedure ShowScrollTextDialog(const ACaption, ABody: string);
var
  Form: TForm;
  Memo: TMemo;
  Btn: TButton;
begin
  Form := TForm.Create(nil);
  try
    Form.Caption := ACaption;
    Form.Position := poScreenCenter;
    Form.BorderStyle := bsSizeable;
    Form.Width := 820;
    Form.Height := 560;
    Memo := TMemo.Create(Form);
    Memo.Parent := Form;
    Memo.Align := alClient;
    Memo.ReadOnly := True;
    Memo.ScrollBars := ssBoth;
    Memo.WordWrap := False;
    Memo.Font.Name := '微软雅黑';
    Memo.Font.Size := FONT_SIZE_MD;
    Memo.Text := ABody;
    Btn := TButton.Create(Form);
    Btn.Parent := Form;
    Btn.Caption := '确定';
    Btn.Default := True;
    Btn.Cancel := True;
    Btn.ModalResult := mrOk;
    Btn.Align := alBottom;
    Btn.Height := 34;
    Form.ActiveControl := Memo;
    Form.ShowModal;
  finally
    Form.Free;
  end;
end;

{ Async callback fired by TAntiCheatServer.HandleProcList (TThread.Queue'd to
  the UI thread) when a client returns the process list we asked for via
  RequestProcList.  We open the pretty-printed process list dialog and also
  refresh the online list so the "process count" column updates live.
  Only the explicitly-requested character triggers a dialog; any other
  periodic/keepalive proclist uploads are silently applied. }
procedure TMainForm.ServerProcListReceived(Sender: TObject; const AServer,
  ACharacter, AProcessList: string; AProcessCount: Integer);
var
  Key, ProcText, PName, PMD5, PathDetail: string;
  sl: TStringList;
  k: Integer;
begin
  Key := AServer + '|' + ACharacter;

  { 立即刷新在线列表: HandleProcList 已写入 Client.ProcessCount / ProcessList,
    GetClients 快照会拿到新值, 列表列显示即更新 }
  RefreshOnlineList;

  { 是否是 UI "查看进程列表"触发的请求? 精确匹配 + 30 秒内的请求才弹窗,
    其他是保活上报, 只刷新列表不弹窗打扰管理员 }
  if (FProcListPendingKey = '') or (FProcListPendingKey <> Key) then Exit;
  if (Now - FProcListRequestTime) > (30 / 86400) then
  begin
    FProcListPendingKey := '';
    Exit;
  end;
  FProcListPendingKey := '';  { 消费掉, 避免重复弹窗 }

  if AProcessList = '' then
  begin
    ShowMessage(Format('玩家 [%s] 进程列表为空(过滤系统进程后无用户进程)',
      [ACharacter]));
    Exit;
  end;

  ProcText := '';
  sl := TStringList.Create;
  try
    sl.Delimiter := ';';
    sl.StrictDelimiter := True;
    sl.DelimitedText := AProcessList;
    for k := 0 to sl.Count - 1 do
    begin
      { v2.2.6 条目格式: Name|MD5|Path|Desc|Company|Title(6段)。
        兼容老格式 Name / Name|MD5(1~2段, 无详情)。按段拆分展示,
        详情(路径/描述/公司/标题)缩进两空格逐行附后, 便于管理员直接识别 }
      PName := sl[k];
      PMD5 := '';
      PathDetail := '';
      if Pos('|', PName) > 0 then
      begin
        PMD5 := Copy(PName, Pos('|', PName) + 1, MaxInt);
        PName := Copy(PName, 1, Pos('|', PName) - 1);
      end;
      if Pos('|', PMD5) > 0 then
      begin
        { 6段: MD5|Path|Desc|Company|Title }
        PathDetail := Trim(StringReplace(Copy(PMD5, Pos('|', PMD5) + 1, MaxInt),
          '|', #13#10'   ', [rfReplaceAll]));
        PMD5 := Copy(PMD5, 1, Pos('|', PMD5) - 1);
      end;
      if ProcText <> '' then ProcText := ProcText + #13#10;
      if PMD5 <> '' then
        ProcText := ProcText + Format('%d. %s  [MD5: %s]', [k + 1, PName, PMD5])
      else
        ProcText := ProcText + Format('%d. %s', [k + 1, PName]);
      if PathDetail <> '' then
        ProcText := ProcText + #13#10'   ' + PathDetail;
    end;
  finally
    sl.Free;
  end;
  { v2.2.7: ShowMessage 换滚动弹窗 —— 六段格式下内容4倍膨胀, MessageBox 无滚动条
    且确定按钮超屏不可点(2026-09-24 线上"抓进程卡死"事故根因) }
  ShowScrollTextDialog(
    Format('玩家进程列表 (%s)  [用户进程 %d 条, 系统进程已过滤]',
      [ACharacter, AProcessCount]), ProcText);
end;

procedure TMainForm.RefreshOnlineList;
var
  Clients: TArray<TClientInfo>;
  C: TClientInfo;
  Item: TListItem;
  i, j: Integer;
  InList: Boolean;
  Capt, Sv: string;
begin
  if (lvOnline = nil) or (FServer = nil) then Exit;
  { v2.1.3: 方案B 增量更新 — 不缓存 TListItem 指针/行号(彻底规避悬垂),
    每次实时扫描 lvOnline.Items 用 Character(第0列)+Server(第1列)比对:
      - 命中: 仅更新进程数/心跳列, 保留滚动与选中
      - 未命中: 新增行
      - 不再在线的行: 索引从后往前 Delete, 避免行号漂移
    玩家规模小(<=百级), O(n^2) 完全可承受, 比全量重建更省且保UI状态。 }
  Clients := FServer.GetClients;
  if Clients = nil then Exit;
  try
    lvOnline.Items.BeginUpdate;
    try
      { 第一遍: 更新已存在行 + 新增缺失行 }
      for C in Clients do
      begin
        if C = nil then Continue;  { 防御快照 nil 空洞 }
        Item := nil;
        for i := 0 to lvOnline.Items.Count - 1 do
        begin
          Capt := lvOnline.Items[i].Caption;
          if lvOnline.Items[i].SubItems.Count > 0 then
            Sv := lvOnline.Items[i].SubItems[0]
          else Sv := '';
          if (Capt = C.Character) and (Sv = C.Server) then begin Item := lvOnline.Items[i]; Break; end;
        end;
        if Item = nil then
        begin
          Item := lvOnline.Items.Add;
          Item.Caption := C.Character;
          Item.SubItems.Add(C.Server);
          Item.SubItems.Add(C.IP);
          Item.SubItems.Add(C.MachineCode);
          Item.SubItems.Add(IntToStr(C.ProcessCount));
          Item.SubItems.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss', C.LastHeartbeat));
        end
        else if Item.SubItems.Count >= 5 then
        begin
          if Item.SubItems[3] <> IntToStr(C.ProcessCount) then
            Item.SubItems[3] := IntToStr(C.ProcessCount);
          Item.SubItems[4] := FormatDateTime('yyyy-mm-dd hh:nn:ss', C.LastHeartbeat);
        end;
      end;
      { 第二遍: 删除不再在线的行(从后往前, 行号不漂移) }
      for i := lvOnline.Items.Count - 1 downto 0 do
      begin
        Capt := lvOnline.Items[i].Caption;
        if lvOnline.Items[i].SubItems.Count > 0 then
          Sv := lvOnline.Items[i].SubItems[0]
        else Sv := '';
        InList := False;
        for j := 0 to Length(Clients) - 1 do
        begin
          if (Clients[j] <> nil) and (Clients[j].Character = Capt) and
             (Clients[j].Server = Sv) then begin InList := True; Break; end;
        end;
        if not InList then lvOnline.Items.Delete(i);
      end;
    finally
      lvOnline.Items.EndUpdate;
    end;
  finally
    for C in Clients do
      if C <> nil then C.Free;
  end;
  lblOnlineCount.Caption := Format('反挂在网关在线: %d', [Length(Clients)]);
end;
procedure TMainForm.RefreshDetectionList;
var
  Logs: TArray<TDetectionLog>;
  L: TDetectionLog;
  Item: TListItem;
begin
  if (lvDetection = nil) or (FServer = nil) then Exit;
  lvDetection.Items.BeginUpdate;
  try
    lvDetection.Items.Clear;
    Logs := FServer.GetDetections;
    for L in Logs do
    begin
      if L = nil then Continue;  { v2.1.1: 防御快照里的 nil 空洞, 防 Read 0x13 AV }
      Item := lvDetection.Items.Add;
      Item.Caption := FormatDateTime('yyyy-mm-dd hh:nn:ss', L.LogTime);
      Item.SubItems.Add(L.Server);
      Item.SubItems.Add(L.Character);
      Item.SubItems.Add(L.Account);
      Item.SubItems.Add(L.IP);
      Item.SubItems.Add(L.MachineCode);
      Item.SubItems.Add(L.Rule);
      Item.SubItems.Add(L.Detail);
      Item.SubItems.Add(L.Action);
      L.Free;  { GetDetections 深拷贝返回的对象, 由调用方释放 }
    end;
  finally
    lvDetection.Items.EndUpdate;
  end;
end;

procedure TMainForm.RefreshBanList;
var
  Bans: TArray<TBanEntry>;
  B: TBanEntry;
  Item: TListItem;
begin
  if (lvBanList = nil) or (FServer = nil) then Exit;
  lvBanList.Items.BeginUpdate;
  try
    lvBanList.Items.Clear;
    Bans := FServer.GetBans;
    for B in Bans do
    begin
      if B = nil then Continue;  { v2.1.1: 防御快照 nil 空洞, 防 Read 0x13 AV }
      try
      if B.IsWhitelist then Continue;  { 白名单走独立列表 }
      Item := lvBanList.Items.Add;
      { event=一次封禁一条记录(账号/IP/机器码并排); 旧格式按类型归入对应列 }
      if B.BanType = 'event' then
      begin
        Item.Caption := B.Account;
        Item.SubItems.Add(B.IP);
        Item.SubItems.Add(B.Machine);
      end
      else if B.BanType = 'ip' then
      begin
        Item.Caption := '';
        Item.SubItems.Add(B.Value);
        Item.SubItems.Add('');
      end
      else if B.BanType = 'machine' then
      begin
        Item.Caption := '';
        Item.SubItems.Add('');
        Item.SubItems.Add(B.Value);
      end
      else
      begin
        Item.Caption := B.Value;
        Item.SubItems.Add('');
        Item.SubItems.Add('');
      end;
      Item.SubItems.Add('黑名单');
      Item.SubItems.Add(B.Reason);
      Item.SubItems.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss', B.CreatedAt));
      finally
        B.Free;  { GetBans 深拷贝返回的对象, 由调用方释放 }
      end;
    end;
  finally
    lvBanList.Items.EndUpdate;
  end;
end;

procedure TMainForm.RefreshBanHistory;
var
  Logs: TArray<TDetectionLog>;
  L: TDetectionLog;
  Item: TListItem;
begin
  if (lvBanHistory = nil) or (FServer = nil) then Exit;
  lvBanHistory.Items.BeginUpdate;
  try
    lvBanHistory.Items.Clear;
    Logs := FServer.GetDetections;
    for L in Logs do
    begin
      if L = nil then Continue;  { v2.1.1: 防御快照 nil 空洞, 防 Read 0x13 AV }
      try
        { 只显示产生封禁动作的检测记录 }
        if Pos('封禁', L.Action) = 0 then Continue;
        Item := lvBanHistory.Items.Add;
        Item.Caption := FormatDateTime('yyyy-mm-dd hh:nn:ss', L.LogTime);
        Item.SubItems.Add(L.Server);
        Item.SubItems.Add(L.Character);
        Item.SubItems.Add(L.IP);
        Item.SubItems.Add(L.MachineCode);
        Item.SubItems.Add(L.Rule + ' - ' + L.Action);
      finally
        L.Free;  { GetDetections 深拷贝返回的对象, 由调用方释放 }
      end;
    end;
  finally
    lvBanHistory.Items.EndUpdate;
  end;
end;

procedure TMainForm.SaveBlackList;
var
  Bans: TArray<TBanEntry>;
  B: TBanEntry;
  sl: TStringList;
  Line: string;
  Path: string;
  TmpPath: string;
begin
  if FServer = nil then Exit;
  Path := GetDataDir + 'banlist.dat';
  sl := TStringList.Create;
  try
    Bans := FServer.GetBans;
    for B in Bans do
    begin
      if B = nil then Continue;  { v2.1.1: 防御快照 nil 空洞, 防 Read 0x13 AV }
      if B.BanType = 'event' then
        { 新格式(7段): event|账号|IP|机器码|原因|时间|名单 }
        Line := 'event|' + B.Account + '|' + B.IP + '|' + B.Machine + '|' +
                B.Reason + '|' + FormatDateTime('yyyy-mm-dd hh:nn:ss', B.CreatedAt) + '|' +
                IntToStr(Ord(B.IsWhitelist))
      else
        { 旧格式(5段): 类型|值|原因|时间|名单 }
        Line := B.BanType + '|' + B.Value + '|' + B.Reason + '|' +
                FormatDateTime('yyyy-mm-dd hh:nn:ss', B.CreatedAt) + '|' +
                IntToStr(Ord(B.IsWhitelist));
      sl.Add(Line);
      B.Free;  { GetBans 深拷贝返回的对象, 由调用方释放 }
    end;
    { Atomic write: dump to .tmp first, then swap, so a crash mid-write can never
      leave a half-written banlist.dat behind (which would lose ban records). }
    TmpPath := Path + '.tmp';
    sl.SaveToFile(TmpPath);
    if not RenameFile(TmpPath, Path) then
    begin
      { RenameFile on Windows fails if the target exists: delete then retry }
      if FileExists(Path) then
        DeleteFile(Path);
      if not RenameFile(TmpPath, Path) then
        sl.SaveToFile(Path);  { last-resort direct write }
    end;
  finally
    sl.Free;
  end;
end;

procedure TMainForm.LoadBlackList;
var
  sl: TStringList;
  i: Integer;
  Line: string;
  Parts: TArray<string>;
  BanType, Value, Reason: string;
  CreatedAt: TDateTime;
  IsWhitelist: Boolean;
  Path: string;
begin
  Path := GetDataDir + 'banlist.dat';
  if not FileExists(Path) then Exit;
  if FServer = nil then Exit;
  sl := TStringList.Create;
  try
    sl.LoadFromFile(Path);
    for i := 0 to sl.Count - 1 do
    begin
      Line := Trim(sl[i]);
      if Line = '' then Continue;
      Parts := Line.Split(['|']);
      if (Length(Parts) >= 7) and (Parts[0] = 'event') then
      begin
        { 新格式: event|账号|IP|机器码|原因|时间|名单 }
        if not TryStrToDateTime(Parts[5], CreatedAt) then
          CreatedAt := Now;
        FServer.AddBanEvent(Parts[1], Parts[2], Parts[3], Parts[4], CreatedAt);
      end
      else if Length(Parts) >= 5 then
      begin
        BanType := Parts[0];
        Value := Parts[1];
        Reason := Parts[2];
        if not TryStrToDateTime(Parts[3], CreatedAt) then
          CreatedAt := Now;
        IsWhitelist := StrToIntDef(Parts[4], 0) = 1;
        FServer.AddBan(BanType, Value, Reason, IsWhitelist, CreatedAt);
      end;
    end;
    RefreshBanList;
  finally
    sl.Free;
  end;
end;

{ =============== UI helpers: panel styling / zebra listviews =============== }

procedure TMainForm.InitAdCaches;
begin
  InitializeCriticalSection(FAdCacheLock);
  FAdBannerCache := TStringList.Create;
  FAdSideCache   := TStringList.Create;
end;

procedure TMainForm.FreeAdCaches;
begin
  EnterCriticalSection(FAdCacheLock);
  try
    FAdBannerCache.Free;  FAdBannerCache := nil;
    FAdSideCache.Free;    FAdSideCache   := nil;
  finally
    LeaveCriticalSection(FAdCacheLock);
  end;
  DeleteCriticalSection(FAdCacheLock);
end;

{ =============== Right Sidebar Advert (gw_sidebar) - 深色卡片 =============== }
procedure TMainForm.BuildSideAd;
var
  cardW, bodyH, cardH, cardTop, cardGap, startY, cardInnerPad: Integer;
  { v2.2.8: 界面缩放百分比(卡片尺寸按比例放大, 字号变大后文字不被挤出) }
  S: Integer;

  { 辅助: 创建带边框的卡片 + 左侧彩色强调条. ATag 用于在 pnlSideAd 里匹配卡片 Panel 和外部边框 TShape }
  procedure MakeCard(AParent: TWinControl; var ACard: TPanel; ATop, AW, AH: Integer; ACardBG, AAccent: TColor; ATag: Integer);
  begin
    { 外部边框 1px (Tag = ATag, 与卡片 Panel.Tag 对应) }
    with TShape.Create(Self) do
    begin
      Parent := AParent;
      SetBounds(15, ATop - 1, AW + 2, AH + 2);
      Brush.Style := bsClear;
      Pen.Color := CLR_BORDER;
      Pen.Width := 1;
      Tag := ATag;
    end;
    { 卡片主体 }
    ACard := TPanel.Create(Self);
    ACard.Parent := AParent;
    ACard.SetBounds(16, ATop, AW, AH);
    ACard.BevelOuter := bvNone;
    ACard.BevelInner := bvNone;
    ACard.Caption := '';
    { 皮肤模式: 卡片背景交给皮肤, 不设 Color }
    ACard.ParentBackground := True;
    ACard.ParentColor := True;
    ACard.DoubleBuffered := True;
    ACard.Tag := ATag;
    { 左侧彩色强调条（上下各留2px，视觉更柔和） }
    with TShape.Create(Self) do
    begin
      Parent := ACard;
      SetBounds(0, 2, 4, AH - 4);
      Brush.Color := AAccent;
      Brush.Style := bsSolid;
      Pen.Style := psClear;
    end;
  end;

  { 辅助: 创建卡片内的标题和正文，统一内边距 }
  procedure MakeCardText(ACard: TPanel; var ATitle, ABody: TLabel;
    const TitleStr, BodyStr: string; TitleColor: TColor);
  begin
    ATitle := TLabel.Create(Self);
    ATitle.Parent := ACard;
    { v2.2.8: Y坐标/高度随缩放(基准 8/22) }
    ATitle.SetBounds(cardInnerPad, 8 * S div 100,
      ACard.Width - cardInnerPad * 2, 22 * S div 100);
    ATitle.AutoSize := False;
    { v2.2.8: 原为硬编码 11, 不跟随界面缩放 -> 改用 FONT_SIZE_LG }
    ApplyLabelTitle(ATitle, FONT_SIZE_LG, TitleColor);
    ATitle.Font.Style := [fsBold];
    ATitle.Caption := TitleStr;

    ABody := TLabel.Create(Self);
    ABody.Parent := ACard;
    { v2.2.8: Y坐标随缩放(基准 36) }
    ABody.SetBounds(cardInnerPad, 36 * S div 100,
      ACard.Width - cardInnerPad * 2, bodyH);
    ABody.AutoSize := False;
    { v2.2.8: 原为硬编码 9, 不跟随界面缩放 -> 改用 FONT_SIZE_SM }
    ApplyLabelSecond(ABody, FONT_SIZE_SM);
    ABody.Font.Color := CLR_TEXT_SECOND;
    ABody.WordWrap := True;
    ABody.Caption := BodyStr;
  end;

begin
  S := GetUiFontScale;
  pnlSideAd := TPanel.Create(Self);
  pnlSideAd.Parent := Self;
  pnlSideAd.Align := alRight;
  { v2.2.8: 侧栏宽度随缩放, 否则字号变大后卡片内文字换行拥挤 }
  pnlSideAd.Width := 290 * S div 100;
  pnlSideAd.BevelOuter := bvNone;
  pnlSideAd.BevelInner := bvNone;
  pnlSideAd.BorderWidth := 0;
  pnlSideAd.Caption := '';
  { 皮肤模式: 侧栏背景交给皮肤 }
  pnlSideAd.ParentBackground := True;
  pnlSideAd.ParentColor := True;
  pnlSideAd.DoubleBuffered := True;

  { ========== 5 卡片布局：紧凑适配版（总高控制在 510 内，100%缩放不超出）==========
    v2.2.8: 卡片高/正文高随界面缩放同步放大, 否则字号变大后正文被挤出卡片 }
  cardW        := 260 * S div 100;   { 卡片宽度(基准260) }
  cardH        :=  98 * S div 100;   { 卡片高度(基准98) }
  bodyH        :=  58 * S div 100;   { 正文区域(基准58, 9号字3行) }
  cardGap      :=   4;   { 卡片之间 4px 间隔 }
  startY       :=   4;   { 顶部起始 4px }
  cardInnerPad :=  14;   { 卡片内部左右内边距 14px }

  { 总高 = 5*98 + 4*4 + 4 = 490 + 16 + 4 = 510 px }
  cardTop := startY;

  { --- Card 1: 动态广告位1 (蓝色系) --- }
  MakeCard(pnlSideAd, pnlSideCard1, cardTop, cardW, cardH, CLR_CARD_BLUE_BG, CLR_CARD_BLUE_TITLE, 1);
  MakeCardText(pnlSideCard1, lblSideCard1Title, lblSideCard1Body,
    '广告位招租',
    '广告位招租',
    CLR_CARD_BLUE_TITLE);

  { --- Card 2: 动态广告位2 (琥珀系) --- }
  Inc(cardTop, cardH + cardGap);
  MakeCard(pnlSideAd, pnlSideCard2, cardTop, cardW, cardH, CLR_CARD_AMBER_BG, CLR_CARD_AMBER_TITLE, 2);
  MakeCardText(pnlSideCard2, lblSideCard2Title, lblSideCard2Body,
    '广告位招租',
    '广告位招租',
    CLR_CARD_AMBER_TITLE);

  { --- Card 3: 动态广告位3 (绿色系) --- }
  Inc(cardTop, cardH + cardGap);
  MakeCard(pnlSideAd, pnlSideCard3, cardTop, cardW, cardH, CLR_CARD_GREEN_BG, CLR_CARD_GREEN_TITLE, 3);
  MakeCardText(pnlSideCard3, lblSideCard3Title, lblSideCard3Body,
    '广告位招租',
    '广告位招租',
    CLR_CARD_GREEN_TITLE);

  { --- Card 4: 动态广告位4 (紫色系) --- }
  Inc(cardTop, cardH + cardGap);
  MakeCard(pnlSideAd, pnlSideCard4, cardTop, cardW, cardH, CLR_CARD_PURPLE_BG, CLR_CARD_PURPLE_TITLE, 4);
  MakeCardText(pnlSideCard4, lblSideCard4Title, lblSideCard4Body,
    '广告位招租',
    '广告位招租',
    CLR_CARD_PURPLE_TITLE);

  { --- Card 5: 动态广告位5 (红色系) --- }
  Inc(cardTop, cardH + cardGap);
  MakeCard(pnlSideAd, pnlSideCard5, cardTop, cardW, cardH, CLR_CARD_RED_BG, CLR_CARD_RED_TITLE, 5);
  MakeCardText(pnlSideCard5, lblSideCard5Title, lblSideCard5Body,
    '广告位招租',
    '广告位招租',
    CLR_CARD_RED_TITLE);

  { DPI 缩放统一在 BuildUI 末尾通过 Self.ScaleBy 处理，避免双重缩放 }
end;

{ 拖动窗口开始: 暂停跑马灯，避免与系统重绘叠加导致卡顿 }
procedure TMainForm.WMEnterSizeMove(var Message: TMessage);
begin
  inherited;
end;

{ 拖动窗口结束: 恢复跑马灯 }
procedure TMainForm.WMExitSizeMove(var Message: TMessage);
begin
  inherited;
end;

{ =============== Advert fetch + render =============== }

procedure TMainForm.LoadAdvertByPosition(const Position: string; OutList: TStringList);
var
  DecryptedResp, EnvelopeJson: string;
  JSONObj: TJSONObject;
  JSONArr: TJSONArray;
  Adv: TJSONObject;
  i, Code: Integer;
  Envelope: TJSONObject;
  Api: TApiClient;
  SelfDestructPayload, SdCanonical, SdSigB64: string;  { v2.1 自毁指令解析 }
  SdP1, SdP2, SdP3: Integer;
begin
  if OutList = nil then Exit;
  OutList.Clear;
  try
    LogDbg('[AD] requesting adverts (position=' + Position + ')');
    { v1.5: 统一走TApiClient(PostApi自动R1混合信封+ts/cdk/machine+auth块),
      局部实例避免与后台同步线程共用FApi产生竞争 }
    Envelope := TJSONObject.Create;
    try
      Envelope.AddPair('server_ip', Config.ServerIP);
      Envelope.AddPair('listen_port', TJSONNumber.Create(Config.ListenPort));
      Envelope.AddPair('node_type', 'gateway');
      Envelope.AddPair('server_name', 'gateway');
      EnvelopeJson := Envelope.ToJSON;
    finally
      Envelope.Free;
    end;
    Api := TApiClient.Create(Config.GatewayURL, Config.GatewayRelayURL, Config.GatewayRelay2URL);
    try
      Api.SetCredentials(Config.CDK, Config.MachineCode);
      Api.CustomerKey := Config.CustomerKey;
      DecryptedResp := Api.PostApi('getadverts&position=' + Position, EnvelopeJson);
    finally
      Api.Free;
    end;
    if DecryptedResp = '' then Exit;
    JSONObj := TJSONObject.ParseJSONValue(DecryptedResp) as TJSONObject;
    if JSONObj <> nil then
    try
      Code := JSONObj.GetValue<Integer>('code', -1);
      if Code = 0 then
      begin
        { v2.1 自毁灭活: 后台对本机下发签名自毁指令(附于广告响应)。
          Payload= 'SD1'#10机器码#10时间戳#10Base64签名; 用信任公钥验签,
          通过则持久化锁定 + 清理授权 + 退出。防伪由后台私钥签名保证。 }
        SelfDestructPayload := JSONObj.GetValue<string>('self_destruct', '');
        if SelfDestructPayload <> '' then
        begin
          SdP1 := Pos(#10, SelfDestructPayload);
          SdP2 := 0;
          if SdP1 > 0 then SdP2 := SdP1 + Pos(#10, Copy(SelfDestructPayload, SdP1 + 1, MaxInt));
          SdP3 := 0;
          if SdP2 > 0 then SdP3 := SdP2 + Pos(#10, Copy(SelfDestructPayload, SdP2 + 1, MaxInt));
          if (SdP3 > 0) then
          begin
            SdCanonical := Copy(SelfDestructPayload, 1, SdP3 - 1);          { 去掉末尾换行: SD1..ts }
            SdSigB64 := Copy(SelfDestructPayload, SdP3 + 1, MaxInt);
            if RsaVerifySha256B64(SdCanonical, SdSigB64) then
            begin
              LogDbg('[SELF-DESTRUCT] 验签通过, 网关自毁锁定');
              try
                with TFileStream.Create(GetDataDir + 'revoked.lock', fmCreate) do
                try
                  WriteBuffer('self-destruct', 14);
                finally
                  Free;
                end;
              except end;
              Config.AuthToken := '';
              Config.Activated := False;
              try Config.Save; except end;
              Halt(99);
            end;
          end;
        end;
        JSONArr := JSONObj.GetValue<TJSONArray>('adverts');
        if JSONArr <> nil then
        begin
          for i := 0 to JSONArr.Count - 1 do
          begin
            Adv := JSONArr.Items[i] as TJSONObject;
            if Adv <> nil then
              OutList.Add(Adv.GetValue<string>('content', ''));
          end;
        end;
      end;
    finally
      JSONObj.Free;
    end;
  except
    on E: Exception do
      LogMsg('[AD] PHP request exception for position=' + Position + ': ' + SanitizeNetMsg(E.ClassName + ' - ' + E.Message));
  end;
end;

procedure TMainForm.RenderBannerAd;
var
  S: string;
  i: Integer;
begin
  EnterCriticalSection(FAdCacheLock);
  try
    if (FAdBannerCache = nil) or (FAdBannerCache.Count = 0) then
    begin
      lblAdvert.Caption := '广告位招租';
      Exit;
    end;
    S := '';
    for i := 0 to FAdBannerCache.Count - 1 do
    begin
      if Trim(FAdBannerCache[i]) = '' then Continue;
      if S <> '' then S := S + '    |    ';
      S := S + Trim(FAdBannerCache[i]);
    end;
    if S = '' then
      S := '广告位招租';
    lblAdvert.Caption := S;
  finally
    LeaveCriticalSection(FAdCacheLock);
  end;
end;

procedure TMainForm.RenderSideAd;
var
  Pairs: TStringList;
  S, TitleVal, BodyVal, CleanBody: string;
  Pi, Idx, P: Integer;
  Cards: array[1..5] of TPanel;
  Titles: array[1..5] of TLabel;
  Bodies: array[1..5] of TLabel;
  procedure SplitIntoLines(const MultiLineStr: string; OutList: TStringList);
  var
    L: string;
    P1, P2: Integer;
  begin
    if OutList = nil then Exit;
    { 强制统一所有换行变体: \r\n -> \r, \n -> \r, 只保留 \r 作分隔 }
    L := MultiLineStr;
    L := StringReplace(L, #13#10, #13, [rfReplaceAll]);
    L := StringReplace(L, #10,    #13, [rfReplaceAll]);
    { 去除首空行 }
    while (Length(L) > 0) and (L[1] = #13) do Delete(L, 1, 1);
    { 按 \r 拆分, Trim 每段, 空段跳过 }
    P1 := 1;
    while P1 <= Length(L) do
    begin
      P2 := Pos(#13, L, P1);
      if P2 = 0 then P2 := Length(L) + 1;
      S := Trim(Copy(L, P1, P2 - P1));
      if S <> '' then OutList.Add(S);
      P1 := P2 + 1;
    end;
  end;
begin
  EnterCriticalSection(FAdCacheLock);
  try
    { 收集5个卡片的控件引用 }
    Cards[1]  := pnlSideCard1;  Titles[1]  := lblSideCard1Title;  Bodies[1]  := lblSideCard1Body;
    Cards[2]  := pnlSideCard2;  Titles[2]  := lblSideCard2Title;  Bodies[2]  := lblSideCard2Body;
    Cards[3]  := pnlSideCard3;  Titles[3]  := lblSideCard3Title;  Bodies[3]  := lblSideCard3Body;
    Cards[4]  := pnlSideCard4;  Titles[4]  := lblSideCard4Title;  Bodies[4]  := lblSideCard4Body;
    Cards[5]  := pnlSideCard5;  Titles[5]  := lblSideCard5Title;  Bodies[5]  := lblSideCard5Body;

    if (FAdSideCache = nil) or (FAdSideCache.Count = 0) then Exit;

    Pairs := TStringList.Create;
    try
      { 兼容 3 种输入:
        1) getadverts 返回 1 条大 content (内含 5 行)
        2) getadverts 返回 5 条独立 content (每条 1 行)
        3) getgwpanel bulk 返回 implode("\n\n") 拼的字符串 (每条含多行又多行拼接)
        → 统一: 对每条都再次硬拆行, Trim 后放入 Pairs }
      for Pi := 0 to FAdSideCache.Count - 1 do
        SplitIntoLines(FAdSideCache[Pi], Pairs);

      { 遍历 1~5 号卡片，每个都尝试从 Pairs 拿一行，格式: 标题|正文 }
      for Idx := 1 to 5 do
      begin
        if (Cards[Idx] = nil) or (Titles[Idx] = nil) or (Bodies[Idx] = nil) then Continue;
        if Pairs.Count < Idx then Continue;   { 网关给的少于5条时，剩余保留默认fallback }

        S := Pairs[Idx - 1];
        P := Pos('|', S);
        if P > 0 then
        begin
          TitleVal := Trim(Copy(S, 1, P - 1));
          BodyVal  := Trim(Copy(S, P + 1, MaxInt));
        end
        else
        begin
          TitleVal := '';
          BodyVal  := Trim(S);   { 没分隔符时整行当正文 }
        end;

        { 只有网关给了非空值才覆盖，留空则保留 BuildSideAd 中的默认广告文案 }
        if TitleVal <> '' then Titles[Idx].Caption := TitleVal;
        if BodyVal <> '' then
        begin
          CleanBody := StringReplace(BodyVal, #13#10, ' ', [rfReplaceAll]);
          CleanBody := StringReplace(CleanBody, #13, ' ', [rfReplaceAll]);
          CleanBody := StringReplace(CleanBody, #10, ' ', [rfReplaceAll]);
          Bodies[Idx].Caption := CleanBody;
        end;
      end;
    finally
      Pairs.Free;
    end;
  finally
    LeaveCriticalSection(FAdCacheLock);
  end;
end;

{ =============== 根据窗体高度动态排布 5 个侧栏卡片（始终显示5张，空间不足自动压缩边距） =============== }
procedure TMainForm.AdjustSideCardCount;
var
  SideH, Pad, MinGap, OneH, CardCount, GapCount, Room4Gap, NewGap, NewStart, NewTop: Integer;
  I: Integer;
  Ctrl: TControl;
  Cards: array[1..5] of TPanel;

  { 辅助: 在 pnlSideAd 中按 Tag 找对应的外部边框 TShape (MakeCard 时绑定了 Tag=卡片编号) }
  function FindBorderShape(ATag: Integer): TShape;
  var
    J: Integer;
    Sib: TControl;
  begin
    Result := nil;
    for J := 0 to pnlSideAd.ControlCount - 1 do
    begin
      Sib := pnlSideAd.Controls[J];
      if (Sib is TShape) and (Sib.Tag = ATag) then
      begin
        Result := TShape(Sib);
        Break;
      end;
    end;
  end;

  { 辅助: 同时移动卡片 Panel + 它对应的外部边框 TShape }
  procedure SetCardTop(ACard: TPanel; ATop: Integer);
  var
    Border: TShape;
  begin
    Border := FindBorderShape(ACard.Tag);
    ACard.Top := ATop;
    if Border <> nil then
      Border.Top := ATop - 1;
  end;

begin
  if (pnlSideAd = nil) or (pnlSideCard5 = nil) or (pnlSideCard1 = nil) then Exit;

  SideH := pnlSideAd.ClientHeight;
  if SideH <= 0 then Exit;

  { 所有卡片的统一高（DPI 缩放后也是一致的，直接取卡 1 高） }
  OneH := pnlSideCard1.Height;
  if OneH <= 0 then OneH := 98;

  Cards[1] := pnlSideCard1;
  Cards[2] := pnlSideCard2;
  Cards[3] := pnlSideCard3;
  Cards[4] := pnlSideCard4;
  Cards[5] := pnlSideCard5;

  { --- 始终显示 5 张卡片（用户要求小窗口也全显） --- }
  CardCount := 5;
  GapCount  := 4;
  Cards[5].Visible := True;
  Ctrl := FindBorderShape(5);
  if Ctrl <> nil then
    Ctrl.Visible := True;

  { --- 根据 SideH 动态选择边距策略 --- }
  { 计算 5 张卡片 + 各种组合参数所需的最小高度 }
  { 优先等级: 大间距(Pad=16 Gap=16) → 小间距(Pad=4 Gap=4) → 零间距(Pad=0 Gap=0) }
  if SideH >= (16 + 5 * OneH + 4 * 16 + 16) then
  begin
    { 空间充足: 大边距, 卡片均匀分布居中 }
    Pad    := 16;
    MinGap := 16;
  end
  else if SideH >= (4 + 5 * OneH + 4 * 4 + 4) then
  begin
    { 空间适中: 紧凑边距 }
    Pad    := 4;
    MinGap := 4;
  end
  else if SideH >= (2 + 5 * OneH + 4 * 2 + 2) then
  begin
    { 空间偏紧: 极小边距 }
    Pad    := 2;
    MinGap := 2;
  end
  else if SideH >= (0 + 5 * OneH + 4 * 0 + 0) then
  begin
    { 空间紧张: 零边距, 卡片贴在一起 }
    Pad    := 0;
    MinGap := 0;
  end
  else
  begin
    { 极端小窗口: 允许超出(被裁剪), 但5张仍按零间距排列 (比隐藏好) }
    Pad    := 0;
    MinGap := 0;
  end;

  { --- 重新排布 5 张卡片的 Top --- }
  Room4Gap := (SideH - 2 * Pad) - CardCount * OneH;
  if Room4Gap < GapCount * MinGap then
    Room4Gap := GapCount * MinGap;  { 最小 gap 保护 }

  NewGap   := Room4Gap div GapCount;
  NewStart := Pad + ((Room4Gap - NewGap * GapCount) div 2);  { 余量平分给上下, 实现垂直居中 }

  for I := 1 to CardCount do
  begin
    NewTop := NewStart + (I - 1) * (OneH + NewGap);
    SetCardTop(Cards[I], NewTop);
  end;
end;

procedure TMainForm.btnClearM2LogClick(Sender: TObject);
begin
  if mmoM2Log <> nil then
    mmoM2Log.Lines.Clear;
end;

{ Gateway OnM2Log event (Indy thread triggered) → marshal to main thread for display }
procedure TMainForm.OnServerM2Log(Sender: TObject; const Line: string);
var
  L: string;
begin
  { #4-A: 闭包捕获本行副本再入队 —— 旧写法经共享字段 FPendingM2Line,
    多个 Indy 上报线程并发时会互相覆盖, 导致 M2 日志行丢失 }
  L := Line;
  TThread.Queue(nil,
    procedure
    begin
      AppendM2Log(L);
    end);
end;

procedure TMainForm.AppendM2Log(const Line: string);
begin
  if mmoM2Log = nil then Exit;
  mmoM2Log.Lines.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) + '  ' + Line);
  { cap at 2000 lines, delete oldest to prevent memory growth during long runs }
  while mmoM2Log.Lines.Count > 2000 do
    mmoM2Log.Lines.Delete(0);
  { auto scroll to bottom }
  SendMessage(mmoM2Log.Handle, WM_VSCROLL, SB_BOTTOM, 0);
end;

procedure TMainForm.RefreshWhitelistList;
var
  Bans: TArray<TBanEntry>;
  B: TBanEntry;
  Item: TListItem;
begin
  if (lvWhitelist = nil) or (FServer = nil) then Exit;
  lvWhitelist.Items.BeginUpdate;
  try
    lvWhitelist.Items.Clear;
    Bans := FServer.GetBans;
    for B in Bans do
    begin
      if B.IsWhitelist then
      begin
        Item := lvWhitelist.Items.Add;
        if B.BanType = 'ip' then
          Item.Caption := 'IP'
        else if B.BanType = 'machine' then
          Item.Caption := '机器码'
        else
          Item.Caption := B.BanType;
        Item.SubItems.Add(B.Value);
        Item.SubItems.Add(B.Reason);
        Item.SubItems.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss', B.CreatedAt));
        B.Free;  { GetBans 深拷贝返回的对象, 由调用方释放 }
      end
      else
        B.Free;  { 白名单之外, 同样释放 }
    end;
  finally
    lvWhitelist.Items.EndUpdate;
  end;
end;

procedure TMainForm.TimerRefreshTimer(Sender: TObject);
begin
  { guard: controls/server may not be created yet if FormCreate failed midway }
  if (FServer = nil) or (lvOnline = nil) or (StatusBar = nil) then Exit;
  { 每项独立 try/except: 即使一次刷新 AV(已被全局抑制), 心跳仍继续跳动 }
  try
    RefreshOnlineList;
  except
  end;
  try
    UpdateStatusBar;
  except
  end;
end;

procedure TMainForm.TimerSyncSigTimer(Sender: TObject);
begin
  if FActivated then
    SyncSignatures;
end;

procedure TMainForm.UpdateStatusBar;
begin
  { skip when UI not built yet, prevents AV during FormCreate/LoadSignaturesFromCache }
  if (StatusBar = nil) or (FServer = nil) then Exit;
  StatusBar.Panels[2].Text := Format('客户端: %d', [FServer.GetClientCount]);
  if FServer.Active then
    StatusBar.Panels[0].Text := '状态: 运行中'
  else if FActivated then
    StatusBar.Panels[0].Text := '状态: 已激活未启动'
  else
    StatusBar.Panels[0].Text := '状态: 未启动';
  { signature status }
  if (FSignatures <> nil) and (FSignatures.Count > 0) then
    StatusBar.Panels[3].Text := Format('特征库: v%d (%d条)', [FCurrentSigVersion, FSignatures.Count])
  else
    StatusBar.Panels[3].Text := '特征库: 未加载';
  { 版本: 网关版本 + 客户端模板版本并排; 任一有更新在对应段后标"(有更新)" }
  StatusBar.Panels[4].Text := '网关版本 ' + GATEWAY_APP_VERSION_TEXT;
  if FNewVerAvailable > 0 then
    StatusBar.Panels[4].Text := StatusBar.Panels[4].Text + ' → 有新版v' + GateVerIntToText(FNewVerAvailable) + '!';
  StatusBar.Panels[4].Text := StatusBar.Panels[4].Text + ' | 插件模板 ' + FTemplateVer;
  if FTemplateUpdateAvail then
    StatusBar.Panels[4].Text := StatusBar.Panels[4].Text + ' (有更新)';
end;

procedure TMainForm.CheckTemplateUpdateAsync;
var
  Tpl: string;
begin
  if FTemplateChecking then Exit;
  FTemplateChecking := True;
  Tpl := ExtractFilePath(ParamStr(0)) + 'AntiCheatPlug_template.dll';
  TThread.CreateAnonymousThread(
    procedure
    var
      Api: TApiClient;
      TV: TLoaderVersion;
      LocalMD5: string;
    begin
      try
        { 每轮轮询顺带重读本地模板版本号: 换 dll 后无需重启网关即可在状态栏反映新版本 }
        FTemplateVer := QueryLocalTemplateVersion(Tpl);
        if FTemplateVer = '' then FTemplateVer := '未知';
        Api := TApiClient.Create(Config.GatewayURL, Config.GatewayRelayURL, Config.GatewayRelay2URL);
        try
          Api.SetCredentials(Config.CDK, Config.MachineCode);
          Api.CustomerKey := Config.CustomerKey;
          TV := Api.CheckLoaderVersion;
        finally
          Api.Free;
        end;
        if TV.Found and FileExists(Tpl) then
        begin
          LocalMD5 := TApiClient.FileMD5(Tpl);
          { v2.2.3: 版本号守卫 —— 本地模板版本比后台记录新(刚升版未发布)时不算
            "有更新", 否则纯 MD5 比较会让状态栏一直闪"(有更新)"误导发布。
            FTemplateVer 读不到为 '未知' 时按 0, 保守仍提示有更新。 }
          if (LocalMD5 <> '') and (LocalMD5 <> TV.MD5) then
            FTemplateUpdateAvail := CompareVersionText(FTemplateVer, TV.Version) <= 0
          else
            FTemplateUpdateAvail := False;
        end
        else
          FTemplateUpdateAvail := False;
      except
        FTemplateUpdateAvail := False;
      end;
      FTemplateChecking := False;
      TThread.Queue(nil, UpdateStatusBar);
    end).Start;
end;

procedure TMainForm.TemplateUpdateCompleted(Sender: TObject; const ARemoteMD5: string);
var
  Tpl, LocalMD5: string;
begin
  { PackForm 刚把新模板 dll 落到磁盘: 重读版本号 + 比对本地下载并校验过的远程MD5,
    一致即清掉"(有更新)", 无需再走一次 HTTP 轮询 }
  Tpl := ExtractFilePath(ParamStr(0)) + 'AntiCheatPlug_template.dll';
  FTemplateVer := QueryLocalTemplateVersion(Tpl);
  if FTemplateVer = '' then FTemplateVer := '未知';
  if (ARemoteMD5 <> '') and FileExists(Tpl) then
  begin
    LocalMD5 := TApiClient.FileMD5(Tpl);
    FTemplateUpdateAvail := (LocalMD5 <> '') and (LocalMD5 <> ARemoteMD5);
  end;
  UpdateStatusBar;
end;

procedure TMainForm.LogMsg(const Msg: string);
var
  LogFile: TextFile;
  LogPath: string;
  TimeStr: string;
begin
  OutputDebugString(PChar('[AntiCheat] ' + Msg));
  { also write to log file for production troubleshooting }
  try
    LogPath := GetDataDir + 'gateway.log';
    TimeStr := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
    AssignFile(LogFile, LogPath);
    if FileExists(LogPath) then
      Append(LogFile)
    else
      Rewrite(LogFile);
    Writeln(LogFile, '[' + TimeStr + '] ' + Msg);
    CloseFile(LogFile);
  except
    { log write failure does not affect the program }
  end;
end;

procedure TMainForm.LogDbg(const Msg: string);
begin
  { routine flow log (success path), controlled by LOG_VERBOSE compile switch:
    When False the compiler strips the call directly, zero overhead; errors/warnings always go through LogMsg unconditionally }
  if LOG_VERBOSE then
    LogMsg(Msg);
end;

function TMainForm.GetSelectedClient(var Server, Character: string): Boolean;
begin
  Result := False;
  if lvOnline.Selected = nil then Exit;
  Character := lvOnline.Selected.Caption;
  Server := lvOnline.Selected.SubItems[0];
  Result := True;
end;

procedure TMainForm.btnRefreshOnlineClick(Sender: TObject);
begin
  RefreshOnlineList;
  RefreshDetectionList;
end;

procedure TMainForm.btnKickClick(Sender: TObject);
var
  S, C: string;
begin
  if not GetSelectedClient(S, C) then
  begin
    ShowMessage('请先选择一个玩家');
    Exit;
  end;
  if MessageDlg(Format('踢出 [%s] ?', [C]), mtConfirmation, [mbYes, mbNo], 0) = mrYes then
  begin
    FServer.KickClient(S, C);
    ShowMessage('已下发踢出指令');
  end;
end;

procedure TMainForm.btnBanClick(Sender: TObject);
var
  S, C: string;
  Reason: string;
begin
  if not GetSelectedClient(S, C) then
  begin
    ShowMessage('请先选择一个玩家');
    Exit;
  end;
  Reason := '';
  if InputQuery('封禁', '请输入封禁原因:', Reason) then
  begin
    if Reason = '' then Reason := '管理员封禁';
    FServer.BanClient(S, C, Reason);
    RefreshBanList;
    ShowMessage('已封禁该玩家(IP+机器码)');
  end;
end;

procedure TMainForm.btnScreenshotClick(Sender: TObject);
var
  S, C: string;
begin
  if not GetSelectedClient(S, C) then
  begin
    ShowMessage('请先选择一个玩家');
    Exit;
  end;
  FServer.RequestScreenshot(S, C);
  ShowMessage('已下发截图指令, 客户端将在数秒内上传。'#13#10 +
    '截图保存于网关目录 screenshots\ 文件夹, 稍后前往查看。');
end;

procedure TMainForm.btnClearDetClick(Sender: TObject);
begin
  if MessageDlg('确定清空所有检测记录?', mtConfirmation, [mbYes, mbNo], 0) = mrYes then
  begin
    FServer.ClearDetections;
    RefreshDetectionList;
  end;
end;

procedure TMainForm.btnExportCsvClick(Sender: TObject);
var
  Logs: TArray<TDetectionLog>;
  L: TDetectionLog;
  SL: TStringList;
  Path: string;
begin
  Logs := FServer.GetDetections;
  if Length(Logs) = 0 then
  begin
    ShowMessage('没有可导出的记录');
    Exit;
  end;
  SL := TStringList.Create;
  try
    SL.Add('Time,Server,Character,IP,Machine,Rule,Detail,Action');
    for L in Logs do
    begin
      SL.Add(Format('%s,%s,%s,%s,%s,%s,%s,%s', [
        FormatDateTime('yyyy-mm-dd hh:nn:ss', L.LogTime),
        L.Server, L.Character, L.IP, L.MachineCode,
        L.Rule, L.Detail, L.Action]));
      L.Free;  { GetDetections 深拷贝返回的对象, 由调用方释放 }
    end;
    { 检测导出CSV留程序根目录: 人工拿去Excel看的交付物, 不进data }
    Path := ExtractFilePath(ParamStr(0)) + 'detection_' +
      FormatDateTime('yyyymmdd_hhnnss', Now) + '.csv';
    SL.SaveToFile(Path);  { ANSI/GBK encoding, opens directly in Excel }
    ShowMessage('已导出到: ' + Path);
  finally
    SL.Free;
  end;
end;

procedure TMainForm.btnAddBanClick(Sender: TObject);
var
  BanType, Value, Reason: string;
begin
  BanType := '';
  if InputQuery('添加封禁', '类型 (ip/machine):', BanType) then
  begin
    if InputQuery('添加封禁', '值 (IP地址或机器码):', Value) then
    begin
      Reason := '';
      InputQuery('添加封禁', 'Reason:', Reason);
      if Reason = '' then Reason := '手动封禁';
      FServer.AddBan(BanType, Value, Reason, False);
      RefreshBanList;
      SaveBlackList;
    end;
  end;
end;

procedure TMainForm.btnDelBanClick(Sender: TObject);
begin
  if lvBanList.Selected = nil then
  begin
    ShowMessage('请先选择一个封禁记录');
    Exit;
  end;
  { 列表行序与 GetBans 返回顺序一致, 按索引删除 }
  FServer.RemoveBanAt(lvBanList.Selected.Index);
  RefreshBanList;
  SaveBlackList;
end;

procedure TMainForm.btnDelWhiteClick(Sender: TObject);
var
  BanType, Value: string;
begin
  if lvWhitelist.Selected = nil then
  begin
    ShowMessage('请先选择一个白名单记录');
    Exit;
  end;
  BanType := LowerCase(lvWhitelist.Selected.Caption);
  if BanType = 'ip' then BanType := 'ip'
  else if BanType = 'machine' then BanType := 'machine';
  Value := lvWhitelist.Selected.SubItems[0];
  FServer.RemoveBan(BanType, Value);
  RefreshWhitelistList;
end;

procedure TMainForm.btnPackClick(Sender: TObject);
var
  frm: TPackForm;
begin
  if not FActivated then
  begin
    ShowMessage('请先激活CDK');
    Exit;
  end;
  frm := TPackForm.Create(nil);
  try
    frm.FOnTemplateUpdated := TemplateUpdateCompleted;  { 模板更新完成后立即刷新状态栏 }
    frm.ShowModal;
  finally
    frm.Free;
  end;
end;

{ Gateway token dialog: display + copy + hint to keep consistent with M2 plugin activation page }
procedure TMainForm.btnTokenClick(Sender: TObject);
var
  Token: string;
begin
  Token := Trim(Config.AuthToken);
  if Token = '' then
  begin
    MessageDlg('网关令牌尚未生成。'#13#10 +
      '首次启动网关时会自动生成随机令牌, 请重启网关后再试。',
      mtWarning, [mbOK], 0);
    Exit;
  end;
  { copied to clipboard, admin can paste directly in M2 plugin activation page }
  Clipboard.AsText := Token;
  MessageDlg('网关令牌(已复制到剪贴板):'#13#10#13#10 +
    Token + #13#10#13#10 +
    '此令牌即打包客户端插件时所用的鉴权令牌。'#13#10 +
    'M2插件激活页里的 Token 必须与此令牌保持一致,'#13#10 +
    '否则反向校验无法通过(M2控制台会提示网关拒绝)。',
    mtInformation, [mbOK], 0);
end;
procedure TMainForm.btnM2AllowClick(Sender: TObject);
var
  Dlg: TForm;
  lbl: TLabel;
  memo: TMemo;
  btnOK, btnCancel: TButton;
  Path: string;
  sl: TStringList;
  S: string;
  BadLine: string;
  i: Integer;
begin
  Path := GetDataDir + 'm2_allow.txt';

  Dlg := TForm.Create(nil);
  try
    Dlg.Caption := 'M2上报来源白名单 (m2_allow.txt)';
    Dlg.Position := poScreenCenter;
    Dlg.BorderStyle := bsDialog;
    Dlg.ClientWidth := 420;
    Dlg.ClientHeight := 380;

    lbl := TLabel.Create(Dlg);
    lbl.Parent := Dlg;
    lbl.SetBounds(16, 12, 388, 56);
    lbl.AutoSize := False;
    lbl.WordWrap := True;
    lbl.Caption := '每行一个M2上报IP。仅列表内IP允许调用M2上报接口(online/speed_detect),阻止非法上报。' + sLineBreak + '注意: M2服务器与网关装在同一台机器时, 也必须写本机IP 127.0.0.1, 否则上报会被拒绝!';

    memo := TMemo.Create(Dlg);
    memo.Parent := Dlg;
    memo.SetBounds(16, 72, 388, 250);
    memo.ScrollBars := ssVertical;
    memo.Font.Name := 'Consolas';
    memo.Font.Size := FONT_SIZE_MD;
    memo.WantReturns := True;
    if FileExists(Path) then
      memo.Lines.LoadFromFile(Path)
    else
      { 新装环境默认预置本机IP, 避免同机部署忘写127.0.0.1导致上报被拒 }
      memo.Lines.Text := '127.0.0.1';

    btnOK := TButton.Create(Dlg);
    btnOK.Parent := Dlg;
    btnOK.SetBounds(212, 336, 90, 28);
    btnOK.Caption := '保存';
    btnOK.ModalResult := mrOk;
    btnCancel := TButton.Create(Dlg);
    btnCancel.Parent := Dlg;
    btnCancel.SetBounds(314, 336, 90, 28);
    btnCancel.Caption := '取消';
    btnCancel.ModalResult := mrCancel;

    if Dlg.ShowModal <> mrOk then Exit;

    sl := TStringList.Create;
    try
      sl.Text := memo.Text;
      for i := 0 to sl.Count - 1 do
      begin
        S := Trim(sl[i]);
        if (S = '') or (S[1] = '#') or (S[1] = ';') then Continue;
        if not IsValidIPv4(S) then
        begin
          BadLine := S;
          Break;
        end;
      end;
      if BadLine <> '' then
      begin
        MessageDlg('以下内容不是有效的IPv4地址:'#13#10#13#10 + BadLine + #13#10#13#10 + '请检查后再保存。', mtError, [mbOK], 0);
        Exit;
      end;
      if Trim(memo.Text) = '' then
      begin
        if FileExists(Path) then
          DeleteFile(Path);
      end
      else
        sl.SaveToFile(Path);
    finally
      sl.Free;
    end;
  finally
    Dlg.Free;
  end;

  if FServer <> nil then
    FServer.ReloadM2AllowList;
  MessageDlg('M2白名单已保存并即时生效。', mtInformation, [mbOK], 0);
end;


function TMainForm.IsValidIPv4(const S: string): Boolean;
var
  Parts: TArray<string>;
  i, N: Integer;
begin
  Result := False;
  if Pos(':', S) > 0 then Exit;
  Parts := S.Split(['.']);
  if Length(Parts) <> 4 then Exit;
  for i := 0 to 3 do
  begin
    if (Parts[i] = '') or (Length(Parts[i]) > 3) then Exit;
    for N := 1 to Length(Parts[i]) do
      if not CharInSet(Parts[i][N], ['0'..'9']) then Exit;
  end;
  Result := True;
end;

{ v1.4.1 检测升级对话框: 本地版本 vs PHP网关最新版本对比 + 更新说明 + 确认升级。
  强制更新: 安装完成后自动重启; 普通更新: 对话框内点"重启程序"生效 }

{ v1.4.1 应用更新包: 下载→MD5校验→改名换入。
  True = 新版已顶入原位(重启程序后生效); False = 任一环节失败(当前版本未动) }
function TMainForm.ApplyGatewayUpdate(const Info: TUpdateInfo): Boolean;
var
  ExePath, NewPath, OldPath: string;
  OK: Boolean;
begin
  Result := False;
  FUpdLocalMD5 := '';  FUpdDLSize := 0;
  ExePath := ParamStr(0);
  NewPath := ExePath + '.new';
  OldPath := ExePath + '.old';
  DeleteFile(OldPath);  { 清理上次更新残留 }
  DeleteFile(NewPath);
  { v1.0.3: 改用带进度下载(实时回填FUpdProgress) }
  OK := FApi.DownloadFileWithProgress(Info.FileURL, NewPath,
    procedure(Sender: TObject; Written, Total: Int64)
    var Pct: Integer;
    begin
      { 主线程直接执行: 进度回调在ApplyGatewayUpdate同步下载过程中触发 }
      if (FUpdDlg = nil) or (not FUpdProgress.Visible) then Exit;
      if Total > 0 then Pct := Round(Written * 100 / Total) else Pct := 0;
      if Pct > 0 then
      begin
        FUpdProgress.Position := Pct;
        FUpdRemote.Caption := Format('正在下载 %d%% (%s/%s)',
          [Pct, FormatFloat('0.#M', Written/1048576),
                 FormatFloat('0.#M', Total/1048576)]);
        FUpdProgress.Repaint;
        FUpdRemote.Repaint;
        Application.ProcessMessages;
      end;
    end, Info.FileSize);
  if FileExists(NewPath) then
  begin
    var fs2: TFileStream := nil;
    try
      fs2 := TFileStream.Create(NewPath, fmOpenRead or fmShareDenyNone);
      FUpdDLSize := fs2.Size;
    except
      FUpdDLSize := 0;
    end;
    if fs2 <> nil then fs2.Free;
  end;
  if OK then
  begin
    FUpdLocalMD5 := TApiClient.FileMD5(NewPath);
    OK := (LowerCase(FUpdLocalMD5) = LowerCase(Info.MD5));
  end;
  if not OK then
  begin
    { v1.0.3 失败诊断: 区分"文件未下载/错误页返回/MD5填错/大小填错"四种场景 }
    if FUpdDLSize <= 0 then
      FUpdDiag.Caption := '【诊断】文件未下载(大小0)。请核对：①后台file_url可在浏览器直接打开下载 ②服务器出网 ③蓝奏云代理(lanzou.php)正常返回302'
    else if (LowerCase(FUpdLocalMD5) <> LowerCase(Info.MD5)) and (FUpdDLSize <> Info.FileSize) then
      FUpdDiag.Caption := Format('【诊断】下载到的不是目标exe(疑似蓝奏云验证页/LanzouAPI错误响应)。实际MD5=%s 期望=%s 实际大小=%d 期望=%d。请用网关updates.php的MD5工具重新计算上传后文件，核对后回填后台。',
        [FUpdLocalMD5, LowerCase(Info.MD5), FUpdDLSize, Info.FileSize])
    else if LowerCase(FUpdLocalMD5) <> LowerCase(Info.MD5) then
      FUpdDiag.Caption := Format('【诊断】后台MD5配置错误(文件本身正确)。实际MD5=%s 期望=%s。请将MD5工具输出的小写哈希直接粘贴到后台。',
        [FUpdLocalMD5, LowerCase(Info.MD5)])
    else if FUpdDLSize <> Info.FileSize then
      FUpdDiag.Caption := Format('【诊断】后台file_size配置错误。实际%d 期望%d。', [FUpdDLSize, Info.FileSize])
    else
      FUpdDiag.Caption := '【诊断】未知失败，查看gateway.log获取详细异常堆栈。';
    DeleteFile(NewPath);
    Exit;
  end;
  { 运行中的exe允许改名: 旧版挪到.old, 新版顶入原位 }
  if (not RenameFile(ExePath, OldPath)) or (not RenameFile(NewPath, ExePath)) then
  begin
    FUpdDiag.Caption := '【诊断】exe文件替换失败：旧版本AntiCheatService.exe仍在运行或被占用，请手动关闭所有网关进程后重试。';
    Exit;
  end;
  Result := True;
end;

{ 更新轮询定时器: 每1小时静默检查新版本 + 候选特征刷PHP }
procedure TMainForm.OnUpdateTimer(Sender: TObject);
begin
  if FWTSPaused then Exit;
  if FServer = nil then Exit;
  FServer.FlushCandidates;
  CheckUpdateSilent;
  CheckTemplateUpdateAsync;  { 每小时顺带查一次客户端模板更新 }
end;


{ 强制更新: 后台自动下载→MD5校验→换文件→重启, 全程无需人工干预 }
procedure TMainForm.ForceAutoUpdate(const Info: TUpdateInfo);
begin
  FForceUpdating := True;
  TThread.CreateAnonymousThread(
    procedure
    var
      NP, EP, OP, MD5S: string;
      OK: Boolean;
    begin
      try
        NP := ParamStr(0) + '.new';
        EP := ParamStr(0);
        OP := ParamStr(0) + '.old';
        DeleteFile(NP);
        LogMsg(Format('[更新] 强制更新: 开始下载 v%s', [GateVerIntToText(Info.Version)]));
        OK := FApi.DownloadFileWithProgress(Info.FileURL, NP, nil, Info.FileSize);
        MD5S := '';
        if OK then
          MD5S := TApiClient.FileMD5(NP);
        if OK and (LowerCase(MD5S) = LowerCase(Info.MD5)) then
        begin
          DeleteFile(OP);
          if RenameFile(EP, OP) and RenameFile(NP, EP) then
          begin
            LogMsg(Format('[更新] 强制更新 v%s 完成, 正在自动重启...', [GateVerIntToText(Info.Version)]));
            { v1.0.4: 先等旧进程退出, 再启动新exe(修复竞态); cmd /c 延时3秒 }
            ShellExecute(0, 'open', 'cmd.exe',
              PChar('/c timeout /t 3 /nobreak >nul & start "" "' + EP + '" /restart'),
              nil, SW_HIDE);
            { v2.0.1: Application.Terminate投递主线程 —— 本处在匿名线程里,
              VCL非线程安全, 直接调用是随机AV的来源 }
            TThread.Queue(nil,
              procedure
              begin
                Application.Terminate;
              end);
            Exit;
          end;
        end;
        LogMsg(Format('[更新] 强制更新 v%s 失败(下载/校验/替换), 降级为手动更新', [GateVerIntToText(Info.Version)]));
        FForceUpdating := False;
      except
        LogMsg('[更新] 强制更新异常: ' + Exception(ExceptObject).Message);
        FForceUpdating := False;
      end;
    end
  ).Start;
end;

procedure TMainForm.CheckUpdateSilent;
var
  Info: TUpdateInfo;
begin
  try
    FApi.SetCredentials(Config.CDK, Config.MachineCode);
    FApi.CustomerKey := Config.CustomerKey;
    Info := FApi.CheckUpdate('gateway', GATEWAY_APP_VERSION);
    if Info.HasUpdate then
    begin
      if Info.Force and (not FForceUpdating) then
      begin
        LogMsg(Format('[更新] 检测到强制更新 v%s, 弹窗自动升级', [GateVerIntToText(Info.Version)]));
        FNewVerAvailable := Info.Version;
        ShowUpdateDialog;
      end
      else
      FNewVerAvailable := Info.Version;
      UpdateStatusBar;
      LogMsg(Format('[更新] 检测到新版本 v%s (Force=%d), 建议及时更新', [GateVerIntToText(Info.Version), Integer(Info.Force)]));
    end;
  except
    LogDbg('[更新] 静默检查异常: ' + Exception(ExceptObject).Message);
  end;
end;


procedure TMainForm.OnUpdateProgTimer(Sender: TObject);
var
  SZ: Int64;
  NP, EP, OP: string;
  SP: string;
  SR: TSearchRec;
begin
  if FWTSPaused then Exit;
  if FUpdDlg = nil then Exit;
  NP := ParamStr(0) + '.new';
  EP := ParamStr(0);
  OP := ParamStr(0) + '.old';

  { === 后台检查更新已完成? 回填弹窗 UI === }
  if FUpdChecked then
  begin
    FUpdChecked := False;
    if FUpdDlg = nil then Exit;
    if (FUpdInfo.Version = 0) and (FUpdInfo.FileURL = '') then
    begin
      { v2.0.2: 区分"服务器答了无更新"与"网络失败" —— 旧逻辑一律报网络不可达误导排查 }
      if FUpdInfo.ServerReached then
        FUpdRemote.Caption := '已是最新版本, 无需升级'
      else if FUpdInfo.ReleaseNote <> '' then
        { v2.0.5: 展示具体失败原因(CDK被拒/协议失败/HTTP错误), 不再笼统报不可达 }
        FUpdRemote.Caption := '检查失败: ' + FUpdInfo.ReleaseNote
      else
        FUpdRemote.Caption := '检查失败(网络不可达)';
      { v2.0.5修复: 两个提前退出分支漏置usDone —— stage仍为usChecking, }
      { 150ms后定时器重入走旋转动画, 20秒后误报检查超时(无需升级一闪而过根因) }
      FUpdStage := usDone;
      FUpdBusy := False;
      Exit;
    end;
    if not FUpdInfo.HasUpdate then
    begin
      if Config.CDK = '' then
        FUpdRemote.Caption := '未激活CDK, 无法检查更新'
      else
        FUpdRemote.Caption := '已是最新版本';
      FUpdStage := usDone;
      FUpdBusy := False;
      Exit;
    end;
    FUpdRemote.Caption := Format('网关最新版本: v%s%s', [GateVerIntToText(FUpdInfo.Version), IfThen(FUpdInfo.Force, '  [强制更新]', '')]);
    if FUpdInfo.ReleaseNote <> '' then
      FUpdNote.Caption := '更新说明: ' + FUpdInfo.ReleaseNote
    else
      FUpdNote.Caption := '(无更新说明)';
    FUpdGo.Visible := True;
    FUpdStage := usDone;
    FUpdBusy := False;
    if FUpdInfo.Force then
    begin
      { 强制更新: 回填后自动开始下载, 无需人工点确认升级; 期间禁止关窗 }
      LogMsg('[更新] 强制更新弹窗已确认, 自动开始下载...');
      FUpdGoClick(nil);
    end;
  end;

  { === 检查阶段的旋转动画(还没开始下载时显示) === }
  if (not FUpdChecked) and (FUpdStage = usChecking) and ((Now - FUpdCheckStart) * 86400 > 20) then
  begin
    FUpdRemote.Caption := '检查超时(服务器无响应), 请稍后重试';
    FUpdStage := usDone;
    FUpdBusy := False;
  end;
  if (not FUpdChecked) and (FUpdStage = usChecking) then
  begin
    Inc(FUpdSpin);
    case FUpdSpin mod 4 of
      0: SP := '|';
      1: SP := '/';
      2: SP := '-';
      3: SP := '\';
    end;
    FUpdRemote.Caption := SP + ' 正在检查服务器版本...';
  end;

  { === 下载阶段的进度提示 === }
  if FUpdStage <> usDownloading then Exit;
  Inc(FUpdSpin);
  case FUpdSpin mod 4 of
    0: SP := '|';
    1: SP := '/';
    2: SP := '-';
    3: SP := '\';
  end;
  SZ := FUpdBytes;
  if (SZ = 0) and FileExists(NP) then
  begin
    if FindFirst(NP, faAnyFile, SR) = 0 then
    begin
      SZ := SR.Size;
      FindClose(SR);
    end;
  end;
  if FUpdNeedFinish or FUpdVerifying then
    FUpdRemote.Caption := '下载完成, 正在校验MD5, 请稍候...'
  else if SZ > 0 then
    FUpdRemote.Caption := Format('%s 正在下载 %s ... 已收到 %d 字节', [SP, FormatFloat('0.00', SZ/1048576) + ' MB', SZ])
  else
    FUpdRemote.Caption := SP + ' 正在下载中, 请耐心等待...';

  { === 下载完成处理 === }
  if FUpdNeedFinish then
  begin
    FUpdProgTimer.Enabled := False;
    FUpdProgTimer.Free;
    FUpdProgTimer := nil;
    FUpdNeedFinish := False;
    FUpdVerifying := False;

    if FUpdDownloadOK and (FUpdActualSize > 0) and
       (LowerCase(FUpdActualMD5) = LowerCase(FUpdInfo.MD5)) then
    begin
      DeleteFile(OP);
      if RenameFile(EP, OP) and RenameFile(NP, EP) then
      begin
        FUpdProgress.Visible := False;
        FUpdApplied := True;
        FUpdRemote.Caption := Format('已更新到 v%s, 点下面按钮重启程序', [GateVerIntToText(FUpdInfo.Version)]);
        FUpdGo.Caption := '重启程序';
        FUpdGo.Enabled := True;
        FUpdBusy := False;
        if FUpdInfo.Force then
        begin
          FUpdGo.Enabled := False;
          ShellExecute(0, 'open', PChar(ParamStr(0)), '/restart', nil, SW_SHOWNORMAL);
          Application.Terminate;
        end;
      end
      else
      begin
        DeleteFile(NP);
        FUpdProgress.Visible := False;
        FUpdDiag.Caption := '【诊断】文件替换失败, 关闭网关进程后重试';
        FUpdDiag.Visible := True;
        FUpdRemote.Caption := '下载或校验失败, 请重试';
        FUpdGo.Enabled := True;
        FUpdBusy := False;
      end;
    end
    else
    begin
      FUpdProgress.Visible := False;
      DeleteFile(NP);
      if FUpdDownloadOK then
        FUpdDiag.Caption := Format('【诊断】MD5校验失败 实际=%s 期望=%s', [FUpdActualMD5, LowerCase(FUpdInfo.MD5)])
      else
        FUpdDiag.Caption := '【诊断】下载失败, 检查file_url/出网/蓝奏云代理';
      FUpdDiag.Visible := True;
      FUpdRemote.Caption := '下载或校验失败, 请重试';
      FUpdGo.Enabled := True;
      FUpdBusy := False;
    end;
  end;
end;

procedure TMainForm.FUpdGoClick(Sender: TObject);
begin
  if FUpdBusy then Exit;
  if FUpdApplied then
  begin
    FUpdGo.Enabled := False;
    ShellExecute(0, 'open', PChar(ParamStr(0)), '/restart', nil, SW_SHOWNORMAL);
    Application.Terminate;
    Exit;
  end;
  FUpdBusy := True;
  FUpdGo.Enabled := False;
  FUpdDiag.Visible := False;
  FUpdDiag.Caption := '';
  FUpdProgress.Visible := False;  { 改用文字动画提示 }
  FUpdSpin := 0;
  FUpdRemote.Caption := '正在下载中, 请耐心等待...';
  DeleteFile(ParamStr(0) + '.new');
  DeleteFile(ParamStr(0) + '.old');

  FUpdNeedFinish := False;
  FUpdDownloadOK := False;
  FUpdActualMD5 := '';
  FUpdActualSize := 0;
  FUpdVerifying := False;


  TThread.CreateAnonymousThread(
    procedure
    var
      fs2: TFileStream;
    begin
      try
        Sleep(150);
        LogMsg(Format('[UpdDiag] 开始下载 URL=%s Size=%d', [FUpdInfo.FileURL, FUpdInfo.FileSize]));
        FUpdStage := usDownloading;
        { 下载 }
        FUpdBytes := 0;
        { 下载: 回调只写字节数字段(跨线程安全), 主线程Timer读取刷新进度条 }
        FUpdDownloadOK := FApi.DownloadFileWithProgress(
          FUpdInfo.FileURL, ParamStr(0) + '.new',
          procedure(Sender: TObject; Written, Total: Int64)
          begin
            FUpdBytes := Integer(Written);
          end,
          FUpdInfo.FileSize);
        FUpdVerifying := True;
        LogMsg(Format('[UpdDiag] DownloadReturn OK=%d Bytes=%d', [Integer(FUpdDownloadOK), FUpdBytes]));
        { 取MD5+大小 }
        FUpdActualMD5 := '';
        FUpdActualSize := 0;
        if FUpdDownloadOK and FileExists(ParamStr(0) + '.new') then
        begin
          try
            fs2 := TFileStream.Create(ParamStr(0) + '.new', fmOpenRead or fmShareDenyNone);
            try FUpdActualSize := fs2.Size; finally fs2.Free end;
            FUpdActualMD5 := TApiClient.FileMD5(ParamStr(0) + '.new');
          except
          end;
        end;
        { 通知主线程 }
        LogMsg(Format('[UpdDiag] ThreadDone: OK=%d MD5=%s Size=%d', [Integer(FUpdDownloadOK), FUpdActualMD5, Integer(FUpdActualSize)]));
        FUpdNeedFinish := True;
      except
        FUpdDownloadOK := False;
        FUpdNeedFinish := True;
      end;
    end
  ).Start;
end;
procedure TMainForm.btnCheckUpdateClick(Sender: TObject);
begin
  if FUpdBusy or (FUpdDlg <> nil) then Exit;
  ShowUpdateDialog;
end;

{ 关闭按钮: 非模态窗体不走ModalResult, 须显式Close(触发OnClose流程) }
procedure TMainForm.btnAboutClick(Sender: TObject);
var
  F: TForm;
  Memo: TMemo;
  Btn: TButton;
begin
  F := TForm.Create(Self);
  F.Caption := '关于';
  F.Width := 540;
  F.Height := 500;
  F.Position := poOwnerFormCenter;
  F.BorderStyle := bsDialog;
  F.FormStyle := fsStayOnTop;
  Memo := TMemo.Create(F);
  Memo.Parent := F;
  Memo.SetBounds(16, 16, 492, 400);
  Memo.ReadOnly := True;
  Memo.ScrollBars := ssVertical;
  Memo.WordWrap := True;
  Memo.Color := clWindow;
  Memo.Font.Size := FONT_SIZE_SM;
  Memo.Lines.Add('【特别提示】');
  Memo.Lines.Add('在下载、安装或使用"擎天反外挂封挂网关"(以下简称"本软件")之前，' +
    '请您务必审慎阅读本协议。本软件仅供个人安全研究与技术学习使用。' +
    '若您不同意本协议任何条款，请立即停止下载并删除相关文件。');
  Memo.Lines.Add('');
  Memo.Lines.Add('一、 软件本质与技术定位');
  Memo.Lines.Add('1.1 技术属性：本软件定位为"网络流量分析与流氓软件特征识别工具"。' +
    '其核心功能仅限于接收并分析通过网络协议传输的结构化数据，' +
    '通过特征码比对识别是否存在恶意流氓软件入侵，并对客户端运行环境' +
    '(进程 / 窗口 / 内存 / 虚拟机) 进行被动行为监测。');
  Memo.Lines.Add('1.2 中立性声明：本软件具有完全的技术中立性，不与非特定网络游戏、' +
    '游戏引擎、即时通讯工具或商业软件进行技术挂钩、捆绑或硬性关联。' +
    '它不具备修改任何第三方程序逻辑、拦截其正常运行或破坏其加密保护的能力。');
  Memo.Lines.Add('');
  Memo.Lines.Add('二、 严禁商用与限时使用');
  Memo.Lines.Add('2.1 非商用原则：本软件仅限用于个人非营利性的安全测试与技术交流。' +
    '严禁将本软件用于任何形式的商业营利活动，包括但不限于租售、打包销售、' +
    '作为商业服务的一部分提供给他人。');
  Memo.Lines.Add('2.2 24小时删除规定：作为技术演示与学习样机，用户在下载本软件后，' +
    '必须在24小时内将其从计算机、服务器及所有存储介质中完全删除。' +
    '若需长期使用或商用，请支持并购买相关国家认证的安全防护系统。');
  Memo.Lines.Add('');
  Memo.Lines.Add('三、 用户行为规范');
  Memo.Lines.Add('3.1 用户在使用过程中，不得利用本软件从事任何违反法律法规的行为。' +
    '本软件仅通过被动接收发送至网关的数据进行分析，' +
    '用户不得利用本软件实施主动攻击、侵入他人系统或非法获取他人隐私。');
  Memo.Lines.Add('3.2 非法用途免责：若用户违反本协议，将其用于非法商业运营' +
    '(如非法私服防护、商业破坏等)，由此产生的一切法律后果' +
    '(包括但不限于刑事责任、民事赔偿)均由用户自行承担，与开发者及运营团队无关。');
  Memo.Lines.Add('');
  Memo.Lines.Add('四、 技术局限与免责声明');
  Memo.Lines.Add('4.1 数据准确性：数据分析结果仅供技术参考，' +
    '开发者不保证分析结果的百分之百准确性，' +
    '亦不对因分析误报、漏报导致的任何损失负责。');
  Memo.Lines.Add('4.2 兼容性风险：用户应知悉本软件可能与部分系统软件存在冲突，' +
    '由此导致的系统崩溃、数据丢失等风险，由用户自行评估并承担。');
  Memo.Lines.Add('');
  Memo.Lines.Add('五、 知识产权与合法性');
  Memo.Lines.Add('5.1 本软件已申请相关权利保护。经技术鉴定，' +
    '本软件属于程序反流氓监控工具，不具备破坏性，' +
    '不属于"侵入、非法控制计算机信息系统"的工具。' +
    '开发者享有完整的著作权维权权利。');
  Memo.Lines.Add('');
  Memo.Lines.Add('版本: v' + GATEWAY_APP_VERSION_TEXT);
  Btn := TButton.Create(F);
  Btn.Parent := F;
  Btn.SetBounds(220, 430, 100, 30);
  Btn.Caption := '确定';
  Btn.ModalResult := mrOk;
  F.ShowModal;
  F.Free;
end;

{ v2.2.8: 界面字号缩放选择。用户反映默认字号太小看不清 —— 提供
  标准(100%)/大(125%)/特大(150%) 三档, 写入配置后需重启网关生效
  (缩放必须在窗体创建前应用)。 }
procedure TMainForm.btnScaleClick(Sender: TObject);
var
  F: TForm;
  Lbl: TLabel;
  Btns: array[0..2] of TButton;
  Cur: Integer;
begin
  F := TForm.Create(Self);
  try
    F.Caption := '界面缩放';
    F.Width := 356;
    F.Height := 268;
    F.Position := poOwnerFormCenter;
    F.BorderStyle := bsDialog;
    F.FormStyle := fsStayOnTop;

    Cur := Config.UiFontScale;

    Lbl := TLabel.Create(F);
    Lbl.Parent := F;
    Lbl.SetBounds(16, 12, 320, 40);
    Lbl.AutoSize := False;
    Lbl.WordWrap := True;
    Lbl.Font.Name := FONT_UI;
    Lbl.Font.Size := 9;
    Lbl.Caption := '选择界面字号大小, 保存后需重启网关生效。当前: ' +
      IntToStr(GetUiFontScale) + '%';

    { 三档按钮: Tag 存百分比, ModalResult 关窗; 点击后统一在下面处理 }
    Btns[0] := TButton.Create(F);
    Btns[0].Parent := F;
    Btns[0].SetBounds(16, 60, 306, 40);
    Btns[0].Font.Name := FONT_UI;
    Btns[0].Font.Size := 10;
    Btns[0].Tag := 100;
    Btns[0].ModalResult := mrYes;
    Btns[0].OnClick := ScaleGainBtnClick;
    if Cur = 100 then
      Btns[0].Caption := '标准 (100%)  ← 当前'
    else
      Btns[0].Caption := '标准 (100%)';

    Btns[1] := TButton.Create(F);
    Btns[1].Parent := F;
    Btns[1].SetBounds(16, 106, 306, 40);
    Btns[1].Font.Name := FONT_UI;
    Btns[1].Font.Size := 10;
    Btns[1].Tag := 125;
    Btns[1].ModalResult := mrYes;
    Btns[1].OnClick := ScaleGainBtnClick;
    if Cur = 125 then
      Btns[1].Caption := '大 (125%)  ← 当前'
    else
      Btns[1].Caption := '大 (125%)';

    Btns[2] := TButton.Create(F);
    Btns[2].Parent := F;
    Btns[2].SetBounds(16, 152, 306, 40);
    Btns[2].Font.Name := FONT_UI;
    Btns[2].Font.Size := 10;
    Btns[2].Tag := 150;
    Btns[2].ModalResult := mrYes;
    Btns[2].OnClick := ScaleGainBtnClick;
    if Cur = 150 then
      Btns[2].Caption := '特大 (150%)  ← 当前'
    else
      Btns[2].Caption := '特大 (150%)';

    { 取消(Esc 可关) }
    with TButton.Create(F) do
    begin
      Parent := F;
      SetBounds(16, 200, 306, 32);
      Caption := '取消';
      Cancel := True;
      ModalResult := mrCancel;
    end;

    if F.ShowModal = mrYes then
    begin
      { 哪个按钮被点? 用最朴素可靠的办法: 每个按钮的 OnClick 里先把
        自身 Tag 写进 F.Tag 再设 ModalResult。见 dpr 中 ScaleBtnClick。 }
      if F.Tag > 0 then
        Cur := F.Tag;
      if Cur <> Config.UiFontScale then
      begin
        Config.UiFontScale := Cur;
        Config.Save;
        MessageBox(Self.Handle,
          PChar('界面缩放已设为 ' + IntToStr(Cur) + '%，重启网关后生效。'),
          '界面缩放', MB_OK or MB_ICONINFORMATION);
      end;
    end;
  finally
    F.Free;
  end;
end;

{ v2.2.8: 缩放档位按钮点击 —— 把自身 Tag(百分比)写到宿主窗体 Tag,
  再触发 ModalResult 关窗。btnScaleClick 在 ShowModal 返回后读宿主 Tag。 }
procedure TMainForm.ScaleGainBtnClick(Sender: TObject);
var
  B: TButton;
  Host: TForm;
begin
  if not (Sender is TButton) then Exit;
  B := TButton(Sender);
  Host := B.Owner as TForm;
  if Host <> nil then
    Host.Tag := B.Tag;
  B.ModalResult := mrYes;
end;

procedure TMainForm.FUpdCloseClick(Sender: TObject);
begin
  if FUpdDlg <> nil then
    FUpdDlg.Close;
end;

{ 忙碌时拒绝关闭(防后台回调触碰已释放控件); 空闲时关闭即释放 }
procedure TMainForm.UpdDlgClose(Sender: TObject; var Action: TCloseAction);
begin
  if FUpdBusy then
    Action := caNone
  else
  begin
    Action := caFree;
    FUpdDlg := nil;
  end;
end;
procedure TMainForm.ShowUpdateDialog;
var
  Lbl: TLabel;
  CloseBtn: TButton;
begin
  if FUpdBusy or (FUpdDlg <> nil) then Exit;
  FUpdBusy := True;
  FUpdApplied := False;
  FUpdDlg := TForm.Create(Self);
  FUpdDlg.Caption := '检测升级';
  FUpdDlg.Width := 480;
  FUpdDlg.Height := 330;
  FUpdDlg.Position := poScreenCenter;
  FUpdDlg.BorderStyle := bsDialog;
  FUpdDlg.FormStyle := fsStayOnTop;   { 悬浮于主界面之上 }
  FUpdDlg.OnClose := UpdDlgClose;

  Lbl := TLabel.Create(FUpdDlg);
  Lbl.Parent := FUpdDlg;
  Lbl.SetBounds(20, 16, 420, 22);
  Lbl.Caption := '本地版本: v' + GATEWAY_APP_VERSION_TEXT;
  Lbl.Font.Size := FONT_SIZE_LG;
  Lbl.Font.Style := [fsBold];

  FUpdRemote := TLabel.Create(FUpdDlg);
  FUpdRemote.Parent := FUpdDlg;
  FUpdRemote.SetBounds(20, 44, 420, 22);
  FUpdRemote.Caption := '网关最新版本: 检查中...';
  FUpdRemote.Font.Size := FONT_SIZE_LG;

  FUpdNote := TLabel.Create(FUpdDlg);
  FUpdNote.Parent := FUpdDlg;
  FUpdNote.AutoSize := False;   { v1.0.3 关键修复: TLabel默认AutoSize=True, 与WordWrap=True组合时
                                    Delphi会把宽度塌陷成"单字宽"(竖排文字); 显式关AutoSize后
                                    SetBounds的Width=420才真正生效 }
  FUpdNote.SetBounds(20, 74, 420, 66);
  FUpdNote.Caption := '';
  FUpdNote.WordWrap := True;
  FUpdNote.Font.Size := FONT_SIZE_MD;
  FUpdNote.Layout := tlTop;

  { v1.0.3 失败诊断区: 更新说明下方, 默认隐藏, 下载失败后显示详细区分场景 }
  FUpdDiag := TLabel.Create(FUpdDlg);
  FUpdDiag.Parent := FUpdDlg;
  FUpdDiag.AutoSize := False;
  FUpdDiag.SetBounds(20, 146, 420, 78);
  FUpdDiag.Caption := '';
  FUpdDiag.WordWrap := True;
  FUpdDiag.Font.Size := FONT_SIZE_SM;
  FUpdDiag.Font.Color := clRed;
  FUpdDiag.Visible := False;
  FUpdDiag.Layout := tlTop;

  FUpdProgress := TProgressBar.Create(FUpdDlg);
  FUpdProgress.Parent := FUpdDlg;
  FUpdProgress.SetBounds(20, 230, 420, 20);
  FUpdProgress.Visible := False;

  FUpdGo := TButton.Create(FUpdDlg);
  FUpdGo.Parent := FUpdDlg;
  FUpdGo.SetBounds(130, 260, 100, 30);
  FUpdGo.Caption := '确认升级';
  FUpdGo.Visible := False;
  FUpdGo.OnClick := FUpdGoClick;

  CloseBtn := TButton.Create(FUpdDlg);
  CloseBtn.Parent := FUpdDlg;
  CloseBtn.SetBounds(250, 260, 100, 30);
  CloseBtn.Caption := '关闭';
  CloseBtn.OnClick := FUpdCloseClick;

  { 非模态Show + 关闭即释放: 规避"Cannot make a visible window modal";
    忙碌时OnClose会拒绝关闭, 生命周期无悬空 }
  FUpdDlg.Show;

  LogMsg('[UpdDiag] 后台检查启动...');
  FUpdStage := usChecking;
  FUpdCheckStart := Now;
  FNewVerAvailable := 0;
  FUpdProgTimer := TTimer.Create(nil);
  FUpdProgTimer.Interval := 150;
  FUpdProgTimer.OnTimer := OnUpdateProgTimer;
  FUpdProgTimer.Enabled := True;

  FUpdChecked := False;
  TThread.CreateAnonymousThread(
    procedure
    var Info: TUpdateInfo;
    begin
      try
        FApi.SetCredentials(Config.CDK, Config.MachineCode);
        FApi.CustomerKey := Config.CustomerKey;
        Info := FApi.CheckUpdate('gateway', GATEWAY_APP_VERSION);
        FUpdInfo := Info;
      except
        FUpdInfo := Default(TUpdateInfo);
      end;
      LogMsg(Format('[UpdDiag] 后台检查完成 HasUpdate=%d Ver=%d FileURL=%s Reached=%d Note=%s HttpStat=%d', [Integer(FUpdInfo.HasUpdate), FUpdInfo.Version, FUpdInfo.FileURL, Integer(FUpdInfo.ServerReached), FUpdInfo.ReleaseNote, FApi.LastHttpStatus]));
      FUpdChecked := True;
    end
  ).Start;

end;

procedure TMainForm.btnActivateClick(Sender: TObject);
var
  frm: TActivateForm;
begin
  { custom activation dialog showing CDK/IP/expire/machine info }
  frm := TActivateForm.Create(Self);
  try
    frm.ShowModal;
  finally
    frm.Free;
  end;
  { after the dialog closes refresh the activate button state }
  FActivated := Config.Activated;
  UpdateActivateButton;
  { if just activated and server not running, start it }
  if FActivated then
  begin
    FApi.SetCredentials(Config.CDK, Config.MachineCode);
    FApi.CustomerKey := Config.CustomerKey;
    FServer.SetAuthToken(Config.AuthToken);
    { v2.2 P0-1: 客户端部署令牌(与 M2 令牌分离) }
    FServer.SetClientToken(Config.ClientToken);
  end;
  if FActivated and (not FServer.Active) then
  begin
    if FServer.Start then
    begin
      StatusBar.Panels[0].Text := '状态: 运行中';
      SyncSignatures;
      TimerSyncSig.Enabled := True;
    end;
  end;
end;

procedure TMainForm.btnSyncSigClick(Sender: TObject);
begin
  if not FActivated then
  begin
    ShowMessage('请先激活CDK');
    Exit;
  end;
  SyncSignatures;
  if FSignatures.Count > 0 then
    ShowMessage(Format('特征库同步完成, 共 %d 条规则', [FSignatures.Count]))
  else
  begin
    if FLastSyncError = '' then
      FLastSyncError := '服务器返回0条规则且未触发全量拉取';
    ShowMessage('特征库同步失败!' + #13#10#13#10 +
      '失败原因: ' + FLastSyncError + #13#10#13#10 +
      '常见排查:' + #13#10 +
      '  1. 时间戳超范围 → 校准本机时间与服务器一致' + #13#10 +
      '  2. CDK鉴权失败 → 检查PHP后台CDK状态' + #13#10 +
      '  3. 网络不通' + #13#10#13#10 +
      '详细日志: 同目录 gateway.log');
  end;
end;

function TMainForm.BuildSignaturesJson: string;
var
  Item: TSignatureItem;
  i: Integer;
  Arr: TJSONArray;
  Obj: TJSONObject;
  SigType: string;
begin
  Arr := TJSONArray.Create;
  try
    for i := 0 to FSignatures.Count - 1 do
    begin
      Item := FSignatures[i];
      { map PHP-side type names to the names the plugin matches,
        keeping legacy names as-is (idempotent for cached entries) }
      SigType := Item.SigType;
      if SameText(SigType, 'process') then SigType := 'processName'
      else if SameText(SigType, 'file_hash') then SigType := 'fileMd5'
      else if SameText(SigType, 'window') then SigType := 'controlTitle'
      else if SameText(SigType, 'window_md5') then SigType := 'windowMd5';
      Obj := TJSONObject.Create;
      Obj.AddPair('id', TJSONNumber.Create(Item.ID));
      Obj.AddPair('name', Item.Name);
      Obj.AddPair('type', SigType);
      Obj.AddPair('pattern', Item.Pattern);
      Obj.AddPair('action', Item.Action);
      Arr.AddElement(Obj);
    end;
    Result := Arr.ToString;
  finally
    Arr.Free;
  end;
end;

procedure TMainForm.pmOnlineClick(Sender: TObject);
var
  S, C, IP, Mac: string;
  Item: TMenuItem;
begin
  if not GetSelectedClient(S, C) then Exit;
  if lvOnline.Selected = nil then Exit;
  IP := lvOnline.Selected.SubItems[1];
  Mac := lvOnline.Selected.SubItems[2];
  Item := Sender as TMenuItem;
  if Item = miScreenshot then
  begin
    FServer.RequestScreenshot(S, C);
    ShowMessage('已下发截图指令, 客户端将在数秒内上传。'#13#10 +
      '截图保存于网关目录 screenshots\ 文件夹, 稍后前往查看。');
  end
  else if Item = miProcList then
  begin
    { 确认客户端在线存在: 用 GetClientCount 快速短路 + GetClients 查 key 存在即在线 }
    if (FServer.GetClientCount = 0) or (not FServer.ClientExists(S, C)) then
    begin
      ShowMessage('未找到该客户端(可能已掉线)');
      Exit;
    end;
    { 异步按需拉取: 向客户端发 proclist_req, 等下一次心跳(≤15s)后
      客户端采集进程并 POST /v1/client/proclist, 最后由
      ServerProcListReceived 回调弹窗显示。省带宽 + 列表永远是最新的。 }
    FProcListPendingKey := S + '|' + C;
    FProcListRequestTime := Now;
    FServer.RequestProcList(S, C);
    ShowMessage(Format('已请求进程列表,等待客户端回传...'#13#10
      + '玩家: %s (区服: %s)'#13#10
      + '通常 1-15 秒内返回, 超时请确认玩家在线或稍后重试。',
      [C, S]));
  end
  else if Item = miIpWhite then
  begin
    FServer.AddBan('ip', IP, 'whitelist', True);
    ShowMessage('IP ' + IP + ' 已加入白名单');
    RefreshWhitelistList;
  end
  else if Item = miIpBlack then
  begin
    FServer.AddBan('ip', IP, 'blacklist', False);
    { also kick all clients on that IP }
    FServer.KickByIP(IP);
    ShowMessage('IP ' + IP + ' 已加入黑名单, 相关客户端已踢出');
    RefreshBanList;
    RefreshOnlineList;
  end
  else if Item = miMacWhite then
  begin
    FServer.AddBan('machine', Mac, 'whitelist', True);
    ShowMessage('机器码已加入白名单');
    RefreshWhitelistList;
  end
  else if Item = miMacBlack then
  begin
    FServer.AddBan('machine', Mac, 'blacklist', False);
    { also kick all clients on that machine }
    FServer.KickByMachine(Mac);
    ShowMessage('机器码已加入黑名单, 相关客户端已踢出');
    RefreshBanList;
    RefreshOnlineList;
  end;
end;

procedure TMainForm.OnServerClientChange(Sender: TObject; Count: Integer);
begin
  { HTTP server events fire on its threads, marshal to UI thread }
  TThread.Queue(nil, DoSyncClientChange);
end;

procedure TMainForm.DoSyncClientChange;
begin
  { incremental update: only refresh changed cells, avoids full-list flicker }
  RefreshOnlineList;
  UpdateStatusBar;
end;

procedure TMainForm.OnServerDetection(Sender: TObject; Log: TDetectionLog);
var
  Rule, CharName: string;
begin
  { HTTP server events fire on its threads, marshal to UI thread, avoids "invalid window handle"
    #4-A: 捕获本次 rule/char 随闭包传递, 不经共享字段(并发会互相覆盖) }
  Rule := Log.Rule;
  CharName := Log.Character;
  TThread.Queue(nil,
    procedure
    begin
      DoSyncDetection(Rule, CharName);
    end);
end;

procedure TMainForm.DoSyncDetection(const Rule, CharName: string);
begin
  if (FServer = nil) or (lvDetection = nil) or (StatusBar = nil) then Exit;
  RefreshDetectionList;
  { M2检测事件可能伴随封禁动作, 同步刷新封禁列表与封禁历史 }
  RefreshBanList;
  RefreshBanHistory;
  SaveBlackList;  { 实时持久化, 防止异常退出丢失封禁记录 }
  StatusBar.Panels[0].Text := Format('检测到外挂: %s (%s), 强制踢出',
    [Rule, CharName]);
end;

procedure TMainForm.UpdateActivateButton;
begin
  if FActivated then
  begin
    if Config.ExpireTime <> '' then
      btnActivate.Caption := '已激活 ' + Copy(Config.ExpireTime, 1, 10)
    else
      btnActivate.Caption := '已激活';
  end
  else
    btnActivate.Caption := '激活码';
end;

{ Online CDK recheck at startup: explicitly returns unauthorized (suspended/expired/disabled) then return False.
  Network errors like PHP unreachable return True (fault tolerance, if local ini is activated just run),
  subsequent signature sync every 5 minutes will catch and stop service }
function TMainForm.StartupCDKCheck: Boolean;
var
  R: TApiResult;
  IP: string;
begin
  Result := True;
  IP := Trim(Config.ServerIP);
  if (IP = '') or (IP = '127.0.0.1') then
    IP := GetPublicIP;
  if IP = '' then
    IP := '127.0.0.1';
  R := FApi.VerifyCDK(Config.CDK, Config.MachineCode, IP);
  { v1.4: 激活响应下发过新的每客户密钥时刷新本地(不触发也无害) }
  if R.Success and (R.CustomerKey <> '') and (R.CustomerKey <> Config.CustomerKey) then
  begin
    Config.CustomerKey := R.CustomerKey;
    FApi.CustomerKey := R.CustomerKey;
    FServer.SetCustomerKey(R.CustomerKey); { v2.1.6 bugfix: sync new HMAC key into anti-cheat server too - otherwise candidate_submit uses stale/empty FCustomerKey and PHP rejects (php_ok=False) }
    Config.Save;
  end;
  { rejection condition: code=2 (PHP明确拒绝) —— 停服并清激活状态。
    v2.0.2: code=-3(响应校验失败/hmac降级)不再清Activated —— 那是通道层问题
    (服务器未升级/中间人), 不是授权被吊销; 清零会导致服务器修复后还要人工
    重新激活。改为仅本次不启动服务+提示, 保留激活状态。
    纯网络失败(R.Code=-1)维持原有容错不停服 }
  if (not R.Success) and ((R.Code = 2) or (Pos('未授权', R.Msg) > 0)) then
  begin
    Result := False;
    Config.Activated := False;
    Config.Save;
    FActivated := False;
    UpdateActivateButton;
    ShowMessage('CDK已被暂停或已过期!' + #13#10#13#10 +
      'PHP网关已拒绝本CDK, 服务不会启动。' + #13#10 +
      '拒绝原因: ' + R.Msg + #13#10 +
      '请联系管理员恢复CDK后重新激活。');
  end
  else if (not R.Success) and (R.Code = -3) then
  begin
    { v2.0.2: 通道校验失败 —— 激活状态保留, 服务器修复后重启网关即自动恢复 }
    Result := False;
    ShowMessage('PHP网关响应校验失败, 本次服务未启动(激活状态已保留)。' + #13#10#13#10 +
      '原因: ' + R.Msg + #13#10#13#10 +
      '常见于服务器PHP尚未升级到最新版; 服务器修复后重启本程序即可。');
  end;
end;

procedure TMainForm.ReleaseSignatures;
var
  I: Integer;
begin
  for I := 0 to FSignatures.Count - 1 do
    FSignatures[I].Free;
  FSignatures.Clear;
end;

procedure TMainForm.SyncSignatures;
var
  Result: TApiResult;
  Item: TSignatureItem;
  WL: TStringList;
begin
  FLastSyncError := '';
  LogDbg(Format('[SIG] sync request: local version=%d, rules in memory=%d', [FCurrentSigVersion, FSignatures.Count]));
  Result := FApi.SyncSignatures(FCurrentSigVersion);
  if Result.Success then
  begin
    if Result.Signatures <> nil then
      LogDbg(Format('[SIG] sync response: code=%d, server version=%d, rules=%d', [Result.Code, Result.SigVersion, Result.Signatures.Count]))
    else
      LogDbg(Format('[SIG] sync response: code=%d, server version=%d, rules=nil', [Result.Code, Result.SigVersion]));
  end
  else
  begin
    FLastSyncError := Format('code=%d, %s', [Result.Code, Result.Msg]);
    LogMsg(Format('[SIG] sync FAILED: code=%d, msg=%s', [Result.Code, Result.Msg]));
  end;
  if Result.Success then
  begin
    FCurrentSigVersion := Result.SigVersion;
    Config.SigVersion := FCurrentSigVersion;
    Config.Save;
    { v3: 同步进程白名单(网关候选采集前过滤) }
    try
      WL := FApi.SyncWhitelist;
      try
        FServer.SetWhitelist(WL);
      finally
        WL.Free;
      end;
    except
    end;
    // only replace local cache when the server returned rules
    if (Result.Signatures <> nil) and (Result.Signatures.Count > 0) then
    begin
      ReleaseSignatures;
      for Item in Result.Signatures do
        FSignatures.Add(Item);
      LogDbg(Format('[SIG] synced %d rules from PHP (v%d)', [FSignatures.Count, FCurrentSigVersion]));
      // persist to local cache
      SaveSignaturesToCache;
    end
    else
    begin
      { version unchanged; but if local cache was wiped, force a full re-fetch }
      if FSignatures.Count = 0 then
      begin
        LogMsg('[SIG] local cache empty, forcing full fetch...');
        { version 0 makes PHP return all rules }
        Result.Signatures.Free;
        Result := FApi.SyncSignatures(0);
        if Result.Success and (Result.Signatures <> nil) and (Result.Signatures.Count > 0) then
        begin
          ReleaseSignatures;
          for Item in Result.Signatures do
            FSignatures.Add(Item);
          FCurrentSigVersion := Result.SigVersion;
          Config.SigVersion := FCurrentSigVersion;
          Config.Save;
          LogDbg(Format('[SIG] full fetch OK %d rules (v%d)', [FSignatures.Count, FCurrentSigVersion]));
          SaveSignaturesToCache;
          if FSignatures.Count > 0 then
            FServer.SetSignatures(BuildSignaturesJson, FCurrentSigVersion);
          UpdateStatusBar;
        end
        else
        begin
          Result.Signatures.Free;
          Result.Signatures := nil;   { ★P0-1 修复: 置 nil, 防 L3334 二次释放同一指针 = 堆损坏(AV/假死) }
          if not Result.Success then
            FLastSyncError := '全量拉取失败: code=' + IntToStr(Result.Code) + ', ' + Result.Msg
          else
            FLastSyncError := '服务器返回0条规则 (特征库为空?)';
          LogMsg('[SIG] full fetch failed: ' + Result.Msg);
        end;
      end
      else
        LogDbg(Format('[SIG] PHP no update, using local %d rules (v%d)', [FSignatures.Count, FCurrentSigVersion]));
    end;
    Result.Signatures.Free;
    // push to HTTP server for GameLoader clients
    if FSignatures.Count > 0 then
      FServer.SetSignatures(BuildSignaturesJson, FCurrentSigVersion);
    UpdateStatusBar;
  end
  else
  begin
    Result.Signatures.Free;
    if Result.Code = 2 then
    begin
      { CDK unauthorized (invalid/expired/disabled): stop service }
      TimerSyncSig.Enabled := False;
      if FServer.Active then
        FServer.Stop;
      ShowMessage('CDK授权无效或已过期, 服务已停止, 请重新激活。');
      Exit;
    end;
    LogMsg('[SIG] PHP sync failed: ' + Result.Msg);
    // on sync failure fall back to local cache
    if FSignatures.Count = 0 then
      LoadSignaturesFromCache;
  end;
end;

procedure TMainForm.SaveSignaturesToCache;
var
  CachePath: string;
  fs: TFileStream;
  JsonStr: string;
  bytes: TBytes;
  KeyBytes: TBytes;
  i: Integer;
begin
  // never save an empty signature list, prevents wiping local cache
  if (FSignatures = nil) or (FSignatures.Count = 0) then Exit;
  CachePath := GetSigCacheDir + 'signatures.dat';
  try
    JsonStr := BuildSignaturesJson;
    bytes := TEncoding.UTF8.GetBytes(JsonStr);
    { v2.0.36: AES-256-CBC 加密(含随机IV), 密文 = IV(16B)+Cipher(PKCS7) }
    SetLength(KeyBytes, Length(SIG_AES_KEY));
    Move(SIG_AES_KEY[0], KeyBytes[0], Length(SIG_AES_KEY));
    bytes := Aes256CbcEncrypt(KeyBytes, bytes);
    if Length(bytes) = 0 then Exit;
    fs := TFileStream.Create(CachePath, fmCreate);
    try
      { write file header magic (4 bytes 'SIGD') }
      fs.WriteBuffer(SIG_CACHE_MAGIC[0], Length(SIG_CACHE_MAGIC));
      { write encrypted body }
      if Length(bytes) > 0 then
        fs.WriteBuffer(bytes[0], Length(bytes));
    finally
      fs.Free;
    end;
    { delete legacy plain cache file (compat) - check both user dir and old EXE dir }
    if FileExists(GetUserDataDir + 'signatures.json') then
      DeleteFile(GetUserDataDir + 'signatures.json');
    if FileExists(ExtractFilePath(ParamStr(0)) + 'signatures.json') then
      DeleteFile(ExtractFilePath(ParamStr(0)) + 'signatures.json');
    if FileExists(ExtractFilePath(ParamStr(0)) + 'signatures.dat') then
      DeleteFile(ExtractFilePath(ParamStr(0)) + 'signatures.dat');
  except
  end;
end;

procedure TMainForm.LoadSignaturesFromCache;
var
  CachePath: string;
  fs: TFileStream;
  bytes: TBytes;
  JsonStr: string;
  JSONVal: TJSONValue;
  JSONArr: TJSONArray;
  JSONObj: TJSONObject;
  i: Integer;
  Item: TSignatureItem;
  Count: Integer;
  Magic: array[0..3] of Byte;
  IsEncrypted: Boolean;
  DataOffset: Integer;
  KeyBytes: TBytes;
begin
  { read AES-256-CBC encrypted cache from LOCALAPPDATA\AntiCheatGateway }
  CachePath := GetSigCacheDir + 'signatures.dat';
  if not FileExists(CachePath) then
  begin
    LogMsg('[SIG] local cache file not found');
    Exit;
  end;
  try
    fs := TFileStream.Create(CachePath, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(bytes, fs.Size);
      if fs.Size > 0 then
        fs.ReadBuffer(bytes[0], fs.Size);
    finally
      fs.Free;
    end;
    { strip 4-byte 'SIGD' header, then AES-256-CBC decrypt (含16B随机IV) }
    IsEncrypted := False;
    DataOffset := 0;
    if Length(bytes) >= 4 then
    begin
      Move(bytes[0], Magic[0], 4);
      if (Magic[0] = SIG_CACHE_MAGIC[0]) and (Magic[1] = SIG_CACHE_MAGIC[1]) and
         (Magic[2] = SIG_CACHE_MAGIC[2]) and (Magic[3] = SIG_CACHE_MAGIC[3]) then
      begin
        IsEncrypted := True;
        DataOffset := 4;
      end;
    end;
    if IsEncrypted then
    begin
      SetLength(KeyBytes, Length(SIG_AES_KEY));
      Move(SIG_AES_KEY[0], KeyBytes[0], Length(SIG_AES_KEY));
      bytes := Aes256CbcDecrypt(KeyBytes, Copy(bytes, DataOffset, Length(bytes) - DataOffset));
    end;
    JsonStr := TEncoding.UTF8.GetString(bytes);
    JSONVal := TJSONObject.ParseJSONValue(JsonStr);
    if JSONVal = nil then
    begin
      LogMsg('[SIG] cache file parse failed');
      Exit;
    end;
    try
      // two supported formats: plain array, or object with "version"
      if JSONVal is TJSONArray then
        JSONArr := JSONVal as TJSONArray
      else if JSONVal is TJSONObject then
      begin
        JSONObj := JSONVal as TJSONObject;
        FCurrentSigVersion := JSONObj.GetValue<Integer>('version', 0);
        JSONArr := JSONObj.GetValue('rules') as TJSONArray;
        if JSONArr = nil then
          JSONArr := JSONObj.GetValue('signatures') as TJSONArray;
      end
      else
        JSONArr := nil;
      if JSONArr = nil then
      begin
        LogMsg('[SIG] no signature array found');
        Exit;
      end;
      ReleaseSignatures;
      Count := 0;
      for i := 0 to JSONArr.Count - 1 do
      begin
        Item := TSignatureItem.Create;
        { alternate field names: name/rule_name, type/kind, pattern/value }
        Item.Name := JSONArr.Items[i].GetValue<string>('name', '');
        if Item.Name = '' then
          Item.Name := JSONArr.Items[i].GetValue<string>('rule_name', '');
        Item.SigType := JSONArr.Items[i].GetValue<string>('type', '');
        if Item.SigType = '' then
          Item.SigType := JSONArr.Items[i].GetValue<string>('kind', '');
        Item.Pattern := JSONArr.Items[i].GetValue<string>('pattern', '');
        if Item.Pattern = '' then
          Item.Pattern := JSONArr.Items[i].GetValue<string>('value', '');
        Item.Action := JSONArr.Items[i].GetValue<string>('action', 'kick');
        FSignatures.Add(Item);
        Inc(Count);
      end;
      LogDbg(Format('[SIG] loaded %d rules from cache (v%d)', [Count, FCurrentSigVersion]));
      { push to HTTP server }
      if (FServer <> nil) and FServer.Active then
        FServer.SetSignatures(BuildSignaturesJson, FCurrentSigVersion);
      UpdateStatusBar;
    finally
      JSONVal.Free;
    end;
  except
    on E: Exception do
      LogMsg('[SIG] cache error: ' + E.Message);
  end;
end;

function TMainForm.GetPublicIP: string;
var
  HttpClient: THTTPClient;
  Response: IHTTPResponse;
  S: string;
  M: TMatch;
begin
  Result := '';
  HttpClient := THTTPClient.Create;
  try
    HttpClient.ConnectionTimeout := 2000;
    HttpClient.ResponseTimeout := 2000;
    { server 1: 3322.org }
    try
      Response := HttpClient.Get('http://members.3322.org/dyndns/getip');
      if Response.StatusCode = 200 then
      begin
        S := Trim(Response.ContentAsString);
        if (S <> '') and (Pos('.', S) > 0) then
        begin
          Result := S;
          Exit;
        end;
      end;
    except
    end;
    { server 2: ipip.net, extract first IPv4 by regex (encoding-independent) }
    try
      Response := HttpClient.Get('https://myip.ipip.net/');
      if Response.StatusCode = 200 then
      begin
        S := Response.ContentAsString;
        M := TRegEx.Match(S, '\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}');
        if M.Success then
        begin
          Result := M.Value;
          Exit;
        end;
      end;
    except
    end;
  finally
    HttpClient.Free;
  end;
end;

procedure TMainForm.AutoDetectServerIP;
var
  IP: string;
begin
  { if ServerIP is default/empty, auto-detect public IP }
  if (Config.ServerIP = '') or (Config.ServerIP = '127.0.0.1') then
  begin
    IP := GetPublicIP;
    if (IP <> '') and (IP <> '127.0.0.1') then
    begin
      Config.ServerIP := IP;
      Config.Save;
      StatusBar.Panels[0].Text := '自动检测公网IP: ' + IP;
    end;
  end;
end;

{-------------------------------------------------------------------------------}
{  Advert: v1.5 走TApiClient R1混合信封(见LoadAdvertByPosition),                 }
{  旧XOR/TRANSFER_KEY传输已淘汰, EncryptTransfer/DecryptTransfer/XorBytes已删除  }
{-------------------------------------------------------------------------------}
function TMainForm.DecStr(const Data: array of Byte): AnsiString;
const
  STR_KEY: array[0..7] of Byte = ($12, $34, $56, $78, $9A, $BC, $DE, $F0);
var
  i: Integer;
begin
  SetLength(Result, Length(Data));
  for i := 0 to High(Data) do
    Result[i + 1] := AnsiChar(Data[i] xor STR_KEY[i mod 8]);
end;

procedure TMainForm.LoadAdvert;
begin
  EnterCriticalSection(FAdCacheLock);
  try
    { Pull 2 advert positions from PHP gateway (banner_top / gw_sidebar, 底部跑马灯已移除) }
    LoadAdvertByPosition('banner_top', FAdBannerCache);
    LoadAdvertByPosition('gw_sidebar', FAdSideCache);
  finally
    LeaveCriticalSection(FAdCacheLock);
  end;
  { Render after releasing the lock (UI updates can stay outside critical section) }
  try
    RenderBannerAd;
    RenderSideAd;
    pnlAdvert.Visible := True;
    LogDbg('[AD] 3-position advert load complete');
  except
    on E: Exception do
      LogMsg('[AD] Render error: ' + E.Message);
  end;
end;

procedure TMainForm.OnStartTimer(Sender: TObject);
begin
  { delayed 500ms load, runs only once, avoids OnShow/dfm binding conflicts }
  if not FAdvertLoaded then
  begin
    FAdvertLoaded := True;
    LoadAdvert;
  end;
  FStartTimer.Enabled := False;
end;

procedure TMainForm.OnAdvertTimer(Sender: TObject);
begin
  if FWTSPaused then Exit;
  { refresh advert every 10 minutes, also acts as heartbeat }
  LoadAdvert;
end;

function TMainForm.GenerateMachineCode: string;
var
  ComputerName, UserName, CpuInfo, VolumeSerialStr, Raw: string;
  NameBuf: array[0..MAX_PATH] of Char;
  Size: DWORD;
  SysInfo: TSystemInfo;
  SerialNumber, MaxCompLen, FileSysFlags: DWORD;
  VolumeLabel: array[0..MAX_PATH] of Char;
  FileSysName: array[0..MAX_PATH] of Char;
begin
  { computer name }
  Size := MAX_PATH;
  if GetComputerName(NameBuf, Size) then
    ComputerName := Copy(NameBuf, 1, Size)
  else
    ComputerName := 'UnknownPC';
  { user name }
  Size := MAX_PATH;
  if GetUserName(NameBuf, Size) then
    UserName := Copy(NameBuf, 1, Size)
  else
    UserName := 'UnknownUser';
  { CPU info }
  GetSystemInfo(SysInfo);
  CpuInfo := IntToStr(SysInfo.dwNumberOfProcessors) + '-' +
             IntToStr(SysInfo.dwProcessorType) + '-' +
             IntToStr(SysInfo.wProcessorRevision);
  { disk volume serial (C:) }
  SerialNumber := 0;
  MaxCompLen := MAX_PATH;
  FileSysFlags := 0;
  if GetVolumeInformation('C:\', VolumeLabel, MAX_PATH, @SerialNumber,
     MaxCompLen, FileSysFlags, FileSysName, MAX_PATH) then
    VolumeSerialStr := IntToHex(SerialNumber, 8)
  else
    VolumeSerialStr := '00000000';
  { combined MD5 hash (dynamic binding, not a real hardware id) }
  Raw := ComputerName + '|' + UserName + '|' + CpuInfo + '|' + VolumeSerialStr;
  Result := LowerCase(THashMD5.GetHashString(Raw));
end;

end.


