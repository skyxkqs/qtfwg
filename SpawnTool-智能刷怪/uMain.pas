unit uMain;

{ LF 刷怪配置器 v2 —— 紧凑版界面。
   · VCL 皮肤 = Cyan Night（dpr 在 CreateForm 前设置）
   · 无过滤框 / 无写回开关：「开始处理」= 处理并写回（写前自动备份+去重）
   · 「取消智能刷怪」= 一键还原 }

interface

uses
  System.SysUtils, System.Classes, Winapi.Windows, Winapi.Messages,
  Vcl.Forms, Vcl.Controls, Vcl.StdCtrls, Vcl.Grids, Vcl.Dialogs, Vcl.ExtCtrls,
  Vcl.CheckLst, System.Generics.Collections, Vcl.Graphics,
  uSpawnCore, uSpawnGen, uMapCfg, uHud;

const
  APP_VER = 'V1.4';   // 程序版本号（窗口标题/任务栏展示；升版本只改这里）

type
  TMainForm = class(TForm)
  private
    FEdPath: TEdit;          // 只读，显示已选版本目录（由「选择版本目录」按钮填充）
    FBtnBrowse: TButton;     // 选择版本目录
    FBtnRun: TButton;
    FBtnCancel: TButton;
    FLblStat: TLabel;
    FGrid: TStringGrid;
    FRowState: array of Byte;   // 每个数据行的处理状态 0..4（顺序=FillGrid 数据行序）
    FLegend: TLabel;            // 表格下方图例
    FChkCount: TCheckBox;  FEdCount: TEdit;
    FChkTime: TCheckBox;   FEdTime: TEdit;
    FChkPct: TCheckBox;    FEdPct: TEdit;
    FChkSmall: TCheckBox;  FEdSmall: TEdit;
    FEdSpawnSec: TEdit;
    FEdClearSec: TEdit;
    FEdBlack: TEdit;
    FEdBatch: TEdit;
    FDoc: TMonGenDoc;
    FHud: THudForm;
    FResolveNote: string;   // 前缀自动定位时的候选说明（多候选时非空）
    // 地图勾选：FMaps=全部地图名(按出现顺序)  FMapQty=图内怪总量  FMapChecked=勾选状态
    FMapBox: TCheckListBox;
    FBtnSelAll, FBtnSelNone, FBtnSelInv: TButton;
    FEdMapFind: TEdit;
    FLblMapStat: TLabel;
    FMaps: TStringList;
    FItemMaps: TStringList;                       // 当前可见行 -> 地图名
    FMapQty: TDictionary<string, Integer>;
    FMapChecked: TDictionary<string, Boolean>;
    FMapCN: TDictionary<string, string>;          // MapInfo.txt：地图名 -> 中文显示名
    FCfg: TMapCfg;                                // MonGen-地图勾选.dat 读写
    FEnvDir: string;                              // 当前 Envir 目录
    procedure DoLoad(Sender: TObject);
    procedure DoRun(Sender: TObject);
    procedure DoCancel(Sender: TObject);
    procedure DoBrowse(Sender: TObject);
    procedure LoadMapCheckList;                   // 载入后重建地图勾选表
    procedure RebuildMapBox;                      // 按搜索词重建可见项
    procedure DoSelAll(Sender: TObject);
    procedure DoSelNone(Sender: TObject);
    procedure DoSelInv(Sender: TObject);
    procedure DoMapFindChange(Sender: TObject);
    function CheckedMapCount: Integer;      // 已勾选地图数量
    function BuildMapFilterStr: string;    // 已勾选地图名 -> '|' 分隔字符串
    procedure MapBoxClickCheck(Sender: TObject);
    procedure SaveMapCfg;                  // 勾选(含新增)增量写回 MonGen-地图勾选.dat
    procedure UpdateMapStat;               // 刷新"共 N 张 / 已勾选 M 张"
    procedure SetMapBoxHScroll;            // 地图列表横向滚动条
    procedure StartWork(AMode: Integer; const Env: string; const Opt: TGenOptions);
    procedure WorkDone(Sender: TObject);
    procedure SetBusy(const Busy: Boolean);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure FillGrid;
    procedure RecalcRowStates;    // 重算每行处理状态（表格着色）
    procedure GridDrawCell(Sender: TObject; ACol, ARow: Longint; Rect: TRect; State: TGridDrawState);
    procedure DoOptChanged(Sender: TObject);   // 过滤参数变化 -> 重算着色
    function EnvirOfRoot(const Dir: string): string;
    procedure ScanServers(const BaseDir: string; Cands: TStringList);
    function ResolveEnvir: string;
    function CollectOptions: TGenOptions;
    function Hud: THudForm;
    procedure Log(const S: string; Kind: Integer = 0);
  public
    procedure BuildUI;
    destructor Destroy; override;
  end;

implementation

{$R *.dfm}
{ ---- 表格行处理状态着色（预览与 ProcessSpawn 判定同语义） ----
  0=进脚本(淡绿)  1=留静态表(淡灰)  2=整行移除(淡红)  3=@参数行保留(淡蓝)  4=地图未勾选(淡黄) }
procedure TMainForm.RecalcRowStates;
var
  Opt: TGenOptions;
  i, r, sc: Integer;
  Row: TMonGenRow;
  ScriptCnt: TDictionary<string, Integer>;

  function InList(const AName, AList: string): Boolean;
  var
    p, q: string;
  begin
    Result := False;
    if (AList = '') or (AName = '') then Exit;
    p := AList + '|';
    while Pos('|', p) > 0 do
    begin
      q := Copy(p, 1, Pos('|', p) - 1);
      Delete(p, 1, Pos('|', p));
      if (Trim(q) <> '') and SameText(Trim(q), AName) then Exit(True);
    end;
  end;

  function RowDroppedPreview(const R: TMonGenRow): Boolean;
  begin
    Result := InList(R.MonName, Opt.Blacklist);
  end;

  function TimeGePreview(const R: TMonGenRow): Boolean;
  begin
    Result := (Opt.FilterTimeGe > 0) and (R.SpTime >= Opt.FilterTimeGe);
  end;

  function MapEnabledPreview(const MapName: string): Boolean;
  begin
    if not Opt.UseMapFilter then Exit(True);
    Result := InList(MapName, Opt.MapFilter);
  end;

begin
  if (FDoc = nil) or (FGrid = nil) then Exit;
  Opt := CollectOptions;
  ScriptCnt := TDictionary<string, Integer>.Create;
  try
    // 第一遍：与 uSpawnGen.BuildCounters 同语义，算每图"待进脚本怪量"
    for i := 0 to FDoc.Rows.Count - 1 do
    begin
      Row := FDoc.Rows[i];
      if not Row.IsData then Continue;
      if RowDroppedPreview(Row) then Continue;
      if TimeGePreview(Row) then Continue;      // 时间超限行保留静态，不进脚本量
      if Row.Locked then Continue;
      if Row.Count > Opt.FilterCountLe then
      begin
        if not ScriptCnt.TryGetValue(Row.MapName, sc) then sc := 0;
        ScriptCnt.AddOrSetValue(Row.MapName, sc + Row.Count);
      end;
    end;
    // 第二遍：与 FillGrid 同序遍历数据行，逐行定状态
    if FGrid.RowCount > FGrid.FixedRows then
      SetLength(FRowState, FGrid.RowCount - FGrid.FixedRows)
    else
      SetLength(FRowState, 0);
    r := 0;
    for i := 0 to FDoc.Rows.Count - 1 do
    begin
      Row := FDoc.Rows[i];
      if not Row.IsData then Continue;
      if r > High(FRowState) then Break;
      if Row.Locked then
        FRowState[r] := 3
      else if not MapEnabledPreview(Row.MapName) then
        FRowState[r] := 4
      else if RowDroppedPreview(Row) then
        FRowState[r] := 2
      else if TimeGePreview(Row) then
        FRowState[r] := 1
      else
      begin
        if not ScriptCnt.TryGetValue(Row.MapName, sc) then sc := 0;
        if (not Opt.ProcessSmallMap) and (sc < Opt.SmallMapTotalLt) then
          FRowState[r] := 1
        else if Row.Count <= Opt.FilterCountLe then
          FRowState[r] := 1
        else
          FRowState[r] := 0;
      end;
      Inc(r);
    end;
  finally
    ScriptCnt.Free;
  end;
  FGrid.Invalidate;
end;

procedure TMainForm.GridDrawCell(Sender: TObject; ACol, ARow: Longint;
  Rect: TRect; State: TGridDrawState);
var
  Idx: Integer;
  S: string;
  C: TColor;
  RC: TRect;
begin
  if gdFixed in State then Exit;
  if gdSelected in State then Exit;      // 选中行保留默认高亮
  Idx := ARow - FGrid.FixedRows;
  if (Idx < 0) or (Idx >= Length(FRowState)) then Exit;
  case FRowState[Idx] of
    1: C := RGB(240, 240, 240);          // 灰：留静态表
    2: C := RGB(250, 222, 226);          // 红：整行移除
    3: C := RGB(220, 235, 252);          // 蓝：@参数行
    4: C := RGB(255, 244, 214);          // 黄：地图未勾选
  else
    C := RGB(215, 240, 215);             // 绿：进动态脚本
  end;
  S := FGrid.Cells[ACol, ARow];
  RC := Rect;
  Dec(RC.Right);                       // 保留右/下 1px 网格线（默认绘制已画好，不覆盖）
  Dec(RC.Bottom);
  FGrid.Canvas.Brush.Color := C;
  FGrid.Canvas.FillRect(RC);
  SetBkMode(FGrid.Canvas.Handle, TRANSPARENT);
  FGrid.Canvas.Font.Color := clWindowText;
  DrawText(FGrid.Canvas.Handle, PChar(S), -1, RC,
    DT_SINGLELINE or DT_VCENTER or DT_END_ELLIPSIS or DT_NOPREFIX);
end;

procedure TMainForm.DoOptChanged(Sender: TObject);
begin
  RecalcRowStates;
end;

type
  // 生成/写回 与 取消 都放进后台线程；主线程只逐行播放日志，界面不卡
  TGenThread = class(TThread)
  private
    FOwner: TMainForm;
    FMode: Integer;          // 0=生成写回  1=取消智能刷怪
    FEnv: string;
    FOpt: TGenOptions;
    FOk: Boolean;
    FStat: string;
    procedure Push(const S: string; Kind: Integer);
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TMainForm; AMode: Integer; const AEnv: string;
      const AOpt: TGenOptions);
    property Ok: Boolean read FOk;
    property Stat: string read FStat;
  end;

const
  COLS: array[0..9] of string =
    ('行', '地图', '坐标X', '坐标Y', '怪物名称', '范围', '数量', '时间', '集中率', '颜色');

destructor TMainForm.Destroy;
begin
  FDoc.Free;
  FMaps.Free;
  FItemMaps.Free;
  FMapQty.Free;
  FMapChecked.Free;
  FMapCN.Free;
  FCfg.Free;
  inherited;
end;

function TMainForm.Hud: THudForm;
begin
  if FHud = nil then
  begin
    FHud := THudForm.CreateNew(Self, 0);
    FHud.Left := Screen.WorkAreaLeft + (Screen.WorkAreaWidth - FHud.Width) div 2;
    FHud.Top := Screen.WorkAreaTop + (Screen.WorkAreaHeight - FHud.Height) div 2;
  end;
  Result := FHud;
end;

procedure TMainForm.Log(const S: string; Kind: Integer);
begin
  Hud;
  if not FHud.Visible then FHud.Show;
  FHud.AddLog(S + #13#10, Kind);
end;

function TMainForm.EnvirOfRoot(const Dir: string): string;
var
  D: string;
begin
  D := ExcludeTrailingPathDelimiter(Dir);
  if SameText(ExtractFileName(D), 'Envir') then
    Result := D
  else if DirectoryExists(D + '\Mir200\Envir') then
    Result := D + '\Mir200\Envir'
  else if DirectoryExists(D + '\Envir') then
    Result := D + '\Envir'
  else
    Result := '';
end;

// 枚举 BaseDir 的一级子目录，收集所有版本目录（含 MonGen.txt 的服务端）
procedure TMainForm.ScanServers(const BaseDir: string; Cands: TStringList);
var
  SR: TSearchRec;
  Root, Env: string;
begin
  if FindFirst(IncludeTrailingPathDelimiter(BaseDir) + '*', faDirectory, SR) = 0 then
  try
    repeat
      if (SR.Attr and faDirectory <> 0) and (SR.Name <> '.') and (SR.Name <> '..') then
      begin
        Root := IncludeTrailingPathDelimiter(BaseDir) + SR.Name;
        Env := EnvirOfRoot(Root);
        if (Env <> '') and FileExists(Env + '\MonGen.txt') then
          Cands.Add(Root);
      end;
    until FindNext(SR) <> 0;
  finally
    System.SysUtils.FindClose(SR);
  end;
end;

function TMainForm.ResolveEnvir: string;
var
  Raw, Env: string;
begin
  FResolveNote := '';
  Raw := Trim(FEdPath.Text);
  if Raw = '' then
    raise Exception.Create('请先点「选择版本目录」按钮，选择服务端版本目录');
  Env := EnvirOfRoot(Raw);
  if (Env <> '') and FileExists(Env + '\MonGen.txt') then
    Exit(Env);
  raise Exception.Create('该目录下没有 MonGen.txt：' + Raw + #13#10 +
    '请选择版本目录（如 D:\Mirserver永战），而不是 Mir200 或其它子目录。');
end;

// 「选择版本目录」按钮：弹文件夹选择对话框，选完自动补齐 Mir200\Envir 并载入
procedure TMainForm.DoBrowse(Sender: TObject);
var
  Dlg: TFileOpenDialog;
  D, Env: string;
  Cands: TStringList;
  i: Integer;
  Msg: string;
begin
  Dlg := TFileOpenDialog.Create(Self);
  try
    Dlg.Options := [fdoPickFolders, fdoPathMustExist];
    Dlg.Title := '选择版本目录（如 D:\Mirserver永战）';
    Dlg.DefaultFolder := 'D:\';
    if not Dlg.Execute then Exit;
    D := ExcludeTrailingPathDelimiter(Dlg.FileName);

    // ① 选中的就是版本目录 → 直接用
    Env := EnvirOfRoot(D);
    if (Env <> '') and FileExists(Env + '\MonGen.txt') then
    begin
      FEdPath.Text := D;
      DoLoad(nil);
      Exit;
    end;

    // ② 选中的是上级目录 → 看它的一级子目录
    Cands := TStringList.Create;
    try
      ScanServers(D, Cands);
      if Cands.Count = 1 then     // 恰好一个版本 → 直接用
      begin
        FEdPath.Text := Cands[0];
        DoLoad(nil);
        Exit;
      end;
      if Cands.Count = 0 then
      begin
        ShowMessage('该目录不是版本目录，它的一级目录里也没有找到版本：' + #13#10 + D);
        Exit;
      end;
      // ③ 多个版本 → 让用户自己再进一层选
      Msg := '该目录下有 ' + IntToStr(Cands.Count) + ' 个版本目录，请进入其中某一个再选择：';
      for i := 0 to Cands.Count - 1 do
      begin
        if i >= 15 then
        begin
          Msg := Msg + #13#10 + '    …（共 ' + IntToStr(Cands.Count) + ' 个）';
          Break;
        end;
        Msg := Msg + #13#10 + '    ' + Cands[i];
      end;
      ShowMessage(Msg);
    finally
      Cands.Free;
    end;
  finally
    Dlg.Free;
  end;
end;

function TMainForm.CollectOptions: TGenOptions;
begin
  Result := DefaultGenOptions;
  // 勾选框 = 规则开关：勾上按右侧数值生效，取消则关闭该规则
  //  · 取消「过滤小于或等于」  -> 数量过滤关闭（-1：任何数量都进脚本）
  //  · 取消「过滤大于或等于」  -> 时间过滤关闭（0：RowNativeStatic 恒假）
  //  · 取消「百分比或固定值刷怪」-> 不再削减，视为 100%
  //  · 取消「待进脚本怪量少于」-> 小图规则关闭（0：sc < 0 恒假）
  if FChkCount.Checked then
    Result.FilterCountLe := StrToIntDef(FEdCount.Text, 1)
  else
    Result.FilterCountLe := -1;
  if FChkTime.Checked then
    Result.FilterTimeGe := StrToIntDef(FEdTime.Text, 60)
  else
    Result.FilterTimeGe := 0;
  if FChkPct.Checked then
    Result.SpawnPercent := StrToIntDef(FEdPct.Text, 50)
  else
    Result.SpawnPercent := 100;
  if FChkSmall.Checked then
    Result.SmallMapTotalLt := StrToIntDef(FEdSmall.Text, 50)
  else
    Result.SmallMapTotalLt := 0;
  Result.DynSpawnSec := StrToIntDef(FEdSpawnSec.Text, 20);
  Result.DynClearSec := StrToIntDef(FEdClearSec.Text, 60);
  Result.Blacklist := Trim(FEdBlack.Text);
  Result.BatchCount := StrToIntDef(FEdBatch.Text, 150);
  // 地图勾选：载入过 MonGen 才启用过滤（未载入 = 全部处理）
  if FMaps.Count > 0 then
  begin
    Result.UseMapFilter := True;
    Result.MapFilter := BuildMapFilterStr;
  end
  else
  begin
    Result.UseMapFilter := False;
    Result.MapFilter := '';
  end;
  // 底稿里没有、但现行 MonGen.txt 里新加的地图，补进来一起处理（不会丢图）
  if FEnvDir <> '' then
    Result.MergeFile := IncludeTrailingPathDelimiter(FEnvDir) + 'MonGen.txt';
end;

procedure TMainForm.BuildUI;
var
  i: Integer;
  D: TGenOptions;
  lbl: TLabel;
  function MkChk(const Cap: string; X, Y: Integer): TCheckBox;
  begin
    Result := TCheckBox.Create(Self);
    Result.Parent := Self;
    Result.SetBounds(X, Y, 182, 20);
    Result.Caption := Cap;
    Result.Checked := True;
    Result.OnClick := DoOptChanged;   // 勾选/取消 = 开关该规则，立即重算表格着色
  end;
  function MkNum(const ADef: Integer; X, Y: Integer): TEdit;
  begin
    Result := TEdit.Create(Self);
    Result.Parent := Self;
    Result.SetBounds(X, Y, 46, 22);
    Result.Text := IntToStr(ADef);
  end;
  function MkLbl(const Cap: string; X, Y, W: Integer): TLabel;
  begin
    Result := TLabel.Create(Self);
    Result.Parent := Self;
    Result.AutoSize := False;
    Result.SetBounds(X, Y, W, 20);
    Result.Caption := Cap;
  end;
begin
  FDoc := TMonGenDoc.Create;
  FMaps := TStringList.Create;
  FItemMaps := TStringList.Create;
  FMapQty := TDictionary<string, Integer>.Create;
  FMapChecked := TDictionary<string, Boolean>.Create;
  FMapCN := TDictionary<string, string>.Create;
  FCfg := TMapCfg.Create('');
  D := DefaultGenOptions;
  Caption := '擎天智能 · LF 刷怪配置器 ' + APP_VER;
  ClientWidth := 986;
  ClientHeight := 566;
  Position := poScreenCenter;
  OnClose := FormClose;

  FEdPath := TEdit.Create(Self);
  FEdPath.Parent := Self;
  FEdPath.SetBounds(8, 10, 347, 24);
  FEdPath.ReadOnly := True;
  FEdPath.Text := '';

  FBtnBrowse := TButton.Create(Self);
  FBtnBrowse.Parent := Self;
  FBtnBrowse.SetBounds(360, 9, 110, 26);
  FBtnBrowse.Caption := '选择版本目录';
  FBtnBrowse.OnClick := DoBrowse;

  FBtnRun := TButton.Create(Self);
  FBtnRun.Parent := Self;
  FBtnRun.SetBounds(476, 9, 118, 26);
  FBtnRun.Caption := '开始处理';
  FBtnRun.OnClick := DoRun;

  FBtnCancel := TButton.Create(Self);
  FBtnCancel.Parent := Self;
  FBtnCancel.SetBounds(600, 9, 122, 26);
  FBtnCancel.Caption := '取消智能刷怪';
  FBtnCancel.OnClick := DoCancel;

  FLblStat := TLabel.Create(Self);
  FLblStat.Parent := Self;
  FLblStat.AutoSize := False;
  FLblStat.SetBounds(8, 42, 714, 18);
  FLblStat.Caption := '请点「选择版本目录」按钮，选择服务端版本目录';

  FGrid := TStringGrid.Create(Self);
  FGrid.Parent := Self;
  FGrid.SetBounds(8, 64, 714, 274);   // 高度让 20px 给下方图例行
  FGrid.FixedRows := 1;
  FGrid.FixedCols := 0;
  FGrid.ColCount := 10;
  FGrid.RowCount := 2;
  FGrid.Options := FGrid.Options + [goRowSelect, goVertLine, goHorzLine, goColSizing];
  FGrid.DefaultRowHeight := 20;
  FGrid.OnDrawCell := GridDrawCell;
  for i := 0 to 9 do
  begin
    FGrid.Cells[i, 0] := COLS[i];
    FGrid.ColWidths[i] := 66;
  end;
  FGrid.ColWidths[0] := 44;
  FGrid.ColWidths[1] := 96;
  FGrid.ColWidths[4] := 120;
  FLegend := MkLbl('底色：绿=进脚本 灰=静态 红=屏蔽 蓝=@行 黄=未勾图', 8, 342, 714);

  // ---- 生成配置 ----
  FChkCount := MkChk('过滤小于或等于', 8, 372);
  FEdCount := MkNum(D.FilterCountLe, 192, 370);
  FEdCount.OnChange := DoOptChanged;
  lbl := MkLbl('只刷新的怪物', 244, 372, 120);

  FChkTime := MkChk('过滤大于或等于', 8, 398);
  FEdTime := MkNum(D.FilterTimeGe, 192, 396);
  FEdTime.OnChange := DoOptChanged;
  lbl := MkLbl('分钟刷新的怪物', 244, 398, 140);

  FChkPct := MkChk('百分比或固定值刷怪', 8, 424);
  FEdPct := MkNum(D.SpawnPercent, 192, 422);
  lbl := MkLbl('%', 244, 424, 30);

  FChkSmall := MkChk('待进脚本怪量少于', 8, 450);
  FEdSmall := MkNum(D.SmallMapTotalLt, 192, 448);
  FEdSmall.OnChange := DoOptChanged;
  lbl := MkLbl('的图整图保留（不处理）', 244, 450, 200);

  lbl := MkLbl('补怪间隔', 8, 476, 100);
  FEdSpawnSec := MkNum(D.DynSpawnSec, 112, 474);
  lbl := MkLbl('秒', 164, 476, 30);

  lbl := MkLbl('清怪间隔', 8, 502, 100);
  FEdClearSec := MkNum(D.DynClearSec, 112, 500);
  lbl := MkLbl('秒', 164, 502, 30);

  lbl := MkLbl('怪物屏蔽', 8, 528, 70);
  FEdBlack := TEdit.Create(Self);
  FEdBlack.Parent := Self;
  FEdBlack.SetBounds(82, 526, 380, 22);
  FEdBlack.Text := '练功师|弓箭护卫';   // 默认屏蔽名单
  FEdBlack.TextHint := '需屏蔽的怪物名，用 | 隔开';
  FEdBlack.OnChange := DoOptChanged;

  lbl := MkLbl('每批刷怪数量', 210, 476, 110);
  FEdBatch := TEdit.Create(Self);
  FEdBatch.Parent := Self;
  FEdBatch.SetBounds(320, 474, 46, 22);
  FEdBatch.Text := IntToStr(D.BatchCount);
  lbl := MkLbl('只（分批刷，防卡顿）', 372, 476, 180);

  // ---- 右侧：地图勾选（只有勾选的地图才参与智能刷怪）----
  lbl := MkLbl('参与智能刷怪的地图', 738, 10, 240);

  FEdMapFind := TEdit.Create(Self);
  FEdMapFind.Parent := Self;
  FEdMapFind.SetBounds(738, 30, 240, 22);
  FEdMapFind.TextHint := '搜索地图名（留空显示全部）';
  FEdMapFind.OnChange := DoMapFindChange;

  FMapBox := TCheckListBox.Create(Self);
  FMapBox.Parent := Self;
  FMapBox.SetBounds(738, 56, 240, 424);
  FMapBox.OnClickCheck := MapBoxClickCheck;

  FBtnSelAll := TButton.Create(Self);
  FBtnSelAll.Parent := Self;
  FBtnSelAll.SetBounds(738, 486, 76, 26);
  FBtnSelAll.Caption := '全选';
  FBtnSelAll.OnClick := DoSelAll;

  FBtnSelNone := TButton.Create(Self);
  FBtnSelNone.Parent := Self;
  FBtnSelNone.SetBounds(820, 486, 76, 26);
  FBtnSelNone.Caption := '全不选';
  FBtnSelNone.OnClick := DoSelNone;

  FBtnSelInv := TButton.Create(Self);
  FBtnSelInv.Parent := Self;
  FBtnSelInv.SetBounds(902, 486, 76, 26);
  FBtnSelInv.Caption := '反选';
  FBtnSelInv.OnClick := DoSelInv;

  FLblMapStat := TLabel.Create(Self);
  FLblMapStat.Parent := Self;
  FLblMapStat.AutoSize := False;
  FLblMapStat.SetBounds(738, 518, 240, 34);
  FLblMapStat.Caption := '未载入（勾选的地图才会做智能刷怪）';
end;

procedure TMainForm.DoLoad(Sender: TObject);
var
  Env, Src, Mig: string;
  Maps, Mons: TStringList;
begin
  try
    Env := ResolveEnvir;
  except
    on E: Exception do
    begin
      ShowMessage(E.Message);
      Exit;
    end;
  end;
  FEnvDir := Env;
  Mig := MigrateBakFile(Env);            // 旧名备份：删除 / 顶上来
  Src := SourceMonGenOf(Env);            // 有底稿就用底稿（每次都从原始表重新生成）
  try
    FDoc.LoadFromFile(Src);
    MergeNewMaps(FDoc, Env + '\MonGen.txt');   // 底稿里没有、现行表里新加的地图补进来
  except
    on E: Exception do
    begin
      ShowMessage('载入失败：' + E.Message);
      Exit;
    end;
  end;
  FMapCN.Clear;
  LoadMapCnNames(Env + '\MapInfo.txt', FMapCN);   // 中文名（列表里好认）
  FCfg.SetPath(Env + '\' + MAPCFG_FILENAME);      // 勾选配置与本版绑定
  // 分隔符在载入时已自动识别
  Maps := TStringList.Create;
  Mons := TStringList.Create;
  try
    FDoc.FillDistinct(Maps, Mons);
    FLblStat.Caption := Format('%s  ｜  来源 %s  ｜  总行 %d，数据 %d  ｜  地图 %d 个 / 怪物 %d 种',
      [Env, ExtractFileName(Src), FDoc.Rows.Count, FDoc.CountData, Maps.Count, Mons.Count]);
  finally
    Maps.Free;
    Mons.Free;
  end;
  if Mig <> '' then FLblStat.Caption := FLblStat.Caption + '  ｜  ' + Mig;
  FillGrid;
  LoadMapCheckList;
  RecalcRowStates;   // 勾选状态就绪后再着色一次（FillGrid 时勾选还没载入）
end;

procedure TMainForm.FillGrid;
var
  i, r: Integer;
  Row: TMonGenRow;
begin
  FGrid.RowCount := FDoc.Rows.Count + 2;
  r := 1;
  for i := 0 to FDoc.Rows.Count - 1 do
  begin
    Row := FDoc.Rows[i];
    if not Row.IsData then Continue;
    FGrid.Cells[0, r] := IntToStr(Row.LineNo);
    FGrid.Cells[1, r] := Row.MapName;
    FGrid.Cells[2, r] := IntToStr(Row.MapX);
    FGrid.Cells[3, r] := IntToStr(Row.MapY);
    FGrid.Cells[4, r] := Row.MonName;
    FGrid.Cells[5, r] := IntToStr(Row.SRange);
    FGrid.Cells[6, r] := IntToStr(Row.Count);
    FGrid.Cells[7, r] := IntToStr(Row.SpTime);
    FGrid.Cells[8, r] := IntToStr(Row.Rate);
    FGrid.Cells[9, r] := IntToStr(Row.Color);
    Inc(r);
  end;
  if r < 2 then r := 2;
  FGrid.RowCount := r;
  RecalcRowStates;
end;

{ ---------------- 地图勾选 ---------------- }

procedure TMainForm.LoadMapCheckList;
var
  i, q: Integer;
  R: TMonGenRow;
  InMaps, OutMaps, Keys: TStringList;
  k: string;
  nm: string;
  ck, hasFile: Boolean;
begin
  FMaps.Clear;
  FMapQty.Clear;
  for i := 0 to FDoc.Rows.Count - 1 do
  begin
    R := FDoc.Rows[i];
    if not R.IsData then Continue;
    if R.MapName = '' then Continue;
    if not FMapQty.TryGetValue(R.MapName, q) then
    begin
      FMapQty.Add(R.MapName, 0);
      FMaps.Add(R.MapName);
    end;
    FMapQty[R.MapName] := FMapQty[R.MapName] + R.Count;
  end;
  // 勾选状态优先来自配置文件；没记过的才用默认值
  hasFile := (FCfg <> nil) and FCfg.Exists;
  InMaps := TStringList.Create;
  OutMaps := TStringList.Create;
  try
    if hasFile then FCfg.Load(InMaps, OutMaps);
    for i := 0 to FMaps.Count - 1 do
    begin
      nm := FMaps[i];
      if InMaps.IndexOf(nm) >= 0 then ck := True
      else ck := False;                            // 未记录过的地图，默认不勾选
      FMapChecked.AddOrSetValue(nm, ck);
    end;
  finally
    InMaps.Free;
    OutMaps.Free;
  end;
  // 清掉本次已不存在的地图
  Keys := TStringList.Create;
  try
    for k in FMapChecked.Keys do
      if FMaps.IndexOf(k) < 0 then Keys.Add(k);
    for i := 0 to Keys.Count - 1 do
      FMapChecked.Remove(Keys[i]);
  finally
    Keys.Free;
  end;
  RebuildMapBox;
  SaveMapCfg;      // 新出现的地图追加进配置文件（不动已有内容）
end;

{ 增量写回 MonGen-地图勾选.dat }
procedure TMainForm.SaveMapCfg;
var
  St: TMapCfgStat;
begin
  if (FCfg = nil) or (FCfg.FileName = '') or (FMaps.Count = 0) then Exit;
  St := FCfg.Save(FMaps, FMapQty, FMapChecked);
  UpdateMapStat;
  if (St.AddedIn > 0) or (St.AddedOut > 0) or (St.Moved > 0) then
    FLblMapStat.Caption := FLblMapStat.Caption +
      Format('（配置：新增%d/%d，变更%d）', [St.AddedIn, St.AddedOut, St.Moved]);
end;

procedure TMainForm.UpdateMapStat;
begin
  if FLblMapStat = nil then Exit;
  if FMaps.Count = 0 then
    FLblMapStat.Caption := '未载入（勾选的地图才会做智能刷怪）'
  else
    FLblMapStat.Caption := Format('共 %d 张图，已勾选 %d 张 → %s',
      [FMaps.Count, CheckedMapCount, ExtractFileName(FCfg.FileName)]);
end;

procedure TMainForm.RebuildMapBox;
var
  i, q: Integer;
  kw, nm, cn: string;
  ck: Boolean;
begin
  FMapBox.Items.BeginUpdate;
  try
    FMapBox.Clear;
    FItemMaps.Clear;
    kw := AnsiLowerCase(Trim(FEdMapFind.Text));
    for i := 0 to FMaps.Count - 1 do
    begin
      nm := FMaps[i];
      cn := '';
      if not FMapCN.TryGetValue(nm, cn) then cn := '';
      if (kw <> '') and (Pos(kw, AnsiLowerCase(nm)) = 0)
         and (Pos(kw, AnsiLowerCase(cn)) = 0) then Continue;
      if not FMapQty.TryGetValue(nm, q) then q := 0;
      if not FMapChecked.TryGetValue(nm, ck) then ck := False;
      FItemMaps.Add(nm);
      if cn <> '' then
        FMapBox.Items.Add(Format('%s · %s  (%d只)', [cn, nm, q]))
      else
        FMapBox.Items.Add(Format('%s  (%d只)', [nm, q]));
      FMapBox.Checked[FMapBox.Items.Count - 1] := ck;
    end;
  finally
    FMapBox.Items.EndUpdate;
  end;
  UpdateMapStat;
  SetMapBoxHScroll;      // 中文名较长时给个横向滚动条
end;

procedure TMainForm.SetMapBoxHScroll;
const
  LB_SETHORIZONTALEXTENT = $0194;
var
  i, w, mx: Integer;
  C: TCanvas;
begin
  if FMapBox = nil then Exit;
  mx := 0;
  C := FMapBox.Canvas;
  for i := 0 to FMapBox.Items.Count - 1 do
  begin
    w := C.TextWidth(FMapBox.Items[i]) + 30;
    if w > mx then mx := w;
  end;
  SendMessage(FMapBox.Handle, LB_SETHORIZONTALEXTENT, mx, 0);
end;

function TMainForm.CheckedMapCount: Integer;
var
  b: Boolean;
begin
  Result := 0;
  for b in FMapChecked.Values do
    if b then Inc(Result);
end;

function TMainForm.BuildMapFilterStr: string;
var
  i: Integer;
  b: Boolean;
begin
  Result := '';
  for i := 0 to FMaps.Count - 1 do
    if FMapChecked.TryGetValue(FMaps[i], b) and b then
    begin
      if Result <> '' then Result := Result + '|';
      Result := Result + FMaps[i];
    end;
end;

procedure TMainForm.MapBoxClickCheck(Sender: TObject);
var
  idx: Integer;
begin
  idx := FMapBox.ItemIndex;
  if (idx < 0) or (idx >= FItemMaps.Count) then Exit;
  FMapChecked.AddOrSetValue(FItemMaps[idx], FMapBox.Checked[idx]);
  SaveMapCfg;      // 勾一次就记一次，关掉程序也不丢
  RecalcRowStates;   // 勾选变化 -> 表格重算着色
end;

procedure TMainForm.DoMapFindChange(Sender: TObject);
begin
  RebuildMapBox;
end;

{ 全选 / 全不选 / 反选：只作用于当前列表里可见的地图（配合搜索框用） }
procedure TMainForm.DoSelAll(Sender: TObject);
var
  i: Integer;
begin
  for i := 0 to FMapBox.Items.Count - 1 do
  begin
    FMapBox.Checked[i] := True;
    if i < FItemMaps.Count then FMapChecked.AddOrSetValue(FItemMaps[i], True);
  end;
  SaveMapCfg;
  RecalcRowStates;
end;

procedure TMainForm.DoSelNone(Sender: TObject);
var
  i: Integer;
begin
  for i := 0 to FMapBox.Items.Count - 1 do
  begin
    FMapBox.Checked[i] := False;
    if i < FItemMaps.Count then FMapChecked.AddOrSetValue(FItemMaps[i], False);
  end;
  SaveMapCfg;
  RecalcRowStates;
end;

procedure TMainForm.DoSelInv(Sender: TObject);
var
  i: Integer;
begin
  for i := 0 to FMapBox.Items.Count - 1 do
  begin
    FMapBox.Checked[i] := not FMapBox.Checked[i];
    if i < FItemMaps.Count then
      FMapChecked.AddOrSetValue(FItemMaps[i], FMapBox.Checked[i]);
  end;
  SaveMapCfg;
  RecalcRowStates;
end;

procedure TMainForm.DoRun(Sender: TObject);
var
  Env: string;
  Opt: TGenOptions;
begin
  try
    Env := ResolveEnvir;
  except
    on E: Exception do
    begin
      ShowMessage(E.Message);
      Exit;
    end;
  end;
  if not FileExists(Env + '\MonGen.txt') then
  begin
    ShowMessage('目录里没有 MonGen.txt：' + #13#10 + Env);
    Exit;
  end;
  Opt := CollectOptions;
  if (FMaps.Count > 0) and (CheckedMapCount = 0) then
  begin
    if MessageBox(Handle,
      '右边「参与智能刷怪的地图」一张都没勾选。' + #13#10 + #13#10 +
      '继续的话不会生成任何动态刷怪脚本（所有地图按原样保留），确定继续吗？',
      '未勾选地图', MB_YESNO or MB_ICONWARNING) <> IDYES then Exit;
  end;

  Hud;
  FHud.ClearLog;
  FHud.SetStatus('正在处理…');
  Log('══════ 开始处理 ══════', 0);
  Log('目录：' + Env, 0);
  if FResolveNote <> '' then Log(FResolveNote, 0);
  Log('生成依据：' + SourceMonGenOf(Env) + '（有底稿就用底稿，结果可重复）', 0);
  if not FileExists(BakMonGenOf(Env)) then
    Log('首次处理：先把当前 MonGen.txt 备份成底稿 ' + MONGEN_BAK + '（写回前完成）', 0);
  if Opt.UseMapFilter then
    Log(Format('地图范围：已勾选 %d / 共 %d 张（未勾选的图还原回 MonGen.txt，不进脚本）',
      [CheckedMapCount, FMaps.Count]), 0)
  else
    Log('地图范围：全部地图', 0);
  Log(Format('配置：数量阈值=%d 时间阈值=%d 百分比=%d 小图阈值=%d 屏蔽=[%s] 刷秒=%d 清秒=%d',
    [Opt.FilterCountLe, Opt.FilterTimeGe, Opt.SpawnPercent, Opt.SmallMapTotalLt,
     Opt.Blacklist, Opt.DynSpawnSec, Opt.DynClearSec]), 0);
  // 生成 + 写回放后台线程，主线程只负责逐行播放日志 → 界面不卡
  SetBusy(True);
  StartWork(0, Env, Opt);
end;

procedure TMainForm.DoCancel(Sender: TObject);
var
  Env: string;
  Opt: TGenOptions;
begin
  try
    Env := ResolveEnvir;
  except
    on E: Exception do
    begin
      ShowMessage(E.Message);
      Exit;
    end;
  end;
  if MessageBox(Handle,
    '确定要「取消智能刷怪」吗？' + #13#10 + #13#10 +
    '将执行：' + #13#10 +
    '· 从底稿（' + MONGEN_BAK + '）还原 MonGen.txt' + #13#10 +
    '· 移除 RobotManage / AutoRunRobot 里的桥(#CALL)与调度行' + #13#10 +
    '· 删除本工具生成的 刷怪脚本・清怪脚本',
    '确认取消智能刷怪', MB_YESNO or MB_ICONQUESTION) <> IDYES then Exit;

  Opt := CollectOptions;
  Hud;
  FHud.ClearLog;
  FHud.SetStatus('正在取消…');
  Log('══════ 取消智能刷怪 ══════', 0);
  Log('目录：' + Env, 0);
  if FResolveNote <> '' then Log(FResolveNote, 0);
  SetBusy(True);
  StartWork(1, Env, Opt);
end;

{ ---------------- TGenThread：后台干活，日志回推主线程 ---------------- }

constructor TGenThread.Create(AOwner: TMainForm; AMode: Integer; const AEnv: string;
  const AOpt: TGenOptions);
begin
  inherited Create(True);          // 创建后挂起，由 Start 启动
  FreeOnTerminate := True;
  FOwner := AOwner;
  FMode := AMode;
  FEnv := AEnv;
  FOpt := AOpt;
  FOk := False;
  FStat := '';
end;

procedure TGenThread.Push(const S: string; Kind: Integer);
begin
  // 回主线程写日志（入 HUD 队列，逐行播放）
  TThread.Queue(nil,
    procedure
    begin
      if FOwner <> nil then
        FOwner.Log(S, Kind);
    end);
end;

procedure TGenThread.Execute;
var
  R: TGenResult;
  Rpt: string;
  SL: TStringList;
  i: Integer;
begin
  try
    if FMode = 0 then
    begin
      R := ProcessSpawn(SourceMonGenOf(FEnv), FOpt);   // 始终从底稿重新生成
      try
        Push(R.Stat, 0);
        R.SaveTo(FEnv, FOpt);
        Push('✔ 已写回（写前已备份 + 去重）：', 1);
        Push('   MonGen.txt', 1);
        Push('   QuestDiary\刷怪脚本-擎天智能.txt', 1);
        Push('   QuestDiary\清怪脚本-擎天智能.txt', 1);
        Push('   Robot_def\RobotManage.txt / AutoRunRobot.txt', 1);
        Push('   重复点「开始处理」不会产生重复的桥/调度。', 1);
        Push('   重启 M2 后生效。', 1);
      finally
        R.Free;
      end;
      FStat := '处理完成（已写回）。';
    end
    else
    begin
      Rpt := CancelSmart(FEnv, FOpt);
      SL := TStringList.Create;
      try
        SL.Text := Rpt;
        for i := 0 to SL.Count - 1 do
          if Trim(SL[i]) <> '' then Push('  ' + SL[i], 0);
      finally
        SL.Free;
      end;
      Push('完成。重启 M2 后生效。', 1);
      FStat := '已取消智能刷怪。';
    end;
    FOk := True;
  except
    on E: Exception do
    begin
      FOk := False;
      FStat := E.Message;
    end;
  end;
end;

{ ---------------- 主线程侧 ---------------- }

procedure TMainForm.StartWork(AMode: Integer; const Env: string; const Opt: TGenOptions);
var
  T: TGenThread;
begin
  T := TGenThread.Create(Self, AMode, Env, Opt);
  T.OnTerminate := WorkDone;
  T.Start;
end;

procedure TMainForm.WorkDone(Sender: TObject);
var
  T: TGenThread;
begin
  T := Sender as TGenThread;
  if T.Ok then
  begin
    Log(T.Stat, 1);
    FHud.SetStatus(T.Stat);
  end
  else
  begin
    Log('✘ 失败：' + T.Stat, 2);
    FHud.SetStatus('处理失败。');
  end;
  SetBusy(False);
  DoLoad(nil);
end;

procedure TMainForm.SetBusy(const Busy: Boolean);
begin
  FBtnRun.Enabled := not Busy;
  FBtnCancel.Enabled := not Busy;
  FBtnBrowse.Enabled := not Busy;
  FMapBox.Enabled := not Busy;
  FBtnSelAll.Enabled := not Busy;
  FBtnSelNone.Enabled := not Busy;
  FBtnSelInv.Enabled := not Busy;
end;

procedure TMainForm.FormClose(Sender: TObject; var Action: TCloseAction);
begin
  Action := caFree;
  Application.Terminate;
end;

end.
