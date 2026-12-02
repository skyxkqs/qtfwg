unit uSpawnCore;

{ LF(翎风引擎) 刷怪配置核心：MonGen.txt 解析 / 生成 / 带备份写回。

  实测于「醉月长歌」(翎风引擎)：
    分隔符 = 空格(0x20)  行尾 = CRLF  编码 = ANSI-GBK(936) 无 BOM
    列(9)：地图名称 | 坐标X | 坐标Y | 怪物名称 | 范围 | 数量 | 时间 | 集中率 | 颜色
    （注：文件自带的表头注释写成"地图Y值 地图X值"是**错的**，已与工具核对确认为 X 在前；
      表头里的"1"=时间、"空白填零"=集中率，均为占位文字，不可当真。）

  解析容错：按"连续空白"切；切出 >9 段时取末 5 段为
    范围/数量/时间/集中率/颜色，中间段用空格拼回怪物名（兼容怪名含空格，
    如 '喑魂行者 (2)'）。地图名假定不含空格。 }

interface

uses
  System.SysUtils, System.Classes, System.Generics.Collections;

const
  { 处理前的"原始底稿"。每次处理都从它重新生成 → 重复点「开始处理」结果一致，
    取消勾选某张图后，那张图的刷怪行会自动还原回 MonGen.txt。
    旧版本用的名字保留做自动迁移（见 uSpawnGen.MigrateBakFile）。 }
  MONGEN_BAK     = 'MonGen-擎天智能自动备份不可删除.txt';
  MONGEN_BAK_OLD = 'MonGen-自动备份.txt';
  MONGEN_BAK_SUBDIR = '擎天智能底稿';   // 底稿专用子文件夹：与输出 MonGen.txt 分开摆放，避免看混

type
  TMonGenKind = (mgComment, mgData);   // mgComment 含空行/注释，原样保留

  TMonGenRow = class
  public
    Kind: TMonGenKind;
    LineNo: Integer;
    Raw: string;
    Sep: Char;            // 字段分隔符(装载探测, 默认空格)
    Locked: Boolean;      // True=带 @参数 的特殊刷怪行（如行尾 @BOSS刷新）→ 一律原样保留
    MapName: string;      // 1 地图名称
    MapX: Integer;        // 2 坐标X  (X 在前)
    MapY: Integer;        // 3 坐标Y
    MonName: string;      // 4 怪物名称
    SRange: Integer;      // 5 范围
    Count: Integer;       // 6 数量
    SpTime: Integer;      // 7 时间
    Rate: Integer;        // 8 集中率
    Color: Integer;       // 9 颜色
    procedure ParseFrom(const ALine: string; ALineNo: Integer; ASep: Char);
    function BuildLine: string;
    function IsData: Boolean;
  end;

  TMonGenDoc = class
  private
    FRows: TObjectList<TMonGenRow>;
    FSrcFile: string;
    FSep: Char;
  public
    constructor Create;
    destructor Destroy; override;
    procedure LoadFromFile(const AFileName: string);
    procedure SaveToFile(const AFileName: string);   // 先备份到 <同名>-自动备份.txt
    function CountData: Integer;
    procedure FillDistinct(Maps, Mons: TStringList);
    property Rows: TObjectList<TMonGenRow> read FRows;
    property SrcFile: string read FSrcFile;
    property Sep: Char read FSep;
  end;

function GbkEncoding: TEncoding;
function SplitWhitespace(const S: string): TArray<string>;
procedure LoadMapDisplayNames(const AMapInfoFile: string; List: TStringList);
{ 读 MapInfo.txt 建"地图名 -> 中文显示名"映射。
   LF 两种写法：
     [假人图1|XL新增地图0088<TAB>幽冥甬道]      -> 地图名=假人图1  中文=幽冥甬道
     [截图地图 截图地图] / [0150 皇宫]           -> 前半=地图名     后半=中文 }
procedure LoadMapCnNames(const AMapInfoFile: string;
  Dict: TDictionary<string, string>);

implementation

uses
  Winapi.Windows;

var
  _Gbk: TEncoding = nil;

function GbkEncoding: TEncoding;
begin
  if _Gbk = nil then
    _Gbk := TEncoding.GetEncoding(936);
  Result := _Gbk;
end;

function SplitWhitespace(const S: string): TArray<string>;
var
  i, n: Integer;
  cur: string;
begin
  SetLength(Result, 0);
  cur := '';
  n := 0;
  for i := 1 to Length(S) do
    if (S[i] = ' ') or (S[i] = #9) then
    begin
      if cur <> '' then
      begin
        SetLength(Result, n + 1);
        Result[n] := cur;
        Inc(n);
        cur := '';
      end;
    end
    else
      cur := cur + S[i];
  if cur <> '' then
  begin
    SetLength(Result, n + 1);
    Result[n] := cur;
  end;
end;

{ ---------------- TMonGenRow ---------------- }

procedure TMonGenRow.ParseFrom(const ALine: string; ALineNo: Integer; ASep: Char);
var
  P: TArray<string>;
  s: string;
  i, n, firstNum: Integer;
begin
  LineNo := ALineNo;
  Raw := ALine;
  Sep := ASep;
  Locked := False;
  s := Trim(ALine);
  if s = '' then
  begin
    Kind := mgComment;
    Exit;
  end;
  if (s[1] = ';') or (s[1] = '\') or (s[1] = '#') then
  begin
    Kind := mgComment;
    Exit;
  end;
  P := SplitWhitespace(s);
  n := Length(P);
  if n < 4 then
  begin
    Kind := mgComment;   // 连 地图/X/Y/怪名 都凑不齐 -> 当注释原样保留
    Exit;
  end;
  Kind := mgData;
  { 行尾/字段里带 @参数 的行（如 ... @BOSS刷新）：列数不标准、是引擎特殊用法，
    一律"锁定"，工具只读不写（保留在 MonGen.txt，不进脚本、不做任何过滤） }
  for i := 0 to n - 1 do
    if (P[i] <> '') and (P[i][1] = '@') then
    begin
      Locked := True;
      Break;
    end;
  MapName := P[0];
  MapX    := StrToIntDef(P[1], 0);   // X 在前
  MapY    := StrToIntDef(P[2], 0);
  if n >= 9 then
  begin
    { 完整 9+ 段：末 5 段固定为 范围/数量/时间/集中率/颜色，中间段拼回怪名 }
    firstNum := n - 5;
    if firstNum < 3 then firstNum := 3;
    MonName := P[3];
    for i := 4 to firstNum - 1 do
      MonName := MonName + ' ' + P[i];
    SRange := StrToIntDef(P[firstNum], 0);
    Count  := StrToIntDef(P[firstNum + 1], 0);
    SpTime := StrToIntDef(P[firstNum + 2], 0);
    Rate   := StrToIntDef(P[firstNum + 3], 0);
    Color  := StrToIntDef(P[firstNum + 4], 0);
  end
  else
  begin
    { 缺尾字段行(4~8 段)：按空读取——怪名取单段 P[3]，数字按固定位置，
      缺的当 0（与引擎"尾字段缺省"语义一致；写回时 BuildLine 补齐为 9 段标准行）。
      例外：颜色缺省=255（引擎默认名色，0 是另一种颜色，不能补 0） }
    MonName := P[3];
    SRange := 0;  Count := 0;  SpTime := 0;  Rate := 0;  Color := 255;
    if n >= 5 then SRange := StrToIntDef(P[4], 0);
    if n >= 6 then Count  := StrToIntDef(P[5], 0);
    if n >= 7 then SpTime := StrToIntDef(P[6], 0);
    if n >= 8 then Rate   := StrToIntDef(P[7], 0);
  end;
end;

function TMonGenRow.IsData: Boolean;
begin
  Result := Kind = mgData;
end;

function TMonGenRow.BuildLine: string;
begin
  if (Kind = mgData) and (not Locked) then
    Result := MapName + Sep + IntToStr(MapX) + Sep + IntToStr(MapY) + Sep +
              MonName + Sep + IntToStr(SRange) + Sep + IntToStr(Count) + Sep +
              IntToStr(SpTime) + Sep + IntToStr(Rate) + Sep + IntToStr(Color)
  else
    Result := Raw;      // 注释行 / 锁定的 @参数行 → 原样吐回，一个字符都不改
end;

{ ---------------- TMonGenDoc ---------------- }

constructor TMonGenDoc.Create;
begin
  inherited Create;
  FRows := TObjectList<TMonGenRow>.Create(True);
  FSep := ' ';
end;

destructor TMonGenDoc.Destroy;
begin
  FRows.Free;
  inherited;
end;

procedure TMonGenDoc.LoadFromFile(const AFileName: string);
var
  SL: TStringList;
  i: Integer;
  R: TMonGenRow;
  s: string;
begin
  FSrcFile := AFileName;
  FRows.Clear;
  FSep := ' ';
  SL := TStringList.Create;
  try
    SL.LoadFromFile(AFileName, GbkEncoding);
    for i := 0 to SL.Count - 1 do
    begin
      s := Trim(SL[i]);
      if (s <> '') and (s[1] <> ';') and (s[1] <> '\') and (s[1] <> '#')
         and (Pos(#9, s) > 0) then
      begin
        FSep := #9;
        Break;
      end;
    end;
    for i := 0 to SL.Count - 1 do
    begin
      R := TMonGenRow.Create;
      R.ParseFrom(SL[i], i + 1, FSep);
      FRows.Add(R);
    end;
  finally
    SL.Free;
  end;
end;

procedure TMonGenDoc.SaveToFile(const AFileName: string);
var
  SL: TStringList;
  i: Integer;
  Bak: string;
begin
  if FileExists(AFileName) then
  begin
    Bak := IncludeTrailingPathDelimiter(ExtractFilePath(AFileName)) + MONGEN_BAK;
    if FileExists(Bak) then DeleteFile(PChar(Bak));
    CopyFile(PChar(AFileName), PChar(Bak), True);
  end;
  SL := TStringList.Create;
  try
    for i := 0 to FRows.Count - 1 do
      SL.Add(FRows[i].BuildLine);
    SL.SaveToFile(AFileName, GbkEncoding);
  finally
    SL.Free;
  end;
end;

function TMonGenDoc.CountData: Integer;
var
  i: Integer;
begin
  Result := 0;
  for i := 0 to FRows.Count - 1 do
    if FRows[i].IsData then Inc(Result);
end;

procedure TMonGenDoc.FillDistinct(Maps, Mons: TStringList);
var
  i: Integer;
  R: TMonGenRow;
begin
  if Maps <> nil then
  begin
    Maps.Sorted := True; Maps.Duplicates := dupIgnore; Maps.Clear;
  end;
  if Mons <> nil then
  begin
    Mons.Sorted := True; Mons.Duplicates := dupIgnore; Mons.Clear;
  end;
  for i := 0 to FRows.Count - 1 do
  begin
    R := FRows[i];
    if not R.IsData then Continue;
    if (Maps <> nil) and (R.MapName <> '') then Maps.Add(R.MapName);
    if (Mons <> nil) and (R.MonName <> '') then Mons.Add(R.MonName);
  end;
end;

procedure LoadMapDisplayNames(const AMapInfoFile: string; List: TStringList);
var
  SL: TStringList;
  i, p, q: Integer;
  s, seg: string;
begin
  if not FileExists(AMapInfoFile) then Exit;
  SL := TStringList.Create;
  try
    SL.LoadFromFile(AMapInfoFile, GbkEncoding);
    for i := 0 to SL.Count - 1 do
    begin
      s := Trim(SL[i]);
      if s = '' then Continue;
      p := Pos('[', s);
      q := Pos(']', s);
      if (p = 1) and (q > p + 1) then
      begin
        seg := Copy(s, p + 1, q - p - 1);
        p := Pos('|', seg);
        if p > 0 then seg := Copy(seg, 1, p - 1);
        seg := Trim(seg);
        if seg <> '' then List.Add(seg);
      end;
    end;
  finally
    SL.Free;
  end;
end;

procedure LoadMapCnNames(const AMapInfoFile: string;
  Dict: TDictionary<string, string>);
var
  SL: TStringList;
  i, p, q, t: Integer;
  s, inner, nm, cn: string;
  Tk: TArray<string>;
begin
  if (Dict = nil) or (not FileExists(AMapInfoFile)) then Exit;
  Dict.Clear;
  SL := TStringList.Create;
  try
    SL.LoadFromFile(AMapInfoFile, GbkEncoding);
    for i := 0 to SL.Count - 1 do
    begin
      s := Trim(SL[i]);
      if (s = '') or (s[1] <> '[') then Continue;
      p := Pos('[', s);
      q := Pos(']', s);
      if (q <= p + 1) then Continue;
      inner := Trim(Copy(s, p + 1, q - p - 1));
      if inner = '' then Continue;
      p := Pos('|', inner);
      if p > 0 then
      begin
        nm := Trim(Copy(inner, 1, p - 1));
        cn := Copy(inner, p + 1, MaxInt);
        // 资源文件名与中文名之间一般是 TAB，也有空格
        t := 0;
        while t < Length(cn) do
        begin
          Inc(t);
          if (cn[t] = #9) or (cn[t] = ' ') then
          begin
            cn := Trim(Copy(cn, t + 1, MaxInt));
            Break;
          end;
        end;
        cn := Trim(cn);
      end
      else
      begin
        Tk := SplitWhitespace(inner);
        nm := '';
        cn := '';
        if Length(Tk) >= 1 then nm := Tk[0];
        if Length(Tk) >= 2 then cn := Tk[1];
      end;
      if (nm = '') or (cn = '') then Continue;
      if SameText(nm, cn) then Continue;          // 没有真正的中文别名
      Dict.AddOrSetValue(nm, cn);
    end;
  finally
    SL.Free;
  end;
end;

initialization

finalization
  if _Gbk <> nil then
    _Gbk.Free;

end.
