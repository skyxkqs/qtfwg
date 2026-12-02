unit uTheme;

{ 擎天反外挂封挂网关 - 主题样式单元 (v2.3.0 皮肤模式)

  v2.3.0 起改为 "VCL Styles 皮肤优先" 架构:
    - 界面外观(背景/边框/按钮/列表/输入框)全部交给 VCL Styles 皮肤
      (Cyan Night, 资源名 STYLE_CYAN, 内嵌在 exe 中)。
    - 本单元不再给控件设置 Color / Brush / Pen, 只负责:
        1. 加载并应用内嵌皮肤 (LoadEmbeddedStyle)
        2. 统一设置字体名/字号/样式 (皮肤不管字体)
        3. 为皮肤覆盖不到的元素保留极少量中性色常量
    - 关键: 一旦给控件设了 Color, 皮肤绘制就会被盖掉或产生冲突
      (v2.2.3 方案C 按钮隐身即由此而来), 所以这里的 ApplyXxx 一律
      保持为空壳或只设字体, 不得再写 .Color :=。

  皮肤内部名: 'Emerald Light Slate' (文件名 EmeraldLightSlate.vsf,
  名字带空格, 这是 VCL Styles 的命名规则, 不能用文件名去 SetStyle)。 }

interface

uses
  Vcl.Controls, Vcl.StdCtrls, Vcl.ComCtrls, Vcl.ExtCtrls, Vcl.Graphics,
  System.UITypes, System.Classes, Winapi.Windows,
  { 皮肤加载实现 (LoadFromStream) 在 Vcl.Styles, 类声明在 Vcl.Themes,
    两个都必须 uses; 且必须放在 interface 段, 否则函数的静态方法不可见。 }
  Vcl.Themes, Vcl.Styles;

{ ========== 皮肤资源 ========== }
const
  STYLE_RES_NAME   = 'STYLE_CYAN';    // rc 里的 VCLSTYLE 资源名
  STYLE_INTERNAL   = 'Cyan Night';    // 皮肤内部名(SetStyle 用)

{ ========== 字体 (皮肤不管字体, 由这里统一) ==========
  v2.2.8: FONT_SIZE_* 由 const 改为 var —— 支持"界面字号缩放"。
  用户反映字太小看不清, 通过 SetUiFontScale(百分比) 整体放大字号。
  必须在任何窗体创建前调用(建议 dpr 里 CreateForm 之前)。
  ⚠ 由于改成变量, interface 里带默认参数的过程不能再用它当默认值
    (Delphi 默认参数要求编译期常量), 故默认值改用字面量 10/9/12。 }
var
  FONT_UI       : string = 'Microsoft YaHei UI';
  FONT_MONO     : string = 'Consolas';
  FONT_SIZE_SM  : Integer = 9;
  FONT_SIZE_MD  : Integer = 10;
  FONT_SIZE_LG  : Integer = 12;
  FONT_SIZE_XL  : Integer = 14;

{ 设置界面字号缩放。Percent: 100=原始, 125=放大25%, 150=放大50%。
  允许范围 80~200, 超出自动夹紧。返回实际生效的百分比。
  注意: 只改字号不改控件尺寸 —— 各窗体布局按 AutoSize/自适应设计,
  字号变大后文字仍可完整显示(窗口若不适应可自行拉大)。 }
function SetUiFontScale(Percent: Integer): Integer;
{ 读取当前缩放百分比 }
function GetUiFontScale: Integer;

{ ========== 保留色 (仅用于皮肤明确覆盖不到的元素, 尽量少用) ========== }
const
  { 强调色: 与 Emerald Light Slate 的绿色主调呼应 }
  CLR_ACCENT       = $6E8E1E;  // #1E8E6E  青绿 (与皮肤同色系)
  CLR_ACCENT_DARK  = $565F0F;  // #0F5F56  深青绿
  CLR_BORDER       = $D9D0C9;  // #C9D0D9  中性边框 (皮肤未画到的分隔)

  { 两个兼容别名: 老代码若还有引用, 指向同一中性色, 不产生视觉冲突 }
  CLR_SEPARATOR    = $D9D0C9;
  CLR_BORDER_LIGHT = $E8E3DE;

  { ---- 以下为兼容别名: 老窗体代码仍在引用, 指向中性值 ----
    皮肤模式下令这些赋值无害化(接近窗体底色), 避免与新皮肤打架。
    后续可逐步清理各窗体对这些常量的引用。 }
  CLR_BG_DARKEST   = $E9E4DC;  // #DCE4E9 浅灰蓝衬底(横幅底色, 比皮肤面板深一档以显出层次)
  CLR_BG_DARK      = $F5F3EE;  // #EEF3F5 皮肤面板同色
  CLR_BG_PANEL     = $FFFFFF;
  CLR_BG_CARD      = $FFFFFF;
  CLR_BG_INPUT     = $FFFFFF;
  CLR_TEXT_PRIMARY = $2E2A24;  // #242A2E 近黑 (浅色皮肤下可读)
  CLR_TEXT_SECOND  = $5A544E;  // #4E545A 深灰
  CLR_TEXT_MUTED   = $8A847E;  // #7E848A 中灰
  CLR_TEXT_ACCENT  = $6E8E1E;  // 同 CLR_ACCENT
  CLR_TEXT_SUCCESS = $6E8E1E;
  CLR_TEXT_DANGER  = $3A3AD9;
  CLR_TEXT_WARN    = $565F0F;

  { 按钮色别名: 皮肤模式下按语义不必再着色, 统一给同一个温和值,
    真正的按钮外观由皮肤绘制。保留以免老代码编译中断。 }
  CLR_BTN_PRIMARY = $6E8E1E;
  CLR_BTN_SUCCESS = $6E8E1E;
  CLR_BTN_DANGER  = $3A3AD9;
  CLR_BTN_WARN    = $6E8E1E;
  CLR_BTN_GRAY    = $B5B2AE;

  { 列表色别名: 交给皮肤, 保留以免编译中断 }
  CLR_LIST_BG     = $FFFFFF;
  CLR_LIST_ALT    = $F7F4F2;
  CLR_LIST_SELECT = $F7B46F;
  CLR_LIST_HEADER = $F0F1ED;
  CLR_LIST_GRID   = $E8E3DE;

  { 侧栏卡片色: 恢复历史 5 彩色相(用户要求"改回之前 5 彩那种")。
    皮肤模式下 TShape 与 TLabel.Font.Color 不受皮肤接管, 故卡片左侧强调条
    与标题文字仍可自由着色 —— 5 色相得以保留, 只把卡片背景交给皮肤。 }
  CLR_CARD_BLUE_BG    = $FFFFFF;
  CLR_CARD_BLUE_TITLE = $EB6325;  // #2563EB 品牌蓝
  CLR_CARD_AMBER_BG   = $FFFFFF;
  CLR_CARD_AMBER_TITLE= $7F9E10;  // #109E7F 青绿
  CLR_CARD_GREEN_BG   = $FFFFFF;
  CLR_CARD_GREEN_TITLE= $0677D9;  // #D97706 琥珀橙 (原深蓝#1B4EC4, 与卡1蓝太近故替换)
  CLR_CARD_PURPLE_BG  = $FFFFFF;
  CLR_CARD_PURPLE_TITLE = $3A3AD9;// #D93A3A 品红
  CLR_CARD_CYAN_BG    = $FFFFFF;
  CLR_CARD_CYAN_TITLE = $F98A4D;  // #4D8AF9 亮蓝
  CLR_CARD_RED_BG     = $FFFFFF;
  CLR_CARD_RED_TITLE  = $ED3A7C;  // #7C3AED 紫 (原中性灰#85909E, 提亮色相故替换)
  CLR_CARD_GRAY_BG    = $FFFFFF;
  CLR_CARD_GRAY_TITLE = $6A5A4E;  // #4E5A6A 深灰

{ ========== 皮肤加载 ========== }
{ 从 exe 内嵌资源加载 STYLE_RES_NAME 并 SetStyle。
  成功返回 True; 失败返回 False 并保持系统默认主题(不抛异常)。 }
function LoadEmbeddedStyle: Boolean;
{ 当前皮肤是否已生效 }
function IsSkinActive: Boolean;

{ 皮肤诊断日志: 追加写到 exe 同目录 data\skin.log。
  皮肤加载失败是静默的(界面照常显示), 只有这份日志能证明它到底成功没有。 }
procedure SkinLog(const S: string);

{ ========== 样式辅助方法 (皮肤模式: 只设字体) ========== }

procedure ApplyPanelStyle(APanel: TPanel; AColor: TColor = clNone);
procedure ApplyButtonPrimary(AButton: TButton);
procedure ApplyButtonSuccess(AButton: TButton);
procedure ApplyButtonDanger(AButton: TButton);
procedure ApplyButtonGray(AButton: TButton);
procedure ApplyButtonSmall(AButton: TButton; AColor: TColor = clNone);
procedure ApplyEditStyle(AEdit: TEdit);
procedure ApplyMemoStyle(AMemo: TMemo);
procedure ApplyListViewStyle(ALV: TListView);
procedure ApplyPageControlStyle(APage: TPageControl);
procedure ApplyStatusBarStyle(AStatus: TStatusBar);
procedure ApplyLabelPrimary(ALabel: TLabel; ASize: Integer = 10);
procedure ApplyLabelSecond(ALabel: TLabel; ASize: Integer = 9);
procedure ApplyLabelTitle(ALabel: TLabel; ASize: Integer = 12;
  AColor: TColor = clNone);
procedure AddAccentLine(AParent: TWinControl; ALeft, ATop, AWidth: Integer);
procedure AddBorderShape(AParent: TWinControl; AControl: TControl;
  AColor: TColor = clNone);

{ 清除控件上残留的手工 Color, 让皮肤完整接管 (窗体内批量调用) }
procedure ReleaseColor(AWinControl: TWinControl);

{ 皮肤模式下把容器面板恢复成"未被修改"状态。
  原理: VCL Styles 用 "ParentBackground=True 且 Color 未被显式改过"
  来判断该容器是否属于皮肤托管区域。一旦容器被设了自定义 Color,
  它内部的按钮/页签/输入框会整体退回系统经典主题绘制
  (表现: 粗边框、纯白底、扁平无圆角)。
  因此皮肤模式下容器一律不设 Color, 交给皮肤画背景。 }
procedure SkinContainer(APanel: TPanel);

implementation

uses
  System.SysUtils, System.StrUtils;

var
  GSkinActive: Boolean = False;
  { v2.2.8 当前界面字号缩放百分比(100=原始) }
  GUiFontScale: Integer = 100;

{ v2.2.8: 界面字号缩放。基准字号 = 设计值×Percent/100, 四舍五入。
  100→(9,10,12,14) 125→(11,13,15,18) 150→(14,15,18,21) 200→(18,20,24,28)。 }
function SetUiFontScale(Percent: Integer): Integer;
begin
  if Percent < 80 then Percent := 80;
  if Percent > 200 then Percent := 200;
  GUiFontScale := Percent;
  FONT_SIZE_SM := (9  * Percent + 50) div 100;
  FONT_SIZE_MD := (10 * Percent + 50) div 100;
  FONT_SIZE_LG := (12 * Percent + 50) div 100;
  FONT_SIZE_XL := (14 * Percent + 50) div 100;
  Result := Percent;
end;

function GetUiFontScale: Integer;
begin
  Result := GUiFontScale;
end;

{ 皮肤诊断日志: 写到 exe 同目录 data\skin.log。
  这是排查"界面没变"的唯一可靠依据 —— 因为皮肤加载失败是静默的,
  界面照常显示, 只有日志能证明它到底成功没有。 }
procedure SkinLog(const S: string);
var
  F: TextFile;
  P: string;
begin
  try
    P := ExtractFilePath(ParamStr(0)) + 'data\';
    if not DirectoryExists(P) then
      ForceDirectories(P);
    AssignFile(F, P + 'skin.log');
    if FileExists(P + 'skin.log') then Append(F) else Rewrite(F);
    WriteLn(F, FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) + '  ' + S);
    Flush(F);
    CloseFile(F);
  except
    { 日志失败绝不影响主流程 }
  end;
end;

function IsSkinActive: Boolean;
begin
  Result := GSkinActive;
end;

function LoadEmbeddedStyle: Boolean;
var
  i: Integer;
begin
  Result := False;
  GSkinActive := False;
  SkinLog('--- LoadEmbeddedStyle begin, res=' + STYLE_RES_NAME +
          ', expect=' + STYLE_INTERNAL);

  { 第 1 步: 把内嵌的 vsf 资源注册进 TStyleManager。
    注意: 这一步"报错"不代表失败 —— ECustomStyleException 会复用上一次
    的错误文本(实测会显示 Unable to load style STYLE_EMERALD, 但资源
    其实已注册成功), 而 EDuplicateStyleException 恰恰是"已成功注册"的旁证。
    因此这里吃掉异常, 真正的成败由第 2 步的 StyleNames 内容判定。 }
  try
    TStyleManager.LoadFromResource(HInstance, STYLE_RES_NAME);
    SkinLog('LoadFromResource returned OK');
  except
    on E: Exception do
      SkinLog('LoadFromResource raised (可能无害): ' + E.ClassName + ' : ' + E.Message);
  end;

  { 第 2 步: 依据 StyleNames 的真实内容判定, 并精确选中目标样式。
    绝不 fallback 到其它样式 —— 误选到内置 'Windows' 会得到直角细框的
    经典外观, 让人误判成"皮肤完全没生效"。宁可退回系统默认主题。 }
  try
    for i := 0 to High(TStyleManager.StyleNames) do
      SkinLog('  registered [' + IntToStr(i) + '] ' + TStyleManager.StyleNames[i]);
  except
    on E: Exception do
      SkinLog('enumerate StyleNames raised: ' + E.ClassName + ' : ' + E.Message);
  end;

  for i := 0 to High(TStyleManager.StyleNames) do
    if SameText(TStyleManager.StyleNames[i], STYLE_INTERNAL) then
    begin
      try
        TStyleManager.SetStyle(TStyleManager.StyleNames[i]);
        GSkinActive := True;
        SkinLog('SetStyle OK -> active=' + TStyleManager.ActiveStyle.Name);
      except
        on E: Exception do
          SkinLog('SetStyle FAILED: ' + E.ClassName + ' : ' + E.Message);
      end;
      Break;
    end;

  if not GSkinActive then
    SkinLog('FAIL: ' + STYLE_INTERNAL + ' 未出现在已注册样式列表中, 退回系统主题');
  Result := GSkinActive;
end;

{ ========== 样式辅助方法实现 (皮肤模式: 一律不设 Color) ========== }

procedure SkinContainer(APanel: TPanel);
begin
  if APanel = nil then Exit;
  { 关键: 皮肤模式下容器必须保持"未被修改"状态。
    ParentBackground := True 表示背景由父级+皮肤绘制;
    不设 Color 才是重点 —— 一旦设了自定义 Color,
    VCL Styles 会把该容器判定为自绘区域,
    其内部所有按钮/页签/输入框退回系统经典主题外观。 }
  APanel.BevelOuter := bvNone;
  APanel.BevelInner := bvNone;
  APanel.ParentBackground := True;
  APanel.ParentColor := True;
  APanel.Caption := '';
  APanel.DoubleBuffered := True;
  APanel.Font.Name := FONT_UI;
end;

procedure ApplyPanelStyle(APanel: TPanel; AColor: TColor);
begin
  if APanel = nil then Exit;
  { 皮肤模式: 一律交给 SkinContainer, 忽略传入的颜色。
    想恢复"手工配色"只需把这里换回 APanel.Color := AColor。 }
  SkinContainer(APanel);
end;

procedure SetBtnFont(AButton: TButton; ASize: Integer; ABold: Boolean);
begin
  AButton.Font.Name := FONT_UI;
  AButton.Font.Size := ASize;
  if ABold then
    AButton.Font.Style := [fsBold]
  else
    AButton.Font.Style := [];
  { 关键: 不设 Font.Color —— 让皮肤决定前景色,
    否则会在深色按钮上出现浅色字(或反之)导致看不见。 }
  AButton.ParentFont := False;
end;

procedure ApplyButtonPrimary(AButton: TButton);
begin
  if AButton = nil then Exit;
  SetBtnFont(AButton, FONT_SIZE_MD, True);
end;

procedure ApplyButtonSuccess(AButton: TButton);
begin
  if AButton = nil then Exit;
  SetBtnFont(AButton, FONT_SIZE_MD, True);
end;

procedure ApplyButtonDanger(AButton: TButton);
begin
  if AButton = nil then Exit;
  SetBtnFont(AButton, FONT_SIZE_MD, True);
end;

procedure ApplyButtonGray(AButton: TButton);
begin
  if AButton = nil then Exit;
  SetBtnFont(AButton, FONT_SIZE_SM, False);
end;

procedure ApplyButtonSmall(AButton: TButton; AColor: TColor);
begin
  if AButton = nil then Exit;
  { AColor 参数为兼容老调用保留, 皮肤模式下忽略 }
  SetBtnFont(AButton, FONT_SIZE_SM, True);
end;

procedure ApplyEditStyle(AEdit: TEdit);
begin
  if AEdit = nil then Exit;
  { 不设 Color, 皮肤画输入框背景 }
  AEdit.Font.Name := FONT_UI;
  AEdit.Font.Size := FONT_SIZE_MD;
  AEdit.ParentFont := False;
end;

procedure ApplyMemoStyle(AMemo: TMemo);
begin
  if AMemo = nil then Exit;
  { 不设 Color, 皮肤画输入框背景 }
  AMemo.Font.Name := FONT_MONO;
  AMemo.Font.Size := FONT_SIZE_SM;
  AMemo.ParentFont := False;
end;

procedure ApplyListViewStyle(ALV: TListView);
var
  ExStyle: Integer;
begin
  if ALV = nil then Exit;
  { 关键: 这里绝不能再 SetWindowTheme(ALV.Handle,'','') ——
    那会强制关闭 Windows 主题, 让 ListView 无视 VCL Styles 皮肤,
    表现为"其它控件都变了就列表还是老样子"。皮肤接管需要保留主题。 }
  if ALV.HandleAllocated then
  begin
    ExStyle := GetWindowLong(ALV.Handle, GWL_EXSTYLE);
    SetWindowLong(ALV.Handle, GWL_EXSTYLE, ExStyle and not WS_EX_CLIENTEDGE);
    SetWindowPos(ALV.Handle, 0, 0, 0, 0, 0,
      SWP_NOMOVE or SWP_NOSIZE or SWP_NOZORDER or SWP_FRAMECHANGED);
  end;
  ALV.ViewStyle := vsReport;
  ALV.Font.Name := FONT_UI;
  ALV.Font.Size := FONT_SIZE_SM;
  ALV.ParentFont := False;
  ALV.RowSelect := True;
  ALV.DoubleBuffered := True;
  ALV.HideSelection := False;
  ALV.ShowColumnHeaders := True;
  { GridLines 交给皮肤; 不设 Color }
end;

procedure ApplyPageControlStyle(APage: TPageControl);
begin
  if APage = nil then Exit;
  APage.Font.Name := FONT_UI;
  APage.Font.Size := FONT_SIZE_MD;
  APage.ParentFont := False;
  APage.DoubleBuffered := True;
end;

procedure ApplyStatusBarStyle(AStatus: TStatusBar);
begin
  if AStatus = nil then Exit;
  AStatus.Font.Name := FONT_UI;
  AStatus.Font.Size := FONT_SIZE_SM;
  AStatus.ParentFont := False;
  AStatus.DoubleBuffered := True;
end;

procedure ApplyLabelPrimary(ALabel: TLabel; ASize: Integer);
begin
  if ALabel = nil then Exit;
  ALabel.Font.Name := FONT_UI;
  ALabel.Font.Size := ASize;
  ALabel.ParentFont := False;
  { TLabel 是 TGraphicControl, 皮肤不会重绘它的字体色,
    但窗体底色由皮肤接管后, 深字/浅底需自行匹配 —— 用透明让底色透出即可,
    颜色留给皮肤推导后的窗体背景(浅色皮肤 -> 深字)。 }
  ALabel.Transparent := True;
end;

procedure ApplyLabelSecond(ALabel: TLabel; ASize: Integer);
begin
  if ALabel = nil then Exit;
  ALabel.Font.Name := FONT_UI;
  ALabel.Font.Size := ASize;
  ALabel.ParentFont := False;
  ALabel.Transparent := True;
  ALabel.AutoSize := False;
end;

procedure ApplyLabelTitle(ALabel: TLabel; ASize: Integer; AColor: TColor);
begin
  if ALabel = nil then Exit;
  ALabel.Font.Name := FONT_UI;
  ALabel.Font.Size := ASize;
  ALabel.Font.Style := [fsBold];
  ALabel.ParentFont := False;
  ALabel.Transparent := True;
  { AColor 兼容保留; 皮肤模式下若要强调色仍可传入, 传 clNone 则用系统默认 }
  if AColor <> clNone then
    ALabel.Font.Color := AColor;
end;

procedure AddAccentLine(AParent: TWinControl; ALeft, ATop, AWidth: Integer);
var
  shp: TShape;
begin
  { 用于装饰的强调条: 皮肤不画 TShape, 需要显式设色, 这是保留色唯一正当用途 }
  shp := TShape.Create(AParent.Owner);
  shp.Parent := AParent;
  shp.SetBounds(ALeft, ATop, AWidth, 3);
  shp.Brush.Color := CLR_ACCENT;
  shp.Brush.Style := bsSolid;
  shp.Pen.Style := psClear;
end;

procedure AddBorderShape(AParent: TWinControl; AControl: TControl; AColor: TColor);
var
  shp: TShape;
begin
  shp := TShape.Create(AParent.Owner);
  shp.Parent := AParent;
  shp.SetBounds(AControl.Left - 1, AControl.Top - 1,
    AControl.Width + 2, AControl.Height + 2);
  shp.Brush.Style := bsClear;
  if AColor = clNone then
    shp.Pen.Color := CLR_BORDER
  else
    shp.Pen.Color := AColor;
  shp.Pen.Width := 1;
end;

procedure ReleaseColor(AWinControl: TWinControl);
var
  i: Integer;
  C: TControl;
begin
  { 遍历子控件, 清除手工 Color, 让皮肤完整接管。
    注意: 只处理 Color 属性(TPanel/TEdit/TMemo/TListView 等),
    Font.Color 由各 ApplyXxx 自行决定, 不在这里动。 }
  if AWinControl = nil then Exit;
  for i := 0 to AWinControl.ControlCount - 1 do
  begin
    C := AWinControl.Controls[i];
    if C is TPanel then
      (C as TPanel).ParentColor := True
    else if C is TEdit then
      (C as TEdit).ParentColor := True
    else if C is TMemo then
      (C as TMemo).ParentColor := True
    else if C is TListView then
      (C as TListView).ParentColor := True
    else if C is TComboBox then
      (C as TComboBox).ParentColor := True;
    if C is TWinControl then
      ReleaseColor(C as TWinControl);
  end;
end;

end.
