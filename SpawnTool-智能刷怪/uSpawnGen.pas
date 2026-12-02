unit uSpawnGen;

{ LF 刷怪配置生成器：把"原始 MonGen.txt"按规则拆成
   ① 精简静态表(MonGen.txt)  ② 动态刷怪脚本  ③ 动态清怪脚本
   ④ RobotManage 追加桥  ⑤ AutoRunRobot 追加调度

  规则(实测对拍自「智能刷怪配置器」的输出，醉月长歌)：
   - 屏蔽名单(Blacklist, '|'分隔) -> 保留静态表(不进脚本、不删除)
   - 时间 >= FilterTimeGe         -> 留静态表(引擎原生刷，长周期/BOSS 行不进脚本)
   - ScriptCnt(图) = Σ 数量 of 该图中"数量 > FilterCountLe"且未被删、未保留静态的行
     · 若 ScriptCnt(图) < SmallMapTotalLt 且未勾"处理小图" -> **整图保留静态**(不生成脚本)
     · 否则: 数量 <= FilterCountLe -> 留静态表 ; 数量 > FilterCountLe -> 进动态刷怪脚本
   - 刷怪总量 cap = 该图动态怪总量 × SpawnPercent%（逐行 round 累加）；同时作为"回补触发地板"：地图怪数 < cap 即补
   - 刷怪块(入口): CheckMapHumanCount 图 > 0 + NOT CheckMonMap 图 cap(=总数×SpawnPercent%) → 触发后错峰刷出该图全部动态怪(每批自带 CheckMapHumanCount 守卫)
   - 清怪块: CheckMapHumanCount 图 < 1  +  CheckMonMap 图 ClearMonGt -> RandomKillMon ...
   - 全量守恒: 原行数 = 静态表 + 脚本行数 }

interface

uses
  System.SysUtils, System.Classes, System.Generics.Collections,
  Winapi.Windows,
  uSpawnCore;

type
  TGenOptions = record
    Blacklist: string;
    FilterCountLe: Integer;
    FilterTimeGe: Integer;
    SpawnPercent: Integer;
    SmallMapTotalLt: Integer;
    ProcessSmallMap: Boolean;
    DynSpawnSec: Integer;
    DynClearSec: Integer;
    ClearMonGt: Integer;
    BatchCount: Integer;      // 每批累计刷怪数量上限（防一次刷太多卡顿）
    BatchDelayMs: Integer;    // 批与批之间的延时(毫秒)，用 DelayCall 错峰执行
    UseMapFilter: Boolean;    // True=只处理勾选的地图（未勾选的图原样保留，完全不进脚本）
    MapFilter: string;        // 勾选的地图名，'|' 分隔（UseMapFilter=True 时生效）
    MergeFile: string;        // 可选：把该文件中"底稿里没有的地图"补进来（一般是现行 MonGen.txt）
    SpawnScriptName: string;
    ClearScriptName: string;
    SpawnLabel: string;
    ClearLabel: string;
    SpawnBridgeLabel: string;
    ClearBridgeLabel: string;
    Brand: string;
  end;

  TGenResult = class
  public
    MonGenLines: TStringList;
    SpawnScript: TStringList;
    ClearScript: TStringList;
    RobotManageAdd: TStringList;
    AutoRunAdd: TStringList;
    BatchDetail: TStringList;
    Stat: string;
    constructor Create;
    destructor Destroy; override;
    procedure SaveTo(const ServerEnvirDir: string; const Opt: TGenOptions);
  end;

function DefaultGenOptions: TGenOptions;
function ProcessSpawn(const OrigMonGenFile: string; const Opt: TGenOptions): TGenResult;
{ 取消智能刷怪：从底稿还原 MonGen.txt，
  并移除 RobotManage/AutoRunRobot 里本工具(及原作者)留下的桥/调度行，删掉生成的脚本文件。
  返回可读的执行结果文本。 }
function CancelSmart(const ServerEnvirDir: string; const Opt: TGenOptions): string;
{ 返回某地图"待进脚本怪量"，供界面/诊断使用 }
function CalcScriptCnt(const OrigMonGenFile: string; const Opt: TGenOptions;
  const MapName: string): Integer;
{ 底稿文件路径：MonGen-擎天智能自动备份不可删除.txt（每次处理都基于它重新生成） }
function BakMonGenOf(const ServerEnvirDir: string): string;
{ 旧名处理：旧的 MonGen-自动备份.txt 一律删除（新底稿还不存在时先把它顶上来），返回说明 }
function MigrateBakFile(const ServerEnvirDir: string): string;
{ 生成来源：有底稿就用底稿，否则用现行 MonGen.txt }
function SourceMonGenOf(const ServerEnvirDir: string): string;
{ 把 ExtraFile 里"Doc 中还没有的地图"整行补进来，返回补进的地图数 }
function MergeNewMaps(Doc: TMonGenDoc; const ExtraFile: string): Integer;

implementation

function DefaultGenOptions: TGenOptions;
begin
  Result.Blacklist := '';
  Result.FilterCountLe := 1;
  Result.FilterTimeGe := 60;
  Result.SpawnPercent := 50;
  Result.SmallMapTotalLt := 50;
  Result.ProcessSmallMap := False;
  Result.DynSpawnSec := 20;
  Result.DynClearSec := 60;
  Result.ClearMonGt := 2;
  Result.BatchCount := 150;     // 每批最多累计 150 只
  Result.BatchDelayMs := 1000;  // 批间隔 1 秒
  Result.UseMapFilter := False; // 默认全部地图都处理
  Result.MapFilter := '';
  Result.MergeFile := '';
  Result.SpawnScriptName := '刷怪脚本-擎天智能.txt';
  Result.ClearScriptName := '清怪脚本-擎天智能.txt';
  Result.SpawnLabel := '@刷怪_擎天智能';
  Result.ClearLabel := '@清怪_擎天智能';
  Result.SpawnBridgeLabel := '@刷怪_擎天';
  Result.ClearBridgeLabel := '@清怪_擎天';
  Result.Brand := '擎天智能';
end;

constructor TGenResult.Create;
begin
  inherited;
  MonGenLines := TStringList.Create;
  SpawnScript := TStringList.Create;
  ClearScript := TStringList.Create;
  RobotManageAdd := TStringList.Create;
  AutoRunAdd := TStringList.Create;
  BatchDetail := TStringList.Create;
end;

destructor TGenResult.Destroy;
begin
  MonGenLines.Free;
  SpawnScript.Free;
  ClearScript.Free;
  RobotManageAdd.Free;
  AutoRunAdd.Free;
  BatchDetail.Free;
  inherited;
end;

{ ---------------- 底稿 / 来源选择 ---------------- }

function BakMonGenOf(const ServerEnvirDir: string): string;
begin
  Result := IncludeTrailingPathDelimiter(ServerEnvirDir) + MONGEN_BAK_SUBDIR + '\' + MONGEN_BAK;
end;

function SourceMonGenOf(const ServerEnvirDir: string): string;
var
  Env, Bak, Live: string;
begin
  Env := IncludeTrailingPathDelimiter(ServerEnvirDir);
  Bak := BakMonGenOf(ServerEnvirDir);
  Live := Env + 'MonGen.txt';
  if FileExists(Bak) then Exit(Bak);
  Result := Live;
end;

function MigrateBakFile(const ServerEnvirDir: string): string;
var
  Env, Bak, RootBak, Old, S: string;

  procedure Msg(const Text: string);
  begin
    if S <> '' then S := S + '；';
    S := S + Text;
  end;

begin
  S := '';
  Env := IncludeTrailingPathDelimiter(ServerEnvirDir);
  Bak := BakMonGenOf(ServerEnvirDir);      // 新位置：Envir\擎天智能底稿\ 下的底稿
  RootBak := Env + MONGEN_BAK;             // 旧位置：Envir 根目录（曾与输出 MonGen.txt 混放）
  Old := Env + MONGEN_BAK_OLD;

  // 1) 根目录的同名底稿挪进子文件夹，Envir 根目录从此只剩输出 MonGen.txt
  if FileExists(RootBak) then
  begin
    ForceDirectories(ExtractFilePath(Bak));
    if FileExists(Bak) then
    begin
      // 子文件夹里已有一份（多半上次已迁移）：根目录这份是重复件，清掉免得又看混
      if DeleteFile(PChar(RootBak)) then
        Msg('已清理根目录重复底稿，底稿统一放在 ' + MONGEN_BAK_SUBDIR + '\')
      else
        Msg('根目录重复底稿删除失败（文件被占用？）');
    end
    else if MoveFile(PChar(RootBak), PChar(Bak)) then
      Msg('底稿已移入 ' + MONGEN_BAK_SUBDIR + '\ 文件夹')
    else if CopyFile(PChar(RootBak), PChar(Bak), True) and DeleteFile(PChar(RootBak)) then
      Msg('底稿已移入 ' + MONGEN_BAK_SUBDIR + '\ 文件夹')
    else
      Msg('底稿暂留根目录（移入子文件夹失败，文件被占用？）');
  end;

  // 2) 更老版本的旧名备份：让它"上位"成新底稿，避免历史原始表丢失
  if FileExists(Old) then
  begin
    if not FileExists(Bak) then
    begin
      ForceDirectories(ExtractFilePath(Bak));
      if MoveFile(PChar(Old), PChar(Bak)) then
        Msg('旧名备份 ' + MONGEN_BAK_OLD + ' 已改名为底稿')
      else if CopyFile(PChar(Old), PChar(Bak), True) then
        Msg('旧名备份 ' + MONGEN_BAK_OLD + ' 已复制为底稿');
      // 动不了就先留着，别把用户的原始表弄丢
    end
    else if DeleteFile(PChar(Old)) then
      Msg('已删除多余的同款备份 ' + MONGEN_BAK_OLD)
    else
      Msg('旧名备份 ' + MONGEN_BAK_OLD + ' 删除失败（文件被占用？）');
  end;

  Result := S;
end;

function MergeNewMaps(Doc: TMonGenDoc; const ExtraFile: string): Integer;
var
  D2: TMonGenDoc;
  Seen: TDictionary<string, Boolean>;
  i: Integer;
  R, N: TMonGenRow;
begin
  Result := 0;
  if (Doc = nil) or (ExtraFile = '') or (not FileExists(ExtraFile)) then Exit;
  if SameText(ExtraFile, Doc.SrcFile) then Exit;    // 同一个文件不必合并
  D2 := TMonGenDoc.Create;
  Seen := TDictionary<string, Boolean>.Create;
  try
    D2.LoadFromFile(ExtraFile);
    for i := 0 to Doc.Rows.Count - 1 do
      if Doc.Rows[i].IsData and (Doc.Rows[i].MapName <> '') then
        Seen.AddOrSetValue(Doc.Rows[i].MapName, True);
    for i := 0 to D2.Rows.Count - 1 do
    begin
      R := D2.Rows[i];
      if (not R.IsData) or (R.MapName = '') then Continue;
      if Seen.ContainsKey(R.MapName) then Continue;   // 底稿里已有 → 以底稿为准
      N := TMonGenRow.Create;
      N.Kind := R.Kind;
      N.LineNo := R.LineNo;
      N.Raw := R.Raw;
      N.Sep := Doc.Sep;
      N.Locked := R.Locked;
      N.MapName := R.MapName;
      N.MapX := R.MapX;
      N.MapY := R.MapY;
      N.MonName := R.MonName;
      N.SRange := R.SRange;
      N.Count := R.Count;
      N.SpTime := R.SpTime;
      N.Rate := R.Rate;
      N.Color := R.Color;
      Doc.Rows.Add(N);
      Seen.AddOrSetValue(R.MapName, True);
      Inc(Result);
    end;
  finally
    Seen.Free;
    D2.Free;
  end;
end;

function InBlacklist(const Name, BL: string): Boolean;
var
  P: TArray<string>;
  i: Integer;
begin
  Result := False;
  if (BL = '') or (Name = '') then Exit;
  P := BL.Split(['|']);
  for i := 0 to High(P) do
    if (Trim(P[i]) <> '') and SameText(Trim(P[i]), Name) then
      Exit(True);
end;

{ 该行是否不参与智能脚本（屏蔽名单）→ 保留在静态表，不再删除任何行 }
function RowDropped(const R: TMonGenRow; const Opt: TGenOptions): Boolean;
begin
  if InBlacklist(R.MonName, Opt.Blacklist) then Exit(True);
  Result := False;
end;

{ 时间 >= FilterTimeGe 的行：长周期刷怪，保留在静态表由引擎原生刷（不再删除） }
function RowNativeStatic(const R: TMonGenRow; const Opt: TGenOptions): Boolean;
begin
  Result := (Opt.FilterTimeGe > 0) and (R.SpTime >= Opt.FilterTimeGe);
end;

{ 地图名是否在勾选名单里（'|' 分隔，忽略大小写） }
function MapInFilter(const MapName, Filter: string): Boolean;
var
  P: TArray<string>;
  i: Integer;
begin
  Result := False;
  if MapName = '' then Exit;
  P := Filter.Split(['|']);
  for i := 0 to High(P) do
    if SameText(Trim(P[i]), MapName) then Exit(True);
end;

{ 该地图是否参与智能刷怪（未启用过滤时恒为 True） }
function MapEnabled(const Opt: TGenOptions; const MapName: string): Boolean;
begin
  if not Opt.UseMapFilter then Exit(True);
  Result := MapInFilter(MapName, Opt.MapFilter);
end;

function BuildCounters(Doc: TMonGenDoc; const Opt: TGenOptions;
  MapOrder: TList<string>; ScriptCnt: TDictionary<string, Integer>): Integer;
var
  i, v: Integer;
  R: TMonGenRow;
begin
  ScriptCnt.Clear;
  for i := 0 to Doc.Rows.Count - 1 do
  begin
    R := Doc.Rows[i];
    if not R.IsData then Continue;
    if (MapOrder <> nil) and (MapOrder.IndexOf(R.MapName) < 0) then
      MapOrder.Add(R.MapName);
    if RowDropped(R, Opt) then Continue;
    if RowNativeStatic(R, Opt) then Continue;   // 时间超限行保留静态，不计入脚本量
    if R.Locked then Continue;                    // @参数行：不参与统计
    if R.Count > Opt.FilterCountLe then
    begin
      if ScriptCnt.TryGetValue(R.MapName, v) then
        ScriptCnt[R.MapName] := v + R.Count
      else
        ScriptCnt.Add(R.MapName, R.Count);
    end;
  end;
  Result := 0;
end;

{ 把怪名转成可用于脚本标签的安全串：保留中文/字母/数字，其余(空格、※、∷等)替换为 _ }
function SanitizeLabelName(const S: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := '';
  for i := 1 to Length(S) do
  begin
    c := S[i];
    if (Ord(c) > 127) or ((c >= 'A') and (c <= 'Z')) or ((c >= 'a') and (c <= 'z'))
       or ((c >= '0') and (c <= '9')) then
      Result := Result + c
    else
      Result := Result + '_';
  end;
end;

function ProcessSpawn(const OrigMonGenFile: string; const Opt: TGenOptions): TGenResult;
var
  Doc: TMonGenDoc;
  i, k: Integer;
  R: TMonGenRow;
  ScriptCnt: TDictionary<string, Integer>;
  MapOrder: TList<string>;
  IsStatic: TArray<Boolean>;
  BkTotal, sc, cap, nStatic, nScriptMaps, nSel, nLocked: Integer;
  Banner: string;
  DynIdx: TList<Integer>;
  Tail: TStringList;
  j, m, BatchQty, Cum, Target, MapIdx, BatchNo, nBatches, DelayMs: Integer;
  BatchNum, Start, take, nTake: Integer;
  HasMore: Boolean;
  Rem, TakeRow, TakeAmt: TArray<Integer>;
  Blk: TStringList;
  BatchBlocks: TObjectList<TStringList>;
  BatchTargets: TList<Integer>;
  BatchLabels: TList<string>;
  MonsterKey, BlkLabel: string;
  b: Integer; nm, DetLine: string;
  MonAgg: TDictionary<string, TStringList>;
  MonOrig, MonTot: TDictionary<string, Integer>;
  MonOrder: TList<string>;
begin
  Result := TGenResult.Create;
  Result.BatchDetail.Add('; 刷怪批次明细（擎天智能）— 按地图、按怪名列出每批刷怪数量');
  Result.BatchDetail.Add('; 用法：搜「怪名」即可看到它在各图被拆成了哪几批、每批多少只');
  Doc := TMonGenDoc.Create;
  ScriptCnt := TDictionary<string, Integer>.Create;
  MapOrder := TList<string>.Create;
  DynIdx := TList<Integer>.Create;
  Tail := TStringList.Create;
  try
    Doc.LoadFromFile(OrigMonGenFile);
    // 底稿里没有、但现行 MonGen.txt 里新加的地图补进来，避免用户后加的图丢掉
    if Opt.MergeFile <> '' then
      MergeNewMaps(Doc, Opt.MergeFile);
    BuildCounters(Doc, Opt, MapOrder, ScriptCnt);

    SetLength(IsStatic, Doc.Rows.Count);
    nLocked := 0;   // 局部变量不自动清零：必须在下面首个循环(会 Inc)之前初始化
    for i := 0 to Doc.Rows.Count - 1 do
    begin
      R := Doc.Rows[i];
      if not R.IsData then
      begin
        IsStatic[i] := False;
        Continue;
      end;
      // ① 带 @参数 的刷怪行（如行尾 @BOSS刷新）：引擎特殊用法，一律原样保留
      if R.Locked then
      begin
        IsStatic[i] := True;
        Inc(nLocked);
        Continue;
      end;
      // ② 未勾选的地图：整图原样保留（不套屏蔽/时间过滤，也不进脚本）
      if not MapEnabled(Opt, R.MapName) then
      begin
        IsStatic[i] := True;
        Continue;
      end;
      // ③ 屏蔽名单：不参与智能刷怪，保留在静态表（不删除）
      if RowDropped(R, Opt) then
      begin
        IsStatic[i] := True;
        Continue;
      end;
      // ④ 时间 >= 阈值的行：长周期刷怪，保留静态由引擎原生刷
      if RowNativeStatic(R, Opt) then
      begin
        IsStatic[i] := True;
        Continue;
      end;
      if ScriptCnt.TryGetValue(R.MapName, sc) then else sc := 0;
      // 该图"待进脚本怪量"不足阈值 -> 整图保留静态
      if (not Opt.ProcessSmallMap) and (sc < Opt.SmallMapTotalLt) then
        IsStatic[i] := True
      else
        IsStatic[i] := R.Count <= Opt.FilterCountLe;
    end;

    // ---- MonGen.txt ----
    Result.MonGenLines.Add(';屏蔽怪物保留在本表（不进脚本）');
    Result.MonGenLines.Add('');
    Result.MonGenLines.Add(Format(';数量小于等于%d只、时间大于等于%d分钟、屏蔽名单、小图的行全部保留，其余转入动态脚本', [Opt.FilterCountLe, Opt.FilterTimeGe]));
    Result.MonGenLines.Add(';其余密集刷怪已转入 QuestDiary 动态脚本');
    Result.MonGenLines.Add(';地图名称 坐标X 坐标Y 怪物名称 刷怪范围 刷怪数量 时间 集中率 颜色');
    for i := 0 to Doc.Rows.Count - 1 do
      if IsStatic[i] then
        Result.MonGenLines.Add(Doc.Rows[i].BuildLine);

    // ---- 脚本 ----
    Result.SpawnScript.Add('[' + Opt.SpawnLabel + ']');
    Result.SpawnScript.Add('{');
    Result.ClearScript.Add('[' + Opt.ClearLabel + ']');
    Result.ClearScript.Add('{');
    nScriptMaps := 0;
    nBatches := 0;
    MapIdx := 0;
    for k := 0 to MapOrder.Count - 1 do
    begin
      if ScriptCnt.TryGetValue(MapOrder[k], sc) then else sc := 0;
      if (not Opt.ProcessSmallMap) and (sc < Opt.SmallMapTotalLt) then Continue;  // 小图不进脚本

      // 先收集该图要进脚本的行
      DynIdx.Clear;
      for i := 0 to Doc.Rows.Count - 1 do
      begin
        R := Doc.Rows[i];
        if not R.IsData then Continue;
        if not SameText(R.MapName, MapOrder[k]) then Continue;
        if RowDropped(R, Opt) then Continue;
        if IsStatic[i] then Continue;
        DynIdx.Add(i);
      end;
      if DynIdx.Count = 0 then Continue;      // 该图没有动态怪

      Inc(nScriptMaps);
      Inc(MapIdx);
      BatchNum := Opt.BatchCount;
      if BatchNum < 1 then BatchNum := 1;   // 防 0 / 负数导致死循环

      // 每只怪的"维持上限" = 自身数量 × 百分比（四舍五入；pct>0 且数量>0 至少留 1 只）。
      // 整图 cap = 各怪上限之和 -> 不会出现"排在后面的怪被前面大行吃光配额、永不补"的问题。
      SetLength(Rem, DynIdx.Count);
      cap := 0;
      for i := 0 to DynIdx.Count - 1 do
      begin
        R := Doc.Rows[DynIdx[i]];
        Rem[i] := (R.Count * Opt.SpawnPercent + 50) div 100;
        if (Opt.SpawnPercent > 0) and (R.Count > 0) and (Rem[i] < 1) then
          Rem[i] := 1;
        Inc(cap, Rem[i]);
      end;
      if cap < 1 then Continue;   // 百分比=0 之类：该图不进脚本

      // ---- 清怪块（每图一个，保持原样）----
      Result.ClearScript.Add('');
      Result.ClearScript.Add('#IF');
      Result.ClearScript.Add('CheckMapHumanCount  ' + MapOrder[k] + ' < 1');
      Result.ClearScript.Add('CheckMonMap  ' + MapOrder[k] + ' ' + IntToStr(Opt.ClearMonGt));
      Result.ClearScript.Add('#ACT');
      Result.ClearScript.Add('');
      for m := 0 to DynIdx.Count - 1 do
      begin
        R := Doc.Rows[DynIdx[m]];
        Result.ClearScript.Add(Format('RandomKillMon %s %s  255 1',
          [R.MapName, R.MonName]));
      end;

      // （不放任何注释：引擎不执行纯装饰，核对信息统一看《刷怪批次明细》）

      // ---- 刷怪：按 BatchCount 分批，批间用 DelayCall 错峰 ----
      // 关键修正：每条 MonGenEX 的"数量"也必须 <= BatchCount。怪量大的行（如 200 只）
      // 会被拆到多批里，每批只补一批的量，逐步补满，绝不会一次性刷出整行。
      // 入口守卫 = NOT CheckMonMap 图 cap（cap=该图动态怪总量×SpawnPercent%，即"总数50%"）。
      // 只要地图怪数跌破 50%，入口就触发，把各批错峰排出去；每批(@SPAWNB)只带
      // CheckMapHumanCount 守卫（玩家在场才刷），不再各自判阈值——这样所有怪物类型
      // 一起按比例补满（保持怪种配比），不会"张冠李戴"只补某一个怪。
      // 结果：地图怪数被托在 50% 以上（cap 是地板不是天花板），掉到 50% 以下立刻回补。
      Cum := 0;
      BatchNo := 0;
      BatchBlocks := TObjectList<TStringList>.Create;
      BatchTargets := TList<Integer>.Create;
      BatchLabels := TList<string>.Create;
      MonAgg := TDictionary<string, TStringList>.Create;
      MonOrig := TDictionary<string, Integer>.Create;
      MonTot := TDictionary<string, Integer>.Create;
      MonOrder := TList<string>.Create;
      try
        while True do
        begin
          // 找第一个还没刷完的行
          Start := -1;
          for i := 0 to DynIdx.Count - 1 do
            if Rem[i] > 0 then begin Start := i; Break; end;
          if (Start < 0) or (Cum >= cap) then Break;

          // 本批取多少：整批累计 <= BatchNum，且整图累计 <= cap
          SetLength(TakeRow, DynIdx.Count);
          SetLength(TakeAmt, DynIdx.Count);
          nTake := 0;
          BatchQty := 0;
          i := Start;
          while (i < DynIdx.Count) and (BatchQty < BatchNum) do
          begin
            if Rem[i] <= 0 then begin Inc(i); Continue; end;
            take := Rem[i];
            if BatchQty + take > BatchNum then take := BatchNum - BatchQty;
            if Cum + BatchQty + take > cap then take := cap - Cum - BatchQty;
            if take <= 0 then Break;
            TakeRow[nTake] := i;
            TakeAmt[nTake] := take;
            Inc(nTake);
            BatchQty := BatchQty + take;
            Inc(i);
          end;
          if BatchQty <= 0 then Break;
          Inc(BatchNo);

          Target := Cum + BatchQty;      // 上面已保证不会超过 cap

          // 攒下这一批的脚本段（全内联）：Robot 上下文实测不支持 DelayCall/@跳转，
          // 每段自带条件（玩家在场 + 怪数 < 本批累计阈值）+ 末尾 BREAK；
          // 调度每隔 DynSpawnSec 秒触发一次入口，怪数不够才补这一批 → 天然错峰直到 cap
          Blk := TStringList.Create;
          Blk.Add('');
          Blk.Add('#IF');
          Blk.Add('CheckMapHumanCount ' + MapOrder[k] + ' > 0');
          Blk.Add('NOT CheckMonMap ' + MapOrder[k] + ' ' + IntToStr(Target));
          Blk.Add('#ACT');
          Blk.Add('');
          for m := 0 to nTake - 1 do
          begin
            R := Doc.Rows[DynIdx[TakeRow[m]]];
            Blk.Add(Format('MonGenEX %s %d %d %s %d %d %d',
              [R.MapName, R.MapX, R.MapY, R.MonName, R.SRange, TakeAmt[m], R.Color]));
            // 累计进批次明细：按怪名记录 第N批 X只
            nm := R.MonName;
            if not MonOrig.ContainsKey(nm) then
            begin
              MonOrig.Add(nm, R.Count);
              MonOrder.Add(nm);
              MonAgg.Add(nm, TStringList.Create);
              MonTot.Add(nm, 0);
            end;
            MonAgg[nm].Add(Format('第%d批 %d只', [BatchNo, TakeAmt[m]]));
            MonTot[nm] := MonTot[nm] + TakeAmt[m];
          end;
          Blk.Add('BREAK');   // 本批补完即断，同一次调度只刷一批，下一批等下次调度
          BatchBlocks.Add(Blk);
          BatchTargets.Add(Target);

          // 减掉本批已刷的量
          for m := 0 to nTake - 1 do
            Rem[TakeRow[m]] := Rem[TakeRow[m]] - TakeAmt[m];

          Inc(nBatches);
          Cum := Cum + BatchQty;

          // 还有未刷完的行就继续，否则收尾
          HasMore := False;
          for i := 0 to DynIdx.Count - 1 do
            if Rem[i] > 0 then begin HasMore := True; Break; end;
          if not HasMore then Break;
        end;

        // 本图批次明细：按怪名汇总每批数量，写进"刷怪批次明细"txt
        if MonAgg.Count > 0 then
        begin
          Result.BatchDetail.Add('');
          Result.BatchDetail.Add('========================================');
          Result.BatchDetail.Add('地图 ' + MapOrder[k]);
          Result.BatchDetail.Add('========================================');
          for i := 0 to MonOrder.Count - 1 do
          begin
            nm := MonOrder[i];
            DetLine := nm + '：';
            for b := 0 to MonAgg[nm].Count - 1 do
            begin
              if b > 0 then DetLine := DetLine + '，';
              DetLine := DetLine + MonAgg[nm][b];
            end;
            DetLine := DetLine + Format('（合计 %d / 原 %d）', [MonTot[nm], MonOrig[nm]]);
            Result.BatchDetail.Add(DetLine);
          end;
        end;

        // 各批全内联追加（每段自带条件+BREAK，无任何 @ 跳转——Robot 上下文实测不支持）
        for j := 0 to BatchBlocks.Count - 1 do
          Tail.AddStrings(BatchBlocks[j]);
      finally
        BatchBlocks.Free;
        BatchTargets.Free;
        BatchLabels.Free;
        for nm in MonAgg.Keys do MonAgg[nm].Free;
        MonAgg.Free;
        MonOrig.Free;
        MonTot.Free;
        MonOrder.Free;
      end;
    end;
    // 分批段：全部落在同一个 { } 里面（标签在内，最后统一收尾一个 }）
    for i := 0 to Tail.Count - 1 do
      Result.SpawnScript.Add(Tail[i]);
    Result.SpawnScript.Add('');
    Result.SpawnScript.Add('}');
    Result.ClearScript.Add('');
    Result.ClearScript.Add('}');

    // ---- RobotManage 追加 ----
    Banner := ';********************** ' + Opt.Brand + ' · 智能刷怪 **********************';
    Result.RobotManageAdd.Add(Banner);
    Result.RobotManageAdd.Add('[' + Opt.SpawnBridgeLabel + ']');
    Result.RobotManageAdd.Add('#IF');
    Result.RobotManageAdd.Add('#ACT');
    Result.RobotManageAdd.Add('#CALL [\' + Opt.SpawnScriptName + '] ' + Opt.SpawnLabel);
    Result.RobotManageAdd.Add('[' + Opt.ClearBridgeLabel + ']');
    Result.RobotManageAdd.Add('#IF');
    Result.RobotManageAdd.Add('#ACT');
    Result.RobotManageAdd.Add('#CALL [\' + Opt.ClearScriptName + '] ' + Opt.ClearLabel);
    Result.RobotManageAdd.Add(Banner);

    // ---- AutoRunRobot 追加 ----
    Result.AutoRunAdd.Add(Banner);
    Result.AutoRunAdd.Add(Format('#AutoRun NPC SEC %d %s', [Opt.DynSpawnSec, Opt.SpawnBridgeLabel]));
    Result.AutoRunAdd.Add(Format('#AutoRun NPC SEC %d %s', [Opt.DynClearSec, Opt.ClearBridgeLabel]));
    Result.AutoRunAdd.Add(Banner);

    nStatic := 0;
    for i := 0 to Doc.Rows.Count - 1 do
      if IsStatic[i] then Inc(nStatic);
    Result.Stat := Format('原数据 %d 行｜静态表 %d 行｜进脚本地图 %d 个｜刷怪批次 %d 个｜脚本 %d 行',
      [Doc.CountData, nStatic, nScriptMaps, nBatches, Result.SpawnScript.Count]);
    if nLocked > 0 then
      Result.Stat := Result.Stat + Format('｜@参数锁定 %d 行（原样保留）', [nLocked]);
    if Opt.UseMapFilter then
    begin
      nSel := 0;
      for k := 0 to MapOrder.Count - 1 do
        if MapInFilter(MapOrder[k], Opt.MapFilter) then Inc(nSel);
      Result.Stat := Result.Stat + Format('｜勾选 %d/%d 张图', [nSel, MapOrder.Count]);
    end;
  finally
    Doc.Free;
    ScriptCnt.Free;
    MapOrder.Free;
    DynIdx.Free;
    Tail.Free;
  end;
end;

function CalcScriptCnt(const OrigMonGenFile: string; const Opt: TGenOptions;
  const MapName: string): Integer;
var
  Doc: TMonGenDoc;
  ScriptCnt: TDictionary<string, Integer>;
  Order: TList<string>;
begin
  Result := 0;
  Doc := TMonGenDoc.Create;
  ScriptCnt := TDictionary<string, Integer>.Create;
  Order := TList<string>.Create;
  try
    Doc.LoadFromFile(OrigMonGenFile);
    BuildCounters(Doc, Opt, Order, ScriptCnt);
    if not ScriptCnt.TryGetValue(MapName, Result) then
      Result := 0;
  finally
    Doc.Free;
    ScriptCnt.Free;
    Order.Free;
  end;
end;

{ 删除含任一关键词的行；若命中行是段标签 "[@...]"，连同其段体(到下一个段标签或空行)一起删 }
procedure CleanLegacyLines(SL: TStringList; const Keywords: string);
var
  KW: TArray<string>;
  i: Integer;

  function Hit(const T: string): Boolean;
  var
    k: Integer;
  begin
    Result := False;
    for k := 0 to High(KW) do
      if (Trim(KW[k]) <> '') and (Pos(Trim(KW[k]), T) > 0) then Exit(True);
  end;

  function IsLabel(const T: string): Boolean;
  var
    u: string;
  begin
    u := Trim(T);
    Result := (u <> '') and (u[1] = '[');
  end;

begin
  KW := Keywords.Split(['|']);
  i := 0;
  while i < SL.Count do
  begin
    if Hit(SL[i]) then
    begin
      if IsLabel(SL[i]) then
      begin
        SL.Delete(i);
        while (i < SL.Count) and (not IsLabel(SL[i])) and (Trim(SL[i]) <> '') do
          SL.Delete(i);
        while (i < SL.Count) and (Trim(SL[i]) = '') do
          SL.Delete(i);
      end
      else
        SL.Delete(i);
    end
    else
      Inc(i);
  end;
  i := SL.Count - 1;
  while i > 0 do
  begin
    if (Trim(SL[i]) = '') and (Trim(SL[i - 1]) = '') then SL.Delete(i);
    Dec(i);
  end;
end;

procedure CleanLegacyFile(const FileName, Keywords: string);
var
  SL: TStringList;
begin
  if not FileExists(FileName) then Exit;
  SL := TStringList.Create;
  try
    SL.LoadFromFile(FileName, GbkEncoding);
    CleanLegacyLines(SL, Keywords);
    SL.SaveToFile(FileName, GbkEncoding);
  finally
    SL.Free;
  end;
end;

function HasLegacy(const FileName, Keywords: string): Boolean;
var
  SL: TStringList;
  KW: TArray<string>;
  i, k: Integer;
begin
  Result := False;
  if not FileExists(FileName) then Exit;
  KW := Keywords.Split(['|']);
  SL := TStringList.Create;
  try
    SL.LoadFromFile(FileName, GbkEncoding);
    for i := 0 to SL.Count - 1 do
      for k := 0 to High(KW) do
        if (Trim(KW[k]) <> '') and (Pos(Trim(KW[k]), SL[i]) > 0) then Exit(True);
  finally
    SL.Free;
  end;
end;

function CancelSmart(const ServerEnvirDir: string; const Opt: TGenOptions): string;
var
  Env, QD, RD, MonGen, Bak, KW: string;
  SL: TStringList;
begin
  Env := IncludeTrailingPathDelimiter(ServerEnvirDir);
  QD := Env + 'QuestDiary\';
  RD := Env + 'Robot_def\';
  MonGen := Env + 'MonGen.txt';
  Bak := BakMonGenOf(Env);
  MigrateBakFile(Env);              // 旧名备份：同名新底稿已存在就删，否则顶上来
  SL := TStringList.Create;
  try
    // 1) 还原 MonGen.txt（底稿本身保留，方便下次直接再开）
    if FileExists(Bak) then
    begin
      if FileExists(MonGen) then DeleteFile(PChar(MonGen));
      if CopyFile(PChar(Bak), PChar(MonGen), True) then
      begin
        SL.Add('✔ 已从底稿 ' + MONGEN_BAK + ' 还原 MonGen.txt');
        SL.Add('   底稿本身保留（文件名已写明不可删除），下次可直接再处理');
      end
      else
        SL.Add('✘ 还原 MonGen.txt 失败（文件被占用？）');
    end
    else
      SL.Add('· 未找到底稿 ' + MONGEN_BAK + '，跳过 MonGen 还原');

    // 2) 移除 桥 / 调度 / 署名 行
    KW := Opt.Brand + '|' + Opt.SpawnBridgeLabel + '|' + Opt.ClearBridgeLabel +
          '|' + Opt.SpawnLabel + '|' + Opt.ClearLabel + '|入魔|QQ446856557';
    if FileExists(RD + 'RobotManage.txt') then
    begin
      CleanLegacyFile(RD + 'RobotManage.txt', KW);
      SL.Add('✔ RobotManage.txt：已移除 桥(#CALL)/署名 相关行');
    end;
    if FileExists(RD + 'AutoRunRobot.txt') then
    begin
      CleanLegacyFile(RD + 'AutoRunRobot.txt', KW);
      SL.Add('✔ AutoRunRobot.txt：已移除 #AutoRun 调度行');
    end;

    // 3) 删掉生成的脚本文件
    if FileExists(QD + Opt.SpawnScriptName) then
    begin
      DeleteFile(PChar(QD + Opt.SpawnScriptName));
      SL.Add('✔ 已删除 ' + Opt.SpawnScriptName);
    end;
    if FileExists(QD + Opt.ClearScriptName) then
    begin
      DeleteFile(PChar(QD + Opt.ClearScriptName));
      SL.Add('✔ 已删除 ' + Opt.ClearScriptName);
    end;

    Result := SL.Text;
  finally
    SL.Free;
  end;
end;

procedure TGenResult.SaveTo(const ServerEnvirDir: string; const Opt: TGenOptions);
var
  Env, QD, RD, MonGen, S1, S2, KW: string;
  SL: TStringList;
begin
  Env := IncludeTrailingPathDelimiter(ServerEnvirDir);
  QD := Env + 'QuestDiary\';
  RD := Env + 'Robot_def\';
  MonGen := Env + 'MonGen.txt';
  ForceDirectories(QD);
  ForceDirectories(RD);

  { 备份=底稿：只建一次，且文件名里就写明"不可删除"。
    每次处理都基于它重新生成 → 重复点「开始处理」结果一致，
    取消勾选的地图会自动还原回 MonGen.txt。 }
  MigrateBakFile(Env);                       // 旧名备份处理 + 根目录底稿归位子文件夹
  if FileExists(MonGen) and (not FileExists(BakMonGenOf(Env))) then
  begin
    ForceDirectories(ExtractFilePath(BakMonGenOf(Env)));
    if not CopyFile(PChar(MonGen), PChar(BakMonGenOf(Env)), True) then
      raise Exception.Create('底稿备份失败：' + BakMonGenOf(Env));
  end;

  { 去重关键词 = 本工具品牌/桥标签 + 原作者旧痕迹(入魔)。
    写回前先删掉旧的同类行/段，因此：
      · 重复点「开始处理」不会产生重复的桥/调度；
      · 也顺手清掉了参考工具留下的旧"入魔"桥与调度，避免两套同时刷怪。 }
  KW := Opt.Brand + '|' + Opt.SpawnBridgeLabel + '|' + Opt.ClearBridgeLabel +
        '|' + Opt.SpawnLabel + '|' + Opt.ClearLabel + '|入魔|QQ446856557';
  if FileExists(RD + 'RobotManage.txt') then
  begin
    if not FileExists(RD + 'RobotManage-自动备份.txt') then
      CopyFile(PChar(RD + 'RobotManage.txt'), PChar(RD + 'RobotManage-自动备份.txt'), True);
    CleanLegacyFile(RD + 'RobotManage.txt', KW);
  end;
  if FileExists(RD + 'AutoRunRobot.txt') then
  begin
    if not FileExists(RD + 'AutoRunRobot-自动备份.txt') then
      CopyFile(PChar(RD + 'AutoRunRobot.txt'), PChar(RD + 'AutoRunRobot-自动备份.txt'), True);
    CleanLegacyFile(RD + 'AutoRunRobot.txt', KW);
  end;

  SL := TStringList.Create;
  try
    SL.Assign(MonGenLines);
    SL.SaveToFile(MonGen, GbkEncoding);
    SL.Assign(SpawnScript);
    SL.SaveToFile(QD + Opt.SpawnScriptName, GbkEncoding);
    SL.Assign(ClearScript);
    SL.SaveToFile(QD + Opt.ClearScriptName, GbkEncoding);
    SL.Assign(BatchDetail);
    SL.SaveToFile(Env + '刷怪批次明细-擎天智能.txt', GbkEncoding);

    S1 := RD + 'RobotManage.txt';
    if FileExists(S1) then SL.LoadFromFile(S1, GbkEncoding) else SL.Clear;
    SL.AddStrings(RobotManageAdd);
    SL.SaveToFile(S1, GbkEncoding);

    S2 := RD + 'AutoRunRobot.txt';
    if FileExists(S2) then SL.LoadFromFile(S2, GbkEncoding) else SL.Clear;
    SL.AddStrings(AutoRunAdd);
    SL.SaveToFile(S2, GbkEncoding);
  finally
    SL.Free;
  end;
  MigrateBakFile(Env);              // 收尾再清一次旧名备份，保证目录里只留一份底稿
end;

end.
