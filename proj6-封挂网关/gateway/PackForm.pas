unit PackForm;

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Classes,
  System.Hash, System.IOUtils, System.Net.HttpClient, System.RegularExpressions,
  Vcl.Controls, Vcl.Forms, Vcl.Dialogs, Vcl.StdCtrls, Vcl.ComCtrls,
  Vcl.ExtCtrls, Vcl.Graphics, Vcl.FileCtrl, uPluginGenerator, uConfig, uApiClient,
  uTheme;

type
  { 模板更新成功后通知主界面(状态栏)刷新: Sender=PackForm, ARemoteMD5=本次下载并校验通过的远程模板MD5 }
  TTemplateUpdatedEvent = procedure(Sender: TObject; const ARemoteMD5: string) of object;

  TPackForm = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure FormShow(Sender: TObject);
  private
    edtOutput: TEdit;
    btnBrowseOutput: TButton;
    btnStart: TButton;
    btnClose: TButton;
    btnCheckVer: TButton;
    edtServerIP: TEdit;
    chkDisableVM: TCheckBox;
    lblVersion: TLabel;
    progBar: TProgressBar;
    FDownloading: Boolean;
    memoLog: TMemo;
    { fields for cross-thread UI marshalling }
    { v2.0.7: FLogMsg/FVerMsg/FVerColor/FProgVal 已删 - 共享字段+Queue 模式存在
      字符串引用计数竞态(Invalid pointer operation 根因), 改闭包捕获副本 }
    FOutDLL: string;
    FGenErrMsg: string;
  public
    FOnTemplateUpdated: TTemplateUpdatedEvent;
    function CalcFileMD5(const FilePath: string): string;
    function CheckAndUpdatePlugin: Boolean;
    procedure SetVersionLabel(const Msg: string; Color: TColor);
    procedure SetProgress(Value: Integer);
    procedure BuildUI;
    procedure btnBrowseOutputClick(Sender: TObject);
    procedure btnCheckVerClick(Sender: TObject);
    procedure btnStartClick(Sender: TObject);
    procedure btnCloseClick(Sender: TObject);
    function GetPublicIP: string;
    procedure Log(const Msg: string);
    { main-thread callbacks queued from worker thread }
    { v2.0.7: DoLogUI/DoVersionUI/DoProgressUI 已由闭包取代 }
    procedure DoCheckDoneUI;
    procedure DoPackFailUI;
    procedure DoPackDoneUI;
    procedure DoPackGenFailUI;
    procedure EnablePackButtons;
  public
    constructor Create(AOwner: TComponent); override;
  end;

var
  frmPack: TPackForm;

implementation

{ QueryLocalTemplateVersion 已上提到 uConfig.pas 共享(网关主界面状态栏与打包窗口统一调用) }

constructor TPackForm.Create(AOwner: TComponent);
begin
  inherited CreateNew(AOwner);
  Caption := '打包插件';
  Width := 580;
  Height := 500;
  Position := poScreenCenter;
  BorderStyle := bsDialog;
  { 皮肤模式: 窗体不设 Color, 交给皮肤绘制 }
  Font.Name := FONT_UI;
  DoubleBuffered := True;
  BuildUI;
  OnShow := FormShow;  { make sure OnShow is wired, FormCreate may not fire in CreateNew mode }
  edtServerIP.Text := '127.0.0.1';  { default local IP, user can change or auto-detect }
  { version label waits for manual "Check Ver" click, not in constructor }
end;

procedure TPackForm.FormCreate(Sender: TObject);
begin
  OnShow := FormShow;
end;

procedure TPackForm.FormShow(Sender: TObject);
begin
  { detect public IP on show, non-blocking enough for this dialog }
  edtServerIP.Text := GetPublicIP;
end;

procedure TPackForm.BuildUI;
var
  lbl: TLabel;
  pnlHeader: TPanel;
  lv: string;
begin
  { 顶部标题栏 }
  pnlHeader := TPanel.Create(Self);
  pnlHeader.Parent := Self;
  pnlHeader.Align := alTop;
  pnlHeader.Height := 44;
  ApplyPanelStyle(pnlHeader, CLR_BG_PANEL);

  { 顶部强调色装饰线 }
  with TShape.Create(Self) do
  begin
    Parent := pnlHeader;
    Align := alBottom;
    Height := 2;
    Brush.Color := CLR_ACCENT;
    Brush.Style := bsSolid;
    Pen.Style := psClear;
  end;

  with TLabel.Create(Self) do
  begin
    Parent := pnlHeader;
    SetBounds(16, 12, 300, 22);
    Caption := '插件打包工具';
    Font.Name := FONT_UI;
    Font.Size := FONT_SIZE_LG;
    Font.Style := [fsBold];
    Font.Color := CLR_TEXT_ACCENT;
    ParentFont := False;
    Transparent := True;
  end;

  { 插件模板版本 }
  lbl := TLabel.Create(Self);
  lbl.Parent := Self;
  lbl.SetBounds(20, 60, 200, 20);
  lbl.Caption := '插件模板版本:';
  ApplyLabelSecond(lbl, FONT_SIZE_MD);

  lblVersion := TLabel.Create(Self);
  lblVersion.Parent := Self;
  { v2.2.3: AutoSize 被 ApplyLabelSecond 关闭, 宽度固定。检查按钮维持原位 360,
    标签维持 320 —— 文案已全部砍到高 DPI(200%) 也不截断的长度, 详情一律看日志区 }
  lblVersion.SetBounds(20, 84, 320, 20);
  { 打开界面即显示本地模板版本(读 dll VERSIONINFO), 检查更新后才知与远程是否一致 }
  lv := QueryLocalTemplateVersion(ExtractFilePath(ParamStr(0)) + 'AntiCheatPlug_template.dll');
  if lv <> '' then
    lblVersion.Caption := Format('v%s (等待检查)', [lv])
  else
    lblVersion.Caption := '等待检查...';
  ApplyLabelSecond(lblVersion, FONT_SIZE_MD);
  lblVersion.Font.Color := CLR_TEXT_MUTED;

  btnCheckVer := TButton.Create(Self);
  btnCheckVer.Parent := Self;
  btnCheckVer.SetBounds(360, 80, 110, 30);
  btnCheckVer.Caption := '检查更新';
  ApplyButtonSmall(btnCheckVer, CLR_BTN_PRIMARY);
  btnCheckVer.OnClick := btnCheckVerClick;

  { 输出目录 }
  lbl := TLabel.Create(Self);
  lbl.Parent := Self;
  lbl.SetBounds(20, 122, 200, 20);
  lbl.Caption := '输出目录:';
  ApplyLabelSecond(lbl, FONT_SIZE_MD);

  edtOutput := TEdit.Create(Self);
  edtOutput.Parent := Self;
  edtOutput.SetBounds(20, 146, 420, 28);
  edtOutput.Text := ExtractFilePath(ParamStr(0));
  ApplyEditStyle(edtOutput);

  btnBrowseOutput := TButton.Create(Self);
  btnBrowseOutput.Parent := Self;
  btnBrowseOutput.SetBounds(448, 144, 90, 30);
  btnBrowseOutput.Caption := '浏览...';
  ApplyButtonGray(btnBrowseOutput);
  btnBrowseOutput.OnClick := btnBrowseOutputClick;

  { 服务器公网IP }
  lbl := TLabel.Create(Self);
  lbl.Parent := Self;
  lbl.SetBounds(20, 186, 300, 20);
  lbl.Caption := '服务器公网IP (插件能访问的地址):';
  ApplyLabelSecond(lbl, FONT_SIZE_MD);

  edtServerIP := TEdit.Create(Self);
  edtServerIP.Parent := Self;
  edtServerIP.SetBounds(20, 210, 170, 28);
  edtServerIP.Text := '127.0.0.1';
  ApplyEditStyle(edtServerIP);
  chkDisableVM := TCheckBox.Create(Self);
  chkDisableVM.Parent := Self;
  chkDisableVM.SetBounds(200, 210, 360, 22);
  chkDisableVM.Caption := '禁止虚拟机运行（检测到虚拟机环境时禁止登录）';
  chkDisableVM.Font.Color := CLR_TEXT_PRIMARY;

  { 操作按钮 + 进度条 }
  btnStart := TButton.Create(Self);
  btnStart.Parent := Self;
  btnStart.SetBounds(20, 256, 110, 34);
  btnStart.Caption := '生成插件';
  ApplyButtonSmall(btnStart, CLR_BTN_SUCCESS);
  btnStart.OnClick := btnStartClick;

  progBar := TProgressBar.Create(Self);
  progBar.Parent := Self;
  progBar.SetBounds(140, 258, 300, 30);

  btnClose := TButton.Create(Self);
  btnClose.Parent := Self;
  btnClose.SetBounds(450, 256, 90, 34);
  btnClose.Caption := '关闭';
  ApplyButtonGray(btnClose);
  btnClose.OnClick := btnCloseClick;

  { 生成日志 }
  lbl := TLabel.Create(Self);
  lbl.Parent := Self;
  lbl.SetBounds(20, 304, 200, 20);
  lbl.Caption := '生成日志:';
  ApplyLabelSecond(lbl, FONT_SIZE_MD);

  memoLog := TMemo.Create(Self);
  memoLog.Parent := Self;
  memoLog.SetBounds(20, 328, 520, 130);
  memoLog.ScrollBars := ssVertical;
  memoLog.ReadOnly := True;
  ApplyMemoStyle(memoLog);
  memoLog.Lines.Add('等待操作...');
end;

procedure TPackForm.btnBrowseOutputClick(Sender: TObject);
var
  Dir: string;
begin
  Dir := edtOutput.Text;
  if SelectDirectory('Select output directory', '', Dir) then
    edtOutput.Text := Dir;
end;

procedure TPackForm.btnCheckVerClick(Sender: TObject);
begin
  btnCheckVer.Enabled := False;
  btnStart.Enabled := False;
  SetProgress(5);
  Log('[版本] 正在检查插件模板版本...');
  TThread.CreateAnonymousThread(
    procedure
    begin
      try
        if CheckAndUpdatePlugin then
        begin
          SetProgress(100);
          Log('[版本] 版本检查完成, 可以打包');
        end
        else
        begin
          SetProgress(0);
          Log('[版本] 版本检查失败');
        end;
      finally
        TThread.Queue(nil, DoCheckDoneUI);
      end;
    end).Start;
end;

function TPackForm.CalcFileMD5(const FilePath: string): string;
var
  fs: TFileStream;
  hash: THashMD5;
  buf: TBytes;
begin
  Result := '';
  if not FileExists(FilePath) then Exit;
  try
    fs := TFileStream.Create(FilePath, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(buf, fs.Size);
      if fs.Size > 0 then
        fs.ReadBuffer(buf[0], fs.Size);
    finally
      fs.Free;
    end;
    hash := THashMD5.Create;
    hash.Update(buf);
    Result := LowerCase(hash.HashAsString);
  except
  end;
end;

function TPackForm.CheckAndUpdatePlugin: Boolean;
var
  TemplatePath: string;
  LocalMD5: string;
  LocalVer: string;
  Api: TApiClient;
  Ver: TLoaderVersion;
  TempPath: string;
begin
  Result := True;
  TemplatePath := ExtractFilePath(ParamStr(0)) + 'AntiCheatPlug_template.dll';
  { 先读本地模板版本(VERSIONINFO), 查询中/各结果分支都展示 }
  LocalVer := QueryLocalTemplateVersion(TemplatePath);
  { 1. query remote version }
  if LocalVer <> '' then
    SetVersionLabel(Format('v%s 查询中...', [LocalVer]), CLR_TEXT_MUTED)
  else
    SetVersionLabel('正在查询远程版本...', CLR_TEXT_MUTED);
  Log('[版本] 正在查询 PHP 网关版本...');
  Api := TApiClient.Create(Config.GatewayURL, Config.GatewayRelayURL, Config.GatewayRelay2URL);
  { v2.x: loader_version 在PHP侧要求 auth块+CDK 双重校验, 裸实例请求必被拒
    (code=1/2), 表现为误报"PHP未配置版本, 使用本地模板"→后台热更永远拉不到。
    与MainForm同款补上凭据(受信公钥链由MainForm启动时LoadTrustedKeysFromConfig
    已注册到uCrypto全局, 此处无需重复) }
  Api.SetCredentials(Config.CDK, Config.MachineCode);
  Api.CustomerKey := Config.CustomerKey;
  try
    Ver := Api.CheckLoaderVersion;
  finally
    Api.Free;
  end;
  { 2. PHP has no version configured, use local template }
  if not Ver.Found then
  begin
    if Ver.ReleaseNote <> '' then
      Log('[版本] ' + Ver.ReleaseNote);  { v2.x: 失败原因可见, 不再静默降级 }
    if FileExists(TemplatePath) then
    begin
      if LocalVer <> '' then
        SetVersionLabel(Format('v%s 远程未配置', [LocalVer]), CLR_TEXT_SUCCESS)
      else
        SetVersionLabel('远程未配置, 用本地模板', CLR_TEXT_SUCCESS);
      Log('[版本] 远程未配置版本, 使用本地模板');
    end
    else
    begin
      SetVersionLabel('模板不存在, 需要模板DLL', CLR_TEXT_DANGER);
      Log('[版本] 错误: 找不到模板 DLL');
      Result := False;
    end;
    Exit;
  end;
  { 3. PHP has a version, compare MD5 }
  Log(Format('[版本] 远程版本: v%s MD5:%s', [Ver.Version, Copy(Ver.MD5, 1, 16) + '...']));
  if not FileExists(TemplatePath) then
  begin
    Log('[版本] 本地模板不存在, 开始下载...');
  end
  else
  begin
    LocalMD5 := CalcFileMD5(TemplatePath);
    Log(Format('[版本] 本地模板 MD5:%s', [Copy(LocalMD5, 1, 16) + '...']));
    if (LocalMD5 <> '') and (LocalMD5 = Ver.MD5) then
    begin
      SetVersionLabel(Format('已是最新 v%s', [Ver.Version]), CLR_TEXT_SUCCESS);
      Log('[版本] 本地模板已是最新, 无需更新');
      { 版本串与MD5不同步(改了dll忘改VERSIONINFO)时给出提示 }
      if (LocalVer <> '') and (Ver.Version <> '') and (LocalVer <> Ver.Version) then
        Log(Format('[版本] 注意: 本地版本号 v%s 与远程 v%s 不一致但 MD5 相同 (改了 DLL 没升版本号?)', [LocalVer, Ver.Version]));
      if Ver.ReleaseNote <> '' then
        Log('[公告] ' + Ver.ReleaseNote);
      Exit;
    end;
    { v2.2.3: 版本号守卫 —— 纯 MD5 比较的盲区: 本地模板刚升版(如 2.2.2)而后台
      "在线更新管理"还挂着旧记录(如 2.2.1)时, MD5 必不等, 旧逻辑直接判"有新版"
      并下载, 把本地新模板覆盖降级成旧模板。本地版本更新时跳过下载并提醒先发布。
      (MD5 不同但版本号相同仍视为远端重发热更, 保持下载) }
    if (LocalVer <> '') and (CompareVersionText(LocalVer, Ver.Version) > 0) then
    begin
      SetVersionLabel(Format('v%s 已比远程新', [LocalVer]), CLR_TEXT_SUCCESS);
      Log(Format('[版本] 本地 v%s 比远程 v%s 新, 跳过下载 (请先在后台-在线更新管理发布 v%s)', [LocalVer, Ver.Version, LocalVer]));
      Exit;
    end;
    Log('[版本] 发现新版本, 开始下载...');
  end;
  { 4. download (runs in background thread, keeps UI alive) }
  SetVersionLabel('正在下载新版本...', CLR_TEXT_ACCENT);
  SetProgress(10);
  Log('[版本] 正在下载插件模板...');
  TempPath := TemplatePath + '.new';
  FDownloading := True;
  { progress thread: animate 10%-48% during download }
  TThread.CreateAnonymousThread(
    procedure
    var
      P: Integer;
    begin
      P := 10;
      while FDownloading do
      begin
        SetProgress(P);
        Inc(P);
        if P > 48 then P := 10;
        Sleep(80);
      end;
    end).Start;
  Api := TApiClient.Create(Config.GatewayURL, Config.GatewayRelayURL, Config.GatewayRelay2URL);
  try
    if Api.DownloadFile(Ver.FileURL, TempPath) then
    begin
      FDownloading := False;
      Sleep(120);
      SetProgress(50);
      if CalcFileMD5(TempPath) = Ver.MD5 then
      begin
        if FileExists(TemplatePath) then
        begin
          if FileExists(TemplatePath + '.bak') then
            DeleteFile(TemplatePath + '.bak');
          RenameFile(TemplatePath, TemplatePath + '.bak');
        end;
        RenameFile(TempPath, TemplatePath);
        SetVersionLabel(Format('已更新到 v%s', [Ver.Version]), CLR_TEXT_SUCCESS);
        Log(Format('[版本] 模板已更新到 v%s', [Ver.Version]));
        { 通知主界面: 模板已落到磁盘, 立即重读版本号并比对MD5, 清掉状态栏"(有更新)" }
        if Assigned(FOnTemplateUpdated) then
          TThread.Queue(nil, procedure begin FOnTemplateUpdated(Self, Ver.MD5); end);
        if Ver.ReleaseNote <> '' then
          Log('[公告] ' + Ver.ReleaseNote);
      end
      else
      begin
        DeleteFile(TempPath);
        if LocalVer <> '' then
          SetVersionLabel(Format('v%s 校验失败', [LocalVer]), CLR_TEXT_DANGER)
        else
          SetVersionLabel('下载校验失败', CLR_TEXT_DANGER);
        Log('[版本] 下载文件 MD5 校验失败, 保留本地模板');
        Result := FileExists(TemplatePath);
      end;
    end
    else
    begin
      FDownloading := False;
      DeleteFile(TempPath);
      if LocalVer <> '' then
        SetVersionLabel(Format('v%s 下载失败', [LocalVer]), CLR_TEXT_DANGER)
      else
        SetVersionLabel('下载失败, 用本地模板', CLR_TEXT_DANGER);
      Log('[版本] 下载失败, 使用本地模板');
      Result := FileExists(TemplatePath);
    end;
  finally
    Api.Free;
    FDownloading := False;
  end;
end;

procedure TPackForm.Log(const Msg: string);
var
  M: string;
begin
  { v2.0.7: 闭包捕获局部副本(替代共享FLogMsg字段)。旧"共享字段+Queue"模式存在
    引用计数竞态: 子线程 FLogMsg := Msg 会DECREF旧串, 若UI线程正在DoLogUI里
    Add(FLogMsg)尚未INCREF, 旧串归零释放 -> UI线程INCREF野指针 ->
    Invalid pointer operation(打包成功后弹窗的根因)。
    闭包在创建时INCREF自己的副本且随Queue入队, 每条日志独立实例,
    竞态与旧模式共用字段导致的丢行/错乱一并消除。 }
  M := Msg;
  if GetCurrentThreadId = MainThreadID then
  begin
    memoLog.Lines.Add(M);
    memoLog.Perform(EM_SCROLLCARET, 0, 0);
  end
  else
    TThread.Queue(nil,
      procedure
      begin
        memoLog.Lines.Add(M);
        memoLog.Perform(EM_SCROLLCARET, 0, 0);
      end);
end;

procedure TPackForm.SetVersionLabel(const Msg: string; Color: TColor);
var
  M: string;
  C: TColor;
begin
  { v2.0.7: 同Log, 闭包捕获副本替代FVerMsg/FVerColor共享字段(引用计数竞态) }
  M := Msg;
  C := Color;
  if GetCurrentThreadId = MainThreadID then
  begin
    lblVersion.Caption := M;
    lblVersion.Font.Color := C;
  end
  else
    TThread.Queue(nil,
      procedure
      begin
        lblVersion.Caption := M;
        lblVersion.Font.Color := C;
      end);
end;

procedure TPackForm.SetProgress(Value: Integer);
var
  V: Integer;
begin
  { v2.0.7: 统一闭包模式(整型赋值虽原子, 一并统一防复制旧错误模式) }
  V := Value;
  if GetCurrentThreadId = MainThreadID then
    progBar.Position := V
  else
    TThread.Queue(nil,
      procedure
      begin
        progBar.Position := V;
      end);
end;

procedure TPackForm.EnablePackButtons;
begin
  btnStart.Enabled := True;
  btnCheckVer.Enabled := True;
end;

procedure TPackForm.DoCheckDoneUI;
begin
  EnablePackButtons;
end;

procedure TPackForm.btnStartClick(Sender: TObject);
var
  TemplateDLL, OutputDLL, ServerIP: string;
  ServerPort: Integer;
  DisableVM: Boolean;
begin
  { UI thread: gather inputs }
  TemplateDLL := ExtractFilePath(ParamStr(0)) + 'AntiCheatPlug_template.dll';
  ServerIP := Trim(edtServerIP.Text);
  if ServerIP = '' then
  begin
    ShowMessage('请输入服务器IP');
    Exit;
  end;
  ServerPort := Config.ListenPort;
  DisableVM := chkDisableVM.Checked;
  { v1.5: 客户端通道密钥已改为从auth_token派生(A2信封), 不再打包静态
    EncryptKey(旧TRANSFER_KEY已泄露作废) }
  OutputDLL := IncludeTrailingPathDelimiter(edtOutput.Text) + 'qtfwg.dll';
  { disable buttons, clear log }
  btnStart.Enabled := False;
  btnCheckVer.Enabled := False;
  memoLog.Clear;
  SetProgress(0);
  Log('正在生成插件...');
  { background thread: version check + pack }
  TThread.CreateAnonymousThread(
    procedure
    var
      Success: Boolean;
      GenOK: Boolean;
      GenErr: string;
    begin
      try
        { 1. version check }
        Log('[1/3] 检查插件模板版本...');
        SetProgress(10);
        Success := CheckAndUpdatePlugin;
        if not Success then
        begin
          Log('[错误] 模板更新失败');
          FGenErrMsg := '模板更新失败, 无法生成插件';
          TThread.Queue(nil, DoPackFailUI);
          Exit;
        end;
        { template file must exist }
        if not FileExists(TemplateDLL) then
        begin
          Log('[错误] 找不到模板 DLL: ' + TemplateDLL);
          FGenErrMsg := '模板DLL不存在:'#13#10 + TemplateDLL + #13#10#13#10 +
            '请将可用的插件模板命名为 AntiCheatPlug_template.dll 放到程序目录';
          TThread.Queue(nil, DoPackFailUI);
          Exit;
        end;
        { 2. pack plugin (v2.2 P0-1: 写入客户端部署令牌, 非网关 M2 令牌) }
        Log('[2/3] 写入配置资源 (IP=' + ServerIP + ', 端口=' + IntToStr(ServerPort) + ')...');
        SetProgress(50);
        if Config.ClientToken = '' then
        begin
          Log('错误: 客户端令牌未生成(网关未激活?), 无法打包');
          TThread.Queue(nil, DoPackFailUI);
          Exit;
        end;
        GenOK := GeneratePluginDLL(TemplateDLL, OutputDLL, ServerIP, ServerPort, '', Config.ClientToken, DisableVM, GenErr);
        { 3. result }
        if GenOK then
        begin
          SetProgress(100);
          Log('[3/3] 打包成功!');
          Log('输出文件: ' + OutputDLL);
          Log('');
          Log('使用方法: 将 qtfwg.dll 放到  \登录器\补丁文件夹\Plugin内');
          Log('客户端启动时会自动加载插件');
          FOutDLL := OutputDLL;
          TThread.Queue(nil, DoPackDoneUI);
        end
        else
        begin
          Log('[错误] 打包失败: ' + GenErr);
          FGenErrMsg := GenErr;
          TThread.Queue(nil, DoPackGenFailUI);
        end;
      except
        on E: Exception do
        begin
          Log('[异常] ' + E.Message);
          FGenErrMsg := E.Message;
          TThread.Queue(nil, DoPackGenFailUI);
        end;
      end;
    end).Start;
end;

procedure TPackForm.DoPackFailUI;
begin
  ShowMessage(FGenErrMsg);
  EnablePackButtons;
end;

procedure TPackForm.DoPackDoneUI;
begin
  ShowMessage('插件生成成功!'#13#10'输出: ' + FOutDLL);
  EnablePackButtons;
end;

procedure TPackForm.DoPackGenFailUI;
begin
  ShowMessage('生成失败:'#13#10 + FGenErrMsg);
  EnablePackButtons;
end;

procedure TPackForm.btnCloseClick(Sender: TObject);
begin
  Close;
end;

function TPackForm.GetPublicIP: string;
var
  HttpClient: THTTPClient;
  Response: IHTTPResponse;
  S: string;
  M: TMatch;
begin
  Result := '127.0.0.1';
  HttpClient := THTTPClient.Create;
  try
    HttpClient.ConnectionTimeout := 2000;
    HttpClient.ResponseTimeout := 2000;
    { server 1: 3322.org, mainland China, fast }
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
    { server 3: ipify.org }
    try
      Response := HttpClient.Get('https://api.ipify.org');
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
  finally
    HttpClient.Free;
  end;
end;

end.
