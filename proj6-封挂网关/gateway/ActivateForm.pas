unit ActivateForm;

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Variants,
  System.Classes, System.UITypes, Vcl.Graphics, Vcl.Controls, Vcl.Forms, Vcl.Dialogs,
  Vcl.StdCtrls, Vcl.ExtCtrls, uConfig, uTheme;

type
  TActivateForm = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure btnActivateClick(Sender: TObject);
    procedure btnCloseClick(Sender: TObject);
  private
    { controls }
    pnlHeader: TPanel;
    lblTitle: TLabel;
    pnlStatus: TPanel;
    lblStatus: TLabel;
    lblStatusValue: TLabel;
    lblCDK: TLabel;
    lblCDKValue: TLabel;
    lblIP: TLabel;
    lblIPValue: TLabel;
    lblExpire: TLabel;
    lblExpireValue: TLabel;
    lblMachine: TLabel;
    lblMachineValue: TLabel;
    lblSigVer: TLabel;
    lblSigVerValue: TLabel;
    lblToken: TLabel;
    lblTokenValue: TLabel;
    lblClientToken: TLabel;
    lblClientTokenValue: TLabel;
    pnlInput: TPanel;
    lblInputHint: TLabel;
    edtCDK: TEdit;
    pnlButtons: TPanel;
    btnActivate: TButton;
    btnRotateToken: TButton;
    btnClose: TButton;
    { methods }
    procedure UpdateStatusDisplay;
    procedure btnRotateTokenClick(Sender: TObject);
    function GetPublicIP: string;
  public
    { Public declarations }
  end;

var
  frmActivate: TActivateForm;

implementation

{$R *.dfm}

uses
  Winapi.WinInet, uApiClient, MainForm;

{ TActivateForm }

procedure TActivateForm.FormCreate(Sender: TObject);
var
  i: Integer;
  lbls: array[0..7] of TLabel;
  vals: array[0..7] of TLabel;
begin
  { form settings }
  Caption := '激活管理';
  Width := 500;
  { 56(标题)+282(状态8行)+80(输入)+56(按钮)=474, 客户区需 >=474+余量,
    480 时按钮条压住第8行 -> 加高到 530 }
  Height := 530;
  Position := poScreenCenter;
  BorderStyle := bsDialog;
  { 皮肤模式: 窗体不设 Color, 交给皮肤绘制 }
  Font.Name := FONT_UI;
  DoubleBuffered := True;

  { header }
  pnlHeader := TPanel.Create(Self);
  pnlHeader.Parent := Self;
  pnlHeader.Align := alTop;
  pnlHeader.Height := 56;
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

  lblTitle := TLabel.Create(Self);
  lblTitle.Parent := pnlHeader;
  lblTitle.SetBounds(20, 16, 360, 26);
  ApplyLabelTitle(lblTitle, FONT_SIZE_XL, CLR_TEXT_ACCENT);
  lblTitle.Caption := '擎天反外挂 - 激活管理';

  { status display area }
  pnlStatus := TPanel.Create(Self);
  pnlStatus.Parent := Self;
  pnlStatus.Align := alTop;
  pnlStatus.Height := 282;
  ApplyPanelStyle(pnlStatus, CLR_BG_DARK);

  { 状态信息行 - 使用数组统一创建 }
  lbls[0] := TLabel.Create(Self); lbls[0].Caption := '激活状态:';
  lbls[1] := TLabel.Create(Self); lbls[1].Caption := 'CDK:';
  lbls[2] := TLabel.Create(Self); lbls[2].Caption := '绑定IP:';
  lbls[3] := TLabel.Create(Self); lbls[3].Caption := '到期时间:';
  lbls[4] := TLabel.Create(Self); lbls[4].Caption := '机器码:';
  lbls[5] := TLabel.Create(Self); lbls[5].Caption := '特征库版本:';
  lbls[6] := TLabel.Create(Self); lbls[6].Caption := '网关令牌:';
  lbls[7] := TLabel.Create(Self); lbls[7].Caption := '客户端令牌:';

  vals[0] := TLabel.Create(Self);
  vals[1] := TLabel.Create(Self);
  vals[2] := TLabel.Create(Self);
  vals[3] := TLabel.Create(Self);
  vals[4] := TLabel.Create(Self);
  vals[5] := TLabel.Create(Self);
  vals[6] := TLabel.Create(Self);
  vals[7] := TLabel.Create(Self);

  for i := 0 to 7 do
  begin
    lbls[i].Parent := pnlStatus;
    lbls[i].SetBounds(24, 16 + i * 32, 100, 20);
    ApplyLabelSecond(lbls[i], FONT_SIZE_MD);

    vals[i].Parent := pnlStatus;
    vals[i].SetBounds(130, 16 + i * 32, 340, 20);
    ApplyLabelPrimary(vals[i], FONT_SIZE_MD);
  end;

  lblStatus := lbls[0];  lblStatusValue := vals[0];
  lblCDK := lbls[1];     lblCDKValue := vals[1];
  lblIP := lbls[2];       lblIPValue := vals[2];
  lblExpire := lbls[3];   lblExpireValue := vals[3];
  lblMachine := lbls[4];  lblMachineValue := vals[4];
  lblMachineValue.Font.Size := FONT_SIZE_SM;
  lblSigVer := lbls[5];   lblSigVerValue := vals[5];
  lblToken := lbls[6];    lblTokenValue := vals[6];
  lblTokenValue.Font.Size := FONT_SIZE_SM;
  lblTokenValue.Font.Color := CLR_TEXT_ACCENT;
  { v2.2 P0-1: 客户端部署令牌展示行 }
  lblClientToken := lbls[7];  lblClientTokenValue := vals[7];
  lblClientTokenValue.Font.Size := FONT_SIZE_SM;
  lblClientTokenValue.Font.Color := CLR_TEXT_ACCENT;

  { CDK input area }
  pnlInput := TPanel.Create(Self);
  pnlInput.Parent := Self;
  pnlInput.Align := alTop;
  pnlInput.Height := 80;
  ApplyPanelStyle(pnlInput, CLR_BG_PANEL);

  lblInputHint := TLabel.Create(Self);
  lblInputHint.Parent := pnlInput;
  lblInputHint.WordWrap := False;          { 强制单行 }
  ApplyLabelSecond(lblInputHint, FONT_SIZE_SM);
  lblInputHint.Font.Color := CLR_TEXT_PRIMARY;  { 用深灰色确保可见 }
  lblInputHint.Font.Style := [fsBold];
  lblInputHint.Caption := '输入CDK激活码进行激活或重新激活:';
  { 与 7 行状态标签相同的模式：显式 SetBounds 定位定宽(440 与下方 edtCDK 同宽)，
    AutoSize 保持 False，文字必然完整渲染 }
  lblInputHint.SetBounds(24, 12, 440, 22);
  lblInputHint.BringToFront;

  edtCDK := TEdit.Create(Self);
  edtCDK.Parent := pnlInput;
  edtCDK.SetBounds(24, 42, 440, 28);
  ApplyEditStyle(edtCDK);

  { buttons }
  pnlButtons := TPanel.Create(Self);
  pnlButtons.Parent := Self;
  pnlButtons.Align := alBottom;
  pnlButtons.Height := 56;
  ApplyPanelStyle(pnlButtons, CLR_BG_DARKEST);

  { 顶部分隔线 }
  with TShape.Create(Self) do
  begin
    Parent := pnlButtons;
    Align := alTop;
    Height := 1;
    Brush.Color := CLR_SEPARATOR;
    Brush.Style := bsSolid;
    Pen.Style := psClear;
  end;

  btnActivate := TButton.Create(Self);
  btnActivate.Parent := pnlButtons;
  btnActivate.SetBounds(60, 14, 100, 32);
  btnActivate.Caption := '激 活';
  ApplyButtonSmall(btnActivate, CLR_BTN_SUCCESS);
  btnActivate.OnClick := btnActivateClick;

  { v2.2 P0-1: 轮换客户端令牌(吊销所有已分发插件) }
  btnRotateToken := TButton.Create(Self);
  btnRotateToken.Parent := pnlButtons;
  btnRotateToken.SetBounds(185, 14, 130, 32);
  btnRotateToken.Caption := '轮换客户端令牌';
  ApplyButtonSmall(btnRotateToken, CLR_BTN_WARN);
  btnRotateToken.OnClick := btnRotateTokenClick;

  btnClose := TButton.Create(Self);
  btnClose.Parent := pnlButtons;
  btnClose.SetBounds(340, 14, 100, 32);
  btnClose.Caption := '关 闭';
  ApplyButtonGray(btnClose);
  btnClose.OnClick := btnCloseClick;

  { 修复 alTop 排列顺序：把标题栏重新置顶 }
  pnlHeader.Align := alNone;
  pnlHeader.Align := alTop;

  { === DPI 自适应缩放 === }
  if Screen.PixelsPerInch <> 96 then
    Self.ScaleBy(Screen.PixelsPerInch, 96);

  { refresh status display }
  UpdateStatusDisplay;
end;

procedure TActivateForm.UpdateStatusDisplay;
begin
  { v2.2 P0-1: 客户端令牌行(激活前可能为空) }
  if Config.ClientToken <> '' then
    lblClientTokenValue.Caption := Copy(Config.ClientToken, 1, 20) + '...  (gen=' +
      IntToStr(Config.ClientTokenGen) + ')'
  else
    lblClientTokenValue.Caption := '(激活后生成)';
  if Config.Activated then
  begin
    lblStatusValue.Caption := '已激活';
    lblStatusValue.Font.Color := CLR_TEXT_SUCCESS;
    lblStatusValue.Font.Style := [fsBold];
    lblCDKValue.Caption := Config.CDK;
    lblIPValue.Caption := Config.ServerIP;
    lblExpireValue.Caption := Config.ExpireTime;
    lblMachineValue.Caption := Copy(Config.MachineCode, 1, 32) + '...';
    lblSigVerValue.Caption := 'v' + IntToStr(Config.SigVersion);
    btnActivate.Caption := '重新激活';
    edtCDK.Text := Config.CDK;
    lblTokenValue.Caption := Copy(Config.AuthToken, 1, 20) + '...';
    lblClientTokenValue.Caption := Copy(Config.ClientToken, 1, 20) + '...  (gen=' +
      IntToStr(Config.ClientTokenGen) + ')';
  end
  else
  begin
    lblStatusValue.Caption := '未激活';
    lblStatusValue.Font.Color := CLR_TEXT_DANGER;
    lblStatusValue.Font.Style := [fsBold];
    lblCDKValue.Caption := '-';
    lblIPValue.Caption := Config.ServerIP;
    lblExpireValue.Caption := '-';
    lblMachineValue.Caption := '-';
    lblSigVerValue.Caption := '-';
    btnActivate.Caption := '激 活';
    edtCDK.Text := '';
    lblTokenValue.Caption := Copy(Config.AuthToken, 1, 20) + '...';
    lblClientTokenValue.Caption := '(激活后生成)';
  end;
end;

{ v2.2 P0-1: 轮换客户端部署令牌。
  轮换后: 旧插件注册会话一律 403, 存量会话立即吊销;
  需用新令牌重新打包插件并随登录器重新下发 }
procedure TActivateForm.btnRotateTokenClick(Sender: TObject);
begin
  if not Config.Activated then
  begin
    ShowMessage('网关未激活, 无客户端令牌可轮换');
    Exit;
  end;
  if MessageDlg('确认轮换客户端令牌?'#13#10#13#10 +
    '轮换后所有已分发的插件将立即无法连接,'#13#10 +
    '必须用本网关重新打包插件并重新下发!', mtWarning, [mbOK, mbCancel], 0) <> mrOK then
    Exit;
  frmMain.RotateClientTokenNow;
  UpdateStatusDisplay;
  ShowMessage('客户端令牌已轮换 (gen=' + IntToStr(Config.ClientTokenGen) + ')。' +
    '请立即重新打包插件并下发。');
end;

function TActivateForm.GetPublicIP: string;
var
  hInet: HINTERNET;
  hUrl: HINTERNET;
  Buffer: array[0..1023] of Byte;
  BytesRead: DWORD;
  Data: AnsiString;
begin
  Result := '';
  hInet := InternetOpen('Mozilla/5.0', INTERNET_OPEN_TYPE_PRECONFIG, nil, nil, 0);
  if hInet = nil then Exit;
  try
    hUrl := InternetOpenUrl(hInet, 'http://api.ipify.org', nil, 0, INTERNET_FLAG_RELOAD, 0);
    if hUrl <> nil then
    try
      BytesRead := 0;
      if InternetReadFile(hUrl, @Buffer, SizeOf(Buffer), BytesRead) then
      begin
        SetString(Data, PAnsiChar(@Buffer), BytesRead);
        Result := Trim(string(Data));
      end;
    finally
      InternetCloseHandle(hUrl);
    end;
  finally
    InternetCloseHandle(hInet);
  end;
end;

procedure TActivateForm.btnActivateClick(Sender: TObject);
var
  CDK: string;
  Api: TApiClient;
  Result: TApiResult;
  IP: string;
begin
  CDK := Trim(edtCDK.Text);
  if CDK = '' then
  begin
    ShowMessage('请输入CDK激活码');
    edtCDK.SetFocus;
    Exit;
  end;
  { get public IP }
  IP := Trim(Config.ServerIP);
  if (IP = '') or (IP = '127.0.0.1') then
    IP := GetPublicIP;
  if IP = '' then
    IP := '127.0.0.1';
  { call API to verify CDK, always send the real machine code }
  Screen.Cursor := crHourGlass;
  try
    Api := TApiClient.Create(Config.GatewayURL, Config.GatewayRelayURL, Config.GatewayRelay2URL);
    try
      { v2.0.2: 重新激活也要SetCredentials —— 只设CustomerKey不设CDK的话,
        PostApi不发auth块, 响应无hmac行, 激活成功但关闭式校验照样过不了。
        带上Credentials后请求带auth, 服务器校验通过后响应必带hmac, 全链路一致 }
      Api.SetCredentials(CDK, Config.MachineCode);
      Api.CustomerKey := Config.CustomerKey;
      Result := Api.VerifyCDK(CDK, Config.MachineCode, IP);
    finally
      Api.Free;
    end;
  finally
    Screen.Cursor := crDefault;
  end;
  if Result.Success then
  begin
    { save activation info }
    Config.CDK := CDK;
    Config.ExpireTime := Result.ExpireTime;
    Config.SigVersion := Result.SigVersion;
    if Result.CustomerKey <> '' then
      Config.CustomerKey := Result.CustomerKey;
    Config.Activated := True;
    Config.ServerIP := IP;
    { v2.1: 激活成功后强制按当前 CDK 重算网关令牌 —— token = HMAC(CDK, 机器码),
      确保每个网关的通信令牌与其 CDK 绑定; 空/伪 CDK 推不出合法 token }
    Config.RegenerateTokenFromCDK;
    Config.Save;
    { update display }
    UpdateStatusDisplay;
    ShowMessage('激活成功!' + #13#10 +
      'CDK: ' + CDK + #13#10 +
      '绑定IP: ' + IP + #13#10 +
      '到期时间: ' + Result.ExpireTime);
    { notify main form to refresh activate button state }
    if Assigned(Owner) and (Owner is TForm) then
      PostMessage(TForm(Owner).Handle, WM_USER + 100, 0, 0);
  end
  else
  begin
    ShowMessage('Activation failed: ' + Result.Msg);
  end;
end;

procedure TActivateForm.btnCloseClick(Sender: TObject);
begin
  Close;
end;

end.
