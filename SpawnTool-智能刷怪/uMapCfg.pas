unit uMapCfg;

{ 地图勾选配置持久化 —— MonGen-地图勾选.dat（与 MonGen.txt 同目录）

  目的：每个版本目录记住"哪些地图参与智能刷怪"，第二次打开直接读回来。

  文件格式（GBK / ANSI，行式，';' 为行注释）：

      ;==== 擎天智能 · 智能刷怪 地图勾选配置 ====
      ;文件版本=1
      ;更新时间=2026-09-21 15:40:12
      ;已加入 = 参与智能刷怪（会进刷怪/清怪脚本）
      ;未加入 = 不参与（整图原样保留在 MonGen.txt）
      ;可以直接改本文件（把地图名在两个小节之间挪），重新载入即可生效

      [已加入]
      假人图1                ; 402只
      回音山洞               ; 30只

      [未加入]
      比奇省                 ; 120只

  更新策略 = **增量**，不是整体覆写：
    · 已存在的行**原样保留**（顺序、缩进、用户手写注释都不动），只把计数注释刷新；
    · 状态变了的行，用**原来的整行文本**从一个小节挪到另一个小节；
    · 新出现的地图，追加到对应小节末尾；
    · 文件里有、但当前 MonGen.txt 里已没有的地图，保留不动（万一服务端又加回来还能认）。 }

interface

uses
  System.SysUtils, System.Classes, System.Generics.Collections,
  uSpawnCore;

const
  MAPCFG_FILENAME = 'MonGen-地图勾选.dat';
  MAPCFG_SEC_IN   = '[已加入]';
  MAPCFG_SEC_OUT  = '[未加入]';

type
  TMapCfgStat = record
    AddedIn: Integer;    // 新追加到「已加入」的地图数
    AddedOut: Integer;   // 新追加到「未加入」的地图数
    Moved: Integer;      // 状态发生变更、被挪动小节的地图数
    Total: Integer;      // 本次参与同步的地图数
    FileTotal: Integer;  // 文件里最终保留的条目总数
  end;

  TMapCfg = class
  private
    FPath: string;
  public
    constructor Create(const APath: string);
    function Exists: Boolean;
    function FileName: string;
    procedure SetPath(const P: string);
    { 读出两个名单（纯地图名，已去注释） }
    procedure Load(InMaps, OutMaps: TStringList);
    { 按当前勾选状态增量写回文件，返回变更统计 }
    function Save(const Maps: TStringList; const Qty: TDictionary<string, Integer>;
      const Checked: TDictionary<string, Boolean>): TMapCfgStat;
  end;

implementation

{ 去掉行尾注释并压缩空白 -> 地图名 }
function CleanName(const S: string): string;
var
  p: Integer;
begin
  Result := Trim(S);
  p := Pos(';', Result);
  if p > 0 then Result := Trim(Copy(Result, 1, p - 1));
end;

{ 判断某行是不是小节标题：0=不是  1=已加入  2=未加入  -1=其它小节。
  注意：必须用**返回值**而不是 var/out 参数带出小节号 —— out 参数每次调用都会清零，
  会把上一行刚记住的小节状态擦掉（血泪 bug：数据行因此全落进头部）。 }
function SecKind(const S: string): Integer;
begin
  Result := 0;
  if (S <> '') and (S[1] = '[') then
  begin
    if SameText(S, MAPCFG_SEC_IN) then Result := 1
    else if SameText(S, MAPCFG_SEC_OUT) then Result := 2
    else Result := -1;
  end;
end;

{ 只在我们自己写的 " ; N只 " 计数注释上刷新数字，用户手写注释原样保留 }
function RefreshCount(const Line: string; Qty: Integer): string;
var
  p: Integer;
  head, cm: string;
  v: Integer;
begin
  Result := Line;
  p := Pos(';', Line);
  if p = 0 then Exit;
  head := Copy(Line, 1, p);
  cm := Trim(Copy(Line, p + 1, MaxInt));
  if not cm.EndsWith('只') then Exit;
  cm := Trim(Copy(cm, 1, Length(cm) - 1));
  if not TryStrToInt(cm, v) then Exit;
  Result := head + ' ' + IntToStr(Qty) + '只';
end;

constructor TMapCfg.Create(const APath: string);
begin
  inherited Create;
  FPath := APath;
end;

procedure TMapCfg.SetPath(const P: string);
begin
  FPath := P;
end;

function TMapCfg.FileName: string;
begin
  Result := FPath;
end;

function TMapCfg.Exists: Boolean;
begin
  Result := (FPath <> '') and FileExists(FPath);
end;

procedure TMapCfg.Load(InMaps, OutMaps: TStringList);
var
  SL: TStringList;
  i, Sec, kk: Integer;
  s, nm: string;
begin
  if InMaps <> nil then InMaps.Clear;
  if OutMaps <> nil then OutMaps.Clear;
  if not Exists then Exit;
  SL := TStringList.Create;
  try
    SL.LoadFromFile(FPath, GbkEncoding);
    Sec := 0;
    for i := 0 to SL.Count - 1 do
    begin
      s := Trim(SL[i]);
      if s = '' then Continue;
      if s[1] = ';' then Continue;
      kk := SecKind(s);
      if kk <> 0 then begin Sec := kk; Continue; end;
      if (Sec <> 1) and (Sec <> 2) then Continue;
      nm := CleanName(s);
      if nm = '' then Continue;
      if Sec = 1 then
      begin
        if InMaps <> nil then InMaps.Add(nm);
      end
      else if OutMaps <> nil then OutMaps.Add(nm);
    end;
  finally
    SL.Free;
  end;
end;

function TMapCfg.Save(const Maps: TStringList; const Qty: TDictionary<string, Integer>;
  const Checked: TDictionary<string, Boolean>): TMapCfgStat;
var
  Head, L1, L2: TStringList;
  Idx1, Idx2: TDictionary<string, Integer>;
  Exist: TDictionary<string, Boolean>;   // 文件里出现过的所有地图名
  SL: TStringList;
  i, j, k, q, want, Sec, kk: Integer;
  s, nm, line: string;
  ck: Boolean;
begin
  Result.AddedIn := 0;
  Result.AddedOut := 0;
  Result.Moved := 0;
  Result.Total := 0;
  Result.FileTotal := 0;

  Head := TStringList.Create;
  L1 := TStringList.Create;
  L2 := TStringList.Create;
  Idx1 := TDictionary<string, Integer>.Create;
  Idx2 := TDictionary<string, Integer>.Create;
  Exist := TDictionary<string, Boolean>.Create;
  SL := TStringList.Create;
  try
    // ---- ① 拆开旧文件：头部 + 两个小节（行文本原样保留）----
    Sec := 0;
    if Exists then
    begin
      SL.LoadFromFile(FPath, GbkEncoding);
      for i := 0 to SL.Count - 1 do
      begin
        s := Trim(SL[i]);
        if s = '' then Continue;
        if s[1] = ';' then
        begin
          if (Sec = 0) and (Pos('更新时间=', s) > 0) then Continue;  // 时间戳行重建
          Head.Add(SL[i]);
          Continue;
        end;
        kk := SecKind(s);
        if kk <> 0 then begin Sec := kk; Continue; end;
        nm := CleanName(s);
        if nm = '' then Continue;
        case Sec of
          1: begin
               if not Idx1.ContainsKey(nm) then Idx1.Add(nm, L1.Count);
               if not Exist.ContainsKey(nm) then Exist.Add(nm, True);
               if not Idx1.TryGetValue(nm, j) then j := -1;
               if j = L1.Count then L1.Add(SL[i])        // 首次出现
               else L1[j] := SL[i];                      // 重复行以最后一条为准
             end;
          2: begin
               if not Idx2.ContainsKey(nm) then Idx2.Add(nm, L2.Count);
               if not Exist.ContainsKey(nm) then Exist.Add(nm, True);
               if not Idx2.TryGetValue(nm, j) then j := -1;
               if j = L2.Count then L2.Add(SL[i])
               else L2[j] := SL[i];
             end;
        else
          Head.Add(SL[i]);   // 其它小节里的内容当头部原样保留
        end;
      end;
    end;

    // ---- ② 逐张地图：原地保留 / 挪小节 / 追加 ----
    if Maps <> nil then
    begin
      Result.Total := Maps.Count;
      for i := 0 to Maps.Count - 1 do
      begin
        nm := Maps[i];
        if nm = '' then Continue;
        if not Checked.TryGetValue(nm, ck) then ck := False;
        if not Qty.TryGetValue(nm, q) then q := 0;
        Exist.AddOrSetValue(nm, True);
        want := 1;
        if not ck then want := 2;

        if Idx1.TryGetValue(nm, j) then
        begin
          // 已在「已加入」
          if want = 1 then
            L1[j] := RefreshCount(L1[j], q)
          else
          begin
            line := L1[j];                 // 用原行文本搬过去，注释不丢
            Idx1.Remove(nm);
            L1.Delete(j);                  // 必须真的删掉旧小节里的那一行
            if not Idx2.ContainsKey(nm) then Idx2.Add(nm, L2.Count);
            L2.Add(line);
            Idx1.Clear;
            for k := 0 to L1.Count - 1 do  // L1 缺了一条 -> 重建索引
              Idx1.AddOrSetValue(CleanName(L1[k]), k);
            Inc(Result.Moved);
          end;
        end
        else if Idx2.TryGetValue(nm, j) then
        begin
          // 已在「未加入」
          if want = 2 then
            L2[j] := RefreshCount(L2[j], q)
          else
          begin
            line := L2[j];
            Idx2.Remove(nm);
            L2.Delete(j);                  // 同上：删掉旧小节里的原行
            if not Idx1.ContainsKey(nm) then Idx1.Add(nm, L1.Count);
            L1.Add(line);
            Idx2.Clear;
            for k := 0 to L2.Count - 1 do
              Idx2.AddOrSetValue(CleanName(L2[k]), k);
            Inc(Result.Moved);
          end;
        end
        else
        begin
          // 新地图 -> 追加到目标小节末尾
          line := nm + '                ; ' + IntToStr(q) + '只';
          if want = 1 then
          begin
            Idx1.AddOrSetValue(nm, L1.Count);
            L1.Add(line);
            Inc(Result.AddedIn);
          end
          else
          begin
            Idx2.AddOrSetValue(nm, L2.Count);
            L2.Add(line);
            Inc(Result.AddedOut);
          end;
        end;
      end;
    end;

    Result.FileTotal := L1.Count + L2.Count;

    // ---- ③ 写回 ----
    SL.Clear;
    if Head.Count = 0 then
    begin
      SL.Add(';==== 擎天智能 · 智能刷怪 地图勾选配置 ====');
      SL.Add(';文件版本=1');
      SL.Add(';已加入 = 参与智能刷怪（会进刷怪/清怪脚本）');
      SL.Add(';未加入 = 不参与（整图原样保留在 MonGen.txt）');
      SL.Add(';可以手工改动本文件：把地图名在两个小节之间挪，重新载入即生效');
    end
    else
    begin
      for i := 0 to Head.Count - 1 do SL.Add(Head[i]);
    end;
    SL.Add(';更新时间=' + FormatDateTime('yyyy-mm-dd hh:nn:ss', Now));
    SL.Add('');
    SL.Add(MAPCFG_SEC_IN);
    for i := 0 to L1.Count - 1 do SL.Add(L1[i]);
    SL.Add('');
    SL.Add(MAPCFG_SEC_OUT);
    for i := 0 to L2.Count - 1 do SL.Add(L2[i]);
    ForceDirectories(ExtractFilePath(FPath));
    SL.SaveToFile(FPath, GbkEncoding);
  finally
    SL.Free;
    Head.Free;
    L1.Free;
    L2.Free;
    Idx1.Free;
    Idx2.Free;
    Exist.Free;
  end;
end;

end.
