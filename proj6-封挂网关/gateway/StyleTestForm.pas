unit StyleTestForm;

{ VCL Styles 兼容性测试窗体：纯代码建控件，靠空 DFM 让 Application.CreateForm 可用 }

{$R *.dfm}

interface

uses
  Vcl.Forms, Vcl.Controls, Vcl.StdCtrls, Vcl.ExtCtrls, Vcl.ComCtrls, Vcl.Themes,
  System.Classes, System.SysUtils, Vcl.Graphics, System.UITypes;

type
  TStyleTestForm = class(TForm)
  private
    FLabel: TLabel;
    FCombo: TComboBox;
    procedure DoBtnClick(Sender: TObject);
    procedure DoStyleChange(Sender: TObject);
    procedure DoSaveShot(Sender: TObject);
    procedure BuildUI;
  public
    constructor Create(AOwner: TComponent); override;
    procedure SaveShot;
  end;

var
  FrmStyleTest: TStyleTestForm;

implementation

constructor TStyleTestForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  BuildUI;
end;

procedure TStyleTestForm.BuildUI;
var
  B: TButton;
  i: Integer;
  P: TPanel;
  PC: TPageControl;
  TS: TTabSheet;
begin
  Caption := 'VCL Styles 兼容性测试  —  下拉框切换皮肤，看下面控件是否跟着变';
  Width := 900;
  Height := 620;
  Position := poScreenCenter;

  FLabel := TLabel.Create(Self);
  FLabel.Parent := Self;
  FLabel.SetBounds(16, 14, 640, 26);
  FLabel.Caption := '当前样式: ' + TStyleManager.ActiveStyle.Name;
  FLabel.Font.Size := 11;

  { 皮肤切换下拉框 }
  FCombo := TComboBox.Create(Self);
  FCombo.Parent := Self;
  FCombo.SetBounds(668, 12, 214, 26);
  FCombo.Style := csDropDownList;
  FCombo.Font.Size := 10;
  for i := 0 to High(TStyleManager.StyleNames) do
    FCombo.Items.Add(TStyleManager.StyleNames[i]);
  FCombo.ItemIndex := FCombo.Items.IndexOf(TStyleManager.ActiveStyle.Name);
  FCombo.OnChange := DoStyleChange;

  { 保存当前样式截图（用户手动触发） }
  B := TButton.Create(Self);
  B.Parent := Self;
  B.SetBounds(690, 54, 192, 40);
  B.Caption := '保存当前样式截图';
  B.OnClick := DoSaveShot;

  { 一排普通按钮：看皮肤如何绘制 TButton }
  for i := 0 to 4 do
  begin
    B := TButton.Create(Self);
    B.Parent := Self;
    B.SetBounds(16 + i * 172, 54, 152, 40);
    B.Caption := '按钮' + IntToStr(i + 1);
    B.OnClick := DoBtnClick;
    if i = 1 then B.Font.Color := clRed;
    if i = 2 then B.Font.Style := [fsBold];
  end;

  { 一排文字色按钮：检查 Font.Color 在皮肤下是否被覆盖 }
  for i := 0 to 2 do
  begin
    B := TButton.Create(Self);
    B.Parent := Self;
    B.SetBounds(16 + i * 220, 112, 200, 40);
    B.Caption := '彩色字按钮' + IntToStr(i + 1);
    B.OnClick := DoBtnClick;
    if i = 0 then B.Font.Color := clBlue;
    if i = 1 then B.Font.Color := clGreen;
    if i = 2 then B.Font.Color := clPurple;
  end;

  { 【新增·关键对照】完全复刻网关按钮规格: 110x34 + YaHeiUI 9号 + Bold + ParentFont=False }
  for i := 0 to 6 do
  begin
    B := TButton.Create(Self);
    B.Parent := Self;
    B.SetBounds(16 + i * 122, 160, 110, 34);
    B.Caption := '网关规格' + IntToStr(i + 1);
    B.Font.Name := 'Microsoft YaHei UI';
    B.Font.Size := 9;
    B.Font.Style := [fsBold];
    B.ParentFont := False;
    B.OnClick := DoBtnClick;
  end;

  { 同规格但不设字体: 单独看尺寸的影响 }
  for i := 0 to 3 do
  begin
    B := TButton.Create(Self);
    B.Parent := Self;
    B.SetBounds(16 + i * 122, 202, 110, 34);
    B.Caption := '小尺寸' + IntToStr(i + 1);
    B.OnClick := DoBtnClick;
  end;

  { 大尺寸同字体: 单独看字体的影响 }
  for i := 0 to 3 do
  begin
    B := TButton.Create(Self);
    B.Parent := Self;
    B.SetBounds(16 + i * 220, 244, 200, 44);
    B.Caption := '大尺寸+YaHei' + IntToStr(i + 1);
    B.Font.Name := 'Microsoft YaHei UI';
    B.Font.Size := 9;
    B.Font.Style := [fsBold];
    B.ParentFont := False;
    B.OnClick := DoBtnClick;
  end;

  { 面板 + 列表样式控制：看背景/边框是否被皮肤接管 }
  P := TPanel.Create(Self);
  P.Parent := Self;
  P.SetBounds(16, 380, 500, 48);
  P.Caption := ' TPanel — 检查皮肤是否接管背景与边框 ';
  P.Font.Size := 10;

  with TListBox.Create(Self) do
  begin
    Parent := Self;
    SetBounds(532, 380, 350, 116);
    Items.Add('列表项 1 — ListBox');
    Items.Add('列表项 2');
    Items.Add('列表项 3 (选中行看突出色)');
    ItemIndex := 2;
    Font.Size := 10;
  end;

  with TEdit.Create(Self) do
  begin
    Parent := Self;
    SetBounds(16, 440, 500, 26);
    Text := '编辑框 — 检查皮肤输入框样式';
    Font.Size := 10;
  end;

  with TCheckBox.Create(Self) do
  begin
    Parent := Self;
    SetBounds(16, 424, 240, 24);
    Caption := '复选框 — 检查皮肤勾选样式';
    Checked := True;
  end;

  with TRadioButton.Create(Self) do
  begin
    Parent := Self;
    SetBounds(270, 424, 240, 24);
    Caption := '单选框 — 检查皮肤圆点样式';
    Checked := True;
  end;

  { 【决定性对照】复刻网关工具栏的两种写法, 验证"父容器设 Color"是否毁掉按钮皮肤。
    左组 = 修复前的网关写法: 容器 ParentColor=False + Color=自定义色
    右组 = 修复后的网关写法: 容器 ParentBackground=True + ParentColor=True, 不设 Color }
  P := TPanel.Create(Self);
  P.Parent := Self;
  P.SetBounds(16, 300, 410, 66);
  P.BevelOuter := bvNone;
  P.ParentColor := False;
  P.Color := $F5F3EE;          { 自定义色 —— 修复前写法 }
  P.Caption := '';
  P.Font.Size := 10;
  with TLabel.Create(Self) do
  begin
    Parent := P;
    SetBounds(4, 2, 400, 16);
    Caption := 'A 组: 容器设了 Color (修复前写法)';
    Font.Size := 9;
    Font.Style := [fsBold];
  end;
  for i := 0 to 2 do
  begin
    B := TButton.Create(Self);
    B.Parent := P;
    B.SetBounds(8 + i * 130, 22, 120, 34);
    B.Caption := 'A按钮' + IntToStr(i + 1);
    B.Font.Name := 'Microsoft YaHei UI';
    B.Font.Size := 9;
    B.ParentFont := False;
  end;

  P := TPanel.Create(Self);
  P.Parent := Self;
  P.SetBounds(440, 300, 442, 66);
  P.BevelOuter := bvNone;
  P.ParentBackground := True;
  P.ParentColor := True;       { 不设 Color —— 修复后写法 }
  P.Caption := '';
  P.Font.Size := 10;
  with TLabel.Create(Self) do
  begin
    Parent := P;
    SetBounds(4, 2, 430, 16);
    Caption := 'B 组: 容器不设 Color (修复后写法)';
    Font.Size := 9;
    Font.Style := [fsBold];
  end;
  for i := 0 to 2 do
  begin
    B := TButton.Create(Self);
    B.Parent := P;
    B.SetBounds(8 + i * 142, 22, 130, 34);
    B.Caption := 'B按钮' + IntToStr(i + 1);
    B.Font.Name := 'Microsoft YaHei UI';
    B.Font.Size := 9;
    B.ParentFont := False;
  end;

  { 页签，模拟真实业务控件 }
  PC := TPageControl.Create(Self);
  PC.Parent := Self;
  PC.SetBounds(16, 508, 866, 70);
  TS := TTabSheet.Create(PC);
  TS.PageControl := PC;
  TS.Caption := '页签一';
end;

procedure TStyleTestForm.DoStyleChange(Sender: TObject);
begin
  if FCombo.ItemIndex < 0 then Exit;
  TStyleManager.SetStyle(FCombo.Items[FCombo.ItemIndex]);
  FLabel.Caption := '当前样式: ' + TStyleManager.ActiveStyle.Name;
  Caption := 'VCL Styles 兼容性测试  —  ' + TStyleManager.ActiveStyle.Name;
end;

procedure TStyleTestForm.DoBtnClick(Sender: TObject);
begin
  FLabel.Caption := '点击: ' + (Sender as TButton).Caption +
                    '  /  样式: ' + TStyleManager.ActiveStyle.Name;
end;

procedure TStyleTestForm.DoSaveShot(Sender: TObject);
begin
  try
    SaveShot;
    FLabel.Caption := '已保存截图到 exe 同目录 (shot_*.bmp)';
  except
    on E: Exception do
      FLabel.Caption := '保存截图失败: ' + E.ClassName + ' ' + E.Message;
  end;
end;

{ 用 PaintTo 把窗体画到 BMP（比 PrintWindow 可靠，能抓到皮肤自绘内容） }
procedure TStyleTestForm.SaveShot;
var
  Bmp: TBitmap;
  P: string;
begin
  Bmp := TBitmap.Create;
  try
    Bmp.Width := ClientWidth;
    Bmp.Height := ClientHeight;
    Bmp.PixelFormat := pf32bit;
    PaintTo(Bmp.Canvas.Handle, 0, 0);
    P := ExtractFilePath(ParamStr(0)) + 'shot_' + TStyleManager.ActiveStyle.Name + '.bmp';
    P := StringReplace(P, ' ', '_', [rfReplaceAll]);
    Bmp.SaveToFile(P);
  finally
    Bmp.Free;
  end;
end;

end.
