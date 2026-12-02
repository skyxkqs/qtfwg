unit uAuthForm;

{-------------------------------------------------------------------------------}
{授权激活窗体单元}
{动态创建 VCL 窗体, CDK 输入 / 验证 / 保存授权文件 }
{-------------------------------------------------------------------------------}

interface

uses
Windows, SysUtils, Classes, System.StrUtils, System.UITypes,
Vcl.Forms, Vcl.StdCtrls, Vcl.Dialogs, Vcl.Graphics, Vcl.Clipbrd, Vcl.ExtCtrls,
Vcl.ComCtrls, Vcl.Controls,
PluginTypeDef, PluginInterface, PluginDelphiUtils,
uUtils, uAuthCore, uStrCrypt,
uCruiseCmd;

type
TAuthForm = class(TForm)
{ === 授权激活区 === }
gbAuthConfig: TGroupBox;
lblHint, lblStatus: TLabel;
edtMachineCode: TEdit;
btnCopyMachine: TButton;
edtCDK: TEdit;
btnVerify, btnCancel: TButton;
  { v2.5: 保存挂机设置 }
  btnSaveAll: TButton;
{ === 左下角系统公告 / 广告区 === }
gbNotice: TGroupBox;
{ 智能挂机控制区 }
gbCruiseConfig: TGroupBox;
chkCruiseEnabled: TCheckBox;
lblCruiseItem: TLabel;
edtCruiseItem: TEdit;
edtCruiseItemCount: TEdit;
lblCruiseCur: TLabel;
cboCruiseCurKind: TComboBox;
edtCruiseCurMin: TEdit;
lblRecBlacklist: TLabel; { v2.0.26: 记录黑名单 }
edtRecBlacklist: TEdit;
lblInfo, lblNotice2, lblNotice3, lblNotice4, lblNotice5, lblNotice6, lblNotice7, lblNotice8: TLabel;
procedure btnVerifyClick(Sender: TObject);
procedure btnCancelClick(Sender: TObject);
procedure btnCopyMachineClick(Sender: TObject);
procedure FormShow(Sender: TObject);
private
FLocalMachineCode: string;
FIsAuthOK: Boolean;
FNoticeLoaded: Boolean;
procedure SaveAuthFile(const CDK, ExpireTime, SigB64, IssuedAt, Ts, CK: string);
procedure RefreshUI;
procedure RefreshAcUI;
procedure btnSaveAllClick(Sender: TObject);  { v2.1.x 统一保存: 一次重写全部设置 }
public
constructor Create(AOwner: TComponent; const AMachineCode: string; AIsAuthOK: Boolean); reintroduce;
end;

procedure Menu_ShowAuthClick(Sender: _TObject); stdcall;


implementation

uses System.TypInfo;

{ TAuthForm }

{ Bold only group-box titles: detach child font inheritance so field labels stay normal }
procedure NormalizeFieldFonts(AParent: TWinControl);
var
I: Integer;
C: TControl;
P: PPropInfo;
begin
  for I := 0 to AParent.ControlCount - 1 do
  begin
    C := AParent.Controls[I];
    if C is TGroupBox then
    begin
      { group-box title keeps bold; only visit its children }
      if C is TWinControl then
      NormalizeFieldFonts(TWinControl(C));
      Continue;
    end;
    { detach font inheritance, then force field controls to normal (non-bold) font }
    P := GetPropInfo(C, 'ParentFont', [tkEnumeration, tkInteger]);
    if P <> nil then
    SetOrdProp(C, P, 0); { ParentFont := False }
    if C is TLabel then
    TLabel(C).Font.Style := TLabel(C).Font.Style - [fsBold]
    else if C is TEdit then
    TEdit(C).Font.Style := TEdit(C).Font.Style - [fsBold]
    else if C is TComboBox then
    TComboBox(C).Font.Style := TComboBox(C).Font.Style - [fsBold]
    else if C is TButton then
    TButton(C).Font.Style := TButton(C).Font.Style - [fsBold]
    else if C is TCheckBox then
    TCheckBox(C).Font.Style := TCheckBox(C).Font.Style - [fsBold]
    else if C is TRadioGroup then
    TRadioGroup(C).Font.Style := TRadioGroup(C).Font.Style - [fsBold]
    else if C is TRadioButton then
    TRadioButton(C).Font.Style := TRadioButton(C).Font.Style - [fsBold];
    if C is TWinControl then
    NormalizeFieldFonts(TWinControl(C));
  end;
end;
constructor TAuthForm.Create(AOwner: TComponent; const AMachineCode: string; AIsAuthOK: Boolean);
begin
  inherited CreateNew(AOwner, 1);
  FLocalMachineCode := AMachineCode;
  FIsAuthOK := AIsAuthOK;
  FNoticeLoaded := False;
  Caption := '擎天智能挂机模块';
  Width := 980; Height := 570;
  Position := poScreenCenter;
  BorderStyle := bsDialog;
  OnShow := FormShow;

  { ============ 顶部激活区（细线圈） ============ }
  gbAuthConfig := TGroupBox.Create(Self);
  gbAuthConfig.Parent := Self;
  gbAuthConfig.SetBounds(20, 44, 435, 180);
  gbAuthConfig.Caption := '授权激活';
  gbAuthConfig.Font.Style := [fsBold];

  lblHint := TLabel.Create(Self);
  lblHint.Parent := gbAuthConfig;
  lblHint.SetBounds(12, 20, 411, 25);
  lblHint.Caption := '请输入授权 CDK 激活本机';
  lblHint.Font.Size := 12;
  lblHint.Font.Style := [fsBold];

  edtMachineCode := TEdit.Create(Self);
  edtMachineCode.Parent := gbAuthConfig;
  edtMachineCode.SetBounds(12, 50, 254, 24);
  edtMachineCode.ReadOnly := True;
  edtMachineCode.Text := FLocalMachineCode;
  edtMachineCode.Font.Color := RGB(0, 0, 200);
  edtMachineCode.Font.Size := 11;

  btnCopyMachine := TButton.Create(Self);
  btnCopyMachine.Parent := gbAuthConfig;
  btnCopyMachine.SetBounds(272, 48, 100, 26);
  btnCopyMachine.Caption := '复制机器码';
  btnCopyMachine.OnClick := btnCopyMachineClick;

  lblStatus := TLabel.Create(Self);
  lblStatus.Parent := gbAuthConfig;
  lblStatus.SetBounds(12, 80, 185, 20);
  lblStatus.Font.Size := 10;

  edtCDK := TEdit.Create(Self);
  edtCDK.Parent := gbAuthConfig;
  edtCDK.SetBounds(12, 110, 230, 28);
  edtCDK.Font.Size := 12;
  edtCDK.TextHint := '请输入 CDK';

  btnVerify := TButton.Create(Self);
  btnVerify.Parent := gbAuthConfig;
  btnVerify.Caption := '验证并激活';
  btnVerify.SetBounds(31, 148, 115, 26);
  btnVerify.OnClick := btnVerifyClick;

  btnCancel := TButton.Create(Self);
  btnCancel.Parent := gbAuthConfig;
  btnCancel.Caption := '关闭';
  btnCancel.SetBounds(158, 148, 85, 26);
  btnCancel.OnClick := btnCancelClick;


    { ============ 左下角系统公告 / 广告区（细线圈） ============ }
  { ============ 智能挂机控制区(右栏底部) ============ }
  gbCruiseConfig := TGroupBox.Create(Self);
  gbCruiseConfig.Parent := Self;
  gbCruiseConfig.SetBounds(20, 198, 435, 196);
  gbCruiseConfig.Caption := '智能挂机控制';
  gbCruiseConfig.Font.Style := [fsBold];

  chkCruiseEnabled := TCheckBox.Create(Self);
  chkCruiseEnabled.Parent := gbCruiseConfig;
  chkCruiseEnabled.SetBounds(12, 26, 400, 20);
  chkCruiseEnabled.Caption := '启用巡航挂机';

  lblCruiseItem := TLabel.Create(Self);
  lblCruiseItem.Parent := gbCruiseConfig;
  lblCruiseItem.SetBounds(12, 62, 70, 16);
  lblCruiseItem.Caption := '物品条件:';

  edtCruiseItem := TEdit.Create(Self);
  edtCruiseItem.Parent := gbCruiseConfig;
  edtCruiseItem.SetBounds(86, 58, 164, 22);
  edtCruiseItem.Text := '';
  edtCruiseItem.Hint := '背包物品名(留空=不检测)';

  edtCruiseItemCount := TEdit.Create(Self);
  edtCruiseItemCount.Parent := gbCruiseConfig;
  edtCruiseItemCount.SetBounds(256, 58, 56, 22);
  edtCruiseItemCount.Text := '0';
  edtCruiseItemCount.Hint := '最少数量';

  { v2.0.27: 补回 lblCruiseCur.Create — v2.0.26误删此行, nil控件设Parent=
  点插件打开窗体即AV崩溃(Read of address 0)的根因 }
  lblCruiseCur := TLabel.Create(Self);
  lblCruiseCur.Parent := gbCruiseConfig;
  lblCruiseCur.SetBounds(12, 88, 62, 16);
  lblCruiseCur.Caption := '货币条件:';

  cboCruiseCurKind := TComboBox.Create(Self);
  cboCruiseCurKind.Parent := gbCruiseConfig;
  cboCruiseCurKind.SetBounds(86, 84, 110, 22);
  cboCruiseCurKind.Items.Add('不检测');
  cboCruiseCurKind.Items.Add('金币');
  cboCruiseCurKind.Items.Add('元宝');
  cboCruiseCurKind.Items.Add('灵符');
  cboCruiseCurKind.Items.Add('游戏点');
  cboCruiseCurKind.Items.Add('金刚石');
  cboCruiseCurKind.Items.Add('荣誉');
  cboCruiseCurKind.Items.Add('充值点');
  cboCruiseCurKind.Items.Add('新游戏点');
  cboCruiseCurKind.ItemIndex := 0;

  edtCruiseCurMin := TEdit.Create(Self);
  edtCruiseCurMin.Parent := gbCruiseConfig;
  edtCruiseCurMin.SetBounds(204, 84, 80, 22);
  edtCruiseCurMin.Text := '0';
  edtCruiseCurMin.Hint := '货币最少数量';

  { v2.0.27: 记录黑名单独立行(v2.0.26错位y=92与货币行y=90重叠) }
  lblRecBlacklist := TLabel.Create(Self);
  lblRecBlacklist.Parent := gbCruiseConfig;
  lblRecBlacklist.SetBounds(12, 118, 400, 14);
  lblRecBlacklist.Caption := '记录黑名单(禁止记录的地图, 逗号分隔):';

  edtRecBlacklist := TEdit.Create(Self);
  edtRecBlacklist.Parent := gbCruiseConfig;
  edtRecBlacklist.SetBounds(12, 134, 400, 22);
  edtRecBlacklist.Text := '';
  edtRecBlacklist.Hint := '例: 盟重省,比奇省 - 黑名单地图客户端点记会被M2拒绝';

  gbNotice := TGroupBox.Create(Self);
  gbNotice.Parent := Self;
  gbNotice.SetBounds(20, 402, 435, 282);
  gbNotice.Caption := '系统公告';
  gbNotice.Font.Style := [fsBold];

  lblInfo := TLabel.Create(Self);
  lblInfo.Parent := gbNotice;
  lblInfo.SetBounds(12, 22, 410, 30);
  lblInfo.Caption := DecStrGbk([$DE, $D5, $9C, $C6, $A0, $9C, $9D, $B4, $59, $14, $86, $90, $48, $16, $11, $02, $AB, $E8, $96, $95, $4E, $0D, $65, $01, $DA, $95, $07, $29, $A2, $8A, $E9, $C2, $2A, $07, $67, $48]);
  lblInfo.Font.Color := RGB(0, 0, 160);
  lblInfo.Font.Size := 10;
  lblInfo.WordWrap := True;

  lblNotice2 := TLabel.Create(Self);
  lblNotice2.Parent := gbNotice;
  lblNotice2.SetBounds(12, 62, 410, 22);
  lblNotice2.Caption := '★ 云端激活 · 智能挂机 · 稳定高效';
  lblNotice2.Font.Color := RGB(150, 0, 120);
  lblNotice2.Font.Size := 10;
  lblNotice2.Font.Style := [fsBold];

  lblNotice3 := TLabel.Create(Self);
  lblNotice3.Parent := gbNotice;
  lblNotice3.SetBounds(12, 90, 410, 20);
  lblNotice3.Caption := '● 智能巡航挂机：自动打怪 / 自动拾取 / 自动巡航';
  lblNotice3.Font.Color := RGB(64, 64, 64);
  lblNotice3.Font.Size := 9;

  lblNotice4 := TLabel.Create(Self);
  lblNotice4.Parent := gbNotice;
  lblNotice4.SetBounds(12, 118, 410, 20);
  lblNotice4.Caption := '● 自动反击 / 自动回城 / 智能回复 / 一键复活';
  lblNotice4.Font.Color := RGB(64, 64, 64);
  lblNotice4.Font.Size := 9;

  lblNotice5 := TLabel.Create(Self);
  lblNotice5.Parent := gbNotice;
  lblNotice5.SetBounds(12, 146, 410, 20);
  lblNotice5.Caption := '● 记录黑名单：一键禁止非法地图录制';
  lblNotice5.Font.Color := RGB(64, 64, 64);
  lblNotice5.Font.Size := 9;
  lblNotice6 := TLabel.Create(Self);
  lblNotice6.Parent := gbNotice;
  lblNotice6.SetBounds(12, 174, 410, 20);
  lblNotice6.Caption := '';
  lblNotice6.Font.Color := RGB(64, 64, 64);
  lblNotice6.Font.Size := 9;
  lblNotice6.Visible := False;
  lblNotice7 := TLabel.Create(Self);
  lblNotice7.Parent := gbNotice;
  lblNotice7.SetBounds(12, 202, 410, 20);
  lblNotice7.Caption := '';
  lblNotice7.Font.Color := RGB(64, 64, 64);
  lblNotice7.Font.Size := 9;
  lblNotice7.Visible := False;
  lblNotice8 := TLabel.Create(Self);
  lblNotice8.Parent := gbNotice;
  lblNotice8.SetBounds(12, 230, 410, 20);
  lblNotice8.Caption := '';
  lblNotice8.Font.Color := RGB(64, 64, 64);
  lblNotice8.Font.Size := 9;
  lblNotice8.Visible := False;

  { 保存挂机设置按钮 }
  btnSaveAll := TButton.Create(Self);
  btnSaveAll.Parent := gbCruiseConfig;
  btnSaveAll.SetBounds(12, 162, 400, 30);
  btnSaveAll.Caption := '保存挂机设置';
  btnSaveAll.OnClick := btnSaveAllClick;
  NormalizeFieldFonts(Self);
  lblHint.Font.Style := [fsBold];
  lblNotice2.Font.Style := [fsBold];

  RefreshUI;
  RefreshAcUI;
end;

procedure TAuthForm.FormShow(Sender: TObject);
begin
  { 智能挂机控制: 回填 }
  chkCruiseEnabled.Checked := g_CruiseEnabled;
  edtCruiseItem.Text := g_CruiseItemName;
  edtCruiseItemCount.Text := IntToStr(g_CruiseItemCount);
  if (g_CruiseCurKind >= 0) and (g_CruiseCurKind < cboCruiseCurKind.Items.Count) then
  cboCruiseCurKind.ItemIndex := g_CruiseCurKind;
  edtCruiseCurMin.Text := IntToStr(g_CruiseCurMin);
  { v2.0.26: 记录黑名单回显(无局部变量, 用辅助函数) }
  edtRecBlacklist.Text := RecordBlacklistText;
  RefreshAcUI;

  if FNoticeLoaded then Exit;
  FNoticeLoaded := True;

  { v1.0.9 公告拉取移至后台线程: 网关慢/不可达时窗体秒开(原同步HTTP
  最坏拖3个超时周期约13-40秒才弹窗); 先用内置默认文案, 公告到达后
  经TThread.Queue回主线程刷新 }
  TThread.CreateAnonymousThread(
  procedure
  var
  ThPopup, ThHL, ThP1, ThP2, ThP3, ThP4, ThP5, ThP6: string;
  ThAdvertFallback, ThNoticeFallback: string;
  begin
    ThPopup := ''; ThHL := ''; ThP1 := ''; ThP2 := ''; ThP3 := '';
    ThAdvertFallback := ''; ThNoticeFallback := '';
    { 1. 优先调用专用接口 getm2panel, 一次拉齐 5 条(左下公告面板) }
    GetM2PanelFromGateway(ThPopup, ThHL, ThP1, ThP2, ThP3);
    ThP4 := Trim(GetAdvertsFromGateway('m2_panel_4'));
    ThP5 := Trim(GetAdvertsFromGateway('m2_panel_5'));
    ThP6 := Trim(GetAdvertsFromGateway('m2_panel_6'));
    TThread.Queue(nil,
    procedure
    begin
      if ThPopup <> '' then
      begin
        lblInfo.Caption := ThPopup;
        WriteDebugLog('M2Panel公告[popup]已从网关加载');
      end
      else
      begin
        ThAdvertFallback := Trim(GetAdvertsFromGateway('popup'));
        if ThAdvertFallback = '' then
        ThNoticeFallback := Trim(GetNoticeFromGateway)
        else
        ThNoticeFallback := '';
        if ThAdvertFallback <> '' then
        begin
          if ThNoticeFallback <> '' then
          lblInfo.Caption := ThNoticeFallback + #13#10 + #13#10 + ThAdvertFallback
          else
          lblInfo.Caption := ThAdvertFallback;
          WriteDebugLog('窗体提示已更新为网关公告(adverts-fallback)');
        end
        else if ThNoticeFallback <> '' then
        begin
          lblInfo.Caption := ThNoticeFallback;
          WriteDebugLog('窗体提示已更新为网关公告(旧notice-fallback)');
        end
        else
        WriteDebugLog('窗体提示[popup]使用内置默认值');
      end;
      { 3. 第2~5条: 高亮标题 / 功能点1~3. 非空即覆盖 }
      if ThHL <> '' then
      begin
        lblNotice2.Caption := ThHL;
        WriteDebugLog('M2Panel公告[hl]已从网关加载');
      end;
      if ThP1 <> '' then
      begin
        lblNotice3.Caption := '● ' + ThP1;
        WriteDebugLog('M2Panel公告[p1]已从网关加载');
      end;
      if ThP2 <> '' then
      begin
        lblNotice4.Caption := '● ' + ThP2;
        WriteDebugLog('M2Panel公告[p2]已从网关加载');
      end;
      if ThP4 <> '' then
      begin
        lblNotice6.Caption := '● ' + ThP4;
        lblNotice6.Visible := True;
      end;
      if ThP5 <> '' then
      begin
        lblNotice7.Caption := '● ' + ThP5;
        lblNotice7.Visible := True;
      end;
      if ThP6 <> '' then
      begin
        lblNotice8.Caption := '● ' + ThP6;
        lblNotice8.Visible := True;
      end;
      if ThP3 <> '' then
      begin
        lblNotice5.Caption := '● ' + ThP3;
        WriteDebugLog('M2Panel公告[p3]已从网关加载');
      end;
    end);
  end
  ).Start;
end;

procedure TAuthForm.RefreshUI;
begin
  if FIsAuthOK then
  begin
    { 激活后: 隐藏授权配置, 功能区上移, 窗体放大 }
    gbAuthConfig.Visible := False;
    gbCruiseConfig.Visible := True;
    gbNotice.Visible := True;
    gbCruiseConfig.Top := 44;
    gbNotice.Top := 248;
    Width := 475; Height := 570;
  end
  else
  begin
    { 激活前: 只显示授权配置小窗体 }
    gbAuthConfig.Visible := True;
    gbCruiseConfig.Visible := False;
    gbNotice.Visible := False;
    Width := 470; Height := 250;
    lblStatus.Caption := '请输入 CDK 进行激活';
    lblStatus.Font.Color := RGB(0, 0, 0);
    edtCDK.Visible := True;
    edtCDK.Text := '';
    btnVerify.Visible := True;
  end;
end;

procedure TAuthForm.btnCancelClick(Sender: TObject);
begin
  Close;
end;

{ v2.4: 封挂区已移除; 本过程仅保留 挂机区 的激活门禁 }
procedure TAuthForm.RefreshAcUI;
begin
  { v2.0.40: 智能挂机(巡航)区同样受激活门禁 — 未激活整组置灰不可勾选/保存 }
  gbCruiseConfig.Enabled := FIsAuthOK;
  { v2.0.41: Win32 下父 GroupBox 禁用不会禁用子控件(勾选仍可点击),
    须逐控件禁用 —— 未激活时智能挂机整区不可操作 }
  chkCruiseEnabled.Enabled := FIsAuthOK;
  edtCruiseItem.Enabled := FIsAuthOK;
  edtCruiseItemCount.Enabled := FIsAuthOK;
  cboCruiseCurKind.Enabled := FIsAuthOK;
  edtCruiseCurMin.Enabled := FIsAuthOK;
  edtRecBlacklist.Enabled := FIsAuthOK;
  btnSaveAll.Enabled := FIsAuthOK;

end;

{ 根据当前全局变量回显挂机界面; 激活前整体禁用 }
procedure TAuthForm.btnSaveAllClick(Sender: TObject);
var
  ItemName: string;
  ItemCount, CurKind: Integer;
  CurMin: Int64;
begin
  { v2.0.40: 未激活禁止保存(控件已置灰, 此为兜底) }
  if not FIsAuthOK then Exit;

  { 巡航参数(界面直读) }
  ItemName := Trim(edtCruiseItem.Text);
  ItemCount := StrToIntDef(Trim(edtCruiseItemCount.Text), 0);
  if (ItemName <> '') and (ItemCount < 0) then ItemCount := 0;
  CurKind := cboCruiseCurKind.ItemIndex;
  if CurKind < 0 then CurKind := 0;
  CurMin := StrToInt64Def(Trim(edtCruiseCurMin.Text), 0);
  if CurMin < 0 then CurMin := 0;

  { 只写挂机配置(封速/封挂已移除) }
  try
    RewriteAllConfig(
      chkCruiseEnabled.Checked, ItemName, ItemCount, CurKind, CurMin,
      CruiseGetLogic, Trim(edtRecBlacklist.Text), RecordBlacklistText);
  except
    on E: Exception do
    begin
      ShowMessage('保存失败: ' + E.Message);
      Exit;
    end;
  end;

  { 同步内存全局 + 刷新界面 }
  g_CruiseEnabled := chkCruiseEnabled.Checked;
  g_CruiseItemName := ItemName;
  g_CruiseItemCount := ItemCount;
  g_CruiseCurKind := CurKind;
  g_CruiseCurMin := CurMin;
  RefreshAcUI;
  ShowMessage('全部设置已保存!'#13#10#13#10 +
    '巡航挂机: ' + IfThen(chkCruiseEnabled.Checked, '启用', '停用'));
end;
procedure TAuthForm.btnCopyMachineClick(Sender: TObject);
begin
  Clipboard.AsText := FLocalMachineCode;
  ShowMessage('机器码已复制到剪贴板');
end;

procedure TAuthForm.SaveAuthFile(const CDK, ExpireTime, SigB64, IssuedAt, Ts, CK: string);
var
rawText: string;
encBuf: TBytes;
fs: TFileStream;
ExpDT: TDateTime;
FormattedExpire: string;
KMachine, KCDK, KAuthTime, KExpire: AnsiString;
begin
  if Trim(ExpireTime) = '' then
  begin
    WriteDebugLog('SaveAuthFile: 过期时间为空，拒绝保存');
    Exit;
  end;
  { v1.4: 有网关签名时按原文保存expire(签名覆盖的是原始串, 不可重格式化) }
  if SigB64 <> '' then
  FormattedExpire := ExpireTime
  else if TryParseAuthDate(ExpireTime, ExpDT) then
  FormattedExpire := FormatAuthDate(ExpDT)
  else
  FormattedExpire := ExpireTime;

  KMachine:= DecStr([$5F, $55, $35, $10, $F3, $D2, $BB, $B3, $7D, $50, $33, $45]);
  KCDK:= DecStr([$51, $70, $1D, $45]);
  KAuthTime := DecStr([$53, $41, $22, $10, $CE, $D5, $B3, $95, $2F]);
  KExpire := DecStr([$57, $4C, $26, $11, $E8, $D9, $8A, $99, $7F, $51, $6B]);

  if SigB64 <> '' then
  begin
    { v1.4 授权文件: 字段值全部来自"网关私钥签名"的激活结果。
    canonical = QS1#10 cdk #10 machine #10 expire #10 issued #10 ts
    (与 uAuthCore.CheckLocalAuthFile 的重建严格一致)
    v1.1.0修复: machine/cdk/expire必须用与读取侧一致的混淆键
    (MachineCode=/CDK=/ExpireTime=), 旧写法用小写短键名导致重启后
    字段全部读空 → "Machine code mismatch" → 激活状态丢失 }
    rawText := 'ver=2' +
    ';' + string(KMachine) + FLocalMachineCode +
    ';' + string(KCDK) + CDK +
    ';issued=' + IssuedAt +
    ';ts=' + Ts +
    ';' + string(KExpire) + FormattedExpire +
    ';ck=' + CK +
    ';sig=' + SigB64;
  end
  else
  begin
    { 兼容旧版PHP网关(未签名): 保存旧格式, 在线复核仍生效 }
    rawText := Format('%s%s;%s%s;%s%s;%s%s',
    [string(KMachine), FLocalMachineCode, string(KCDK), CDK,
    string(KAuthTime), FormatAuthDate(Now), string(KExpire), FormattedExpire]);
  end;
  encBuf := StrToEncryptBuf(rawText);
  fs := TFileStream.Create(g_AuthFilePath, fmCreate);
  try
    if Length(encBuf) > 0 then
    fs.WriteBuffer(encBuf[0], Length(encBuf));
  finally
    fs.Free;
  end;
  if SigB64 <> '' then
  WriteDebugLog('授权文件已保存(v2, 网关签名已验证)')
  else
  WriteDebugLog('授权文件已保存(legacy, 网关未签名)');
end;


procedure TAuthForm.btnVerifyClick(Sender: TObject);
var
CDK, ExpireTime, ErrMsg, SigB64, IssuedAt, Ts, CK: string;
begin
  CDK := Trim(edtCDK.Text);
  if CDK = '' then
  begin
    ShowMessage('CDK 不能为空！');
    Exit;
  end;
  if not g_VersionFileOK then
  begin
    ShowMessage('授权环境异常，请联系管理员获取支持。');
    Exit;
  end;
  WriteDebugLog('开始CDK验证, 机器码: ' + FLocalMachineCode);
  M2Log('正在验证 CDK...', False);
  if VerifyCDKWithGateway(FLocalMachineCode, CDK, ExpireTime, ErrMsg,
  SigB64, IssuedAt, Ts, CK) then
  begin
    if Trim(ExpireTime) = '' then
    begin
      M2Log('CDK 授权失败: 网关未返回过期时间', True);
      ShowMessage('CDK 验证失败！'#13#10 + '错误: 网关未返回过期时间，请联系管理员');
      Exit;
    end;
    SaveAuthFile(CDK, ExpireTime, SigB64, IssuedAt, Ts, CK);
    g_CDKExpireTime := ExpireTime;
    g_ActiveCDK := CDK; { v1.4.1: 供"检测升级"等后续在线操作使用 }
    g_IsAuthOK := True;
    M2Log('============================================', False);
    M2Log('【CDK激活】成功 ', False);
    M2Log('【机器码】' + FLocalMachineCode, False);
    M2Log('【到期时间】' + ExpireTime, False);
    M2Log('重启 M2 服务 功能模块正式生效 ', False);
    M2Log('============================================', False);
    ShowMessage('授权成功！'#13#10 +
    '机器码: ' + FLocalMachineCode + #13#10 +
    'CDK: ' + CDK + #13#10 +
    '过期时间: ' + ExpireTime + #13#10 +
    '所有功能已解锁！');
    FIsAuthOK := True;
    RefreshUI;
    { 激活成功: 解锁挂机设置区 }
    RefreshAcUI;
  end
  else
  begin
    M2Log('CDK 授权失败', True);
    ShowMessage('CDK 验证失败！'#13#10 +
    '错误: ' + ErrMsg + #13#10 +
    '请检查：'#13#10 +
    '1. CDK 是否正确'#13#10 +
    '2. 网关是否正常运行'#13#10 +
    '3. 网络连接是否正常');
  end;
end;

{ 菜单点击入口 }

procedure Menu_ShowAuthClick(Sender: _TObject); stdcall;
var
frm: TAuthForm;
begin
  { 不再重读本地授权文件!
  原逻辑: g_IsAuthOK=False时调CheckLocalAuthFile → 重新读本地文件 → 又变True
  → 在线复核的锁定被菜单点击绕过(禁用CDK后点菜单即可解锁)。
  正确行为: 授权状态只由 启动时本地验证 + 启动在线复核 + 激活按钮 决定。
  复核锁定后唯一解锁途径 = 在窗体里重新输CDK走网关验证 }
  frm := TAuthForm.Create(nil, g_MachineCode, g_IsAuthOK);
  try
    frm.ShowModal;
  finally
    frm.Free;
  end;
end;


end.
