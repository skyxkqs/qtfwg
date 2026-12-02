unit uCruise;
{ ==============================================================================
  uCruise.pas  —  v4.0 巡航挂机核心模块 (地图级决策, 无UI)
  ------------------------------------------------------------------------------
  功能蓝图(参考 GEE 服务端巡航页):
    · 9 个地图槽位: 记录当前地图名(GameAPI.MapTitle) / 清除 / 显示
    · 无怪随机: S 秒(15-60)视野无怪 → 随机传送卷 (冷却 4s)
    · 单图时长: N 秒(60-3600) → 切换下一记录地图 (SendSay 服务端命令)
    · 死后继续巡航 (开关; 关=死亡即停巡航)
    · [20%]残血自动回城 (开关; 冷却 15s)
    · 身边有人随机 (开关; 玩家进入 200px → 随机飞, 冷却 8s)
    · 自动全屏嘲讽 (开关; 有怪时每 30s 施放嘲讽技能)
  模块化设计(为融入 PROJ1 准备):
    · 本单元只做决策与配置状态, UI 在 uBotFrame, 持久化在 uConfig
    · 工作线程调用 CruiseTick; UI 线程调用 Rec/Clear/Start/Stop (临界区保护)
    · 换图命令模板可配置: SwitchCmd 中 MAP 占位符替换为地图名
      (默认 @ZYCRUISE MAP, 由 M2 端 PROJ1 插件/脚本执行 MAPMOVE)
  ============================================================================== }
interface
uses
  Windows, SysUtils, Classes, uMemScan, uBotState;

const
  CRUISE_MAX_MAPS = 8;   { v1.4.16 FIX: must match uConfig CruiseMaps[0..7]! Was 9 = OOB read of adjacent globals as string = heap corruption / random freeze+crash }
  { v2.1.1: 无攻随机飞固定计时(用户要求固定10秒, 不再可配置) }
  CRUISE_NOATK_SEC = 10;
  { UI线程消息(Worker经PostMessage异步请求, 避免Worker线程直接调引擎API) }
  CRUISE_WM_MAP   = $80C8;   { = WM_APP+200 UI线程刷新地图名缓存 }
  CRUISE_WM_CMD   = $80C9;   { = WM_APP+201 UI线程发送命令队列 }

{ ---- UI线程: 地图槽管理 ---- }
procedure CruiseRecMap(slot: Integer);              { 记录当前地图到槽(0..8) }
procedure CruiseClearMap(slot: Integer);            { 清除槽 }
function  CruiseGetMap(slot: Integer): string;      { 读槽显示 }

{ ---- v1.4.42: 两阶段记录(M2确认后才写槽) ---- }
procedure CruiseRecMsgText(const txt: string);   { 消息钩子喂M2 SysMsg文本(游戏线程) }
procedure CruiseRecPoll;                         { DrawScene3每帧轮询: M2回复/2s超时落槽 }
function  CruiseRecTakeDirty: Boolean;           { 取走面板刷新标志 }
function  CruiseRecPendingActive: Boolean;      { v1.4.43: 记录确认等待中(uBotBridge诊断用) }
procedure CruiseNoteMapKey(const s: string);     { v3.3: packet-decoded map code (unique key), fed from game thread }

{ ---- v1.4.45: M2巡航开关状态(@ZYSTATUS, 面板/按钮显隐依据) ---- }
procedure CruiseQuerySrvStatus;                 { 查询M2端启用状态(回复走消息钩子) }
procedure CruiseQueryAcStatus;                  { v2.1.2: 查询M2端封挂检测开关(回复走消息钩子) }
function  CruiseSrvEnabled: Boolean;            { M2端启用状态(未回复前默认True) }
function  CruiseSrvAcEnabled: Boolean;          { v2.1.2: M2端封挂检测开关(未回复前默认True=保守放行) }
function  CruiseSrvStatusKnown: Boolean;         { 是否已收到过M2状态回复 }
function  CruiseSrvAcKnown: Boolean;             { v2.2.4: 是否已收到过 @ZYAC 回复(区分"未知"与"明确关闭") }
function  CruiseSrvAcConfirmed: Boolean;        { v2.2.4: 是否收到过 M2 真实 @ZYAC 回复(主循环据此停止重查) }
procedure CruiseSetSrvAcOn(AValue: Boolean);     { v2.2.4: 显式设置封挂开关(超时保守放行用) }
{ v2.2.7: 由【网关】下发的封挂开关状态驱动(替代 @ZYAC 链路)。
  AKnown=False(网关未收到 M2 上报/已过期) 一律按【关闭】处理 —— 用户 2026-09-28 拍板:
  只有 M2 明确上报"已开启", 客户端才工作。 }
procedure CruiseApplyGatewayAcState(AKnown, AOn: Boolean);

{ ---- UI线程: 巡航控制 ---- }
procedure CruiseStart;
procedure CruiseStop;
function  CruiseActive: Boolean;
function  CruiseStatusLine: string;                { UI 状态行文本 }

{ ---- 工作线程: 每循环调用(内部 1000ms 节流) ---- }
procedure CruiseTick;

{ ---- 配置装载(uConfig 调用, Load/Save 后同步) ---- }
procedure CruiseSetMap(slot: Integer; const mapName: string);
procedure CruiseApplySettings(noMonSec, perMapSec: Integer;
  deathCont, lowHp, playerAvoid, taunt: Boolean; tauntSkill: Integer);

{ 内部状态查询 }
function  CruiseCurSlot: Integer;
function  CruiseMapTimeLeft: Integer;              { 当前图剩余秒 }

{ ---- 挂机模块复用: 回城/复活后每秒恢复1% (@ZYHEAL) ---- }
{ 返回 True=仍在恢复中(需继续等待); False=HP/MP已达标 }
function  CruiseHealOnce(const me: TPlayerState): Boolean;

{ ---- 挂机模块复用: 死亡复活/随机飞后进入恢复流程 ---- }
{ (每秒@ZYHEAL -> 满血 -> 30s CD -> 自动传回目标图, 由CruiseTick接管) }
procedure CruiseBeginTownRecovery;

{ ---- UI线程: 注册消息目标窗口 + 处理异步消息(uBotFrame面板过程调用) ---- }
procedure CruiseSetUiWnd(w: HWND);
procedure CruiseHandleUiMsg(msg: UINT);

{ ---- 死亡复活: 发 @ZYREVIVE <token>, M2端 ReAlive+MoveToHome 回城复活 ---- }
{ 内部3s节流防狂发; 复活后由 CruiseTick 恢复流程接管(@ZYHEAL->满血->30s->传回) }
procedure CruiseNotifyRevive;

{ ---- 内挂自动挂机联动: on=True 发 @ZYAUTOPLAY 开启 / False 发停止 ---- }
{ M2 QF [@ZYAUTOPLAY] 执行 StartAutoPlayGame / [@ZYSTOPPLAY] 执行 StopAutoPlayGame }
procedure CruiseNotifyAutoPlay(on: Boolean);

{ ---- HUD快照(uBotBridge.DrawScene3渲染线程读取, 只读派生量) ---- }
type
  TCruiseHud = record
    Active      : Boolean;   { 巡航开/停 }
    MapName     : string;    { 当前地图 }
    Slot        : Integer;   { 当前槽(1基) }
    SlotMax     : Integer;
    PlayerAvoidLeftSec: Integer;   { v3: 有人随机 CD 剩余秒(供 HUD 显示), -1=不适用 }
    TargetMap   : string;    { 换图目标 }
    MapLeftSec  : Integer;   { 本图剩余秒, -1=不计 }
    NoMonLeftSec: Integer;   { 无怪剩余秒, -1=有怪 }
    NoAtkLeftSec: Integer;   { v2.1.1: 无攻倒计时剩余秒(10→0), -1=开关未开/不适用 }
    IdleNoAtkOn: Boolean;    { v2.1.5: 无攻随机飞开关(HUD据此隐藏怪物行, 开启时不显示有怪没怪) }
    NearestPl  : Integer;    { v1.4.39: 最近玩家距离px, 0=没人(供HUD状态行) }
    TownState   : Integer;   { 0=战斗 1=回城中 2=恢复中(满血) 3=CD等待 }
    TownCdSec   : Integer;   { CD剩余秒 }
  end;

function CruiseHud: TCruiseHud;

implementation

uses
  uUtils, uConfig, uSimInput, ClientAPI, uVmpMark;

{ 内部: Min2 (本单元未引用Math) }
function Min2(a, b: Integer): Integer;
begin
  if a < b then Result := a else Result := b;
end;

var
  g_Lock  : TRTLCriticalSection;
  g_Active: Boolean = False;

  { 决策状态(仅工作线程写) }
  g_CurSlot      : Integer = 0;      { 当前巡航槽 }
  g_LastMap      : string = '';      { 最近观测到的地图名 }
  g_MapEnterTick : DWORD = 0;        { 进入当前地图时刻 }
  g_NoMonTick    : DWORD = 0;        { 无怪开始时刻(0=有怪) }
  g_LastFlyTick  : DWORD = 0;        { 上次随机飞(冷却共用) }
  g_LastAtkTick  : DWORD = 0;        { v2.1.0: 我最近一次发起攻击/施法(me.TargetId<>0)的时刻, 怪打我不算 }
  g_LastMonHP    : Integer = 0;      { v2.1.4: 上tick 200px活怪HP总和, 下降=有输出(引擎挂机攻击在M2侧执行不经客户端, TargetId恒0) }
  g_LastAliveMon : Integer = 0;      { v2.1.4b: 上tick活怪数, 减少=有怪被击杀(HP链不可用时的冗余输出信号) }
  g_DbgIdleTick  : DWORD = 0;        { v2.1.4b: 诊断日志3秒节流(定位后删) }
  g_LastRecallTick: DWORD = 0;      { 上次残血回城 }
  g_LastTauntTick: DWORD = 0;       { 上次嘲讽 }
  g_LastSwitchTick: DWORD = 0;      { 上次发换图命令 }
  g_TickThrottle : DWORD = 0;       { 1000ms 节流(v1.4.19: 降频省资源, 冷却均秒级无影响) }
  { 换图状态机: 0 idle / 1 sent(等待切图) / 2 confirmed }
  g_SwitchState   : Integer = 0;
  g_SwitchSentTick: DWORD = 0;
  { 回城/复活后恢复门控 (@ZYHEAL) }
  g_Healing       : Boolean = False;
  g_LastHealTick  : DWORD = 0;
  g_HealFailStreak: Integer = 0;   { v1.4.30: 恢复无效退避(HP不动->间隔递增至10s) }
  g_HealCount: Integer = 0;       { v1.4.36: 恢复期HEAL发送次数(上限3, 防无效重试刷屏) }
  g_HealLastHP    : Integer = -1;
  g_LastCmdSentTick: DWORD = 0;    { v1.4.30: M2命令节流(每条>=300ms) }
  { 回城/复活后恢复: 直接满血满蓝, 完成后15s才允许换图 }
  g_TownRecovery : Boolean = False;
  g_TownOkTick   : DWORD = 0;     { 满血完成时刻, 换图需再等15s }
  g_TownStartTick: DWORD = 0;     { 恢复开始时刻(60s兜底防卡死) }
  { UI异步桥: Worker线程不直接调引擎API(MapTitle/SendSay), 经PostMessage由UI线程执行 }
  g_UiWnd         : HWND = 0;              { 消息目标(挂机面板窗口) }
  g_MapCache      : string = '';           { 地图名缓存: 传送名/键(UI线程写/Worker读) }
  g_MapDisplayCache: string = '';          { v3: 地图显示名缓存(仅HUD展示) }
  g_DbgLastRaw    : string = '';           { v3 诊断: 上次打印过的原始地图标题(定位串图用, 可删) }
  g_DbgLastBarMsg : string = '';           { v3 诊断: 上次打印过的含 | 的 SysMsg(可删) }
  g_PktMapKey     : string = '';           { v3.3: packet-decoded map code (unique key; more unique than display name) }
  g_MapCacheReq   : Boolean = False;       { Worker请求刷新标志 }
  g_CmdQueue      : TStringList = nil;     { 待发命令队列(g_Lock保护) }
  g_AutoPlayLast  : Integer = -1;  { -1 unknown / 0 stop / 1 start: last ZYAUTOPLAY state sent }
  { revive: 死亡发@ZYREVIVE的节流(v1.4.20) }
  g_LastReviveTick  : DWORD = 0;
  g_WasDead        : Boolean = False;  { v1.4.33: 死亡->活着跳变兜底(引擎自动复活/手动复活也进恢复流程) }
  { cruise start: delay @ZYAUTOPLAY 1 until arrived at target map (avoid M2 deadlock: autoplay+mapmove same tick) }
  g_AutoPlayPending : Boolean = False;
  g_StartTick      : DWORD = 0;     { debounce: CruiseStop ignored 600ms after start }
  { v1.4.42: 记录两阶段(先问M2再写槽) — 游戏线程访问(点击/消息钩子/DrawScene3);
    结构体g_Lock保护, g_RecReplySt对齐Integer原子写 }
  g_RecPending : Boolean = False;
  g_RecSlot    : Integer = -1;
  g_RecMapNm   : string  = '';
  g_RecMapLbl  : string  = '';
  g_RecTick    : DWORD   = 0;
  g_RecReplySt : Integer = 0;     { 0=等待 1=M2允许 2=M2拒绝 }
  g_RecUiDirty : Boolean = False;
  { v1.4.45: M2巡航开关状态(@ZYSTATUS回复维护; 消息钩子线程写, UI线程读) }
  g_SrvCruiseOn    : Boolean = True;   { 默认启用(未收到回复前不隐藏面板) }
  g_SrvStatusKnown : Boolean = False;
  { v2.1.3: M2封挂检测开关(@ZYAC回复维护) — False时不注册/不心跳/不扫描/不上报; 默认False(关闭), 上线后由@ZYAC询问M2实际状态决定 — 管理员关闭时玩家不再以开启态跑一轮 }
  g_SrvAcOn        : Boolean = False;
  { v2.2.4: 是否已收到过 @ZYAC 回复 — 用于区分"未知"(需继续查询/超时保守放行)
    与"明确关闭"(应老老实实等待开关打开, 不可放行) }
  g_SrvAcKnown     : Boolean = False;
  { v2.2.4: 是否收到过 M2 真实 @ZYAC 回复 — 与 g_SrvAcKnown 区分:
    g_SrvAcKnown=True 可能来自"超时保守放行"(并未真正收到回复);
    g_SrvAcConfirmed=True 一定来自 M2 真实回"[封挂] 检测已启用/已关闭"。
    主循环据此决定是否继续低频重查, 直到拿到 M2 权威状态。 }
  g_SrvAcConfirmed : Boolean = False;

{ ==============================================================================
  内部: 读当前地图名(引擎 ANSI)
  ============================================================================== }
{ 内部: 读引擎原始地图标题串(含传送名/显示名的完整串) }
function _CurMapRaw: string;
var
  i: Integer;
  codes: string;
begin
  Result := '';
  if not Assigned(@GameAPI.MapTitle) then Exit;
  try
    if GameAPI.MapTitle <> nil then
      Result := string(AnsiString(PAnsiChar(GameAPI.MapTitle())));
  except end;
  { v3 诊断: 原始地图标题变化时打印(含字符码点) — 用于定位"串图/改名"。定位后可删 }
  if Result <> g_DbgLastRaw then
  begin
    g_DbgLastRaw := Result;
    codes := '';
    for i := 1 to Length(Result) do
    begin
      if i > 48 then begin codes := codes + '...'; Break; end;
      codes := codes + IntToHex(Ord(Result[i]), 4) + ' ';
    end;
    DebugLog('[MapDbg] raw=[%s] len=%d codes=%s', [Result, Length(Result), codes]);
  end;
end;

{ 内部: 拆分地图标题(格式: "传送名 显示名" 或 "新名|原名 显示名"; | = 改名)
   AKey  = 传送名(首个 | 或 空白之前; MAPMOVE/FindMap 用它) — 内部唯一键
   ADisp = 显示名(首个空白之后; 仅 HUD 展示) }
procedure _SplitMapTitle(const raw: string; var AKey, ADisp: string);
var
  i: Integer;
  c: Char;
begin
  { 传送名: 第一个 | / 空白 之前 }
  AKey := Trim(raw);
  for i := 1 to Length(raw) do
  begin
    c := raw[i];
    if (c = '|') or (c = '｜') or (c = ' ') or (c = #9) or (c = #$3000) then
    begin
      AKey := Trim(Copy(raw, 1, i - 1));
      Break;
    end;
  end;
  { 显示名: 第一个 空白 之后(没有则退化为传送名) }
  ADisp := '';
  for i := 1 to Length(raw) do
  begin
    c := raw[i];
    if (c = ' ') or (c = #9) or (c = #$3000) then
    begin
      ADisp := Trim(Copy(raw, i + 1, MaxInt));
      Break;
    end;
  end;
  if ADisp = '' then ADisp := AKey;
end;

{ v3.3: packet-decoded map code takes priority over display-name-derived key }
function _MapKeyOr(const fallback: string): string;
begin
  EnterCriticalSection(g_Lock);
  try
    Result := g_PktMapKey;
  finally
    LeaveCriticalSection(g_Lock);
  end;
  if Result = '' then Result := fallback;
end;

{ v3.3: game thread: store map code (first line of decoded SM_CHANGEMAP payload) }
procedure CruiseNoteMapKey(const s: string);
var
  seg, last: string;
  i: Integer;
begin
  { decode = file CRLF alias; transfer key is the LAST segment (alias, part before '|') }
  last := ''; seg := '';
  for i := 1 to Length(s) + 1 do
  begin
    if (i > Length(s)) or (s[i] = #13) or (s[i] = #10) then
    begin
      seg := Trim(seg);
      if seg <> '' then last := seg;
      seg := '';
    end
    else
      seg := seg + s[i];
  end;
  if last = '' then Exit;
  EnterCriticalSection(g_Lock);
  try
    g_PktMapKey := last;
  finally
    LeaveCriticalSection(g_Lock);
  end;
  DebugLog('[Cruise] mapkey(pkt)=[%s]', [last]);
end;

{ 内部: 当前地图"传送名"(内部键: 记录/比较/换图) }
function _CurMapName: string;
var
  raw, disp: string;
begin
  raw := _CurMapRaw;
  _SplitMapTitle(raw, Result, disp);
  Result := _MapKeyOr(Result);   { v3.3 }
end;

{ 内部: 当前地图"显示名"(仅 HUD 展示) }
function _CurMapDisplayName: string;
var
  raw, key: string;
begin
  raw := _CurMapRaw;
  _SplitMapTitle(raw, key, Result);
end;

{ 内部: 槽位地图名(调用方持锁) }
{ v3.3: slot string = key + #1 + display; key = transfer map code, display = in-game name }
function _KeyPart(const s: string): string;
var
  p: Integer;
begin
  p := Pos(#1, s);
  if p > 0 then Result := Copy(s, 1, p - 1) else Result := s;
end;
function _DispPart(const s: string): string;
var
  p: Integer;
begin
  p := Pos(#1, s);
  if p > 0 then Result := Copy(s, p + 1, MaxInt) else Result := s;
end;
function _MapAt(i: Integer): string;
begin
  Result := '';
  if (i < 0) or (i >= CRUISE_MAX_MAPS) then Exit;
  { v2.2.9 FIX: CruiseMaps[] 为共享 string(Worker 持锁写/UI 线程读), 读侧也须进 g_Lock,
    否则引用计数型字符串的无锁并发读写会堆损坏。CS 可重入, 已在锁内的调用安全 }
  EnterCriticalSection(g_Lock);
  try
    Result := _KeyPart(CruiseMaps[i]);
  finally
    LeaveCriticalSection(g_Lock);
  end;
end;

{ 内部: 找下一个非空槽(循环 1..9 步), 全空返回 -1 }
function _NextSlot(fromSlot: Integer): Integer;
var
  k, idx: Integer;
begin
  Result := -1;
  for k := 1 to CRUISE_MAX_MAPS do
  begin
    idx := (fromSlot + k) mod CRUISE_MAX_MAPS;
    if _MapAt(idx) <> '' then begin Result := idx; Exit; end;
  end;
end;

{ 内部: 当前地图在槽列表中的索引, -1 = 不在列表 }
function _SlotOfMap(const mapName: string): Integer;
var
  i: Integer;
begin
  Result := -1;
  { v2.2.9 FIX: 同上 — 读共享 CruiseMaps[] 须持 g_Lock(CruiseStart 中此调用在锁外) }
  EnterCriticalSection(g_Lock);
  try
    for i := 0 to CRUISE_MAX_MAPS - 1 do
      if (CruiseMaps[i] <> '') and SameText(_KeyPart(CruiseMaps[i]), mapName) then
      begin
        Result := i;
        Exit;
      end;
  finally
    LeaveCriticalSection(g_Lock);
  end;
end;

{ 内部: 发送换图命令(服务端 MAPMOVE) }
{ 内部: 命令优先级(v1.4.30 调度器) — 数值小=优先级高 }
function _CmdPriority(const cmd: string): Integer;
begin
  if Pos('@ZYREVIVE', cmd) = 1 then Result := 0      { 复活: 最高 }
  else if Pos('@ZYAUTOPLAY', cmd) = 1 then Result := 1 { 挂机开关 }
  else if Pos('@ZYHOME', cmd) = 1 then Result := 2   { 回城 }
  else if Pos('@ZYCRUISE', cmd) = 1 then Result := 2 { 换图 }
  else if Pos('@ZYHEAL', cmd) = 1 then Result := 3   { 恢复 }
  else if Pos('@ZYTAUNT', cmd) = 1 then Result := 4  { 嘲讽 }
  else if Pos('@ZYFLY', cmd) = 1 then Result := 5    { 随机飞: 最低 }
  else Result := 3;
end;

procedure _SendChat(const cmd: string);
var
  i, pri, ins: Integer;
  tok, s: string;
begin
  { v1.4.30 调度器: Worker线程入队(优先级排序+同令牌去重), UI线程节流发送 }
  if (cmd = '') or (not Assigned(@SocketAPI.SendSay)) then Exit;
  tok := cmd;
  i := Pos(' ', tok);
  if i > 0 then tok := Copy(tok, 1, i - 1);
  pri := _CmdPriority(cmd);
  EnterCriticalSection(g_Lock);
  try
    if g_CmdQueue = nil then g_CmdQueue := TStringList.Create;
    { 同令牌去重: 新命令替换旧待发(如AUTOPLAY 1替换AUTOPLAY 0) }
    for i := g_CmdQueue.Count - 1 downto 0 do
    begin
      s := g_CmdQueue[i];
      if Pos(tok, s) = 1 then g_CmdQueue.Delete(i);
    end;
    { 按优先级插入(稳定: 同级追加队尾) }
    ins := g_CmdQueue.Count;
    for i := 0 to g_CmdQueue.Count - 1 do
      if _CmdPriority(g_CmdQueue[i]) > pri then
      begin
        ins := i;
        Break;
      end;
    g_CmdQueue.Insert(ins, cmd);
  finally
    LeaveCriticalSection(g_Lock);
  end;
  if (g_UiWnd <> 0) and IsWindow(g_UiWnd) then
    PostMessage(g_UiWnd, CRUISE_WM_CMD, 0, 0);
end;

{ 内部: UI线程直接发送(引擎调用仅限主线程) }
procedure _SendChatDirect(const cmd: string);
begin
  if (cmd = '') or (not Assigned(@SocketAPI.SendSay)) then Exit;
  try
    SocketAPI.SendSay(PChar(PAnsiChar(AnsiString(cmd))));
    { v2.0.36: 不再打印命令内容, 隐藏发送细节 }
  except
    on E: Exception do WriteLog('[Cruise] SendSay异常: ' + E.Message);
  end;
end;

{ 内部: Worker线程安全版地图名(用缓存, 异步请求UI刷新) }
{ v1.4.15: g_MapCache 是共享字符串, 任何读写都必须持 g_Lock (无锁并发字符串拷贝=引用计数竞态=堆损坏=闪退/卡死) }
function _CurMapNameSafe: string;
begin
  if g_MapCacheReq then
  begin
    EnterCriticalSection(g_Lock);   { re-entrant CS: CruiseTick 已持锁时同线程重入安全 }
    try
      Result := g_MapCache;
    finally
      LeaveCriticalSection(g_Lock);
    end;
    Exit;
  end;
  g_MapCacheReq := True;
  if (g_UiWnd <> 0) and IsWindow(g_UiWnd) then
    PostMessage(g_UiWnd, CRUISE_WM_MAP, 0, 0);
  EnterCriticalSection(g_Lock);
  try
    Result := g_MapCache;
  finally
    LeaveCriticalSection(g_Lock);
  end;
end;
{ 内部: 嘲讽令牌(按日轮换, M2 端 uCruiseCmd 同算法校验; 手输命令无法伪造) }
function _TauntToken: string;
const
  TAUNT_KEY = $5A3C91F7;
begin
  VMProtectBeginVirtualization('proj5bot.uCruise._TauntToken');
  try
  Result := IntToStr(Int64(Cardinal(Trunc(SysUtils.Date)) xor TAUNT_KEY));
  finally
    VMProtectEnd;
  end;
end;

{ 内部: 恢复令牌(与嘲讽不同盐, M2 端校验时用同盐同日期算法) }
function _HealToken: string;
begin
  VMProtectBeginVirtualization('proj5bot.uCruise._HealToken');
  try
  Result := IntToStr(Int64(Cardinal(Trunc(SysUtils.Date)) xor $7C2A5E1B));
  finally
    VMProtectEnd;
  end;
end;

{ 内部: 自动挂机开关令牌(M2 端 ValidAutoPlayToken 同盐同日期算法) }
function _AutoPlayToken: string;
begin
  VMProtectBeginVirtualization('proj5bot.uCruise._AutoPlayToken');
  try
  Result := IntToStr(Int64(Cardinal(Trunc(SysUtils.Date)) xor $3E7B5D2F));
  finally
    VMProtectEnd;
  end;
end;

{ 内部: 复活令牌(M2 端 ValidReviveToken 同盐同日期算法, 盐 $9D4F73A8) }
function _ReviveToken: string;
begin
  VMProtectBeginVirtualization('proj5bot.uCruise._ReviveToken');
  try
  Result := IntToStr(Int64(Cardinal(Trunc(SysUtils.Date)) xor $9D4F73A8));
  finally
    VMProtectEnd;
  end;
end;

{ v1.4.32: HOME/FLY/CRUISE 令牌(7条命令全保护, M2端 v2.0.19 同盐) }
function _HomeToken: string;
begin
  VMProtectBeginVirtualization('proj5bot.uCruise._HomeToken');
  try
  Result := IntToStr(Int64(Cardinal(Trunc(SysUtils.Date)) xor $4E8A6C1D));
  finally
    VMProtectEnd;
  end;
end;

function _FlyToken: string;
begin
  VMProtectBeginVirtualization('proj5bot.uCruise._FlyToken');
  try
  Result := IntToStr(Int64(Cardinal(Trunc(SysUtils.Date)) xor $6B1F9E42));
  finally
    VMProtectEnd;
  end;
end;

function _CruiseToken: string;
begin
  VMProtectBeginVirtualization('proj5bot.uCruise._CruiseToken');
  try
  Result := IntToStr(Int64(Cardinal(Trunc(SysUtils.Date)) xor $8C3D5A77));
  finally
    VMProtectEnd;
  end;
end;

{ v1.4.39: 记录校验令牌(M2 端 ValidRecChkToken 同盐 ) }
function _RecChkToken: string;
begin
  VMProtectBeginVirtualization('proj5bot.uCruise._RecChkToken');
  try
  Result := IntToStr(Int64(Cardinal(Trunc(SysUtils.Date)) xor $A5E2C4F1));
  finally
    VMProtectEnd;
  end;
end;

{ v1.4.45: 状态查询令牌(M2 端 ValidStatusToken 同盐 $2F8E4B6A) }
function _StatusToken: string;
begin
  VMProtectBeginVirtualization('proj5bot.uCruise._StatusToken');
  try
  Result := IntToStr(Int64(Cardinal(Trunc(SysUtils.Date)) xor $2F8E4B6A));
  finally
    VMProtectEnd;
  end;
end;

{ v2.1.2: 封挂开关查询令牌(M2 端 ValidAcStatusToken 同盐 $4A7D2E93) }
function _AcToken: string;
begin
  VMProtectBeginVirtualization('proj5bot.uCruise._AcToken');
  try
  Result := IntToStr(Int64(Cardinal(Trunc(SysUtils.Date)) xor $4A7D2E93));
  finally
    VMProtectEnd;
  end;
end;
{ ==============================================================================
  CruiseHealOnce - 挂机模块(bpResurrect/bpSupplyTown)复用的恢复入口
  每秒发一次 @ZYHEAL <token>, M2 端 CHANGEHP/CHANGEMP +300/+150 ≈ 1%
  返回 True = 仍在恢复(HP/MP未达标, 调用方应继续等待)
       False = 已达标, 可继续下一阶段
  ============================================================================== }
function CruiseHealOnce(const me: TPlayerState): Boolean;
var
  nowT: DWORD;
  hpOk, mpOk: Boolean;
begin
  Result := False;
  hpOk := True; mpOk := True;
  { v1.4.17: MaxHP/MaxMP<10 = m_Abil垃圾读数 -> 跳过HP/MP判定(视为达标) }
  if me.MaxHP >= 10 then
    hpOk := Int64(me.HP) * 100 >= Int64(Round(HpThreshold * 100)) * me.MaxHP;  { 面板HP阈值 }
  if me.MaxMP >= 10 then
    mpOk := Int64(me.MP) * 100 >= Int64(Round(MpThreshold * 100)) * me.MaxMP;  { 面板MP阈值 }

  if (not hpOk) or (not mpOk) then
  begin
    nowT := GetTickCount;
    if (g_LastHealTick = 0) or (nowT - g_LastHealTick >= 1000) then
    begin
      _SendChat('@ZYHEAL ' + _HealToken);
      g_LastHealTick := nowT;
    end;
    Result := True;   { 仍在恢复中 }
  end
  else
    g_LastHealTick := 0;   { 恢复完成, 重置节流 }
end;

{ ==============================================================================
  CruiseBeginTownRecovery - 死亡复活/随机飞后进入恢复流程
  (CruiseTick 3+ heal gate 接管: 每秒@ZYHEAL -> 满血 -> 30s CD -> 偏图自动传回)
  ============================================================================== }
procedure CruiseBeginTownRecovery;
begin
  EnterCriticalSection(g_Lock);
  try
    g_TownRecovery  := True;
    g_TownStartTick := GetTickCount;
    g_Healing       := False;
    g_LastHealTick  := 0;
    g_HealCount     := 0;   { v1.4.36: 恢复期HEAL限3次 }
    { v1.4.33: 重新武装挂机联动 — 引擎在死亡/回城时关闭系统挂机, }
    { 恢复完成传回目标图后必须重发 @ZYAUTOPLAY 1, 否则到图后站桩 }
    g_AutoPlayPending := True;
  finally
    LeaveCriticalSection(g_Lock);
  end;
  
end;

{ ==============================================================================
  CruiseSetUiWnd / CruiseHandleUiMsg - UI线程异步桥
  Worker线程不直接调引擎API(MapTitle/SendSay非线程安全, 会导致死锁/闪退);
  改为 PostMessage 到面板窗口, 由游戏主线程(_PanelProc)调用这里执行
  ============================================================================== }
procedure CruiseSetUiWnd(w: HWND);
begin
  g_UiWnd := w;
  { 注册后清一次积压: 面板创建前入队的命令立即补发 }
  if (w <> 0) and IsWindow(w) then
    PostMessage(w, CRUISE_WM_CMD, 0, 0);
end;

{ ==============================================================================
  CruiseNotifyRevive - 死亡时发 @ZYREVIVE <token>
  M2端: ReAlive满状态复活 + MoveToHome回城复活; 之后 TownRecovery 接管恢复
  3s节流: Worker死亡分支每10ms调用一次, 防命令风暴
  ============================================================================== }
procedure CruiseNotifyRevive;
var
  nowT: DWORD;
begin
  nowT := GetTickCount;
  if (g_LastReviveTick <> 0) and (nowT - g_LastReviveTick < 3000) then Exit;
  g_LastReviveTick := nowT;
  
  _SendChat('@ZYREVIVE ' + _ReviveToken);
  { v1.4.33: M2端已改为先回城后复活(v2.0.22), 客户端不再补发@ZYHOME; }
  { TownRecovery接管: 确认满血 -> 30s CD -> 传回目标图 }
  CruiseBeginTownRecovery;
end;

{ 内挂自动挂机联动: 发 @ZYAUTOPLAY <token> <1/0>.
  M2端 HookUserCommand 校验token后直调 PlayObject.StartAutoPlayGame/
  StopAutoPlayGame 引擎API(不依赖QF/GotoLable) }
procedure CruiseNotifyAutoPlay(on: Boolean);
var
  i: Integer;
begin
  { v1.4.7 dedup: skip if same as last sent state (prevents cmd flood) }
  if g_AutoPlayLast = Ord(on) then Exit;
  g_AutoPlayLast := Ord(on);
  { drop stale @ZYAUTOPLAY cmds still pending in queue (keep newest state only) }
  EnterCriticalSection(g_Lock);
  try
    if g_CmdQueue <> nil then
      for i := g_CmdQueue.Count - 1 downto 0 do
        if Pos('@ZYAUTOPLAY', g_CmdQueue[i]) = 1 then
          g_CmdQueue.Delete(i);
  finally
    LeaveCriticalSection(g_Lock);
  end;
  if on then
  begin
    
    _SendChat('@ZYAUTOPLAY ' + _AutoPlayToken + ' 1');
  end
  else
  begin
    
    _SendChat('@ZYAUTOPLAY ' + _AutoPlayToken + ' 0');
  end;
end;

procedure CruiseHandleUiMsg(msg: UINT);
var
  cmds: TStringList;
  mapNmUi: string;
  mapDispUi: string;
  rawUi: string;
  more: Boolean;
begin
  case msg of
    CRUISE_WM_MAP:   { UI线程: 刷新地图名缓存 }
      begin
        { v1.4.15: write shared string under g_Lock (engine call outside lock first) }
        rawUi := _CurMapRaw;
        _SplitMapTitle(rawUi, mapNmUi, mapDispUi);
        mapNmUi := _MapKeyOr(mapNmUi);   { v3.3 }
        EnterCriticalSection(g_Lock);
        try
          g_MapCache := mapNmUi;
          g_MapDisplayCache := mapDispUi;
          g_MapCacheReq := False;
        finally
          LeaveCriticalSection(g_Lock);
        end;
      end;
    CRUISE_WM_CMD:   { UI线程: 节流发送命令队列(v1.4.30 每条>=300ms, 防M2命令风暴) }
      begin
        cmds := nil;
        more := False;
        EnterCriticalSection(g_Lock);
        try
          if (g_CmdQueue <> nil) and (g_CmdQueue.Count > 0) then
          begin
            more := True;
            if (g_LastCmdSentTick = 0) or (GetTickCount - g_LastCmdSentTick >= 300) then
            begin
              cmds := TStringList.Create;
              cmds.Add(g_CmdQueue[0]);       { 队头=最高优先级 }
              g_CmdQueue.Delete(0);
              g_LastCmdSentTick := GetTickCount;
            end;
          end;
        finally
          LeaveCriticalSection(g_Lock);
        end;
        if cmds <> nil then
        try
          _SendChatDirect(cmds[0]);
        finally
          cmds.Free;
        end;
        { 队列有余: 350ms后由面板WM_TIMER(7935)续发 }
        if more and (g_UiWnd <> 0) and IsWindow(g_UiWnd) then
          SetTimer(g_UiWnd, 7935, 350, nil);
      end;
  end;
end;
procedure _SendSwitchCmd(const mapName: string);
var
  cmd: string;
begin
  if (mapName = '') or (not Assigned(@SocketAPI.SendSay)) then Exit;
  DebugLog('[MapDbg] switch target=[%s]', [mapName]);   { v3 诊断: 实际发出的换图目标 }
  { v1.4.32: 换图命令自动追加令牌 — 7条命令全Token保护 }
  cmd := StringReplace(CruiseSwitchCmd, '{MAP}', mapName, [rfIgnoreCase, rfReplaceAll]);
  if cmd = '' then Exit;
  cmd := StringReplace(cmd, '@ZYCRUISE', '@ZYCRUISE ' + _CruiseToken, []);   { 紧跟令牌 }
  _SendChat(cmd);   { 入队由UI线程发送 }
  g_LastSwitchTick := GetTickCount;
  { v2.0.36: 不再打印换图命令内容, 隐藏发送细节 }
end;

{ ==============================================================================
  UI线程接口
  ============================================================================== }
procedure CruiseRecMap(slot: Integer);
var
  nm, disp: string;
begin
  if (slot < 0) or (slot >= CRUISE_MAX_MAPS) then Exit;
  nm := _CurMapName;
  disp := _CurMapDisplayName;
  if nm = '' then
  begin
    WriteLog('[Cruise] 记录失败: 无法读取当前地图名');
    Exit;
  end;
  { v1.4.38: 记录黑名单 — BotConfig.ini [Cruise] RecordBlacklist 内的地图禁止记录 }
  if (CruiseRecordBlacklist <> nil) and (CruiseRecordBlacklist.IndexOf(nm) >= 0) then
  begin
    WriteLog('[Cruise] 记录失败: %s 在记录黑名单内(RecordBlacklist)', [nm]);
    Exit;
  end;
  { v1.4.42: 两阶段记录 — 先问M2(@ZYRECCHK), 收到"记录成功"回复或2s超时才写槽;
    原: 发完立即写槽, M2的"禁止记录"只是聊天文本, 黑名单图照样入列(用户实测) }
  EnterCriticalSection(g_Lock);
  try
    g_RecSlot := slot;
    g_RecMapNm := nm;
    g_RecMapLbl := disp;
    g_RecTick := GetTickCount;
    g_RecReplySt := 0;
    g_RecPending := True;
  finally
    LeaveCriticalSection(g_Lock);
  end;
  _SendChat('@ZYRECCHK ' + _RecChkToken + ' ' + nm);
  DebugLog('[Cruise] 槽%d 记录请求已发M2(等待确认): %s', [slot + 1, nm]);
end;

{ v1.4.42: M2 SysMsg文本喂入(网络消息钩子, 游戏线程) — 匹配@ZYRECCHK两种回复 }
procedure CruiseRecMsgText(const txt: string);
begin
  if txt = '' then Exit;
  { v3 诊断: 含 | 的 SysMsg(地图改名串可能来自 SysMsg), 去重打印 — 定位后可删 }
  if (Pos('|', txt) > 0) and (txt <> g_DbgLastBarMsg) then
  begin
    g_DbgLastBarMsg := txt;
    DebugLog('[MapDbg] sysmsg-bar=[%s]', [txt]);
  end;

  { v2.0.9: M2 gate rejected autoplay (@ZYAUTOPLAY blocked by item/currency condition);
    revert the cruise so the button/HUD do not falsely show as botting. Do NOT match the broad
    cruise-condition-not-met (that is the shared HOME/FLY/HEAL gate). }
  if g_Active and
     ((Pos('[挂机] 门禁条件不足', txt) > 0) or (Pos('自动打怪未开启', txt) > 0)) then
  begin
    EnterCriticalSection(g_Lock);
    try
      g_AutoPlayPending := False;
      if g_Active then g_Active := False;
    finally
      LeaveCriticalSection(g_Lock);
    end;
    uBotState.BotCruiseOff;
    WriteLog('[Cruise] M2 gate rejected autoplay, cruise auto-reverted');
    { v1.4.48: M2物品/货币门禁不达标拒挂 — 明确弹窗提示(WM_TOPMOST以免被游戏遮挡) }
    MessageBox(0, '智能挂机未启动：检测物品或货币不达标，无法开始挂机',
      '智能挂机', MB_OK or MB_ICONWARNING or MB_TOPMOST or MB_SETFOREGROUND);
    Exit;
  end;
  { v1.4.45: M2巡航开关状态回复(@ZYSTATUS) — 独立于记录确认 }
  if Pos('[巡航] 挂机已启用', txt) > 0 then
  begin
    g_SrvCruiseOn := True;
    g_SrvStatusKnown := True;
    Exit;
  end;
  if Pos('[巡航] 挂机已禁用', txt) > 0 then
  begin
    g_SrvCruiseOn := False;
    g_SrvStatusKnown := True;
    Exit;
  end;
  { v2.1.2: M2封挂检测开关回复(@ZYAC) — 控制封挂模块是否工作 }
  if Pos('[封挂] 检测已启用', txt) > 0 then
  begin
    g_SrvAcOn := True;
    g_SrvAcKnown := True;      { v2.2.4: 标记已知, 门禁据此停止轮询 }
    g_SrvAcConfirmed := True;  { v2.2.4: 收到 M2 真实回复, 主循环可停止重查 }
    Exit;
  end;
  if Pos('[封挂] 检测已关闭', txt) > 0 then
  begin
    g_SrvAcOn := False;
    g_SrvAcKnown := True;      { v2.2.4: 明确关闭 — 不可再"超时保守放行" }
    g_SrvAcConfirmed := True;  { v2.2.4: 收到 M2 真实回复, 主循环据此优雅退出 }
    Exit;
  end;
  if (not g_RecPending) or (g_RecReplySt <> 0) then Exit;
  if Pos('[巡航] 该地图禁止记录', txt) > 0 then
    g_RecReplySt := 2
  else if Pos('[巡航] 记录成功', txt) > 0 then
    g_RecReplySt := 1;
end;

{ v1.4.42: 记录确认轮询(PlugDrawScene3每帧调用, 游戏线程) }
procedure CruiseRecPoll;
var
  slot, act: Integer;
  fromReply: Boolean;
  nm, lbl: string;
begin
  act := 0; slot := -1; nm := ''; fromReply := False;
  EnterCriticalSection(g_Lock);
  try
    if not g_RecPending then Exit;
    if g_RecReplySt = 2 then
      act := 2
    else if g_RecReplySt = 1 then
      act := 1
    else if (g_RecTick <> 0) and (GetTickCount - g_RecTick > 5000) then
      act := 1;   { 超时兜底: 旧M2无@ZYRECCHK时不至于永远记不上 (v1.4.43: 2s->5s, M2主循环+网络延迟实测会超2s) }
    if act <> 0 then
    begin
      slot := g_RecSlot;
      nm := g_RecMapNm;
      lbl := g_RecMapLbl;
      fromReply := (g_RecReplySt <> 0);
      g_RecPending := False;
      if (act = 1) and (slot >= 0) and (slot < CRUISE_MAX_MAPS) then
        if lbl <> '' then CruiseMaps[slot] := nm + #1 + lbl else CruiseMaps[slot] := nm;
    end;
  finally
    LeaveCriticalSection(g_Lock);
  end;
  if act = 0 then Exit;
  if act = 2 then
    WriteLog('[Cruise] M2拒绝记录: %s (服务端记录黑名单)', [nm])
  else if fromReply then
    DebugLog('[Cruise] 槽%d 已记录地图(M2确认): %s', [slot + 1, nm])
  else
    WriteLog('[Cruise] 槽%d 超时兜底落槽(5s无M2回复): %s', [slot + 1, nm]);
  g_RecUiDirty := True;
end;

function CruiseRecTakeDirty: Boolean;
begin
  Result := g_RecUiDirty;
  g_RecUiDirty := False;
end;

function CruiseRecPendingActive: Boolean;
begin
  Result := g_RecPending;
end;

{ v1.4.45: M2巡航开关查询/状态 — 面板显隐依据(M2禁用=按钮消失) }
procedure CruiseQuerySrvStatus;
begin
  _SendChat('@ZYSTATUS ' + _StatusToken);
end;

function CruiseSrvEnabled: Boolean;
begin
  { v2.2.9: 与消息钩写侧同步读 }
  EnterCriticalSection(g_Lock);
  try
    Result := g_SrvCruiseOn;
  finally
    LeaveCriticalSection(g_Lock);
  end;
end;

{ v2.1.2: 封挂检测开关查询/读取 — AntiCheatPlugMain 线程据此决定是否注册/心跳/扫描 }
procedure CruiseQueryAcStatus;
begin
  _SendChat('@ZYAC ' + _AcToken);
end;

function CruiseSrvAcEnabled: Boolean;
begin
  Result := g_SrvAcOn;
end;

{ v2.2.4: 是否已收到过 @ZYAC 回复 }
function CruiseSrvAcKnown: Boolean;
begin
  Result := g_SrvAcKnown;
end;

function CruiseSrvAcConfirmed: Boolean;
begin
  Result := g_SrvAcConfirmed;
end;

{ v2.2.4: 显式设置封挂开关(超时保守放行用)。
  同时把"已知"置 True —— 表示"已作出决定, 不再等待 M2 回复",
  否则注册成功后主循环 if not CruiseSrvAcEnabled then Break 会立刻把线程
  踢回门禁, 形成"每 60 秒注册一次"的死循环。
  后续若 M2 真的回复"检测已关闭", 消息钩子会把 g_SrvAcOn 覆写回 False,
  届时主循环 Break 回门禁 —— 那时 g_SrvAcKnown 为 True, 会老老实实等待开关打开。 }
procedure CruiseSetSrvAcOn(AValue: Boolean);
begin
  g_SrvAcOn := AValue;
  g_SrvAcKnown := True;       { 已作出决定(保守放行), 门禁不再轮询 }
  g_SrvAcConfirmed := False;  { v2.2.4: 但这是"未收到真实回复"的兜底, 主循环需继续重查 }
end;

{ v2.2.7: 网关下发的开关状态(register/heartbeat 响应里的 ac_known/ac_on)。
  ? 与旧的 @ZYAC 语义不同: 未知不再是"保守放行", 而是【关闭】——
    只有 AKnown 且 AOn 才认为本服封挂在跑(g_SrvAcOn=True)。
  g_SrvAcConfirmed 置为 AKnown: True 时表示"已拿到权威状态, 无需再查";
  False 时主循环每轮心跳仍会带上状态自动刷新(网关每轮都下发)。 }
procedure CruiseApplyGatewayAcState(AKnown, AOn: Boolean);
begin
  g_SrvAcKnown := AKnown;
  g_SrvAcConfirmed := AKnown;
  if AKnown then
    g_SrvAcOn := AOn
  else
    g_SrvAcOn := False;   { 未知 = 关闭(用户拍板) }
end;

function CruiseSrvStatusKnown: Boolean;
begin
  Result := g_SrvStatusKnown;
end;

procedure CruiseClearMap(slot: Integer);
begin
  if (slot < 0) or (slot >= CRUISE_MAX_MAPS) then Exit;
  EnterCriticalSection(g_Lock);
  try
    CruiseMaps[slot] := '';
  finally
    LeaveCriticalSection(g_Lock);
  end;
  DebugLog('[Cruise] 槽%d 已清除', [slot + 1]);
end;

function CruiseGetMap(slot: Integer): string;
begin
  { v2.2.9 FIX: 读侧加锁(原无锁读 CruiseMaps[]，与 Worker 的写并发) }
  if (slot < 0) or (slot >= CRUISE_MAX_MAPS) then Result := ''
  else
  begin
    EnterCriticalSection(g_Lock);
    try
      Result := _DispPart(CruiseMaps[slot]);
    finally
      LeaveCriticalSection(g_Lock);
    end;
  end;
end;

procedure CruiseSetMap(slot: Integer; const mapName: string);
begin
  if (slot < 0) or (slot >= CRUISE_MAX_MAPS) then Exit;
  EnterCriticalSection(g_Lock);
  try
    CruiseMaps[slot] := mapName;
  finally
    LeaveCriticalSection(g_Lock);
  end;
end;

procedure CruiseApplySettings(noMonSec, perMapSec: Integer;
  deathCont, lowHp, playerAvoid, taunt: Boolean; tauntSkill: Integer);
begin
  EnterCriticalSection(g_Lock);
  try
    if noMonSec >= 0 then
    begin
      if noMonSec < 15 then noMonSec := 15;
      if noMonSec > 60 then noMonSec := 60;
      CruiseNoMonsterSec := noMonSec;
    end;
    if perMapSec >= 0 then
    begin
      if perMapSec < 60 then perMapSec := 60;
      if perMapSec > 3600 then perMapSec := 3600;
      CruisePerMapSec := perMapSec;
    end;
    CruiseContinueAfterDeath := deathCont;
    CruiseLowHpRecall := lowHp;
    CruisePlayerAvoid := playerAvoid;
    CruiseAutoTaunt := taunt;
    if tauntSkill >= 0 then CruiseTauntSkillId := tauntSkill;
  finally
    LeaveCriticalSection(g_Lock);
  end;
end;

procedure CruiseStart;
var
  slot: Integer;
  mapNm: string;
  mapDisp: string;
  rawNm: string;
begin
  { v1.4.47: M2门禁兜底 — 服务端禁用巡航时拒绝启动(面板入口已弹窗提示) }
  if not g_SrvCruiseOn then
  begin
    WriteLog('[Cruise] M2端巡航已禁用, 启动被拒绝');
    Exit;
  end;
  rawNm := _CurMapRaw;   { v1.4.14: engine call BEFORE taking g_Lock (no engine API under our lock) }
  _SplitMapTitle(rawNm, mapNm, mapDisp);
  mapNm := _MapKeyOr(mapNm);   { v3.3 }
  EnterCriticalSection(g_Lock);
  try
    if g_Active then Exit;
    g_Active := True;
    { v1.4.21: 当前图在记录列表 -> 从对应槽原地开始(不强制切槽1); 
      不在列表 -> 从槽1开始(CruiseTick 第⑦步偏图检测自动 @ZYCRUISE 飞过去) }
    slot := _SlotOfMap(mapNm);
    if slot < 0 then
      slot := _NextSlot(0);
    if slot < 0 then
    begin
      g_Active := False;
      WriteLog('[Cruise] 启动失败: 无任何已记录地图(进图后点[记]按钮)');
      Exit;   { 不弹MessageBox: 游戏内模态框易被遮挡, 看似卡死 }
    end;
    g_CurSlot := slot;
    g_AutoPlayPending := True;   { v1.4.11: do NOT send @ZYAUTOPLAY 1 yet - wait until arrived at target map }
    g_StartTick := GetTickCount;  { debounce base }
    g_MapCache := mapNm;             { 传送名(内部键) }
    g_MapDisplayCache := mapDisp;    { v3: 显示名(仅HUD) }
    g_MapCacheReq := False;
    g_LastMap := g_MapCache;
    g_MapEnterTick := GetTickCount;
    g_NoMonTick := 0;
    g_LastAtkTick := GetTickCount;   { v2.0.x: 启动即arm, 避免首tick误判"无攻击" }
    g_TickThrottle := 0;
  finally
    LeaveCriticalSection(g_Lock);
  end;

  { v1.4.18: 打怪交给系统内挂(@ZYAUTOPLAY, 到达目标图后发送), 不再调StartBot
    (中心点/半径概念已废弃); 仅开Worker检测门禁+HUD计时 }
  uBotState.BotCruiseOn;
  if _SlotOfMap(mapNm) >= 0 then
    DebugLog('[Cruise] 当前图在列表内(槽%d), 原地开始', [_SlotOfMap(mapNm) + 1])
  else
    DebugLog('[Cruise] 当前图不在列表, 飞往槽%d', [g_CurSlot + 1]);
  WriteLog('[Cruise] 巡航启动: 起始槽=%d 图=%s 无怪%d秒 换图%d秒 未攻击随机飞%d秒',
    [g_CurSlot + 1, CruiseMaps[g_CurSlot], CruiseNoMonsterSec, CruisePerMapSec, CRUISE_NOATK_SEC]);
end;

procedure CruiseStop;
begin
  { v1.4.11 debounce: ignore stop within 600ms of start (kills the start/stop oscillation 
    observed in log 10:06:59: Start->Stop->Start->Stop in same ms) }
  if (g_StartTick <> 0) and (GetTickCount - g_StartTick < 600) then
  begin
    DebugLog('[Cruise] CruiseStop debounced (started <600ms ago)');
    Exit;
  end;
  g_AutoPlayPending := False;
  CruiseNotifyAutoPlay(False);  { always notify M2 stop autoplay, even if cruise not active }
  EnterCriticalSection(g_Lock);
  try
    if not g_Active then Exit;
    g_Active := False;
  finally
    LeaveCriticalSection(g_Lock);
  end;
  uBotState.BotCruiseOff;   { v1.4.18: 门禁关闭+HUD计时清零 }
  WriteLog('[Cruise] 巡航停止');
end;

function CruiseActive: Boolean;
begin
  { v2.2.9: 跨线程读加锁(Worker 持锁改) }
  EnterCriticalSection(g_Lock);
  try
    Result := g_Active;
  finally
    LeaveCriticalSection(g_Lock);
  end;
end;

function CruiseCurSlot: Integer;
begin
  { v2.2.9: 跨线程读加锁 }
  EnterCriticalSection(g_Lock);
  try
    Result := g_CurSlot;
  finally
    LeaveCriticalSection(g_Lock);
  end;
end;

function CruiseMapTimeLeft: Integer;
var
  used, left: Integer;
begin
  Result := -1;
  { v2.2.9: 跨线程读加锁 }
  EnterCriticalSection(g_Lock);
  try
    if not g_Active then Exit;
    if g_MapEnterTick = 0 then Exit;
    used := (GetTickCount - g_MapEnterTick) div 1000;
    left := CruisePerMapSec - used;
    if left < 0 then left := 0;
    Result := left;
  finally
    LeaveCriticalSection(g_Lock);
  end;
end;

function CruiseStatusLine: string;
var
  nm: string;
  left: Integer;
begin
  if not g_Active then
  begin
    Result := '巡航: 停止';
    Exit;
  end;
  nm := _CurMapDisplayName;
  left := CruiseMapTimeLeft;
  if left >= 0 then
    Result := Format('巡航中: %s(槽%d) 剩%d:%.2d', [nm, g_CurSlot + 1, left div 60, left mod 60])
  else
    Result := Format('巡航中: %s(槽%d)', [nm, g_CurSlot + 1]);
end;

{ ==============================================================================
  CruiseHud - HUD快照(渲染线程每帧读取, 全部为只读派生量)
  ============================================================================== }
function CruiseHud: TCruiseHud;
var
  nowT: DWORD;
begin
  Result := Default(TCruiseHud);
  Result.SlotMax := CRUISE_MAX_MAPS;
  Result.NoMonLeftSec := -1;
  Result.NoAtkLeftSec := -1;
  Result.PlayerAvoidLeftSec := -1;
  Result.MapLeftSec := -1;
  Result.Active := g_Active;
  nowT := GetTickCount;
  Result.NearestPl := MainScan.NearestPl;
  { v3: 有人随机 CD 剩余秒(供 HUD 显示) }
  if CruisePlayerAvoid and (g_LastFlyTick <> 0) and
     (nowT - g_LastFlyTick < DWORD(CruisePlayerAvoidCooldown)) then
    Result.PlayerAvoidLeftSec := (CruisePlayerAvoidCooldown - Integer(nowT - g_LastFlyTick)) div 1000
  else
    Result.PlayerAvoidLeftSec := -1;   { 无CD: HUD不显示 }
  EnterCriticalSection(g_Lock);
  try
    if g_MapDisplayCache <> '' then Result.MapName := g_MapDisplayCache
    else Result.MapName := g_MapCache;
    Result.Slot := g_CurSlot + 1;
    if not g_Active then Exit;
    if _MapAt(g_CurSlot) <> '' then Result.TargetMap := _MapAt(g_CurSlot);
    if g_MapEnterTick <> 0 then
    begin
      Result.MapLeftSec := CruisePerMapSec - Integer((nowT - g_MapEnterTick) div 1000);
      if Result.MapLeftSec < 0 then Result.MapLeftSec := 0;
    end;
    if g_NoMonTick <> 0 then
    begin
      Result.NoMonLeftSec := CruiseNoMonsterSec - Integer((nowT - g_NoMonTick) div 1000);
      if Result.NoMonLeftSec < 0 then Result.NoMonLeftSec := 0;
    end;
    { v2.1.5: 开关状态供HUD隐藏怪物行(与倒计时显示无关, 开关关时怪物行照常) }
    Result.IdleNoAtkOn := CruiseIdleNoAtkFly;
    { v2.1.1: 无攻倒计时(仅开关开启时供HUD显示) — 与第5段同一计时源 g_LastAtkTick }
    if CruiseIdleNoAtkFly and (g_LastAtkTick <> 0) then
    begin
      Result.NoAtkLeftSec := CRUISE_NOATK_SEC - Integer((nowT - g_LastAtkTick) div 1000);
      if Result.NoAtkLeftSec < 0 then Result.NoAtkLeftSec := 0;
    end;
    if g_TownRecovery then
    begin
      Result.TownState := 2;   { 恢复中(满血) }
      Result.TownCdSec := 15;   { v3: 残血/死亡回城 等待CD 30s->15s }
    end
    else if (g_TownOkTick <> 0) and (nowT - g_TownOkTick < 15000) then
    begin
      Result.TownState := 3;   { CD等待 }
      Result.TownCdSec := 15 - Integer((nowT - g_TownOkTick) div 1000);
      if Result.TownCdSec < 0 then Result.TownCdSec := 0;
    end
    else if (g_LastRecallTick <> 0) and (nowT - g_LastRecallTick < 5000) then
      Result.TownState := 1;   { 回城中 }
  finally
    LeaveCriticalSection(g_Lock);
  end;
end;

{ ==============================================================================
  工作线程: 巡航决策主循环 (1000ms 节流)
  ============================================================================== }
procedure CruiseTick;
var
  me: TPlayerState;
  curMap, targetMap: string;
  nowT: DWORD;
  slot: Integer;
  mAlive: Integer;
  sc: TMainScan;
  mi: Integer;
  sCoords: string;
  coordCnt: Integer;
begin
  if not g_Active then Exit;
  nowT := GetTickCount;
  if (g_TickThrottle <> 0) and (nowT - g_TickThrottle < 1000) then Exit;
  g_TickThrottle := nowT;

  { ==== v2.1.7 快速通道: 地图变更检测+切图确认+重arm(只读缓存, 冻结期也执行) ====
    原逻辑在SafeReadPlayer之后, 冻结期SafeReadPlayer=False直接Exit,
    切图确认+@ZYAUTOPLAY重arm被拖到冻结结束(发命令时冻6s), 玩家感知5-6秒不连贯。
    地图名缓存由UI线程异步刷新(CRUISE_WM_MAP), 不受EngineBusy影响;
    本段只读缓存+发命令队列(g_CmdQueue), 不读引擎 -> 冻结期安全。 }
  EnterCriticalSection(g_Lock);
  try
    { ---- 1. 地图追踪(缓存版, Worker线程禁止直接调MapTitle) ---- }
    curMap := _CurMapNameSafe;
    if (curMap <> '') and (curMap <> g_LastMap) then
    begin
      { v2.1.7: 原SetEngineBusy(2500)已删 — ActorList重建冻结由uBotBridge消息钩在
        SM_NEWMAP/SM_CHANGEMAP到达(真实切图时刻)ForceEngineBusy(2500)精确接管;
        SetEngineBusy只延长不缩短, 此处再冻只会把恢复拖长(检测经缓存链已滞后1-1.5秒) }
      g_LastMap := curMap;
      g_MapEnterTick := nowT;
      g_NoMonTick := 0;
      g_LastAtkTick := nowT;   { v2.1.0: 进新图重新计"未攻击"秒数 }
      g_LastMonHP := 0;   { v2.1.4: 切图重置HP基线, 防旧图残留误判 }
      { v1.4.36: 每次进新图强制重arm挂机联动+清去重 — 引擎在换图/死亡时关闭系统挂机, }
      { 原g_AutoPlayLast=1去重导致到图后不再发@ZYAUTOPLAY 1(站桩根因) }
      g_AutoPlayPending := True;
      g_AutoPlayLast := -1;
      { 状态机: 若上次发了切图命令(sent=1), 且进入图就是target → 确认成功 }
      if (g_SwitchState = 1) and SameText(curMap, _MapAt(g_CurSlot)) then   { v1.4.25: 原用未赋值局部targetMap(第⑦步才赋值,此处恒空串)->确认永不成功->每次切图拖30s超时跳槽 }
      begin
        g_SwitchState := 0;
        g_SwitchSentTick := 0;
        DebugLog('[Cruise] 切图确认成功: %s (用时%dms)', [curMap, nowT - g_LastSwitchTick]);
      end;
      
    end;

    { v1.4.11: pending autoplay - send @ZYAUTOPLAY 1 only after ARRIVED at target map }
    { (fixes M2 deadlock when StartAutoPlayGame and MapRandomMove run same tick) }
    if g_AutoPlayPending and (curMap <> '') and (_MapAt(g_CurSlot) <> '') then
      if SameText(curMap, _MapAt(g_CurSlot)) then
      begin
        g_AutoPlayPending := False;
        g_SwitchState := 0;   { v1.4.28: 到达目标图=切图确认成功(原不清标志->人在目标图也拖30s超时误报跳槽) }
        g_SwitchSentTick := 0;
        CruiseNotifyAutoPlay(True);
        
      end;
  finally
    LeaveCriticalSection(g_Lock);
  end;

  { ---- v2.1.7: 冻结期到此为止。以下决策需要SDK读, 冻结期SafeReadPlayer=False ---- }
  if not SafeReadPlayer(me) then Exit;
  sc := MainScan;  { main-thread scan cache: alive-mon count / nearest player / be-attacked }

  EnterCriticalSection(g_Lock);
  try
    { ---- 2. 死亡 ---- }
    if me.Dead then
    begin
      g_WasDead := True;
      if not CruiseContinueAfterDeath then
      begin
        CruiseStop;
        Exit;
      end;
      Exit;   { 死亡时 ModDeath 分支负责发@ZYREVIVE }
    end;
    { v1.4.33: 死亡->活着跳变兜底 — 复活不经插件(引擎自动复活/手输ZYREVIVE)时, }
    { TownRecovery可能未启动(没走CruiseNotifyRevive), 这里补启动恢复+30s冷静期 }
    if g_WasDead then
    begin
      g_WasDead := False;
      if not g_TownRecovery then
      begin
        WriteLog('[Cruise] 检测到复活(非插件路径) -> 补启动恢复流程');
        CruiseBeginTownRecovery;
      end;
    end;

    { v1.4.33: 复活已由@ZYREVIVE一条命令完成(回城+满血), 无需补发@ZYHOME }

    { ---- 2.5 恢复锁 (v1.4.31) ------------------------------------------------ }
    { 残血回城/死亡复活后的 TownRecovery 期 + 15s换图CD内: 全部决策静默,       }
    { 唯一合法命令=@ZYHEAL(满血模式). 避人/无怪/嘲讽/换图/残血回城一律不触发 }
    { (原乱源: 这些决策排在旧heal gate之前, 恢复期照常发命令)                }
    if g_TownRecovery or ((g_TownOkTick <> 0) and (nowT - g_TownOkTick < 15000)) then
    begin
      if g_TownRecovery then
      begin
        { v1.4.36: 恢复期HEAL最多3次(2s节奏) — ReAlive对活人无效时不再无限重试; }
        { 死亡期间不发HEAL(等复活, 防M2门禁提示刷屏) }
        if (not me.Dead) and (g_HealCount < 120) and
           ((g_LastHealTick = 0) or (nowT - g_LastHealTick >= 2000)) then
        begin
          Inc(g_HealCount);
          _SendChat('@ZYHEAL ' + _HealToken + ' 2');
          g_LastHealTick := nowT;
        end;
        { 满血 或 已发满3次(放弃) 或 60s兜底 -> 恢复完成, 进入15s CD }
        if (((me.MaxHP >= 10) and (Int64(me.HP) * 100 >= me.MaxHP * 95)) and
            ((me.MaxMP >= 10) and (Int64(me.MP) * 100 >= me.MaxMP * 95)))
           or (g_HealCount >= 120)
           or ((g_TownStartTick <> 0) and (nowT - g_TownStartTick > 120000)) then
        begin
          g_TownRecovery := False;
          g_TownOkTick := nowT;
          g_HealFailStreak := 0; g_HealLastHP := -1;
          if (me.MaxHP >= 10) and (Int64(me.HP) * 100 >= me.MaxHP * 95) then
            WriteLog('[Cruise] 恢复完成(满血), 15s后传回目标图')
          else
            WriteLog('[Cruise] 恢复结束(HEALx%d未满血, 城内自然回血), 15s后传回', [g_HealCount]);
        end;
      end;
      Exit;   { 锁定期: 不触发任何其他决策 }
    end;

    { ---- 3. 残血回城: HP或MP低于面板阈值 -> @ZYHOME回城 -> 恢复 -> 15s -> 传回 ---- }
    { v1.4.17: MaxHP/MaxMP<10 = m_Abil垃圾读数 -> 跳过该路判定 }
    if CruiseLowHpRecall and
       ( ((me.MaxHP >= 10) and (Int64(me.HP) * 100 < Int64(Round(HpThreshold * 100)) * me.MaxHP)) or
         ((me.MaxMP >= 10) and (Int64(me.MP) * 100 < Int64(Round(MpThreshold * 100)) * me.MaxMP)) ) then
    begin
      if (g_LastRecallTick = 0) or (nowT - g_LastRecallTick > 15000) then
      begin
        g_LastRecallTick := nowT;
        WriteLog('[Cruise] 残血(HP=%d/%d MP=%d/%d)自动回城', [me.HP, me.MaxHP, me.MP, me.MaxMP]);
        _SendChat('@ZYHOME ' + _HomeToken);
        SetEngineBusy(1500);  { v2.1.7: 只需覆盖"命令发出->SM_NEWMAP到达"间隙; ActorList重建冻结由消息钩ForceEngineBusy(2500)精确接管 }
        g_TownRecovery := True; g_TownStartTick := nowT;  { 回城后: 满血+15sCD }
        Exit;
      end;
    end;

    { ---- 4. 定时嘲讽 (v1.4.50b: 读主线程扫描缓存 sc.MonXY(400px内怪坐标,
         主线程 SdkMainThreadScan 顺带收集)——Worker 线程禁止枚举 ActorList,
         之前直接调 ListNearbyMonsters 违反该红线导致恒空。活怪格坐标随
         @ZYTAUNT 上报, 服务端按坐标扣血; 缓存空=无怪不发) ---- }
    if CruiseAutoTaunt and
       ((g_LastTauntTick = 0) or (nowT - g_LastTauntTick >= 60000)) then
    begin
      g_LastTauntTick := nowT;
      sCoords := '';
      coordCnt := 0;
      for mi := 0 to sc.MonCnt - 1 do
      begin
        if sCoords <> '' then sCoords := sCoords + ';';
        sCoords := sCoords + IntToStr(sc.MonXY[mi].X) + ',' + IntToStr(sc.MonXY[mi].Y);
        Inc(coordCnt);
        if coordCnt >= 20 then Break;   { 命令长度保护 }
      end;
      if sCoords <> '' then
        _SendChat('@ZYTAUNT ' + _TauntToken + ' ' + sCoords);
    end;

    { ---- 4. 身边有人随机 (v1.4.12: use main-thread scan cache, Worker never iterates ActorList) ---- }
    if CruisePlayerAvoid and (g_SwitchState <> 1) and (sc.NearestPl > 0) and (sc.NearestPl <= CruisePlayerAvoidRange) then   { v1.4.22: 切图等待中不触发 }
    begin
      if (g_LastFlyTick = 0) or (nowT - g_LastFlyTick > DWORD(CruisePlayerAvoidCooldown)) then
      begin
        g_LastFlyTick := nowT;
        
        _SendChat('@ZYFLY ' + _FlyToken);
        Exit;
      end;
    end;

    { ---- 5. idle-no-attack => random fly (v2.1.0: 判定="我没在攻击", 优先级高于无怪) ---- }
    mAlive := sc.AliveMon;
    { v1.4.22: 扫描不可靠兜底 — 正在攻击/施法(m_nTargetRecog有目标)视为有怪(用户需求) }
    if (mAlive = 0) and (me.TargetId <> 0) then
      mAlive := 1;
    if CruiseIdleNoAtkFly then
    begin
      { v2.1.0 空闲无攻击随机飞: 活跃信号=me.TargetId(我攻击/施法的目标锁定,
        打怪/施法非0、空闲为0, uMemScan 两模式均赋值); 怪打我不算活跃(用户需求);
        且不看无怪 —— 怪在墙那头(视野有怪但够不着)也照样判空闲, 优先于无怪判断 }
      g_NoMonTick := 0;   { 无怪计时休眠, 防切回旧逻辑时残留触发 }
      { v2.1.4: 活跃信号扩展 — TargetId(客户端施法目标锁) 或 活怪HP总量下降(有输出证据)。
        引擎侧自动挂机(@ZYAUTOPLAY)的攻击在M2执行, 不经客户端, m_nTargetRecog恒0,
        原信号失效致"在打怪也判无攻10秒飞"; 怪HP下降=确实有怪被输出, 引擎挂机/墙外怪/尸体残留均成立 }
      { v2.1.5: HP/数量信号改 550px Atk 口径(200px 漏远程怪); 基线变量沿用 g_LastMonHP/g_LastAliveMon }
      { v2.1.6: 服务端证据信号 — SM_STRUCK(怪被击中回执, 全职业通吃, 打不死大怪也发) 2秒内
        或 自己施法(m_boUseMagic) 2秒内 = 正在输出。走位/待机零误报(帧动画方案已否决) }
      if (me.TargetId <> 0) or (sc.AtkMonHP < g_LastMonHP) or (sc.AtkAliveMon < g_LastAliveMon)
         or ((nowT - LastMonStruckTick) < 2000) or ((nowT - LastUseMagicTick) < 2000) then
        g_LastAtkTick := nowT;   { 我正在攻击/施法, 或活怪HP在降/活怪在减少(输出中) -> 刷新计时 }
      { v2.1.4b 诊断(定位后删): 基线更新前输出, MonHP/Alive=本tick值, LastHP/LastAlive=上tick值 }
      if (g_DbgIdleTick = 0) or (nowT - g_DbgIdleTick > 3000) then
      begin
        g_DbgIdleTick := nowT;
        DebugLog('[IdleAtk] Tgt=%d AtkHP=%d LastHP=%d AtkAlive=%d LastAlive=%d Mon200=%d HP200=%d MonCnt=%d Struck=%d Magic=%d',
          [Integer(me.TargetId), sc.AtkMonHP, g_LastMonHP, sc.AtkAliveMon, g_LastAliveMon,
           mAlive, sc.TotalMonHP, sc.MonCnt,
           Integer((nowT - LastMonStruckTick) shr 10), Integer((nowT - LastUseMagicTick) shr 10)]);
      end;
      g_LastMonHP := sc.AtkMonHP;     { v2.1.5: 基线随Atk口径(每tick更新, 回升=新怪刷入不算输出) }
      g_LastAliveMon := sc.AtkAliveMon;
      { 三重门控: 切图等待中/读图失败/不在巡航目标图 -> 不飞(交给第7/8段换图逻辑), 防白飞 }
      if (g_SwitchState <> 1) and (curMap <> '') and
         SameText(curMap, _MapAt(g_CurSlot)) then
      begin
        if g_LastAtkTick = 0 then
          g_LastAtkTick := nowT;  { 首tick兜底arm }
        if nowT - g_LastAtkTick >= DWORD(CRUISE_NOATK_SEC * 1000) then
        begin
          if (g_LastFlyTick = 0) or (nowT - g_LastFlyTick > 4000) then
          begin
            g_LastFlyTick := nowT;
            g_LastAtkTick := nowT;   { 飞完重新计N秒 }
            _SendChat('@ZYFLY ' + _FlyToken);
            Exit;
          end;
        end;
      end;
    end
    else
    begin
      { 开关关闭: 原无怪随机逻辑(v1.4.12+v1.4.22)完整保留 }
      if (mAlive = 0) and (g_SwitchState = 1) then
        g_NoMonTick := 0   { 重置计时, 到图后重新计 }
      else if mAlive = 0 then
      begin
        if g_NoMonTick = 0 then
          g_NoMonTick := nowT
        else if nowT - g_NoMonTick > DWORD(CruiseNoMonsterSec * 1000) then
        begin
          if (g_LastFlyTick = 0) or (nowT - g_LastFlyTick > 4000) then
          begin
            g_LastFlyTick := nowT;
            g_NoMonTick := nowT;

            _SendChat('@ZYFLY ' + _FlyToken);
            Exit;
          end;
        end;
      end
      else
        g_NoMonTick := 0;
    end;

    { v1.4.34: 全屏嘲讽模块已删除(无法通过插件达成, 不干扰游戏内脚本; 面板开关同步移除) }
    { ---- 7. 单图时长 → 换图 ---- }
    targetMap := _MapAt(g_CurSlot);
    if targetMap = '' then
    begin
      slot := _NextSlot(g_CurSlot);
      if slot < 0 then
      begin
        CruiseStop;
        Exit;
      end;
      g_CurSlot := slot;
      targetMap := _MapAt(g_CurSlot);
    end;

    { ---- 7a. state=sent 超时30s → 失败跳槽重试 ---- }
    if (g_SwitchState = 1) and (nowT - g_SwitchSentTick > 30000) then
    begin
      WriteLog('[Cruise] 切图超时30s失败: 槽%d(%s), 跳过下一槽重试', [g_CurSlot + 1, targetMap]);
      slot := _NextSlot(g_CurSlot);
      if slot < 0 then
      begin
        g_SwitchState := 0; g_SwitchSentTick := 0;
        CruiseStop;
        Exit;
      end;
      g_CurSlot    := slot;
      targetMap    := _MapAt(g_CurSlot);
      g_SwitchState := 0;
    end;

    if (CruisePerMapSec > 0) and (g_MapEnterTick <> 0) and
       (nowT - g_MapEnterTick > DWORD(CruisePerMapSec * 1000)) then
    begin
      { 时长到: 若当前就在目标图 → 切下一槽; 否则重发当前槽命令 }
      if SameText(curMap, targetMap) and (g_SwitchState <> 1) then
      begin
        slot := _NextSlot(g_CurSlot);
        if (slot >= 0) and (slot <> g_CurSlot) then
          g_CurSlot := slot
        else
        begin
          { v2.0.47: 单槽(下一槽绕回=自己) — 对当前图发MAPMOVE会被引擎执行成
            同图随机传送, 且图名不变→切图确认永不触发→30s超时无限重发,
            玩家表现为打怪中每十几秒被随机一次。无图可换时重置本图计时原地继续打 }
          g_MapEnterTick := nowT;
          DebugLog('[Cruise] 单槽无下一图, 重置本图计时继续打(%s)', [curMap]);
          Exit;
        end;
        targetMap := _MapAt(g_CurSlot);
      end;
      if (targetMap <> '') and (not SameText(curMap, targetMap)) and
         (g_SwitchState = 0) and ((g_TownOkTick = 0) or (nowT - g_TownOkTick >= 15000)) and ((g_LastSwitchTick = 0) or (nowT - g_LastSwitchTick > 5000)) then  { v3: 回城恢复15sCD内不换图; v2.0.47: 已在目标图不发命令 }
      begin
        
        _SendSwitchCmd(targetMap);
        SetEngineBusy(1500);  { v2.1.7: 只需覆盖"命令发出->SM_NEWMAP到达"间隙; ActorList重建冻结由消息钩ForceEngineBusy(2500)精确接管 }
        g_SwitchState    := 1;
        g_SwitchSentTick := nowT;
      end;
      Exit;
    end;


    { ---- 8. 不在目标图(复活后/被传送) → 自动切回 ---- }
    if (curMap <> '') and (not SameText(curMap, targetMap)) and (g_SwitchState = 0) then
    begin
      if ((g_TownOkTick = 0) or (nowT - g_TownOkTick >= 15000)) and ((g_LastSwitchTick = 0) or (nowT - g_LastSwitchTick > 8000)) then  { v3: 回城恢复15sCD内不换图 }
      begin
        
        _SendSwitchCmd(targetMap);
        SetEngineBusy(1500);  { v2.1.7: 只需覆盖"命令发出->SM_NEWMAP到达"间隙; ActorList重建冻结由消息钩ForceEngineBusy(2500)精确接管 }
        g_SwitchState    := 1;
        g_SwitchSentTick := nowT;
      end;
      Exit;
    end;
  finally
    LeaveCriticalSection(g_Lock);
  end;
end;

initialization
  InitializeCriticalSection(g_Lock);
finalization
  EnterCriticalSection(g_Lock);
  g_Active := False;
  if g_CmdQueue <> nil then begin g_CmdQueue.Free; g_CmdQueue := nil; end;
  LeaveCriticalSection(g_Lock);
  DeleteCriticalSection(g_Lock);
end.
