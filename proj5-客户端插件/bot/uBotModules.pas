unit uBotModules;
{ ==============================================================================
  6 大智能挂机模�?  每个模块:
    · 对外只有一个主函数 Tick() + 可�?FindTarget/ShouldDrink/DetectedThreat
    · 读取�?MemScan / 写入�?TStateArbiter (唯一写入仲裁, 经验 B)
    · 进入阶段时首次动作至少提交一�?(NeedSubmit + Commit, 经验 C)
    · 不做全局 return; 使用细粒度门�?(经验 A)
    · 动作生命周期使用显式 PendingAction (Seq+SubmitUs), 不堆散落布尔 (经验 D)
  ============================================================================== }
interface
uses
  Windows, Types, Math, uMemScan, uBotState;

const
  STATE_CONT = 0;  // 继续
  STATE_DONE = 1;  // 阶段完成, 仲裁器切�?Idle

type
  TReturnKind = (rtBackCenter, rtTownSell, rtEmergency);

  { 妯″潡 1: 鑷姩鎵撴€?(閫夋€?+ 杩藉嚮 + 鎶€鑳藉惊鐜? }
  TModAttack = record
    function  FindTarget(const me: TPlayerState): Boolean;
    function  Tick(const me: TPlayerState): Integer;
  end;

  { 模块 2: 自动拾取 }
  TModPickup = record
    function  FindNearItem(const me: TPlayerState): Boolean;
    function  Tick(const me: TPlayerState): Integer;
  end;

  { 模块 3: 自动补给 + 死亡前喝�?}
  TModSupply = record
    function  ShouldDrink(const me: TPlayerState): Boolean;
    procedure Tick(const me: TPlayerState);
    function  TickContinue(const me: TPlayerState): Integer;
    function  NeedReturn(const me: TPlayerState): Boolean;
  end;

  { 模块 4: 死亡处理 }
  TModDeath = record
    procedure Tick(const me: TPlayerState);
    function  TickContinue(const me: TPlayerState): Integer;
  end;

  { 模块 5: 回城 / 返回挂机�?}
  TModReturn = record
    function  Tick(const me: TPlayerState; kind: TReturnKind): Integer;
    function  TickContinue(const me: TPlayerState): Integer;
    function  SupplyTownTick(const me: TPlayerState): Integer;   { bpSupplyTown: 安全区等恢复 }
    procedure ImmediateRecall;
  end;

  { 模块 6: PK 自卫 / 反杀 }
  TModPk = record
    function  DetectedThreat(const me: TPlayerState): Boolean;
    function  Tick(const me: TPlayerState): Integer;
    function  TickContinue(const me: TPlayerState): Integer;
  end;

  { 空转 Wait }
  TModWait = record
    procedure SleepFor(ms: Integer);
    function  Tick: Integer;
  end;

var
  ModAttack: TModAttack;
  ModPickup: TModPickup;
  ModSupply: TModSupply;
  ModDeath : TModDeath;
  ModReturn: TModReturn;
  ModPk    : TModPk;
  ModWait  : TModWait;

implementation
uses
  SysUtils, uConfig, uSimInput, uUtils, uCruise, uVmpMark;

{ ==============================================================================
  内部辅助: 构造一�?PendingAction 并提交给仲裁�?(经验规则 D)
  满足 NeedSubmit 就执行模拟动�?  ============================================================================== }
procedure ExecuteIntent(const it: TActionIntent); forward;

procedure SubmitIntent(const it: TActionIntent);
var
  x: TActionIntent;
begin
  BotState.SetIntent(it);
  if BotState.ConsumeIntent(x) then
    ExecuteIntent(x);
end;

procedure ExecuteIntent(const it: TActionIntent);
begin
  try
    case it.AtpType of
      aiMove     : MoveTo(it.TargetX, it.TargetY);
      aiCastSkill: CastSkill(it.SkillId, it.TargetX, it.TargetY, it.TargetId);
      aiAttack   : NormalAttack(it.TargetId);
      aiDrink    : DrinkPotion(it.DrinkId);
      aiPick     : PickItem(it.TargetId);
      aiRecall   : UseRecallScroll;
      aiRandomFly: UseRandomScroll;
      aiPkCast   : CastSkill(it.SkillId, it.TargetX, it.TargetY, it.TargetId);
      aiOpenNpc  : ClickNpc(it.TargetId);
    end;
  finally
    BotState.Commit(it);   // 唯一写入点记录提�?(经验规则 B)
  end;
end;

function MakeIntent(kind: TAtpType; tx, ty: Integer;
  tid, sid, did: DWORD): TActionIntent;
var
  tmp: Int64;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.AtpType   := kind;
  Result.TargetX   := tx;
  Result.TargetY   := ty;
  Result.TargetId  := tid;
  Result.SkillId   := Integer(sid);
  Result.DrinkId   := Integer(did);
  if QueryPerformanceCounter(tmp) then
    Result.SubmitUs := tmp
  else
    Result.SubmitUs := GetTickCount;
end;

{ ==============================================================================
  妯″潡 1: 鑷姩鎵撴€?    閫夋€瓥鐣? 鍗婂緞鍐呮渶杩?+ 闈炴棤鏁?+ 闈炲凡姝?+ 闈炲叾浠栫帺瀹舵敾鍑?鍙€?
    鏀诲嚮娴佺▼: 杩涘叆鑼冨洿鏅敾 鈫?鍐峰嵈涓斁鎶€鑳?鈫?鎬窇杩藉嚮 鈫?姝讳骸鍚庢悳涓嬩竴涓?  ============================================================================== }
function TModAttack.FindTarget(const me: TPlayerState): Boolean;
var
  mobs: TArray<TMonsterState>;
  i, best: Integer;
  d, bestD: Int64;
begin
  VMProtectBeginMutation('proj5bot.uBotModules.FindTarget');
  try
  Result := False;
  mobs := ListNearbyMonsters(me, AttackRange);
  if Length(mobs) = 0 then Exit;

  best  := -1;
  bestD := $7FFFFFFFFFFFFFFF;
  for i := 0 to High(mobs) do
  begin
    if mobs[i].Dead or mobs[i].Invincible then Continue;
    if IgnoreOtherTarget and (mobs[i].TargetId <> me.MyId) and
       (mobs[i].TargetId <> 0) then Continue;

    d := Int64(mobs[i].X - me.X) * (mobs[i].X - me.X) +
         Int64(mobs[i].Y - me.Y) * (mobs[i].Y - me.Y);
    if d < bestD then begin bestD := d; best := i; end;
  end;
  if best < 0 then Exit;

  BotState.SetTarget(mobs[best].Id);   // 仲裁器唯一写入目标
  // 涓嶇珛鍗虫墦 鈫?鐢?Tick 鍘昏拷+鎵?閬垮厤Find閲屾墽琛屽壇浣滅敤)
  Result := True;
  finally
    VMProtectEnd;
  end;
end;

function TModAttack.Tick(const me: TPlayerState): Integer;
var
  mob: TMonsterState;
  dist, sid, i: Integer;
  it: TActionIntent;
begin
  Result := STATE_CONT;
  if not GetMonsterById(BotState.TargetId, mob) then
  begin
    // 目标丢失
    BotState.SetTarget(0);
    Exit(STATE_DONE);
  end;
  if mob.Dead then
    Exit(STATE_DONE);  // 怪死, 切Idle �?下一帧Pickup或找下一�?
  dist := Max(Abs(mob.X - me.X), Abs(mob.Y - me.Y)); // 切比雪夫距离

  { 1) 超出普攻范围 �?先移�?}
  if dist > MeleeDist then
  begin
    it := MakeIntent(aiMove, mob.X, mob.Y, 0, 0, 0);
    SubmitIntent(it);
    Exit;
  end;

  { 2) 鑼冨洿鍐?鈫?鎶€鑳戒紭鍏?(鎸夐厤缃『搴? 闀垮害SkillLoopCount) }
  for i := 0 to Min(7, SkillLoopCount - 1) do
  begin
    sid := SkillLoop[i];
    if sid = 0 then Break;
    it := MakeIntent(aiCastSkill, mob.X, mob.Y, mob.Id, DWORD(sid), 0);
    if BotState.NeedSubmit(it) then
    begin
      SubmitIntent(it);
      Exit;
    end;
  end;

  { 3) 普攻 }
  it := MakeIntent(aiAttack, mob.X, mob.Y, mob.Id, 0, 0);
  SubmitIntent(it);
end;

{ ==============================================================================
  模块 2: 自动拾取
    杩囨护: 鍝佽川(鐧?钃?绱?姗?榛戝悕鍗?+ 鑳屽寘绌洪棿 + 璺濈
  ============================================================================== }
function TModPickup.FindNearItem(const me: TPlayerState): Boolean;
var
  items: TArray<TDroppedItem>;
  i, best: Integer;
  d, bestD: Int64;
  q: Integer;
  nm: WideString;
begin
  VMProtectBeginMutation('proj5bot.uBotModules.FindNearItem');
  try
  Result := False;
  if not AutoPickup then Exit;
  items := ListNearbyDrops(me, PickupRadius);
  if Length(items) = 0 then Exit;

  best  := -1;
  bestD := $7FFFFFFFFFFFFFFF;
  for i := 0 to High(items) do
  begin
    q := items[i].Quality;
    if (q < 0) or (q > 7) then Continue;
    if not (q in PickupQualities) then Continue;
    nm := WideString(items[i].Name);
    if PickupBlacklistIndexOf(string(nm)) >= 0 then Continue;
    d := Int64(items[i].X - me.X) * (items[i].X - me.X) +
         Int64(items[i].Y - me.Y) * (items[i].Y - me.Y);
    if d < bestD then begin bestD := d; best := i; end;
  end;
  if best < 0 then Exit;

  BotState.SetTarget(items[best].Id);
  Result := True;
  finally
    VMProtectEnd;
  end;
end;

function TModPickup.Tick(const me: TPlayerState): Integer;
var
  itm: TDroppedItem;
  dist: Integer;
  it: TActionIntent;
begin
  Result := STATE_CONT;
  if not GetDropById(BotState.TargetId, itm) then
    Exit(STATE_DONE);

  dist := Max(Abs(itm.X - me.X), Abs(itm.Y - me.Y));

  if dist > 2 then
  begin
    it := MakeIntent(aiMove, itm.X, itm.Y, 0, 0, 0);
    SubmitIntent(it);
    Exit;
  end;

  it := MakeIntent(aiPick, itm.X, itm.Y, itm.Id, 0, 0);
  SubmitIntent(it);
  Exit(STATE_DONE);
end;

{ ==============================================================================
  模块 3: 补给 + 背包判定
  ============================================================================== }
function TModSupply.ShouldDrink(const me: TPlayerState): Boolean;
begin
  VMProtectBeginMutation('proj5bot.uBotModules.ShouldDrink');
  try
  Result := False;
  if (me.MaxHP > 0) and (me.HP < Round(me.MaxHP * HpThreshold)) and (HpSlot > 0) then
    Result := True
  else if (me.MaxMP > 0) and (me.MP < Round(me.MaxMP * MpThreshold)) and (MpSlot > 0) then
    Result := True;
  finally
    VMProtectEnd;
  end;
end;

procedure TModSupply.Tick(const me: TPlayerState);
var
  it: TActionIntent;
begin
  if (me.MaxHP > 0) and (me.HP < Round(me.MaxHP * HpThreshold)) and (HpSlot > 0) then
  begin
    it := MakeIntent(aiDrink, 0,0, 0, 0, DWORD(HpSlot));
    SubmitIntent(it);
  end;
  if (me.MaxMP > 0) and (me.MP < Round(me.MaxMP * MpThreshold)) and (MpSlot > 0) then
  begin
    it := MakeIntent(aiDrink, 0,0, 0, 0, DWORD(MpSlot));
    SubmitIntent(it);
  end;
end;

function TModSupply.TickContinue(const me: TPlayerState): Integer;
begin
  Result := STATE_DONE;
end;

function TModSupply.NeedReturn(const me: TPlayerState): Boolean;
var
  bagUsed, bagTot: Integer;
begin
  VMProtectBeginMutation('proj5bot.uBotModules.NeedReturn');
  try
  Result := False;
  bagUsed := ReadBagUsedSlots;
  bagTot  := ReadBagTotalSlots;
  if ReturnBagFull and (bagTot > 0) and (bagUsed * 100 >= BagFullPercent * bagTot) then
    Result := True;
  if (me.HpPotionCount = 0) and (HpSlot > 0) and (me.MaxHP > 0) and ReturnNoPotion then
    Result := True;
  finally
    VMProtectEnd;
  end;
end;

{ ==============================================================================
  模块 4: 死亡处理
    · 判断是否有回城卷 �?复活回城
    · 有随机卷 �?先随机飞防连杀
    路 閰嶇疆涓?澶嶆椿鍚庤嚜鍔ㄥ洖鐐?鈫?杩斿洖涓績鐐?  ============================================================================== }
procedure TModDeath.Tick(const me: TPlayerState);
begin
  { v1.4.20: 死亡 -> 直接发 @ZYREVIVE <token> 命令, M2端 ReAlive+MoveToHome 回城复活
    (不依赖回城卷/随机卷道具); CruiseNotifyRevive 内部3s节流,
    复活后由 CruiseTick TownRecovery 接管(@ZYHEAL->满血->30s->传回) }
  if CruiseActive then
    CruiseNotifyRevive;
end;

function TModDeath.TickContinue(const me: TPlayerState): Integer;
begin
  Result := STATE_CONT;
  if me.Dead then Exit;   { 还死着 → 继续等待复活 }
  { 调用 CruiseHealOnce: 每秒发 @ZYHEAL 恢复1%, 返回True=仍在恢复中 }
  if CruiseHealOnce(me) then Exit;   { STATE_CONT: 等恢复达标 }
  { HP/MP 已达标 → 复活后回点或回Idle }
  if ResAutoBack then
    BotState.SwitchPhase(bpReturn)
  else
    BotState.SwitchPhase(bpIdle);
  Result := STATE_DONE;
end;

{ ==============================================================================
  模块 5: 回城 / 返回挂机�?    回城: 用回城卷 + NPC 买药卖物 (可�?
    回中�? �?MoveTo 连续寻路
  ============================================================================== }
function TModReturn.Tick(const me: TPlayerState; kind: TReturnKind): Integer;
var
  it: TActionIntent;
begin
  Result := STATE_CONT;
  case kind of
    rtBackCenter:
      begin
        it := MakeIntent(aiMove, BotState.Center.X, BotState.Center.Y, 0, 0, 0);
        SubmitIntent(it);
        if Max(Abs(me.X-BotState.Center.X), Abs(me.Y-BotState.Center.Y)) < 3 then
          Exit(STATE_DONE);
      end;
    rtTownSell,
    rtEmergency:
      begin
        ImmediateRecall;
        { 回城后进入安全区补给阶段: 每秒 @ZYHEAL 恢复1%至达标 }
        BotState.SwitchPhase(bpSupplyTown);
      end;
  end;
end;

procedure TModReturn.ImmediateRecall;
var
  it: TActionIntent;
begin
  it := MakeIntent(aiRecall, 0,0, 0, 0, 0);
  SubmitIntent(it);
end;

function TModReturn.TickContinue(const me: TPlayerState): Integer;
begin
  Result := STATE_DONE;
end;

{ ==============================================================================
  TModReturn.SupplyTownTick - bpSupplyTown 阶段: 回城安全区补给
  残血回城/卖物回城后, 在安全区每秒 @ZYHEAL 恢复1%, HP/MP达标后回Idle继续挂机
  ============================================================================== }
function TModReturn.SupplyTownTick(const me: TPlayerState): Integer;
begin
  Result := STATE_CONT;
  { 每秒发 @ZYHEAL 恢复, 返回True=仍在恢复中 }
  if CruiseHealOnce(me) then Exit;   { STATE_CONT: 等恢复 }
  { HP/MP 达标 → 回Idle, 由调度器重新选攻击/拾取 }
  BotState.SwitchPhase(bpIdle);
  Result := STATE_DONE;
end;

{ ==============================================================================
  模块 6: PK 自卫 / 反杀
    检�? me.IsAttackedByPlayer = True / ListNearbyPlayers 中敌对玩家距�?X
    策略:  0=�? 1=飞随�? 2=回城  3=反杀 (PkPolicy)
  ============================================================================== }
function TModPk.DetectedThreat(const me: TPlayerState): Boolean;
var
  list: TArray<TPlayerStateExt>;
  i: Integer;
begin
  VMProtectBeginMutation('proj5bot.uBotModules.DetectedThreat');
  try
  Result := False;
  { 纯反击模式: 独立于PkEnabled总开关(UI只暴露反击复选框), 只看IsAttackedByPlayer }
  if PkCounterAttack then
  begin
    Result := me.IsAttackedByPlayer;
    Exit;
  end;
  if not PkEnabled then Exit;
  { 被打反击模式: 只有真正被玩家攻击时才触发, 不主动扫描附近敌人 }
  if me.IsAttackedByPlayer then begin Result := True; Exit; end;

  list := ListNearbyPlayers(me, PkScanRange);
  for i := 0 to High(list) do
    if list[i].IsEnemy then begin Result := True; Break; end;
  finally
    VMProtectEnd;
  end;
end;

function TModPk.Tick(const me: TPlayerState): Integer;
var
  list: TArray<TPlayerStateExt>;
  i, best: Integer;
  d, bestD: Int64;
begin
  Result := STATE_CONT;
  { 被打反击: 被攻击时锁定最近敌对玩家反击, 不受 PkPolicy 影响 }
  if PkCounterAttack and me.IsAttackedByPlayer then
  begin
    list := ListNearbyPlayers(me, PkScanRange);
    best := -1; bestD := $7FFFFFFFFFFFFFFF;
    for i := 0 to High(list) do
    begin
      if not list[i].IsEnemy then Continue;
      d := Int64(list[i].X-me.X)*(list[i].X-me.X) +
           Int64(list[i].Y-me.Y)*(list[i].Y-me.Y);
      if d < bestD then begin bestD := d; best := i; end;
    end;
    if best < 0 then Exit(STATE_DONE);
    BotState.SetTarget(list[best].Id);
    BotState.SwitchPhase(bpPk);
    Exit(TickContinue(me));
  end;
  case PkPolicy of
    0: Exit(STATE_DONE);
    1: begin SubmitIntent(MakeIntent(aiRandomFly, 0,0,0,0,0)); Exit(STATE_DONE); end;
    2: begin ModReturn.ImmediateRecall;           Exit(STATE_DONE); end;
    3: begin
         list := ListNearbyPlayers(me, PkScanRange);
         best := -1; bestD := $7FFFFFFFFFFFFFFF;
         for i := 0 to High(list) do
         begin
           if not list[i].IsEnemy then Continue;
           d := Int64(list[i].X-me.X)*(list[i].X-me.X) +
                Int64(list[i].Y-me.Y)*(list[i].Y-me.Y);
           if d < bestD then begin bestD := d; best := i; end;
         end;
         if best < 0 then Exit(STATE_DONE);
         BotState.SetTarget(list[best].Id);
         BotState.SwitchPhase(bpPk);
         Exit(TickContinue(me));
       end;
  end;
end;

function TModPk.TickContinue(const me: TPlayerState): Integer;
var
  en: TPlayerStateExt;
  dist, sid, i: Integer;
  it: TActionIntent;
begin
  Result := STATE_CONT;
  if not GetPlayerById(BotState.TargetId, en) then Exit(STATE_DONE);
  if en.Dead then Exit(STATE_DONE);

  dist := Max(Abs(en.X-me.X), Abs(en.Y-me.Y));
  if dist > 5 then
  begin
    it := MakeIntent(aiMove, en.X, en.Y, 0, 0, 0);
    SubmitIntent(it);
    Exit;
  end;

  for i := 0 to 7 do
  begin
    sid := PkSkillLoop[i];
    if sid = 0 then Break;
    it := MakeIntent(aiPkCast, en.X, en.Y, en.Id, DWORD(sid), 0);
    if BotState.NeedSubmit(it) then
    begin
      SubmitIntent(it);
      Exit;
    end;
  end;
  it := MakeIntent(aiAttack, en.X, en.Y, en.Id, 0, 0);
  SubmitIntent(it);
end;

{ ==============================================================================
  Wait 模块
  ============================================================================== }
var
  _wakeTick: DWORD = 0;

procedure TModWait.SleepFor(ms: Integer);
begin
  _wakeTick := GetTickCount + DWORD(ms);
  BotState.SwitchPhase(bpWait);
end;

function TModWait.Tick: Integer;
begin
  if GetTickCount >= _wakeTick then
    Exit(STATE_DONE);
  Sleep(5);
  Result := STATE_CONT;
end;

end.
