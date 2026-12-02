unit uRelayMain;

{ 擎天网关中转配置器 主窗体 v1.2
  - 主监听: TIdHTTPServer + TIdServerIOHandlerSSLOpenSSL (TLS 1.2+, HTTPS)
            证书写死同目录 cert.pem/key.pem/ca.pem
  - 备用监听: 可选第二 TIdHTTPServer 纯HTTP (双协议共存, 给老客户端兜底)
  - 转发: THTTPClient (WinHTTP, HTTPS原生支持, 无需OpenSSL DLL)
  - 仅转发 /api.php, 其余路径404, 防止被当开放代理
  - 原始POST体(UnparsedParams)逐字节透传, 不解不重组
  - 配置持久化 RelayGateway.ini, 启动时加载
  - v1.2 新增: 右下角托盘常驻(关闭X=收托盘不退出, 中转继续跑);
              托盘右键菜单 显示主窗口/启动/停止/退出;
              托盘图标 = MAINICON 资源(标题栏/任务栏/托盘统一) }

interface

uses
  Winapi.Windows, Winapi.Messages, Winapi.ShellAPI,
  System.SysUtils, System.Classes, System.IniFiles,
  System.SyncObjs, System.Net.HttpClient, System.Net.URLClient,
  Vcl.Graphics, Vcl.Controls, Vcl.Forms, Vcl.Dialogs, Vcl.StdCtrls,
  Vcl.ExtCtrls, Vcl.Menus,
  IdHTTPServer, IdContext, IdCustomHTTPServer, IdSSLOpenSSL;

const
  { 与 RelayGateway.rc 的 VERSIONINFO 同步维护 }
  RELAY_APP_VERSION_TEXT = '1.2';

  { 托盘图标的回调消息 }
  WM_TRAYICON = WM_USER + 102;

  { 托盘菜单命令码 (与 TMenuItem.Tag 对应) }
  MI_SHOW   = 1;
  MI_START  = 2;
  MI_STOP   = 3;
  MI_EXIT   = 4;

type
  TRelayMainForm = class(TForm)
    procedure FormDestroy(Sender: TObject);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
  private
    { 控件 }
    edUpstream: TEdit;
    edPort: TEdit;
    edBind: TEdit;
    lblStatus: TLabel;
    lblStats: TLabel;
    lblLast: TLabel;
    mmoLog: TMemo;
    btnStart: TButton;
    btnStop: TButton;
    btnTest: TButton;
    cbAlsoHttp: TCheckBox;
    edHttpPort: TEdit;
    lblHttpPort: TLabel;
    { 服务 }
    HttpServer: TIdHTTPServer;
    FHttpServer: TIdHTTPServer;  { 备用纯HTTP监听(双协议模式) }
    StatsTimer: TTimer;
    { 状态 }
    FTotal: Int64;
    FFail: Int64;
    FLock: TCriticalSection;
    FLastReq: string;
    FUpstream: string;   { 运行期锁定的上游地址 }
    { v1.2 托盘 }
    FAppIcon: TIcon;     { 从 MAINICON 资源加载的图标, 标题栏/任务栏/托盘共用 }
    FTrayMenu: TPopupMenu;
    FTrayIconAdded: Boolean;
    FQuitRequested: Boolean;
    procedure BuildControls;
    procedure BuildTrayMenu;
    procedure LoadSettings;
    procedure SaveSettings;
    procedure SetControls(Running: Boolean);
    procedure Log(const S: string);
    procedure BtnStartClick(Sender: TObject);
    procedure BtnStopClick(Sender: TObject);
    procedure BtnTestClick(Sender: TObject);
    procedure StatsTimerTimer(Sender: TObject);
    procedure ServerCommandGet(AContext: TIdContext;
      ARequestInfo: TIdHTTPRequestInfo; AResponseInfo: TIdHTTPResponseInfo);
    function BuildUpstreamURL(const Doc, Query: string): string;
    function SetupSSLIOHandler: Boolean;
    procedure CbAlsoHttpClick(Sender: TObject);
    { v1.2 托盘相关 }
    function IsServiceRunning: Boolean;
    procedure ShowTrayIcon;
    procedure RemoveTrayIcon;
    procedure UpdateTrayTip;
    procedure TrayMenuClick(Sender: TObject);
    procedure WMTrayIcon(var Msg: TMessage); message WM_TRAYICON;
  public
    { 本工程无DFM文件(控件全部纯代码创建), 必须用CreateNew跳过资源加载,
      否则默认构造会尝试加载TRelayMainForm资源导致EResNotFound }
    constructor Create(AOwner: TComponent); override;
  end;

var
  RelayMainForm: TRelayMainForm;

implementation

const
  INI_NAME = 'RelayGateway.ini';

{ Trim末尾斜杠 }
function TrimSlash(const S: string): string;
begin
  Result := Trim(S);
  while (Result <> '') and (Result[Length(Result)] = '/') do
    Delete(Result, Length(Result), 1);
end;

constructor TRelayMainForm.Create(AOwner: TComponent);
begin
  { CreateNew(1): 跳过DFM资源加载(工程无DFM), 1=默认Params占位 }
  inherited CreateNew(AOwner, 1);
  Caption := '擎天网关中转配置器 v' + RELAY_APP_VERSION_TEXT;
  Width := 560;
  Height := 510;
  Position := poScreenCenter;
  Constraints.MinWidth := 540;
  Constraints.MinHeight := 470;

  { 本工程无 DFM —— 事件必须在代码里显式绑定!
    纯代码工程(VCL 无 DFM 事件表)下, 只声明方法 VCL 不会自动挂接,
    导致 FormCloseQuery/FormDestroy 形同虚设(点X会直接退出、且不停监听)。
    这是原版就存在的隐患, v1.2 一并修掉。 }
  OnCloseQuery := FormCloseQuery;
  OnDestroy := FormDestroy;

  { 显式从 MAINICON 资源加载图标并赋给 Application.Icon —— 用资源名而非序号,
    防将来加壳/资源重排把序号打乱(与网关同款做法)。 }
  try
    FAppIcon := TIcon.Create;
    FAppIcon.LoadFromResourceName(HInstance, 'MAINICON');
    Self.Icon.Assign(FAppIcon);
    Application.Icon.Assign(FAppIcon);
  except
    { 资源缺失不致命, 只是图标空白 }
    if FAppIcon <> nil then FreeAndNil(FAppIcon);
  end;

  FLock := TCriticalSection.Create;
  FTotal := 0;
  FFail := 0;
  FUpstream := '';
  FQuitRequested := False;
  FTrayIconAdded := False;

  BuildControls;
  BuildTrayMenu;
  LoadSettings;

  HttpServer := TIdHTTPServer.Create(Self);
  HttpServer.OnCommandGet := ServerCommandGet;
  FHttpServer := nil;  { 备用HTTP监听, 按需创建 }

  { 创建后即常驻托盘: 即使最小化也保留入口 }
  ShowTrayIcon;
end;

procedure TRelayMainForm.FormDestroy(Sender: TObject);
begin
  RemoveTrayIcon;
  SaveSettings;
  if FHttpServer <> nil then
    FreeAndNil(FHttpServer);
  if FAppIcon <> nil then
    FreeAndNil(FAppIcon);
  FLock.Free;
end;

{ 关闭行为(v1.2): 点 X / Alt+F4 一律收进右下角托盘, 中转继续跑。
  只有托盘菜单"退出"才真退出(FQuitRequested=True)。 }
procedure TRelayMainForm.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
begin
  if not FQuitRequested then
  begin
    { 收托盘: 取消关闭, 隐藏窗口 }
    CanClose := False;
    Hide;
    ShowTrayIcon;
    UpdateTrayTip;
    Exit;
  end;
  { 真退出: 停掉所有监听 }
  CanClose := True;
  if FHttpServer <> nil then
  begin
    try FHttpServer.Active := False; except end;
  end;
  if HttpServer <> nil then
    HttpServer.Active := False;
end;

{ ================ v1.2 托盘 ================ }

function TRelayMainForm.IsServiceRunning: Boolean;
begin
  Result := (HttpServer <> nil) and HttpServer.Active;
end;

procedure TRelayMainForm.BuildTrayMenu;
var
  It: TMenuItem;

  function AddItem(const ACap: string; ATag: Integer): TMenuItem;
  begin
    Result := TMenuItem.Create(FTrayMenu);
    Result.Caption := ACap;
    Result.Tag := ATag;
    Result.OnClick := TrayMenuClick;
    FTrayMenu.Items.Add(Result);
  end;

begin
  FTrayMenu := TPopupMenu.Create(Self);
  AddItem('显示主窗口', MI_SHOW);
  { Tag=0 且标题为 '-' 即分隔线 }
  It := AddItem('-', 0);
  It.Caption := '-';
  AddItem('启动中转', MI_START);
  AddItem('停止中转', MI_STOP);
  It := AddItem('-', 0);
  It.Caption := '-';
  AddItem('退出', MI_EXIT);
end;

procedure TRelayMainForm.ShowTrayIcon;
var
  NID: TNotifyIconData;
  IcoHandle: HICON;
begin
  if FTrayIconAdded then Exit;
  if FAppIcon = nil then
  begin
    Log('[托盘] 图标资源 MAINICON 未加载, 跳过托盘注册');
    Exit;
  end;
  IcoHandle := FAppIcon.Handle;

  FillChar(NID, SizeOf(NID), 0);
  NID.cbSize := SizeOf(TNotifyIconData);
  NID.Wnd := Handle;
  NID.uID := 1;
  NID.uFlags := NIF_MESSAGE or NIF_ICON or NIF_TIP;
  NID.uCallbackMessage := WM_TRAYICON;
  NID.hIcon := IcoHandle;
  StrPLCopy(NID.szTip, '擎天网关中转 v' + RELAY_APP_VERSION_TEXT, SizeOf(NID.szTip) - 1);

  if Shell_NotifyIcon(NIM_ADD, @NID) then
  begin
    FTrayIconAdded := True;
    Log('[托盘] 已注册到右下角 (右键=菜单, 双击=显示窗口, 点X=收托盘)');
  end
  else
    Log('[托盘] 注册失败 (Shell_NotifyIcon 返回 False)');
end;

procedure TRelayMainForm.RemoveTrayIcon;
var
  NID: TNotifyIconData;
begin
  if not FTrayIconAdded then Exit;
  FillChar(NID, SizeOf(NID), 0);
  NID.cbSize := SizeOf(TNotifyIconData);
  NID.Wnd := Handle;
  NID.uID := 1;
  Shell_NotifyIcon(NIM_DELETE, @NID);
  FTrayIconAdded := False;
end;

procedure TRelayMainForm.UpdateTrayTip;
var
  NID: TNotifyIconData;
  Tip: string;
begin
  if not FTrayIconAdded then Exit;
  if IsServiceRunning then
    Tip := Format('擎天网关中转 v%s - 运行中 (转发%d/失败%d)', [RELAY_APP_VERSION_TEXT, FTotal, FFail])
  else
    Tip := Format('擎天网关中转 v%s - 已停止', [RELAY_APP_VERSION_TEXT]);

  FillChar(NID, SizeOf(NID), 0);
  NID.cbSize := SizeOf(TNotifyIconData);
  NID.Wnd := Handle;
  NID.uID := 1;
  NID.uFlags := NIF_TIP;
  StrPLCopy(NID.szTip, Tip, SizeOf(NID.szTip) - 1);
  Shell_NotifyIcon(NIM_MODIFY, @NID);
end;

procedure TRelayMainForm.TrayMenuClick(Sender: TObject);
begin
  if not (Sender is TMenuItem) then Exit;
  case TMenuItem(Sender).Tag of
    MI_SHOW:
      begin
        Show;
        if WindowState = wsMinimized then WindowState := wsNormal;
        SetForegroundWindow(Handle);
        Application.BringToFront;
      end;
    MI_START:
      if not IsServiceRunning then BtnStartClick(nil);
    MI_STOP:
      if IsServiceRunning then BtnStopClick(nil);
    MI_EXIT:
      begin
        FQuitRequested := True;   { 放行真关闭 }
        Close;
      end;
  end;
end;

{ 托盘图标鼠标消息: 双击=显示主窗口; 右键=弹出菜单 }
procedure TRelayMainForm.WMTrayIcon(var Msg: TMessage);
var
  P: TPoint;
begin
  case Msg.LParam of
    WM_LBUTTONDBLCLK:
      begin
        Show;
        if WindowState = wsMinimized then WindowState := wsNormal;
        SetForegroundWindow(Handle);
      end;
    WM_RBUTTONUP, WM_CONTEXTMENU:
      begin
        GetCursorPos(P);
        { SetForegroundWindow 是弹出菜单能正常消失的必要前置(MSDN 要求) }
        SetForegroundWindow(Handle);
        FTrayMenu.Popup(P.X, P.Y);
        PostMessage(Handle, WM_NULL, 0, 0);
      end;
  end;
end;

procedure TRelayMainForm.BuildControls;
var
  Lbl: TLabel;

  function AddLabel(const ACaption: string; ATop: Integer): TLabel;
  begin
    Result := TLabel.Create(Self);
    Result.Parent := Self;
    Result.Left := 16;
    Result.Top := ATop;
    Result.Caption := ACaption;
  end;

begin
  AddLabel('上游PHP网关地址 (海外服务器):', 14);
  edUpstream := TEdit.Create(Self);
  edUpstream.Parent := Self;
  edUpstream.Left := 16;
  edUpstream.Top := 32;
  edUpstream.Width := 512;
  edUpstream.Text := 'http://127.0.0.1';
  edUpstream.Hint := '形如 https://xxx.com, 不带末尾斜杠';

  AddLabel('监听端口:', 62);
  edPort := TEdit.Create(Self);
  edPort.Parent := Self;
  edPort.Left := 16;
  edPort.Top := 80;
  edPort.Width := 120;
  edPort.Text := '9000';

  AddLabel('监听地址 (0.0.0.0=对外, 127.0.0.1=仅本机):', 110);
  edBind := TEdit.Create(Self);
  edBind.Parent := Self;
  edBind.Left := 16;
  edBind.Top := 128;
  edBind.Width := 240;
  edBind.Text := '0.0.0.0';

  btnStart := TButton.Create(Self);
  btnStart.Parent := Self;
  btnStart.SetBounds(16, 162, 100, 30);
  btnStart.Caption := '启动中转';
  btnStart.OnClick := BtnStartClick;

  btnStop := TButton.Create(Self);
  btnStop.Parent := Self;
  btnStop.SetBounds(124, 162, 100, 30);
  btnStop.Caption := '停止';
  btnStop.OnClick := BtnStopClick;
  btnStop.Enabled := False;

  btnTest := TButton.Create(Self);
  btnTest.Parent := Self;
  btnTest.SetBounds(232, 162, 110, 30);
  btnTest.Caption := '测试连通性';
  btnTest.OnClick := BtnTestClick;

  cbAlsoHttp := TCheckBox.Create(Self);
  cbAlsoHttp.Parent := Self;
  cbAlsoHttp.SetBounds(16, 196, 180, 24);
  cbAlsoHttp.Caption := '同时启用 HTTP 监听';
  cbAlsoHttp.Checked := False;
  cbAlsoHttp.OnClick := CbAlsoHttpClick;

  lblHttpPort := TLabel.Create(Self);
  lblHttpPort.Parent := Self;
  lblHttpPort.SetBounds(210, 200, 60, 18);
  lblHttpPort.Caption := 'HTTP端口:';

  edHttpPort := TEdit.Create(Self);
  edHttpPort.Parent := Self;
  edHttpPort.SetBounds(272, 196, 80, 24);
  edHttpPort.Text := '9001';

  lblStatus := TLabel.Create(Self);
  lblStatus.Parent := Self;
  lblStatus.SetBounds(360, 168, 180, 20);
  lblStatus.Caption := '状态: 已停止';
  lblStatus.Font.Style := [fsBold];

  lblStats := TLabel.Create(Self);
  lblStats.Parent := Self;
  lblStats.SetBounds(16, 232, 512, 18);
  lblStats.Caption := '转发: 0 次 | 失败: 0 次';

  lblLast := TLabel.Create(Self);
  lblLast.Parent := Self;
  lblLast.SetBounds(16, 252, 512, 18);
  lblLast.Caption := '最近请求: (无)';
  lblLast.AutoSize := False;

  Lbl := TLabel.Create(Self);
  Lbl.Parent := Self;
  Lbl.SetBounds(16, 274, 512, 18);
  Lbl.Caption := '转发日志:';

  mmoLog := TMemo.Create(Self);
  mmoLog.Parent := Self;
  mmoLog.Left := 16;
  mmoLog.Top := 292;
  mmoLog.Width := 512;
  mmoLog.Height := 148;
  mmoLog.ReadOnly := True;
  mmoLog.ScrollBars := ssVertical;
  mmoLog.Anchors := [akLeft, akTop, akRight, akBottom];

  StatsTimer := TTimer.Create(Self);
  StatsTimer.Interval := 1000;
  StatsTimer.OnTimer := StatsTimerTimer;
  StatsTimer.Enabled := True;

  SetControls(False);
end;

procedure TRelayMainForm.LoadSettings;
var
  Ini: TIniFile;
  Path: string;
begin
  Path := ExtractFilePath(ParamStr(0)) + INI_NAME;
  if not FileExists(Path) then Exit;
  Ini := TIniFile.Create(Path);
  try
    edUpstream.Text := Ini.ReadString('Relay', 'Upstream', edUpstream.Text);
    edPort.Text := Ini.ReadString('Relay', 'Port', edPort.Text);
    edBind.Text := Ini.ReadString('Relay', 'Bind', edBind.Text);
    cbAlsoHttp.Checked := Ini.ReadBool('Relay', 'AlsoHttp', False);
    edHttpPort.Text := Ini.ReadString('Relay', 'HttpPort', edHttpPort.Text);
  finally
    Ini.Free;
  end;
end;

procedure TRelayMainForm.SaveSettings;
var
  Ini: TIniFile;
begin
  Ini := TIniFile.Create(ExtractFilePath(ParamStr(0)) + INI_NAME);
  try
    Ini.WriteString('Relay', 'Upstream', edUpstream.Text);
    Ini.WriteString('Relay', 'Port', edPort.Text);
    Ini.WriteString('Relay', 'Bind', edBind.Text);
    Ini.WriteBool('Relay', 'AlsoHttp', cbAlsoHttp.Checked);
    Ini.WriteString('Relay', 'HttpPort', edHttpPort.Text);
  finally
    Ini.Free;
  end;
end;

procedure TRelayMainForm.SetControls(Running: Boolean);
begin
  edUpstream.Enabled := not Running;
  edPort.Enabled := not Running;
  edBind.Enabled := not Running;
  cbAlsoHttp.Enabled := not Running;
  edHttpPort.Enabled := not Running and cbAlsoHttp.Checked;
  btnStart.Enabled := not Running;
  btnTest.Enabled := not Running;
  btnStop.Enabled := Running;
  if Running then
    lblStatus.Caption := '状态: 运行中'
  else
    lblStatus.Caption := '状态: 已停止';
  { v1.2: 托盘菜单项跟着服务状态启停 }
  if (FTrayMenu <> nil) and (FTrayMenu.Items.Count >= 5) then
  begin
    FTrayMenu.Items[2].Enabled := not Running;  { 启动中转 }
    FTrayMenu.Items[3].Enabled := Running;      { 停止中转 }
  end;
  UpdateTrayTip;
end;

procedure TRelayMainForm.CbAlsoHttpClick(Sender: TObject);
begin
  edHttpPort.Enabled := cbAlsoHttp.Checked;
end;

procedure TRelayMainForm.Log(const S: string);
var
  Line: string;
  FS: TFileStream;
  Buf: TBytes;
begin
  Line := FormatDateTime('hh:nn:ss  ', Now) + S + sLineBreak;

  { v1.2: 同时落盘 —— VPS/无桌面环境看不到 UI 日志, 排障靠 RelayGateway.log }
  try
    if FileExists(ExtractFilePath(ParamStr(0)) + 'RelayGateway.log') then
      FS := TFileStream.Create(ExtractFilePath(ParamStr(0)) + 'RelayGateway.log',
                               fmOpenWrite or fmShareDenyWrite)
    else
      FS := TFileStream.Create(ExtractFilePath(ParamStr(0)) + 'RelayGateway.log',
                               fmCreate or fmShareDenyWrite);
    try
      FS.Seek(0, soEnd);            { 追加到末尾 }
      Buf := TEncoding.UTF8.GetBytes(Line);
      FS.WriteBuffer(Buf[0], Length(Buf));
    finally
      FS.Free;
    end;
  except
    { 日志落盘失败不影响主流程 }
  end;

  TThread.Queue(nil,
    procedure
    begin
      if mmoLog = nil then Exit;
      mmoLog.Lines.Add(Line.TrimRight([#13, #10]));
      while mmoLog.Lines.Count > 500 do
        mmoLog.Lines.Delete(0);
    end);
end;

{ ================ 转发核心 ================ }

function TRelayMainForm.BuildUpstreamURL(const Doc, Query: string): string;
begin
  Result := FUpstream + Doc;
  if Query <> '' then
    Result := Result + '?' + Query;
end;

function TRelayMainForm.SetupSSLIOHandler: Boolean;
var
  ExeDir, CertPath, KeyPath, CAPath: string;
  SSL: TIdServerIOHandlerSSLOpenSSL;
begin
  Result := False;
  ExeDir := ExtractFilePath(ParamStr(0));
  CertPath := ExeDir + 'cert.pem';
  KeyPath  := ExeDir + 'key.pem';
  CAPath   := ExeDir + 'ca.pem';
  if not FileExists(CertPath) then
  begin
    Log('SSL启动失败: 缺少证书文件 cert.pem');
    Exit;
  end;
  if not FileExists(KeyPath) then
  begin
    Log('SSL启动失败: 缺少私钥文件 key.pem');
    Exit;
  end;
  SSL := TIdServerIOHandlerSSLOpenSSL.Create(HttpServer);
  try
    SSL.SSLOptions.Mode := sslmServer;
    SSL.SSLOptions.Method := sslvTLSv1_2;
    SSL.SSLOptions.CertFile := CertPath;
    SSL.SSLOptions.KeyFile  := KeyPath;
    if FileExists(CAPath) then
      SSL.SSLOptions.RootCertFile := CAPath;
    HttpServer.IOHandler := SSL;
    Result := True;
    Log('SSL已启用: TLS 1.2+ 证书=' + ExtractFileName(CertPath));
  except
    on E: Exception do
    begin
      SSL.Free;
      Log('SSL初始化异常: ' + E.Message);
    end;
  end;
end;

procedure TRelayMainForm.ServerCommandGet(AContext: TIdContext;
  ARequestInfo: TIdHTTPRequestInfo; AResponseInfo: TIdHTTPResponseInfo);
var
  URL: string;
  HC: THTTPClient;
  Resp: IHTTPResponse;
  SS: TStringStream;
begin
  TInterlocked.Increment(FTotal);

  { 仅转发 api.php: 防止被当开放代理滥用 }
  if not SameText(ARequestInfo.Document, '/api.php') then
  begin
    TInterlocked.Increment(FFail);
    AResponseInfo.ResponseNo := 404;
    AResponseInfo.ContentText := 'not found';
    Exit;
  end;

  URL := BuildUpstreamURL(ARequestInfo.Document, ARequestInfo.QueryParams);
  HC := THTTPClient.Create;
  try
    HC.ConnectionTimeout := 8000;
    HC.ResponseTimeout := 15000;
    HC.UserAgent := 'QishiRelay/1.0';
    try
      if SameText(ARequestInfo.Command, 'POST') then
      begin
        { UnparsedParams = 原始POST体(data=密文信封), 逐字节透传
          不经解析重组, 插件侧的URL编码/HMAC信封原样保持 }
        SS := TStringStream.Create(ARequestInfo.UnparsedParams, TEncoding.UTF8, False);
        try
          Resp := HC.Post(URL, SS, nil,
            [TNetHeader.Create('Content-Type', 'application/x-www-form-urlencoded')]);
        finally
          SS.Free;
        end;
      end
      else
        Resp := HC.Get(URL);

      AResponseInfo.ResponseNo := Resp.StatusCode;
      AResponseInfo.ContentType := 'text/plain';
      AResponseInfo.CharSet := 'utf-8';
      AResponseInfo.ContentText := Resp.ContentAsString(TEncoding.UTF8);

      FLock.Enter;
      try
        FLastReq := Format('%s api.php -> HTTP %d', [ARequestInfo.QueryParams, Resp.StatusCode]);
      finally
        FLock.Leave;
      end;
      Log('转发 ' + ARequestInfo.QueryParams + ' -> HTTP ' + IntToStr(Resp.StatusCode));
    except
      on E: Exception do
      begin
        TInterlocked.Increment(FFail);
        AResponseInfo.ResponseNo := 502;
        AResponseInfo.ContentText := 'upstream error: ' + E.Message;
        Log('转发失败 ' + ARequestInfo.QueryParams + ' - ' + E.Message);
      end;
    end;
  finally
    HC.Free;
  end;
end;

{ ================ 按钮 ================ }

procedure TRelayMainForm.BtnStartClick(Sender: TObject);
var
  Port, HttpPort: Integer;
  BindIP: string;
begin
  FUpstream := TrimSlash(edUpstream.Text);
  if (Pos('http://', LowerCase(FUpstream)) <> 1) and
     (Pos('https://', LowerCase(FUpstream)) <> 1) then
  begin
    ShowMessage('上游地址必须以 http:// 或 https:// 开头');
    Exit;
  end;
  Port := StrToIntDef(Trim(edPort.Text), 0);
  if (Port < 1) or (Port > 65535) then
  begin
    ShowMessage('HTTPS监听端口必须在 1-65535 之间');
    Exit;
  end;
  HttpPort := 0;
  if cbAlsoHttp.Checked then
  begin
    HttpPort := StrToIntDef(Trim(edHttpPort.Text), 0);
    if (HttpPort < 1) or (HttpPort > 65535) then
    begin
      ShowMessage('HTTP备用监听端口必须在 1-65535 之间');
      Exit;
    end;
    if HttpPort = Port then
    begin
      ShowMessage('HTTP备用端口不能与HTTPS端口相同');
      Exit;
    end;
  end;
  BindIP := Trim(edBind.Text);
  if BindIP = '' then BindIP := '0.0.0.0';

  SaveSettings;

  { 主HTTPS监听: 挂SSL IOHandler }
  if not SetupSSLIOHandler then
  begin
    ShowMessage('SSL初始化失败, 请检查 cert.pem/key.pem 是否存在且有效');
    Exit;
  end;

  try
    HttpServer.Bindings.Clear;
    with HttpServer.Bindings.Add do
      IP := BindIP;
    { with块内Port字段会遮蔽同名局部变量, 置端口须在块外 }
    HttpServer.Bindings[0].Port := Port;
    HttpServer.Active := True;
  except
    on E: Exception do
    begin
      ShowMessage('HTTPS启动失败: ' + E.Message + #10#13 +
        '常见原因: 端口被占用 / 防火墙未放行 / 证书无效 / 监听地址无效');
      Exit;
    end;
  end;

  { 备用HTTP监听: 按需创建 }
  if cbAlsoHttp.Checked then
  begin
    FHttpServer := TIdHTTPServer.Create(Self);
    FHttpServer.OnCommandGet := ServerCommandGet;
    try
      FHttpServer.Bindings.Clear;
      with FHttpServer.Bindings.Add do
        IP := BindIP;
      FHttpServer.Bindings[0].Port := HttpPort;
      FHttpServer.Active := True;
      Log(Format('备用HTTP监听已启动 %s:%d', [BindIP, HttpPort]));
    except
      on E: Exception do
      begin
        FreeAndNil(FHttpServer);
        Log('备用HTTP监听启动失败: ' + E.Message);
        { 备用启动失败不阻塞主HTTPS服务 }
      end;
    end;
  end;

  SetControls(True);
  FTotal := 0;
  FFail := 0;
  Log(Format('HTTPS中转已启动 %s:%d -> %s', [BindIP, Port, FUpstream]));
  Log('提示: 请在云服务器安全组/防火墙放行 TCP ' + IntToStr(Port));
  if cbAlsoHttp.Checked and (FHttpServer <> nil) then
    Log('提示: 备用HTTP端口 ' + IntToStr(HttpPort) + ' 也需放行');
end;

procedure TRelayMainForm.BtnStopClick(Sender: TObject);
begin
  if FHttpServer <> nil then
  begin
    try FHttpServer.Active := False; except end;
    FreeAndNil(FHttpServer);
  end;
  HttpServer.Active := False;
  { 释放SSL IOHandler, 下次启动重新挂 }
  if HttpServer.IOHandler <> nil then
  begin
    HttpServer.IOHandler.Free;
    HttpServer.IOHandler := nil;
  end;
  SetControls(False);
  Log('中转已停止');
end;

procedure TRelayMainForm.BtnTestClick(Sender: TObject);
var
  Up: string;
  HC: THTTPClient;
  Resp: IHTTPResponse;
begin
  Up := TrimSlash(edUpstream.Text);
  if Up = '' then
  begin
    ShowMessage('请先填写上游地址');
    Exit;
  end;
  HC := THTTPClient.Create;
  try
    HC.ConnectionTimeout := 5000;
    HC.ResponseTimeout := 8000;
    try
      Resp := HC.Get(Up + '/api.php?action=relay_test');
      Log(Format('连通性测试: HTTP %d, 响应 %s',
        [Resp.StatusCode, Copy(Resp.ContentAsString(TEncoding.UTF8), 1, 80)]));
      if (Resp.StatusCode >= 200) and (Resp.StatusCode < 500) then
        ShowMessage(Format('连通正常 (HTTP %d)'#13#10#13#10'响应: %s',
          [Resp.StatusCode, Copy(Resp.ContentAsString(TEncoding.UTF8), 1, 200)]))
      else
        ShowMessage(Format('网关可达但返回异常 (HTTP %d)', [Resp.StatusCode]));
    except
      on E: Exception do
        ShowMessage('连接失败: ' + E.Message + #13#10#13#10 +
          '检查: 上游地址拼写 / 本机出网 / 上游服务器状态');
    end;
  finally
    HC.Free;
  end;
end;

procedure TRelayMainForm.StatsTimerTimer(Sender: TObject);
var
  Last: string;
begin
  lblStats.Caption := Format('转发: %d 次 | 失败: %d 次', [FTotal, FFail]);
  FLock.Enter;
  try
    Last := FLastReq;
  finally
    FLock.Leave;
  end;
  if Last <> '' then
    lblLast.Caption := '最近请求: ' + Last;
  { v1.2: 托盘提示同步转发计数, 鼠标悬停即可看运行态 }
  UpdateTrayTip;
end;

end.