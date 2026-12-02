unit uBotState;
{ ==============================================================================
  智能挂机状态机 + 写入权仲裁器 + 首次动作提交保证
  ------------------------------------------------------------------------------
  (经验 100031343) 规则:
    A. 接管开关做细粒度门禁 (不做全局 return), 只跳过原生那小段
    B. 关键状态写入收敛到 1 个仲裁点 (TStateArbiter)
    C. 状态进入时首次动作必须至少提交 1 次 (冷却仅防重复, 不防首次)
    D. 用显式 PendingAction 请求表达生命周期, 不做散落布尔组合
  ============================================================================== }
interface
uses
  Windows, SysUtils, Classes, Math, Types;

type
  TBotPhase = (
    bpIdle,         // 停止
    bpAttack,       // 打怪 (选怪→追击→技能/普攻)
    bpPickup,       // 拾取
    bpSupply,       // 补给 (喝药)
    bpReturn,       // 回城 / 回中心点
    bpResurrect,    // 死亡复活后回点
    bpPk,           // PK 自卫 / 反杀
    bpWait,         // 短等 (冷却, 避免空转)
    bpSupplyTown    // 回城安全区补给 (NPC买药修装备, P2阶段实现)
  );

  TAtpType = (aiNone, aiMove, aiCastSkill, aiAttack, aiDrink,
              aiPick, aiRecall, aiRandomFly, aiPkCast, aiOpenNpc);

  TActionIntent = record
    AtpType : TAtpType;
    TargetX : Integer;
    TargetY : Integer;
    TargetId: DWORD;   // 怪物/玩家/物品唯一ID
    SkillId : Integer;
    DrinkId : Integer; // 药瓶快捷栏位 1..6
    Seq     : UInt64;  // 仲裁序号 (防重复提交)
    SubmitUs: Int64;   // 提交时刻 (QueryPerf)
    Committed: Boolean;// 首次已提交
  end;
  PActionIntent = ^TActionIntent;

  { --- 状态仲裁器: 唯一写入点 --- }
  TStateArbiter = class
  private
    FLock : TRTLCriticalSection;
    FPhase: TBotPhase;
    FIntent: TActionIntent;      // 当前动作请求
    FSeq   : UInt64;             // 动作序号 (单调递增)
    FTarget: DWORD;              // 当前唯一目标 ID (怪/玩家/物品)
    FCenter: TPoint;             // 挂机中心点
    FRadius: Integer;            // 允许半径 (像素)
    FBotOn : Boolean;            // 总开关
    // 上一次提交类型+时间, 防同一动作短时间重复提交
    FLastAtp : TActionIntent;
    FLastAtpTime : Int64;
  public
    constructor Create;
    destructor Destroy; override;
    { --- 唯一写入接口 --- }
    procedure SwitchPhase(newPhase: TBotPhase);
    procedure SetIntent(const it: TActionIntent);    // 提交动作意图
    procedure Commit(const it: TActionIntent);       // 记录已提交 (仲裁器内部)
    procedure SetTarget(id: DWORD);
    procedure SetCenter(pt: TPoint; radius: Integer);
    procedure SetBotOn(on: Boolean);
    { --- 读取接口 (各处只读) --- }
    property  Phase : TBotPhase read FPhase;
    property  TargetId: DWORD read FTarget;
    property  Center: TPoint read FCenter;
    property  Radius: Integer read FRadius;
    property  BotOn : Boolean read FBotOn;
    function  PeekIntent: TActionIntent;             // 查看当前意图 (不消费)
    function  ConsumeIntent(out it: TActionIntent): Boolean; // 取并验证是否需首次提交
    function  WithinRadius(pt: TPoint): Boolean;
    function  NeedSubmit(const it: TActionIntent): Boolean; // 是否应当提交(去重+首次)
  end;

  { --- 工作线程 --- }
  TBotWorker = class(TThread)
  private
    FStop: THandle;
  protected
    procedure Execute; override;
  public
    constructor Create(hStopEvent: THandle);
  end;

{ --- 全局访问点 --- }
function  BotState: TStateArbiter;
function  StartWorkerThread(hStopEvent: THandle): TThread;
function  ExportState(idx: Integer; var Buf; cbBuf: Integer): Integer;
{ v1.4.18: 挂机=巡航模式, 打怪交给系统内挂(@ZYAUTOPLAY). 无中心点/半径概念 }
procedure BotCruiseOn;    { 巡航启动: Worker检测门禁开闸 + HUD会话计时 }
procedure BotCruiseOff;   { 巡航停止: 门禁关闭 + HUD计时清零 }
procedure SetCenterPoint(const pt: TPoint);
procedure EmergencyReturn;
function  GetCenterPoint: TPoint;        { 读当前中心(用于 Ctrl+Alt+Z 自恢复) }
function  GetRangeRadius: Integer;       { 读当前半径 }
procedure SetCenterPointToCurrent;       { 读自己当前坐标 -> 设为中心点(Ctrl+Alt+C) }
function  FilterGlobalMsg(const cwp: TCWPStruct): Boolean; // 返回 false 拦截

{ ---- HUD快照(渲染线程读取; Worker线程每帧更新) ---- }
type
  TBotHud = record
    BotOn    : Boolean;    { 挂机开/关 }
    Alive    : Boolean;    { 存活 }
    Phase    : Integer;    { 当前阶段 }
    SessionMs: DWORD;      { 本次挂机时长 }
    HP, MaxHP, MP, MaxMP: Int64;   { 64位血量 }
    BeAtk    : Boolean;    { 5秒内被玩家攻击 }
  end;

function BotHudSnapshot: TBotHud;

implementation
uses
  uMemScan, uSimInput, uBotModules, uConfig, uUtils, uCruise, uVmpMark;

var
  g_Arb: TStateArbiter = nil;
  { HUD: Worker写/渲染线程读 }
  g_HudLock     : TRTLCriticalSection;
  g_HudStartTick: DWORD = 0;          { 本次挂机开始时刻 }
  g_Hud         : TBotHud;            { Worker每帧更新的实时字段 }

function BotState: TStateArbiter;
begin
  if g_Arb = nil then g_Arb := TStateArbiter.Create;
  Result := g_Arb;
end;

{ ==============================================================================
  TStateArbiter  唯一写入仲裁点 (经验规则 B)
  ============================================================================== }
constructor TStateArbiter.Create;
begin
  inherited;
  InitializeCriticalSection(FLock);
  FPhase := bpIdle;
  FIntent.AtpType := aiNone;
  FSeq := 0;
  FTarget := 0;
  FCenter := Point(0,0);
  FRadius := 500;
  FBotOn := False;
end;

destructor TStateArbiter.Destroy;
begin
  DeleteCriticalSection(FLock);
  inherited;
end;

procedure TStateArbiter.SwitchPhase(newPhase: TBotPhase);
var
  oldPhase: TBotPhase;
begin
  EnterCriticalSection(FLock);
  try
    if FPhase <> newPhase then
    begin
      oldPhase := FPhase;
      FPhase := newPhase;
      { v1.4.22: 正确显示旧->新(原来总显示new->new); Idle<->Wait每200ms振荡不记(刷屏+日志文件交叉) }
      if not ((oldPhase = bpIdle) and (newPhase = bpWait)) and
         not ((oldPhase = bpWait) and (newPhase = bpIdle)) then
        DebugLog('阶段切换: %d -> %d', [Integer(oldPhase), Integer(newPhase)]);
      // 切阶段时重置上次提交时间, 保证【首次动作提交】(经验规则 C)
      FLastAtpTime := 0;
      FLastAtp.AtpType := aiNone;
    end;
  finally LeaveCriticalSection(FLock); end;
end;

procedure TStateArbiter.SetIntent(const it: TActionIntent);
begin
  EnterCriticalSection(FLock);
  try
    Inc(FSeq);
    FIntent := it;
    FIntent.Seq := FSeq;
    FIntent.Committed := False;
  finally LeaveCriticalSection(FLock); end;
end;

procedure TStateArbiter.Commit(const it: TActionIntent);
begin
  EnterCriticalSection(FLock);
  try
    FLastAtp := it;
    QueryPerformanceCounter(PLargeInteger(@FLastAtpTime)^);
    FIntent.Committed := True;
  finally LeaveCriticalSection(FLock); end;
end;

procedure TStateArbiter.SetTarget(id: DWORD);
begin
  EnterCriticalSection(FLock);
  try
    FTarget := id;
  finally LeaveCriticalSection(FLock); end;
end;

procedure TStateArbiter.SetCenter(pt: TPoint; radius: Integer);
begin
  EnterCriticalSection(FLock);
  try
    FCenter := pt;
    if radius > 0 then FRadius := radius;
  finally LeaveCriticalSection(FLock); end;
end;

procedure TStateArbiter.SetBotOn(on: Boolean);
begin
  EnterCriticalSection(FLock);
  try
    FBotOn := on;
  finally LeaveCriticalSection(FLock); end;
end;

function TStateArbiter.PeekIntent: TActionIntent;
begin
  EnterCriticalSection(FLock);
  try
    Result := FIntent;
  finally LeaveCriticalSection(FLock); end;
end;

function TStateArbiter.ConsumeIntent(out it: TActionIntent): Boolean;
begin
  EnterCriticalSection(FLock);
  try
    it := FIntent;
    // 不消费掉 (保留给 NeedSubmit 比较), 只告诉调用方是否有未提交
    Result := (it.AtpType <> aiNone) and NeedSubmit(it);
  finally LeaveCriticalSection(FLock); end;
end;

function TStateArbiter.NeedSubmit(const it: TActionIntent): Boolean;
var
  now, diffUs, minGapUs: Int64;
  freq: Int64;
begin
  VMProtectBeginMutation('proj5bot.uBotState.NeedSubmit');
  try
  Result := False;
  if it.AtpType = aiNone then Exit;
  QueryPerformanceCounter(PLargeInteger(@now)^);
  QueryPerformanceFrequency(PLargeInteger(@freq)^);

  EnterCriticalSection(FLock);
  try
    // 【首次动作提交保证】(经验规则 C)
    if FLastAtpTime = 0 then begin Result := True; Exit; end;

    diffUs := ((now - FLastAtpTime) * 1000000) div freq;

    // 同一类型+同一目标: 300ms 内不再重复 (冷却)
    // 不同类型或不同目标: 立即允许 (仅拦重复, 不拦首次)
    if (FLastAtp.AtpType = it.AtpType) and
       (FLastAtp.TargetId = it.TargetId) and
       (FLastAtp.SkillId = it.SkillId) then
    begin
      case it.AtpType of
        aiMove      : minGapUs :=  80000;  // 移动 80ms
        aiCastSkill : minGapUs := 400000;  // 技能 400ms (受CurSS影响可动态)
        aiAttack    : minGapUs := 250000;  // 普攻 250ms
        aiDrink     : minGapUs := 1500000; // 喝药 1.5s
        aiPick      : minGapUs :=  70000;  // 拾取 70ms
        aiRecall,
        aiRandomFly : minGapUs := 500000;  // 回城/随机卷 500ms
        aiPkCast    : minGapUs := 300000;
        aiOpenNpc   : minGapUs := 500000;
        else          minGapUs := 200000;
      end;
      Result := (diffUs >= minGapUs);
    end
    else
      Result := True;  // 新类型/新目标: 立即放行 (不拦首次)
  finally LeaveCriticalSection(FLock); end;
  finally
    VMProtectEnd;
  end;
end;

function TStateArbiter.WithinRadius(pt: TPoint): Boolean;
var
  dx, dy: Integer;
begin
  VMProtectBeginMutation('proj5bot.uBotState.WithinRadius');
  try
  dx := pt.X - FCenter.X;
  dy := pt.Y - FCenter.Y;
  Result := (Cardinal(dx)*Cardinal(dx) + Cardinal(dy)*Cardinal(dy))
            <= Cardinal(FRadius)*Cardinal(FRadius);
  finally
    VMProtectEnd;
  end;
end;

{ ==============================================================================
  工作线程: 10ms 一帧, 细粒度门禁 (经验规则 A)
  注意: 绝对不用 "if BotOn then Exit" 式全局早退.
        每步单独判断门禁, 让收尾/提交链路完整执行
  ============================================================================== }
constructor TBotWorker.Create(hStopEvent: THandle);
begin
  inherited Create(True);
  FStop := hStopEvent;
  FreeOnTerminate := False;
  Priority := tpNormal;
end;

{ --- Worker 诊断用全局计数器 --- }
var
  hbScan: TMainScan;
  g_FrameCnt: Integer = 0;

procedure TBotWorker.Execute;
var
  step: Integer;
  player: TPlayerState;
begin
  while WaitForSingleObject(FStop, 10) = WAIT_TIMEOUT do
  try
    Inc(g_FrameCnt);
    if not SafeReadPlayer(player) then
    begin
      { 低频诊断: 300帧(约3s)报一次, 不再静默空转 }
      if BotState.BotOn and ((g_FrameCnt mod 300) = 0) then   { v1.4.25: 停止后不再刷 }
        DebugLog('[Worker] 读不到玩家数据(SDK/偏移未就绪?), 帧=%d', [g_FrameCnt]);
      Continue;
    end;
    { ---- Worker 诊断: 首帧[DIAG] + 每60帧[HB]心跳 (v1.4.12: HB uses main-thread scan cache) ---- }
    if g_FrameCnt = 1 then
      DebugLog('[DIAG] Worker首帧: on=%d phase=%d me.X=%d me.Y=%d 攻击范围=%d',
        [Ord(BotState.BotOn), Ord(BotState.Phase), player.X, player.Y, AttackRange])
    else if BotState.BotOn and ((g_FrameCnt mod 60) = 0) then   { v1.4.25: 停止后不再刷HB心跳 }
    begin
      hbScan := MainScan;
      DebugLog('[HB] on=%d ph=%d HP%%=%d MP%%=%d 怪物(屏内活怪)=%d 最近玩家px=%d TargetId=%d',
        [Ord(BotState.BotOn), Ord(BotState.Phase),
         Integer(Int64(player.HP)*100 div Max(1,player.MaxHP)),
         Integer(Int64(player.MP)*100 div Max(1,player.MaxMP)),
         hbScan.AliveMon, hbScan.NearestPl, Integer(BotState.TargetId)]);
    end;

    { HUD快照: 每帧更新实时字段(渲染线程BotHudSnapshot读取) }
    EnterCriticalSection(g_HudLock);
    try
      g_Hud.Alive  := not player.Dead;
      g_Hud.HP     := player.HP;   g_Hud.MaxHP := player.MaxHP;
      g_Hud.MP     := player.MP;   g_Hud.MaxMP := player.MaxMP;
      g_Hud.Beatk  := player.IsAttackedByPlayer;
      g_Hud.Phase  := Integer(BotState.Phase);
    finally
      LeaveCriticalSection(g_HudLock);
    end;

    { v1.4.17: 总开关门禁提前 — 未点"启动挂机巡航"按钮一切检测不执行(用户需求) }
    if not BotState.BotOn then Continue;

    { Cruise: map-level decisions (per-map switch / low-hp recall / player avoid / taunt / no-monster fly) }
    if CruiseActive then
      CruiseTick;

    { ① 死亡分支: 回城卷复活(城里) -> TownRecovery恢复 -> 30s CD -> 传回目标图 }
    if player.Dead then
    begin
      ModDeath.Tick(player);
      Continue;
    end;

    { ② 被打反击 — v2.0.37起M2攻击钩子全自动执行(SetTargetCret+内挂转头),
      客户端不再发送@ZYKILL(v1.4.49) }
    if ModPk.DetectedThreat(player) then
    begin
      if PkEnabled then
      begin
        ModPk.Tick(player);
        Continue;
      end;
    end;

    { ⑦ 主循环: 根据当前 Phase 由模块驱动 (经验规则 D - 显式 PendingAction) }
    case BotState.Phase of
      bpAttack   : step := ModAttack.Tick(player);
      bpPickup   : step := ModPickup.Tick(player);
      bpReturn   : step := ModReturn.TickContinue(player);
      bpPk       : step := ModPk.TickContinue(player);
      bpResurrect: step := ModDeath.TickContinue(player);
      bpSupply   : step := ModSupply.TickContinue(player);
      bpSupplyTown: step := ModReturn.SupplyTownTick(player);
      bpWait     : step := ModWait.Tick;
      else         step := 0; // bpIdle: 等下一帧选状态
    end;

    { ⑧ Idle: 打怪/捡物交给引擎内挂(StartAutoPlayGame), 插件不再自选目标,
      只等高级决策(死亡/回城/恢复/反击/巡航换图)触发阶段切换 }
    if (BotState.Phase = bpIdle) and BotState.BotOn then
    begin
      // 短等 200ms (Wait 状态不占 CPU)
      if step = 0 then ModWait.SleepFor(200);
    end;

    { ⑨ 任何阶段完成后如果返回 step=STATE_DONE => 回到 Idle (下一帧自动选) }
    if step = 1 (*STATE_DONE*) then
      BotState.SwitchPhase(bpIdle);

  except
    on E: Exception do WriteLog('Worker帧异常: ' + E.ClassName + ': ' + E.Message);
  end;
end;

{ ==============================================================================
  对外全局桥接
  ============================================================================== }
function StartWorkerThread(hStopEvent: THandle): TThread;
begin
  Result := TBotWorker.Create(hStopEvent);
  Result.Start;  // 旧版Delphi用Resume, 新版(Sydney)已废弃, 用Start替代线程挂起启动
end;

procedure BotCruiseOn;
begin
  { v1.4.18: 巡航模式启动. @ZYAUTOPLAY 1 由 uCruise 到达目标图后发送(防M2同tick死锁);
    这里仅开 Worker 检测门禁 + HUD 会话计时 + 相位复位 }
  BotState.SetBotOn(True);
  EnterCriticalSection(g_HudLock);
  try
    g_HudStartTick := GetTickCount;
    FillChar(g_Hud, SizeOf(g_Hud), 0);
  finally
    LeaveCriticalSection(g_HudLock);
  end;
  BotState.SwitchPhase(bpIdle);
  DebugLog('[Cruise] BotCruiseOn: Worker检测开闸 (打怪=系统内挂)');
end;

procedure BotCruiseOff;
begin
  BotState.SetBotOn(False);
  EnterCriticalSection(g_HudLock);
  try
    g_HudStartTick := 0;
  finally
    LeaveCriticalSection(g_HudLock);
  end;
  BotState.SwitchPhase(bpIdle);
  DebugLog('[Cruise] BotCruiseOff: Worker检测关闭');
end;

procedure SetCenterPoint(const pt: TPoint);
begin
  BotState.SetCenter(pt, BotState.Radius);
  DebugLog('设置中心点 (%d,%d)', [pt.X, pt.Y]);
end;

procedure EmergencyReturn;
begin
  WriteLog('紧急回城');
  ModReturn.ImmediateRecall;
end;

{ ----- 新接口: 热键需要的读/写函数 ----- }
function GetCenterPoint: TPoint;
begin
  if Assigned(g_Arb) then Result := g_Arb.Center
                     else Result := Point(0, 0);
end;

function GetRangeRadius: Integer;
begin
  if Assigned(g_Arb) then Result := g_Arb.Radius
                     else Result := 500;
end;

procedure SetCenterPointToCurrent;
var
  me: TPlayerState;
begin
  if SafeReadPlayer(me) and (me.X > 0) and (me.Y > 0) then
    SetCenterPoint(Point(me.X, me.Y))
  else
    WriteLog('SetCenterPointToCurrent: 读不到自己坐标, 未设置.');
end;

function FilterGlobalMsg(const cwp: TCWPStruct): Boolean;
begin
  VMProtectBeginMutation('proj5bot.uBotState.FilterGlobalMsg');
  try
  // 默认不拦截; 各模块可以在这里做过滤
  Result := True;
  if Assigned(g_Arb) and g_Arb.BotOn then
  begin
    // 例: 如果正在模拟吃药, 屏蔽外界对同热键的重复触发 (冷却保护)
    // Result := ModSupply.FilterHotkeyMsg(cwp);
  end;
  finally
    VMProtectEnd;
  end;
end;

function ExportState(idx: Integer; var Buf; cbBuf: Integer): Integer;
type
  TIntBuf  = array[0..1023] of Integer;
  TByteBuf = array[0..16383] of Byte;
var
  pb: ^TByteBuf absolute Buf;
  pi: ^TIntBuf  absolute Buf;
  s: AnsiString;
begin
  Result := 0;
  if not Assigned(g_Arb) then Exit;
  case idx of
    0: begin pi^[0] := Ord(g_Arb.BotOn); Result := 4; end;
    1: begin pi^[0] := Integer(g_Arb.Phase); Result := 4; end;
    2: begin pi^[0] := g_Arb.Center.X; pi^[1] := g_Arb.Center.Y;
             pi^[2] := g_Arb.Radius; Result := 12; end;
    10: begin
          s := AnsiString(Format('{"on":%d,"phase":%d,"cx":%d,"cy":%d,"r":%d}',
            [Ord(g_Arb.BotOn), Integer(g_Arb.Phase),
             g_Arb.Center.X, g_Arb.Center.Y, g_Arb.Radius]));
          Result := Min(cbBuf, Length(s));
          if Result > 0 then Move(s[1], Buf, Result);
        end;
  end;
end;

{ ==============================================================================
  BotHudSnapshot - HUD快照读取(渲染线程调用)
  ============================================================================== }
function BotHudSnapshot: TBotHud;
begin
  EnterCriticalSection(g_HudLock);
  try
    Result := g_Hud;
    Result.BotOn := (g_Arb <> nil) and g_Arb.BotOn;
    if Result.BotOn and (g_HudStartTick <> 0) then
      Result.SessionMs := GetTickCount - g_HudStartTick
    else
      Result.SessionMs := 0;
  finally
    LeaveCriticalSection(g_HudLock);
  end;
end;

initialization
  InitializeCriticalSection(g_HudLock);
finalization
  if Assigned(g_Arb) then FreeAndNil(g_Arb);
  DeleteCriticalSection(g_HudLock);
end.
