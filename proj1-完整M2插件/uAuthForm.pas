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
uUtils, uAuthCore, uStrCrypt, uAntiCheatSpeed,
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
{ v1.4.1 在线更新 }
btnCheckUpdate: TButton;
lblUpdateInfo: TLabel;
{ 封挂网关设置区 }
gbAcConfig: TGroupBox;
lblAcGateway, lblAcServer, lblAcServerHint: TLabel;
lblAcToken, lblAcTokenHint: TLabel;
edtAcGateway, edtAcServer, edtAcToken: TEdit;
chkAcEnabled: TCheckBox;
{ === 封速检测设置区 === }
lblSpeedSec: TLabel;
SepAcSpeed: TBevel;
{ 预设策略 }
lblSpeedPreset: TLabel;
rgpSpeedPreset: TRadioGroup;
{ 检测参数 }
lblSpeedTolerance: TLabel;
cboSpeedTolerance: TComboBox;
lblSpeedToleranceHint: TLabel;
lblSpeedThreshold: TLabel;
cboSpeedThreshold: TComboBox;
lblSpeedThresholdHint: TLabel;
{ 处置方式 }
lblSpeedAction: TLabel;
{ 处置方式: 仅警告可选, 其余置灰(仅警告无自动踢号/封禁) }
rbSpeedWarn: TRadioButton;
rbSpeedKick: TRadioButton;
rbSpeedBan: TRadioButton;
rbSpeedBanMachine: TRadioButton;
rbSpeedOff: TRadioButton;
{ 白名单 }
lblSpeedWhitelist: TLabel;
edtSpeedWhitelist: TEdit;
lblSpeedWhitelistHint: TLabel;
{ 误判提示 }
lblSpeedMisfireHint: TLabel;
{ 测试/保存 }
btnSpeedTest: TButton;
btnSaveAll: TButton;   { v2.1.x 统一"保存全部设置": 一次落盘网关/封速/挂机三节, 取代原3个保存按钮 }
  chkSpeedWgcKnife: TCheckBox;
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
btnAbout: TButton; { v2.1.3: 关于 }
lblInfo, lblNotice2, lblNotice3, lblNotice4, lblNotice5, lblNotice6, lblNotice7, lblNotice8: TLabel;
procedure btnVerifyClick(Sender: TObject);
procedure btnCancelClick(Sender: TObject);
procedure btnCopyMachineClick(Sender: TObject);
procedure btnCheckUpdateClick(Sender: TObject);
procedure RefreshUpdateUI;
{ v1.0.5 下载进度弹窗回调(uAuthCore.g_DlUIUpdate指向本方法), 刷新弹窗控件 }
procedure DlUIProgress(const AText: string; APct: Integer);
procedure FormShow(Sender: TObject);
procedure rgpSpeedPresetClick(Sender: TObject);
procedure btnSpeedTestClick(Sender: TObject);
procedure chkSpeedWgcKnifeClick(Sender: TObject);
procedure btnAboutClick(Sender: TObject);
private
FLocalMachineCode: string;
FIsAuthOK: Boolean;
FNoticeLoaded: Boolean;
{ v1.0.5 下载进度弹窗控件(DlUIProgress回调访问) }
FProgForm: TForm;
FProgLbl: TLabel;
FProgPB: TProgressBar;
{ v1.0.7 两步式更新弹窗(与网关风格一致): 先版本对比, 再点确认升级下载 }
FUpdDlg: TForm;
FUpdLocal: TLabel;{ 本地版本展示 }
FUpdRemote: TLabel; { 远端版本/状态展示 }
FUpdNote: TLabel; { 更新说明 }
FUpdDiag: TLabel; { 失败诊断 }
FUpdProgress: TProgressBar;
FUpdGo: TButton;{ 确认升级 }
FUpdBusy: Boolean;
FUpdApplied: Boolean;
FUpdInfo: TPluginUpdateInfo;
procedure ShowM2UpdateDialog;
procedure ShowAboutDialog;
procedure FUpdGoClick(Sender: TObject);
procedure FUpdCloseClick(Sender: TObject);
procedure UpdDlgClose(Sender: TObject; var Action: TCloseAction);
procedure SaveAuthFile(const CDK, ExpireTime, SigB64, IssuedAt, Ts, CK: string);
procedure RefreshUI;
procedure RefreshAcUI;
procedure RefreshSpeedUI;
procedure ApplyPreset(const PresetIdx: Integer);
procedure DoSaveSpeedSettings;  { v1.4.50: 仅保存不弹窗(勾选"无限刀"快捷键时用, 避免每次弹框) }
procedure btnSaveAllClick(Sender: TObject);  { v2.1.x 统一保存: 一次重写全部设置 }
public
constructor Create(AOwner: TComponent; const AMachineCode: string; AIsAuthOK: Boolean); reintroduce;
end;

procedure Menu_ShowAuthClick(Sender: _TObject); stdcall;

{ v1.0.5 下载进度跳板: 类方法不能直接赋给普通过程变量(g_DlUIUpdate),
用单元级包装转发到当前激活窗体实例。 }
procedure DlUIProgressBridge(const AText: string; APct: Integer);
procedure SetDlUIBridge(AForm: TAuthForm);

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
  FProgForm := nil;
  { v1.0.7 两步式更新弹窗字段初始值 }
  FUpdDlg := nil;
  FUpdBusy := False;
  FUpdApplied := False;
  SetDlUIBridge(Self); { v1.0.5: 注册下载进度跳板(窗体销毁时清空) }
  Caption := '擎天反挂M2模块';
  Width := 980; Height := 748;
  Position := poScreenCenter;
  BorderStyle := bsDialog;
  OnShow := FormShow;

  { ============ 顶部激活区（细线圈） ============ }
  gbAuthConfig := TGroupBox.Create(Self);
  gbAuthConfig.Parent := Self;
  gbAuthConfig.SetBounds(20, 10, 435, 180);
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

  { v1.4.1 在线更新: 版本号 + 检测升级按钮 + 更新说明 }
  btnCheckUpdate := TButton.Create(Self);
  btnCheckUpdate.Parent := gbAuthConfig;
  btnCheckUpdate.Caption := '检测升级';
  btnCheckUpdate.SetBounds(253, 148, 100, 26);
  btnCheckUpdate.OnClick := btnCheckUpdateClick;

  lblUpdateInfo := TLabel.Create(Self);
  lblUpdateInfo.Parent := gbAuthConfig;
  lblUpdateInfo.SetBounds(244, 78, 179, 48);
  lblUpdateInfo.Caption := '插件版本: v' + M2PLUGIN_VERSION_TEXT;
  lblUpdateInfo.Font.Size := 10;
  lblUpdateInfo.WordWrap := True;

  { ============ 封挂网关设置区（左侧栏） ============ }
  gbAcConfig := TGroupBox.Create(Self);
  gbAcConfig.Parent := Self;
  gbAcConfig.SetBounds(470, 10, 478, 674);
  gbAcConfig.Caption := '封挂网关设置';
  gbAcConfig.Font.Style := [fsBold];

  lblAcGateway := TLabel.Create(Self);
  lblAcGateway.Parent := gbAcConfig;
  lblAcGateway.SetBounds(12, 56, 65, 20);
  lblAcGateway.Caption := '网关IP:';

  edtAcGateway := TEdit.Create(Self);
  edtAcGateway.Parent := gbAcConfig;
  edtAcGateway.SetBounds(80, 52, 235, 24);
  edtAcGateway.TextHint := '填网关IP即可, 端口固定25701不可更改';

  lblAcServer := TLabel.Create(Self);
  lblAcServer.Parent := gbAcConfig;
  lblAcServer.SetBounds(12, 92, 65, 20);
  lblAcServer.Caption := '区服名:';

  edtAcServer := TEdit.Create(Self);
  edtAcServer.Parent := gbAcConfig;
  edtAcServer.SetBounds(80, 88, 235, 24);
  edtAcServer.ReadOnly := True;
  edtAcServer.Color := clBtnFace;
  edtAcServer.Font.Color := RGB(0, 0, 200);

  lblAcServerHint := TLabel.Create(Self);
  lblAcServerHint.Parent := gbAcConfig;
  lblAcServerHint.SetBounds(80, 116, 340, 16);
  lblAcServerHint.Caption := '自动从引擎 !Setup.txt 提取(与<$SERVERNAME>同源), 无需手动填写';
  lblAcServerHint.Font.Color := RGB(128, 128, 128);
  lblAcServerHint.Font.Size := 8;

  { Token: 与网关侧令牌保持一致(反向校验接口鉴权用) }
  lblAcToken := TLabel.Create(Self);
  lblAcToken.Parent := gbAcConfig;
  lblAcToken.SetBounds(12, 148, 65, 20);
  lblAcToken.Caption := 'Token:';

  edtAcToken := TEdit.Create(Self);
  edtAcToken.Parent := gbAcConfig;
  edtAcToken.SetBounds(80, 144, 235, 24);
  edtAcToken.TextHint := '粘贴网关侧Token';

  lblAcTokenHint := TLabel.Create(Self);
  lblAcTokenHint.Parent := gbAcConfig;
  lblAcTokenHint.SetBounds(80, 172, 340, 30);
  lblAcTokenHint.Caption := '从网关配置的 Token 复制粘贴(即打包客户端插件时所用的令牌),'#13#10 +
  'M2插件与网关两处 Token 必须保持一致, 否则反向校验无法通过';
  lblAcTokenHint.Font.Color := RGB(128, 128, 128);
  lblAcTokenHint.Font.Size := 8;

  chkAcEnabled := TCheckBox.Create(Self);
  chkAcEnabled.Parent := gbAcConfig;

  { 合并区: 封挂网关设置 + 封速检测设置 之间的分隔线与小节标题 }
  SepAcSpeed := TBevel.Create(Self);
  SepAcSpeed.Parent := gbAcConfig;
  SepAcSpeed.Shape := bsTopLine;
  SepAcSpeed.SetBounds(12, 212, 466, 3);
  lblSpeedSec := TLabel.Create(Self);
  lblSpeedSec.Parent := gbAcConfig;
  lblSpeedSec.SetBounds(12, 218, 240, 18);
  lblSpeedSec.Caption := '—— 封挂检测设置 ——';
  lblSpeedSec.Font.Style := [fsBold];
  chkAcEnabled.SetBounds(12, 24, 240, 22);
  chkAcEnabled.Caption := '启用封挂校验';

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
  lblRecBlacklist.Caption := '地图黑名单(禁止记录和巡航进入, 逗号分隔):';

  edtRecBlacklist := TEdit.Create(Self);
  edtRecBlacklist.Parent := gbCruiseConfig;
  edtRecBlacklist.SetBounds(12, 134, 400, 22);
  edtRecBlacklist.Text := '';
  edtRecBlacklist.Hint := '例: 盟重省,比奇省 - 客户端点记会被拒, 巡航也不会飞入';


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
  lblNotice2.Caption := '★ 安全稳定 · 多重拦截 · 智能识别外挂行为';
  lblNotice2.Font.Color := RGB(150, 0, 120);
  lblNotice2.Font.Size := 10;
  lblNotice2.Font.Style := [fsBold];

  lblNotice3 := TLabel.Create(Self);
  lblNotice3.Parent := gbNotice;
  lblNotice3.SetBounds(12, 90, 410, 20);
  lblNotice3.Caption := '● 实时封速检测：移动 / 攻击 / 施法 全方位覆盖';
  lblNotice3.Font.Color := RGB(64, 64, 64);
  lblNotice3.Font.Size := 9;

  lblNotice4 := TLabel.Create(Self);
  lblNotice4.Parent := gbNotice;
  lblNotice4.SetBounds(12, 118, 410, 20);
  lblNotice4.Caption := '● 处置灵活：警告 / 踢下线 / 封号 / 封机器码';
  lblNotice4.Font.Color := RGB(64, 64, 64);
  lblNotice4.Font.Size := 9;

  lblNotice5 := TLabel.Create(Self);
  lblNotice5.Parent := gbNotice;
  lblNotice5.SetBounds(12, 146, 410, 20);
  lblNotice5.Caption := '● 一键对接封挂网关，统一封禁策略下发';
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

  { ============ 封速检测设置区（右侧栏） ============ }


  { 预设策略 }
  lblSpeedPreset := TLabel.Create(Self);
  lblSpeedPreset.Parent := gbAcConfig;
  lblSpeedPreset.SetBounds(12, 244, 65, 20);
  lblSpeedPreset.Caption := '检测策略:';

  rgpSpeedPreset := TRadioGroup.Create(Self);
  rgpSpeedPreset.Parent := gbAcConfig;
  rgpSpeedPreset.SetBounds(80, 240, 395, 48);
  rgpSpeedPreset.Caption := '';
  rgpSpeedPreset.Columns := 3;
  rgpSpeedPreset.Items.Add('严格');
  rgpSpeedPreset.Items.Add('均衡(推荐)');
  rgpSpeedPreset.Items.Add('宽松');
  rgpSpeedPreset.ItemIndex := 1;
  rgpSpeedPreset.OnClick := rgpSpeedPresetClick;

  { 宽容度 }
  lblSpeedTolerance := TLabel.Create(Self);
  lblSpeedTolerance.Parent := gbAcConfig;
  lblSpeedTolerance.SetBounds(12, 302, 65, 20);
  lblSpeedTolerance.Caption := '宽容度:';

  cboSpeedTolerance := TComboBox.Create(Self);
  cboSpeedTolerance.Parent := gbAcConfig;
  cboSpeedTolerance.SetBounds(80, 298, 80, 24);
  cboSpeedTolerance.Style := csDropDownList;
  cboSpeedTolerance.Items.Add('1 (最严)');
  cboSpeedTolerance.Items.Add('2');
  cboSpeedTolerance.Items.Add('3');
  cboSpeedTolerance.Items.Add('4');
  cboSpeedTolerance.Items.Add('5 (均衡)');
  cboSpeedTolerance.Items.Add('6');
  cboSpeedTolerance.Items.Add('7');
  cboSpeedTolerance.Items.Add('8');
  cboSpeedTolerance.Items.Add('9');
  cboSpeedTolerance.Items.Add('10 (最松)');
  cboSpeedTolerance.ItemIndex := 4;

  lblSpeedToleranceHint := TLabel.Create(Self);
  lblSpeedToleranceHint.Parent := gbAcConfig;
  lblSpeedToleranceHint.SetBounds(170, 302, 310, 20);
  lblSpeedToleranceHint.Caption := '越大越宽松, 正常玩家被误判时可提高';
  lblSpeedToleranceHint.Font.Color := RGB(128, 128, 128);
  lblSpeedToleranceHint.Font.Size := 9;

  { 处置阈值 }
  lblSpeedThreshold := TLabel.Create(Self);
  lblSpeedThreshold.Parent := gbAcConfig;
  lblSpeedThreshold.SetBounds(12, 334, 65, 20);
  lblSpeedThreshold.Caption := '处置阈值:';

  cboSpeedThreshold := TComboBox.Create(Self);
  cboSpeedThreshold.Parent := gbAcConfig;
  cboSpeedThreshold.SetBounds(80, 330, 80, 24);
  cboSpeedThreshold.Style := csDropDownList;
  cboSpeedThreshold.Items.Add('1 次');
  cboSpeedThreshold.Items.Add('2 次');
  cboSpeedThreshold.Items.Add('3 次');
  cboSpeedThreshold.Items.Add('5 次');
  cboSpeedThreshold.Items.Add('10 次');
  cboSpeedThreshold.ItemIndex := 0;

  lblSpeedThresholdHint := TLabel.Create(Self);
  lblSpeedThresholdHint.Parent := gbAcConfig;
  lblSpeedThresholdHint.SetBounds(170, 334, 310, 20);
  lblSpeedThresholdHint.Caption := '5分钟窗口内累计异常次数达到后处置';
  lblSpeedThresholdHint.Font.Color := RGB(128, 128, 128);
  lblSpeedThresholdHint.Font.Size := 9;

  { 处置方式 }
  lblSpeedAction := TLabel.Create(Self);
  lblSpeedAction.Parent := gbAcConfig;
  lblSpeedAction.SetBounds(12, 370, 65, 20);
  lblSpeedAction.Caption := '处置方式:';

  { 处置方式: 仅警告常亮可选, 其余置灰不可勾选(避免误封) }
  rbSpeedWarn := TRadioButton.Create(Self);
  rbSpeedWarn.Parent := gbAcConfig;
  rbSpeedWarn.SetBounds(80, 368, 70, 20);
  rbSpeedWarn.Caption := '仅警告';
  rbSpeedWarn.Checked := True;

  rbSpeedKick := TRadioButton.Create(Self);
  rbSpeedKick.Parent := gbAcConfig;
  rbSpeedKick.SetBounds(165, 368, 70, 20);
  rbSpeedKick.Caption := '踢下线';
  rbSpeedKick.Enabled := False;

  rbSpeedBan := TRadioButton.Create(Self);
  rbSpeedBan.Parent := gbAcConfig;
  rbSpeedBan.SetBounds(250, 368, 70, 20);
  rbSpeedBan.Caption := '封号';
  rbSpeedBan.Enabled := False;

  rbSpeedBanMachine := TRadioButton.Create(Self);
  rbSpeedBanMachine.Parent := gbAcConfig;
  rbSpeedBanMachine.SetBounds(80, 396, 110, 20);
  rbSpeedBanMachine.Caption := '封号+机器码';
  rbSpeedBanMachine.Enabled := False;

  rbSpeedOff := TRadioButton.Create(Self);
  rbSpeedOff.Parent := gbAcConfig;
  rbSpeedOff.SetBounds(165, 396, 110, 20);
  rbSpeedOff.Caption := '关闭(仅日志)';
  rbSpeedOff.Enabled := False;

  { 白名单 }
  lblSpeedWhitelist := TLabel.Create(Self);
  lblSpeedWhitelist.Parent := gbAcConfig;
  lblSpeedWhitelist.SetBounds(12, 460, 65, 20);
  lblSpeedWhitelist.Caption := '账号白名单:';

  edtSpeedWhitelist := TEdit.Create(Self);
  edtSpeedWhitelist.Parent := gbAcConfig;
  edtSpeedWhitelist.SetBounds(80, 456, 395, 24);
  edtSpeedWhitelist.TextHint := '多个账号用英文逗号分隔, 例如: admin,gm001';

  lblSpeedWhitelistHint := TLabel.Create(Self);
  lblSpeedWhitelistHint.Parent := gbAcConfig;
  lblSpeedWhitelistHint.SetBounds(80, 482, 390, 18);
  lblSpeedWhitelistHint.Caption := '白名单内的账号不受封速检测约束(GM账号建议加入)';
  lblSpeedWhitelistHint.Font.Color := RGB(128, 128, 128);
  lblSpeedWhitelistHint.Font.Size := 9;

  { 测试 + 保存 }
  btnSpeedTest := TButton.Create(Self);
  btnSpeedTest.Parent := gbAcConfig;
  btnSpeedTest.SetBounds(80, 524, 130, 32);
  btnSpeedTest.Caption := '测试推送(网关)';
  btnSpeedTest.OnClick := btnSpeedTestClick;

  { v2.1.x 统一保存按钮: 一次保存网关/封速/挂机全部设置 }
  btnSaveAll := TButton.Create(Self);
  btnSaveAll.Parent := gbAcConfig;
  btnSaveAll.SetBounds(220, 524, 240, 32);
  btnSaveAll.Caption := '保存全部设置';
  btnSaveAll.OnClick := btnSaveAllClick;
  chkSpeedWgcKnife := TCheckBox.Create(Self);
  chkSpeedWgcKnife.Parent := gbAcConfig;
  chkSpeedWgcKnife.SetBounds(12, 422, 398, 20);  { 处置方式下方空白区, 不与白名单/误判提示重叠 }
  chkSpeedWgcKnife.Caption := '无限刀模式: 只检测移动速度(攻击/施法不检测)';
  chkSpeedWgcKnife.OnClick := chkSpeedWgcKnifeClick;
  { 误判提示: 封速检测有误判可能, 提示过多时人工到网关后台复核 }
  lblSpeedMisfireHint := TLabel.Create(Self);
  lblSpeedMisfireHint.Parent := gbAcConfig;
  lblSpeedMisfireHint.SetBounds(12, 566, 454, 40);
  lblSpeedMisfireHint.Caption :=
    '说明：封挂检测基于行为特征判定，可能存在误判。'#13#10 +
    '若某玩家被反复预警，请在封挂网关后台核查进程与截图后再判断。';
  lblSpeedMisfireHint.AutoSize := True;
  lblSpeedMisfireHint.WordWrap := True;
  lblSpeedMisfireHint.Font.Color := RGB(255, 140, 0);
  lblSpeedMisfireHint.Font.Size := 11;

  { 鍏充簬 }
  { 关于 }
  btnAbout := TButton.Create(Self);
  btnAbout.Parent := gbAuthConfig;
  btnAbout.SetBounds(361, 148, 62, 26);
  btnAbout.Caption := '关于';
  btnAbout.OnClick := btnAboutClick;
  NormalizeFieldFonts(Self);
  lblHint.Font.Style := [fsBold];
  lblSpeedSec.Font.Style := [fsBold];
  lblNotice2.Font.Style := [fsBold];

  RefreshUI;
  RefreshAcUI;
  RefreshSpeedUI;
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
  { v2.0.43: 记录/巡航共用一个地图黑名单; 老配置两边都有值时合并显示 }
  if (Trim(RecordBlacklistText) <> '') and (Trim(BlockedMapsText) <> '') and
     (Trim(RecordBlacklistText) <> Trim(BlockedMapsText)) then
    edtRecBlacklist.Text := RecordBlacklistText + ',' + BlockedMapsText
  else if Trim(RecordBlacklistText) <> '' then
    edtRecBlacklist.Text := RecordBlacklistText
  else
    edtRecBlacklist.Text := BlockedMapsText;
  { 区服名每次打开窗体重新提取(引擎可能已重载配置, 或上次提取失败) }
  g_ServerName := GetEngineServerName;
  RefreshAcUI;
  RefreshSpeedUI;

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
    lblStatus.Caption := '已激活，无需再次输入 CDK';
    lblStatus.Font.Color := RGB(0, 128, 0);
    edtCDK.Visible := False;
    btnVerify.Visible := False;
    btnCancel.Left := 94;// 激活态: 关闭+检测升级两键居中(435宽)
    btnCheckUpdate.Left := 206;
  end
  else
  begin
    lblStatus.Caption := '请输入 CDK 进行激活';
    lblStatus.Font.Color := RGB(0, 0, 0);
    edtCDK.Visible := True;
    edtCDK.Text := '';
    btnVerify.Visible := True;
    btnVerify.Left := 31;// 未激活: 验证/关闭/升级三键居中(435宽)
    btnCancel.Left := 158;
    btnCheckUpdate.Left := 253;
  end;
end;

procedure TAuthForm.btnCancelClick(Sender: TObject);
begin
  Close;
end;

{ 封挂网关设置区显示: 界面只显示网关IP(端口固定25701不显示),
开关可编辑, 区服名只读显示引擎提取结果。
未激活时整组禁用(灰色不可操作), 激活后方可调整 }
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
  { 控件可用性随激活状态: 激活前禁止调整封挂网关设置 }
  edtAcGateway.Enabled := FIsAuthOK;
  edtAcToken.Enabled := FIsAuthOK;
  chkAcEnabled.Enabled := FIsAuthOK;
  btnSaveAll.Enabled := FIsAuthOK;

  { g_AcGateway内部格式为 IP:25701, 界面只回显IP部分 }
  edtAcGateway.Text := Copy(g_AcGateway, 1, Pos(':', g_AcGateway + ':') - 1);
  edtAcToken.Text := g_AcToken;
  chkAcEnabled.Checked := g_AcEnabled;
  if not FIsAuthOK then
  begin
    { 未激活: 设置区整体置灰提示 }
    edtAcGateway.TextHint := '';
    lblAcServerHint.Caption := '激活后才可调整封挂网关设置';
    edtAcServer.Text := '';
  end
  else
  begin
    lblAcServerHint.Caption := '自动从引擎 !Setup.txt 提取(与<$SERVERNAME>同源), 无需手动填写';
    if g_ServerName <> '' then
    begin
      edtAcServer.Text := g_ServerName;
      edtAcServer.Font.Color := RGB(0, 128, 0);
    end
    else
    begin
      edtAcServer.Text := '(提取失败, 详见 auth_debug.log)';
      edtAcServer.Font.Color := RGB(200, 0, 0);
    end;
  end;
end;

{ 根据当前全局变量回显封速界面; 激活前整体禁用 }
procedure TAuthForm.RefreshSpeedUI;
var
TolIdx, ThrIdx: Integer;
WlList: TArray<string>;
I: Integer;
WlText: string;
begin
  { 整体可用性: 未激活 + 封挂校验全局关闭时禁用 }
  rgpSpeedPreset.Enabled:= FIsAuthOK and g_AcEnabled;
  cboSpeedTolerance.Enabled := FIsAuthOK and g_AcEnabled;
  cboSpeedThreshold.Enabled := FIsAuthOK and g_AcEnabled;
  rbSpeedWarn.Enabled := FIsAuthOK and g_AcEnabled;
  rbSpeedWarn.Checked := True; { 仅警告常亮; 其余选项保持置灰不可勾选 }
  edtSpeedWhitelist.Enabled := FIsAuthOK and g_AcEnabled;
  btnSpeedTest.Enabled:= FIsAuthOK;{ 测试不需要封速开关开 }
  chkSpeedWgcKnife.Enabled := FIsAuthOK and g_AcEnabled;
  chkSpeedWgcKnife.OnClick := nil;                       { v1.4.49: 回显不触发保存弹窗(Checked赋值会触发OnClick) }
  chkSpeedWgcKnife.Checked  := g_SpeedWgcKnife;
  chkSpeedWgcKnife.OnClick  := chkSpeedWgcKnifeClick;



  { 宽容度映射 1..10 -> ItemIndex 0..9 }
  TolIdx := g_SpeedTolerance - 1;
  if TolIdx < 0 then TolIdx := 0;
  if TolIdx > 9 then TolIdx := 9;
  cboSpeedTolerance.ItemIndex := TolIdx;

  { 处置阈值映射: 1->0, 2->1, 3->2, 5->3, 10->4 }
  case g_SpeedThreshold of
    1:ThrIdx := 0;
    2:ThrIdx := 1;
    3:ThrIdx := 2;
    5:ThrIdx := 3;
    10: ThrIdx := 4;
    else  ThrIdx := 0;
  end;
  cboSpeedThreshold.ItemIndex := ThrIdx;

  { 处置方式: 仅警告必选, 始终为0; 踢/封选项已置灰不可用 }
  rbSpeedWarn.Checked := True;


  { 白名单: 从 g_SpeedWhitelist 拼成逗号分隔字符串回显 }
  WlText := '';
  if g_SpeedWhitelist <> nil then
  begin
    WlList := g_SpeedWhitelist.Keys.ToArray;
    for I := 0 to High(WlList) do
    begin
      if WlText <> '' then WlText := WlText + ',';
      WlText := WlText + WlList[I];
    end;
  end;
  edtSpeedWhitelist.Text := WlText;
end;

{ 预设策略切换: 严格/均衡/宽松 -> 把默认参数塞进界面控件 }
procedure TAuthForm.ApplyPreset(const PresetIdx: Integer);
begin
  case PresetIdx of
    0:{ 严格: 宽容度=3, 阈值=1 }
    begin
      cboSpeedTolerance.ItemIndex := 2; { 3 }
      cboSpeedThreshold.ItemIndex := 0; { 1 }
    end;
    1:{ 均衡: 宽容度=5, 阈值=1 }
    begin
      cboSpeedTolerance.ItemIndex := 4; { 5 }
      cboSpeedThreshold.ItemIndex := 0; { 1 }
    end;
    2:{ 宽松: 宽容度=8, 阈值=3 }
    begin
      cboSpeedTolerance.ItemIndex := 7; { 8 }
      cboSpeedThreshold.ItemIndex := 2; { 3 }
    end;
  end;
end;

procedure TAuthForm.rgpSpeedPresetClick(Sender: TObject);
begin
  ApplyPreset(rgpSpeedPreset.ItemIndex);
end;

{ 测试封速推送: 发送 settings_test 虚拟报文, 成功/失败弹窗提示 }
procedure TAuthForm.btnSpeedTestClick(Sender: TObject);
var
ErrMsg: string;
OK: Boolean;
begin
  btnSpeedTest.Enabled := False;
  try
    OK := TestSpeedGatewayPost(ErrMsg);
    if OK then
    ShowMessage('封速网关测试成功！'#13#10'网关已返回 code=0, 通道正常。')
    else
    begin
      if ErrMsg = '' then ErrMsg := '未知错误';
      ShowMessage('封速网关测试失败！'#13#10'原因: ' + ErrMsg + #13#10#13#10 +
      '请检查：'#13#10 +
      '1. 上方"网关IP"是否填对'#13#10 +
      '2. 上方"Token"是否与网关一致'#13#10 +
      '3. 网关 AntiCheatService.exe 是否已启动');
    end;
  finally
    btnSpeedTest.Enabled := True;
  end;
end;

{ 保存封速设置: 读取界面值 -> 调用 SaveSpeedConfig 落加密ini }
{ v2.1.x 统一保存: 一次把网关/封速/挂机全部设置写入加密ini(中心化RewriteAllConfig),
  取代原3个保存按钮, 避免各模块独立写配置互相踩踏(如保存巡航把无限刀冲掉) }
procedure TAuthForm.btnSaveAllClick(Sender: TObject);
var
  IP, ItemName, Whitelist: string;
  i: Integer;
  b: Byte;
  ItemCount, CurKind, Tolerance, Threshold: Integer;
  CurMin: Int64;
  Wgc: Boolean;
begin
  { v2.0.40: 未激活禁止保存(控件已置灰, 此为兜底) }
  if not FIsAuthOK then Exit;

  { 1) 网关IP/Token/开关(校验与旧btnSaveAcClick一致) }
  IP := Trim(edtAcGateway.Text);
  if IP = '' then
  begin
    ShowMessage('网关IP不能为空！');
    Exit;
  end;
  if (Pos(':', IP) > 0) or (Pos('://', IP) > 0) then
  begin
    ShowMessage('只需填写网关IP, 不要带端口(端口固定为25701)'#13#10'例如: 127.0.0.1');
    Exit;
  end;
  for i := 1 to Length(IP) do
  begin
    b := Ord(IP[i]);
    if not (((b >= Ord('0')) and (b <= Ord('9'))) or (IP[i] = '.')) then
  begin
    ShowMessage('网关IP格式不正确, 例如: 127.0.0.1');
    Exit;
  end;
end;

  { 2) 封速参数(界面直读) }
  Tolerance := cboSpeedTolerance.ItemIndex + 1; { 0..9 -> 1..10 }
  case cboSpeedThreshold.ItemIndex of
    0: Threshold := 1;
    1: Threshold := 2;
    2: Threshold := 3;
    3: Threshold := 5;
    4: Threshold := 10;
    else  Threshold := 1;
  end;
  Whitelist := Trim(edtSpeedWhitelist.Text);
  Wgc := chkSpeedWgcKnife.Checked;   { 无限刀直接读勾选框, 保存巡航也不会丢 }

  { 3) 巡航参数(界面直读) }
  ItemName := Trim(edtCruiseItem.Text);
  ItemCount := StrToIntDef(Trim(edtCruiseItemCount.Text), 0);
  if (ItemName <> '') and (ItemCount < 0) then ItemCount := 0;
  CurKind := cboCruiseCurKind.ItemIndex;
  if CurKind < 0 then CurKind := 0;
  CurMin := StrToInt64Def(Trim(edtCruiseCurMin.Text), 0);
  if CurMin < 0 then CurMin := 0;

  { 4) v2.0.43: 三节一次落盘; 地图黑名单只有一份, 同一文本同时写入
    BlockedMaps(巡航禁止进入) 与 RecordBlacklist(禁止客户端记录) }
  g_AcGateway := IP + ':25701';
  g_AcEnabled := chkAcEnabled.Checked;
  g_AcToken   := Trim(edtAcToken.Text);
  g_SpeedEnabled := g_AcEnabled;
  g_SpeedTolerance := Tolerance;
  g_SpeedThreshold := Threshold;
  g_SpeedAction := 0;
  g_SpeedNotifyMode := 1;
  g_SpeedWgcKnife := Wgc;
  ParseWhitelist(Whitelist);
  try
    RewriteAllConfig(
      IP + ':25701', chkAcEnabled.Checked, Trim(edtAcToken.Text), '',
      chkAcEnabled.Checked, Tolerance, Threshold, 0, 1, Whitelist, Wgc,
      chkCruiseEnabled.Checked, ItemName, ItemCount, CurKind, CurMin,
      CruiseGetLogic, Trim(edtRecBlacklist.Text), Trim(edtRecBlacklist.Text));
    LoadCruiseConfig;   { v2.0.42: 立即应用刚写入的两个黑名单 }
  except
    on E: Exception do
    begin
      ShowMessage('保存失败: ' + E.Message);
      Exit;
    end;
  end;

  { 5) 同步内存全局(与各保存函数行为一致) + 刷新界面 }
  g_AcGateway := IP + ':25701';
  g_AcEnabled := chkAcEnabled.Checked;
  g_AcToken   := Trim(edtAcToken.Text);
  g_SpeedEnabled := g_AcEnabled;
  g_SpeedTolerance := Tolerance;
  g_SpeedThreshold := Threshold;
  g_SpeedNotifyMode := 1;
  g_SpeedWgcKnife := Wgc;
  ParseWhitelist(Whitelist);
  g_CruiseEnabled := chkCruiseEnabled.Checked;
  g_CruiseItemName := ItemName;
  g_CruiseItemCount := ItemCount;
  g_CruiseCurKind := CurKind;
  g_CruiseCurMin := CurMin;
  g_ServerName := GetEngineServerName;
  RefreshAcUI;
  RefreshSpeedUI;
  { v2.1.2: 广播封挂开关到在线客户端 — 关闭后客户端不注册/不心跳/不扫描; 开启后重新注册 }
  try
    BroadcastAcStatus;
  except
  end;
  ShowMessage('全部设置已保存!'#13#10#13#10 +
    '封挂校验: ' + IfThen(chkAcEnabled.Checked, '启用', '停用') + #13#10 +
    '无限刀:   ' + IfThen(Wgc, '开启', '关闭') + #13#10 +
    '巡航挂机: ' + IfThen(chkCruiseEnabled.Checked, '启用', '停用'));
end;
procedure TAuthForm.DoSaveSpeedSettings;
var
  Enabled: Boolean;
  Tolerance, Threshold, Action, Notify: Integer;
  Whitelist: string;
begin
  Enabled := g_AcEnabled;  { 绑定顶部启用封挂校验 }
  Tolerance := cboSpeedTolerance.ItemIndex + 1; { 0..9 -> 1..10 }
  case cboSpeedThreshold.ItemIndex of
    0: Threshold := 1;
    1: Threshold := 2;
    2: Threshold := 3;
    3: Threshold := 5;
    4: Threshold := 10;
    else  Threshold := 1;
  end;
  Action := 0;{ 强制仅警告 }
  Notify := 1;{ 默认推送到封挂网关 }
  Whitelist := Trim(edtSpeedWhitelist.Text);

  try
    SaveSpeedConfig(Enabled, Tolerance, Threshold, Action, Notify, Whitelist);
  except
    on E: Exception do
    begin
      ShowMessage('保存失败: ' + E.Message);
      Exit;
    end;
  end;

  { 保存后重新同步界面, 同时让封挂网关区也刷新(确保区服名新鲜) }
  g_ServerName := GetEngineServerName;
  RefreshAcUI;
  RefreshSpeedUI;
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

{ v1.0.7 手动检查更新: 改成与网关一致的两步式弹窗。
步骤1: 弹出对话框展示"本地版本/远端版本/更新说明", 点击"确认升级"再进入步骤2
步骤2: 显示进度条实时下载→换入, 完成后提示"重启M2生效" }
procedure TAuthForm.btnCheckUpdateClick(Sender: TObject);
begin
  if Trim(g_ActiveCDK) = '' then
  begin
    ShowMessage('请先激活CDK后再检查更新');
    Exit;
  end;
  if FUpdBusy or (FUpdDlg <> nil) then Exit;
  SyncPubKeysFromGateway;
  ShowM2UpdateDialog;
end;

procedure TAuthForm.FUpdCloseClick(Sender: TObject);
begin
  if FUpdDlg <> nil then FUpdDlg.Close;
end;

procedure TAuthForm.UpdDlgClose(Sender: TObject; var Action: TCloseAction);
begin
  if FUpdBusy then
  Action := caNone
  else
  begin
    Action := caFree;
    FUpdDlg := nil;
  end;
end;

{ 点击"确认升级"后: 显示进度条, 后台线程下载→校验→换入 }
procedure TAuthForm.FUpdGoClick(Sender: TObject);
begin
  if FUpdBusy then Exit;
  FUpdBusy := True;
  FUpdGo.Enabled := False;
  FUpdDiag.Visible := False;
  FUpdDiag.Caption := '';
  FUpdProgress.Visible := True;
  FUpdProgress.Position := 0;
  FUpdRemote.Caption := '正在下载更新包...';
  TThread.CreateAnonymousThread(
  procedure
  var
  OK: Boolean;
  begin
    OK := PluginUpdate_Apply(FUpdInfo);
    TThread.Queue(nil,
    procedure
    begin
      if FUpdDlg = nil then Exit;
      FUpdProgress.Visible := False;
      if OK then
      begin
        FUpdApplied := True;
        FUpdRemote.Caption := Format('已更新到 v%s (重启M2生效)', [FUpdInfo.VersionText]);
        FUpdGo.Caption := '完成';
        FUpdGo.Enabled := True;
        FUpdGo.OnClick := FUpdCloseClick; { 完成后点击=关闭 }
      end
      else
      begin
        FUpdRemote.Caption := '下载或校验失败, 请重试';
        FUpdDiag.Caption := '【诊断】' + g_UpdateNote + '。请核对后台配置(MD5/大小/URL)与实际上传文件一致。';
        FUpdDiag.Visible := True;
        FUpdGo.Enabled := True;
      end;
      FUpdBusy := False;
      RefreshUpdateUI;
    end);
  end).Start;
end;

{ 第一步: 展示本地版本 vs 最新版本 + 更新说明(仿网关MainForm.ShowUpdateDialog布局) }
procedure TAuthForm.btnAboutClick(Sender: TObject);
begin
  ShowAboutDialog;
end;

procedure TAuthForm.ShowAboutDialog;
var
  F: TForm;
  Memo: TMemo;
  Btn: TButton;
begin
  F := TForm.Create(Self);
  F.Caption := '关于 - 擎天反挂M2模块';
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
  Memo.Font.Size := 9;
  Memo.Lines.Add('【特别提示】');
  Memo.Lines.Add('在下载、安装或使用"擎天反挂软件监控系统"(以下简称"本软件")之前，' +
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
  Memo.Lines.Add('版本: v' + M2PLUGIN_VERSION_TEXT);
  Btn := TButton.Create(F);
  Btn.Parent := F;
  Btn.SetBounds(220, 430, 100, 30);
  Btn.Caption := '确定';
  Btn.ModalResult := mrOk;
  F.ShowModal;
  F.Free;
end;

procedure TAuthForm.ShowM2UpdateDialog;
var
CloseBtn: TButton;
Lbl: TLabel;
begin
  if FUpdBusy or (FUpdDlg <> nil) then Exit;
  FUpdBusy := True;
  FUpdApplied := False;
  FUpdDlg := TForm.Create(Self);
  FUpdDlg.Caption := '检测升级';
  FUpdDlg.Width := 460;
  FUpdDlg.Height := 340;
  FUpdDlg.Position := poOwnerFormCenter;
  FUpdDlg.BorderStyle := bsDialog;
  FUpdDlg.FormStyle := fsStayOnTop;
  FUpdDlg.OnClose := UpdDlgClose;

  Lbl := TLabel.Create(FUpdDlg);
  Lbl.Parent := FUpdDlg;
  Lbl.SetBounds(20, 16, 400, 22);
  Lbl.Caption := '本地插件版本: v' + M2PLUGIN_VERSION_TEXT;
  Lbl.Font.Size := 11;
  Lbl.Font.Style := [fsBold];
  FUpdLocal := Lbl;

  FUpdRemote := TLabel.Create(FUpdDlg);
  FUpdRemote.Parent := FUpdDlg;
  FUpdRemote.SetBounds(20, 44, 400, 22);
  FUpdRemote.Caption := '最新版本: 检查中...';
  FUpdRemote.Font.Size := 11;

  FUpdNote := TLabel.Create(FUpdDlg);
  FUpdNote.Parent := FUpdDlg;
  FUpdNote.AutoSize := False; { 防止宽度塌陷为竖排(同网关修复) }
  FUpdNote.SetBounds(20, 74, 400, 66);
  FUpdNote.Caption := '';
  FUpdNote.WordWrap := True;
  FUpdNote.Font.Size := 10;

  FUpdDiag := TLabel.Create(FUpdDlg);
  FUpdDiag.Parent := FUpdDlg;
  FUpdDiag.AutoSize := False;
  FUpdDiag.SetBounds(20, 146, 400, 78);
  FUpdDiag.Caption := '';
  FUpdDiag.WordWrap := True;
  FUpdDiag.Font.Size := 9;
  FUpdDiag.Font.Color := clRed;
  FUpdDiag.Visible := False;

  FUpdProgress := TProgressBar.Create(FUpdDlg);
  FUpdProgress.Parent := FUpdDlg;
  FUpdProgress.SetBounds(20, 236, 400, 20);
  FUpdProgress.Visible := False;

  FUpdGo := TButton.Create(FUpdDlg);
  FUpdGo.Parent := FUpdDlg;
  FUpdGo.SetBounds(120, 268, 100, 30);
  FUpdGo.Caption := '确认升级';
  FUpdGo.Visible := False;
  FUpdGo.OnClick := FUpdGoClick;

  CloseBtn := TButton.Create(FUpdDlg);
  CloseBtn.Parent := FUpdDlg;
  CloseBtn.SetBounds(240, 268, 100, 30);
  CloseBtn.Caption := '关闭';
  CloseBtn.OnClick := FUpdCloseClick;

  FUpdDlg.Show;
  FUpdDlg.Repaint;

  { 后台线程检查更新, 结果通过Queue回填 }
  TThread.CreateAnonymousThread(
  procedure
  var
  Info: TPluginUpdateInfo;
  begin
    Info := PluginUpdate_Check;
    FUpdInfo := Info;
    TThread.Queue(nil,
    procedure
    begin
      if FUpdDlg = nil then Exit;
      if not Info.HasUpdate then
      begin
        FUpdRemote.Caption := Info.FailReason;
        FUpdNote.Caption := '';
        FUpdBusy := False;
        Exit;
      end;
      FUpdRemote.Caption := Format('最新版本: v%s%s',
      [Info.VersionText, IfThen(Info.Force, '[强制更新]', '')]);
      if Info.ReleaseNote <> '' then
      FUpdNote.Caption := '更新说明: ' + Info.ReleaseNote
      else
      FUpdNote.Caption := '(无更新说明)';
      FUpdGo.Visible := True;
      if Info.Force then
      begin
        { 强制更新: 禁用关闭按钮, 自动开始下载 }
        CloseBtn.Enabled := False;
        FUpdGoClick(nil);
      end;
      FUpdBusy := False;
    end);
  end).Start;
end;

{ 下载进度回调: 刷新弹窗进度条与文字。仅在btnCheckUpdateClick执行期间被引用,
与下载同处UI线程, 无跨线程风险。 }
procedure TAuthForm.DlUIProgress(const AText: string; APct: Integer);
begin
  if FProgForm = nil then Exit;
  FProgLbl.Caption := AText;
  FProgPB.Position := APct;
  FProgLbl.Repaint;
  FProgPB.Repaint;
end;

procedure TAuthForm.RefreshUpdateUI;
begin
  if g_UpdateAvailable then
    lblUpdateInfo.Caption := g_UpdateNote
  else
    lblUpdateInfo.Caption := Format('插件版本: v%s (已是最新)', [M2PLUGIN_VERSION_TEXT]);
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
    { 激活成功: 解锁封挂网关设置区 + 封速设置区 }
    RefreshAcUI;
    RefreshSpeedUI;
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
    SetDlUIBridge(nil); { 窗体销毁后清空跳板引用, 防悬挂指针 }
    frm.Free;
  end;
end;

{ ==== v1.0.5 下载进度跳板 ==== }
var
G_DlBridgeForm: TAuthForm = nil;

procedure SetDlUIBridge(AForm: TAuthForm);
begin
  G_DlBridgeForm := AForm;
  if AForm <> nil then
  g_DlUIUpdate := DlUIProgressBridge
  else
  g_DlUIUpdate := nil;
end;

procedure DlUIProgressBridge(const AText: string; APct: Integer);
begin
  if G_DlBridgeForm <> nil then
  G_DlBridgeForm.DlUIProgress(AText, APct);
end;

procedure TAuthForm.chkSpeedWgcKnifeClick(Sender: TObject);
begin
  g_SpeedWgcKnife := chkSpeedWgcKnife.Checked;
  DoSaveSpeedSettings;  { v1.4.50: 勾选即保存但不弹窗(弹窗仅由"保存封速设置"按钮触发) }
end;

end.
