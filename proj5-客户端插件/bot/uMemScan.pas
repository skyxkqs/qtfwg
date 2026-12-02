unit uMemScan;
{ ==============================================================================
  GEE 客户端数据读�?玩家/怪物/掉落/背包)

  v1.2.0 双后�?优先SDK, 失败回退偏移):
    后端A(优先, �?: 直接走GEE官方 SDK
         GameAPI.MySelf / ActorList / DropedItemList / ItemBag / Gold
         ActorAPI.m_nCurrX / m_nCurrY / m_Abil / m_btRace / m_sUserName / m_nRecogId
         DropItemsMgr.Count / Get / GetItemByID
    后端B(回退, �?: MemoryLayout.ini + 指针偏移 + try/except (原版uMemScan)

  选后端机�? ProbeGeeSignature 改为:
    - ClientAPI.GameAPI.MySelf pointer readable => g_UseSdk := True (recommended)
    - else fallback to legacy AOB/INI offsets; all read funcs route by g_UseSdk }
interface
uses
  Windows, Types, SysUtils;

type
  TPlayerState = record
    MyId        : DWORD;
    X, Y        : Integer;
    MapIndex    : Integer;
    HP, MaxHP   : Int64;         { 64位血量 }
    MP, MaxMP   : Int64;
    Dead        : Boolean;
    HpPotionCount: Integer;
    MpPotionCount: Integer;
    Invincible  : Boolean;
    TargetId    : DWORD;
    IsAttackedByPlayer: Boolean;
  end;

  TMonsterState = record
    Id          : DWORD;
    X, Y        : Integer;
    HP, MaxHP   : Int64;         { 64位血量 }
    Dead        : Boolean;
    Invincible  : Boolean;
    TargetId    : DWORD;
  end;

  TDroppedItem = record
    Id       : DWORD;
    X, Y     : Integer;
    Quality  : Integer;
    Name     : array[0..63] of WideChar;
  end;

  TPlayerStateExt = record
    Id     : DWORD;
    X, Y   : Integer;
    HP     : Int64;              { 64位血量 }
    Dead   : Boolean;
    IsEnemy: Boolean;
  end;

{ 启动时探测后�? SDK可用→用SDK, 否则→用偏移 (每次启动自动�? }
function ProbeGeeSignature: Boolean; stdcall;

{ 统一对外读接�?(所有调用方不变) }
function SafeReadPlayer(out me: TPlayerState): Boolean; stdcall;
type
  { v1.4.50: 单只怪坐标(嘲讽上报用, 主线程扫描缓存) }
  TMonXY = record
    X, Y: Integer;
  end;

  TMainScan = record
    AliveMon  : Integer;    { alive monsters within 200px (v1.4.43, was 550px) }
    TotalMonHP: Integer;    { v2.1.4: 200px内活怪HP总和 — 较上tick下降=有输出证据(引擎挂机时TargetId恒0的替代活跃信号) }
    AtkMonHP: Integer;      { v2.1.5: 550px内活怪HP总和 — 第5段输出证据专用口径(200px约4格漏远程怪:
                              法/道射程8格, 怪在5格外输出HP不进200px统计致打怪仍飞) }
    AtkAliveMon: Integer;   { v2.1.5: 550px内活怪数(输出证据配套, 与AliveMon的200px无怪口径解耦互不影响) }
    NearestPl : Integer;    { nearest other-player distance in px, 0 = none }
    BeAtk     : Boolean;    { some player/hero currently targets me }
    AtkId     : DWORD;      { attacker recog id, 0 = none }
    AtkX, AtkY: Integer;    { attacker position }
    { v1.4.50: 400px(8格)内怪格坐标缓存(含尸体, 服务端有死亡过滤)——
      主线程扫描顺带收集, Worker 直接读, 规避 Worker 枚举 ActorList 红线 }
    MonCnt    : Integer;
    MonXY     : array[0..23] of TMonXY;
  end;

{ main-thread unified scan result (Worker reads this, never scans itself) }
function  MainScan: TMainScan; stdcall;
{ MUST be called from engine main thread only (WM_TIMER 7933 in uBotBridge) }
procedure SdkMainThreadScan; stdcall;
{ map-switch freeze window: freeze all SDK reads while engine rebuilds ActorList }
procedure SetEngineBusy(ms: DWORD); stdcall;
{ v2.1.7: 强制设置冻结窗(可缩短既有窗口, 与SetEngineBusy只延长相反)。
  切图消息钩(SM_NEWMAP/SM_CHANGEMAP, 引擎主线程)在真实切图时刻调用,
  把发命令时预留的长冻结截断为"切图时刻+ms", 恢复不再被拖到冻结结束。 }
procedure ForceEngineBusy(ms: DWORD); stdcall;
function  EngineBusy: Boolean; stdcall;
{ v2.1.6: 攻击证据时间戳(SM_STRUCK被击回执/施法标志), 供uCruise第5段判定 }
procedure NotifyStruckIfNotSelf(nRecog: Int64); stdcall;
function LastMonStruckTick: DWORD; stdcall;
function LastUseMagicTick: DWORD; stdcall;
function ListNearbyMonsters(const me: TPlayerState; radiusPixels: Integer): TArray<TMonsterState>; stdcall;
function ListNearbyDrops(const me: TPlayerState; radiusPixels: Integer): TArray<TDroppedItem>; stdcall;
function ListNearbyPlayers(const me: TPlayerState; radiusPixels: Integer): TArray<TPlayerStateExt>; stdcall;
function GetMonsterById(id: DWORD; out mob: TMonsterState): Boolean; stdcall;
function GetDropById(id: DWORD; out di: TDroppedItem): Boolean; stdcall;
function GetPlayerById(id: DWORD; out pl: TPlayerStateExt): Boolean; stdcall;
function ReadBagUsedSlots: Integer; stdcall;
function ReadBagTotalSlots: Integer; stdcall;
function HasRandomScroll: Boolean; stdcall;
function HasRecallScroll: Boolean; stdcall;
function CountBagItemByName(const ItemName: string): Integer; stdcall;  { v1.4.43: 按名数背包物品(MakeIndex是实例流水号,数字ID比对永远失败) }

implementation
uses
  uConfig, uUtils, ClientAPI, ClientType, uSdkShare, uVmpMark;

{ ==============================================================================
  全局后端选择标志 + 旧偏移后端变�?  ============================================================================== }
var
  g_UseSdk: Boolean = False;    { True=走SDK, False=走旧偏移回退 }
  { engine freeze window: during map switch the engine rebuilds ActorList;
    Worker MUST NOT call any SDK read func until unfrozen, else crash }
  g_BusyUntil: DWORD = 0;
  g_RealHpOff: Integer = -1;        { v1.4.29: 活着时学到的实时HP偏移(死亡时HP=0扫描不匹配, 用缓存偏移读) }
  g_HpDeadStreak: Integer = 0;      { v1.4.29: HP=0连续帧数(防瞬时误读) }
  g_LastGoodMaxHP: Int64 = 0;    { v1.4.37: 最近一次有效实时MaxHP(死亡时属性区整体失效, 用它识别) }
  g_HpMpOrder: Integer = 0;      { v2.3.3: 0=未定 1=HP,MP,MaxHP,MaxMP 2=MP,HP,MaxMP,MaxHP }
  g_HpMpOrderId: DWORD = 0;      { 学习顺序时的角色ID, 换角色重新判定 }
  g_WasDeadLogged: Boolean = False; { v1.4.29: 死亡跳变日志 }
  g_layout: TMemoryLayout;
  g_layoutFileLoaded: Boolean = False;
  g_Probed: Integer = 0;   { 0=not probed yet (thread-safe via Interlocked) }

const
  SIGN_PLAYER: array[0..15] of Byte = ($8B,$0D,$00,$00,$00,$00,$83,$3D,$00,$00,$00,$00,$00,$75,$08,$8B);

{ ==============================================================================
  内部小工�?  ============================================================================== }
function SdkAvailable: Boolean; inline;
begin
  Result := g_UseSdk
        and Assigned(GameAPI.MySelf)
        and Assigned(ActorAPI.m_nCurrX)
        and Assigned(ActorAPI.m_Abil);
end;

function Dist2(ax, ay, bx, by: Integer): Int64; inline;
begin
  Result := Int64(ax - bx) * (ax - bx) + Int64(ay - by) * (ay - by);
end;

{ 引擎短字符串(string[N]) �?UnicodeString }
function ShortStringToWide(const s: ShortString): string;
var
  i, len: Integer;
  enc: TEncoding;
  b: TBytes;
begin
  Result := '';
  len := Ord(s[0]);
  if len <= 0 then Exit;
  SetLength(b, len);
  for i := 1 to len do b[i-1] := Byte(s[i]);
  enc := TEncoding.GetEncoding(936);
  try
    Result := enc.GetString(b);
  finally
    enc.Free;
  end;
end;

{ ==============================================================================
  ====== SDK 后端实现 (优先) ======
  ============================================================================== }

{ --- SafeReadPlayer SDK version --- }
{ SDK路径: 是否被玩家/英雄锁定为攻击目标(~被攻击). }
{ 扫描ActorList: 玩家的 m_nTargetRecog = MyId 即视为被攻击; 500ms节流 }
{ freeze/unfreeze engine reads (called by uCruise on map switch) }
procedure SetEngineBusy(ms: DWORD);
var nowT: DWORD;
begin
  nowT := GetTickCount;
  if (g_BusyUntil = 0) or (nowT >= g_BusyUntil) or (g_BusyUntil - nowT < ms) then
    g_BusyUntil := nowT + ms;
end;

{ v2.1.7: 强制重设冻结窗。任何时候 g_BusyUntil := now + ms。
  消息钩在SM_NEWMAP/SM_CHANGEMAP解码时刻调用 = 冻结起点精确等于真实切图时刻,
  单DWORD写, 主线程钩子内调用无锁安全。 }
procedure ForceEngineBusy(ms: DWORD);
begin
  g_BusyUntil := GetTickCount + ms;
end;

function EngineBusy: Boolean;
begin
  Result := (g_BusyUntil <> 0) and (GetTickCount < g_BusyUntil);
end;

{ ============================================================================== }
{ MAIN-THREAD UNIFIED SCAN (WM_TIMER 7933, engine main thread ONLY!)            }
{ Worker thread NEVER iterates ActorList: cross-thread iteration during engine   }
{ rebuild causes crash/hang. All list scans happen here on the main thread;     }
{ the Worker only reads the TMainScan cache (plain ints/bools = atomic enough). }
{ ============================================================================== }
var
  g_MainScan: TMainScan;   { main thread writes, Worker reads }

{ v2.1.6: 攻击证据时间戳(引擎主线程写, Worker读; DWORD对齐读写原子) }
var
  g_LastMonStruckTick: DWORD = 0;  { 最近屏内怪被击中(SM_STRUCK, 排除被击=自己) }
  g_LastUseMagicTick: DWORD = 0;   { 最近自己施法(m_boUseMagic=True) }

procedure NotifyStruckIfNotSelf(nRecog: Int64); stdcall;
var
  my: TActor;
  pId: PInt64;
begin
  my := GameAPI.MySelf();
  if my = nil then Exit;
  pId := ActorAPI.m_nRecogId(my);
  if pId = nil then Exit;
  { 被击者非自己 = 有输出(怪打我不算; PVP他人互击误计, 方向=漏飞无害) }
  if pId^ <> nRecog then
    g_LastMonStruckTick := GetTickCount;
end;

function LastMonStruckTick: DWORD; stdcall;
begin
  Result := g_LastMonStruckTick;
end;

function LastUseMagicTick: DWORD; stdcall;
begin
  Result := g_LastUseMagicTick;
end;

function MainScan: TMainScan; stdcall;
begin
  Result := g_MainScan;
end;

procedure SdkMainThreadScan; stdcall;
var
  list: TList;
  i, n: Integer;
  act, my: TActor;
  myId: Int64;
  bestD2, d2: Int64;
  pRace: PByte;
  pTgt, pId: PInt64;
  pX, pY: PInteger;
  pAb: pTAbility;
  pnSt: PInteger;
  dead: Boolean;              { v2.1.4: 死怪/尸体判定 }
  mobHP: Integer;             { v2.1.4: 当前怪HP(活怪累加用) }
  pMag: PBoolean;             { v2.1.6: 自己施法标志(法/道输出证据) }
  myX, myY: Integer;
begin
  FillChar(g_MainScan, SizeOf(g_MainScan), 0);
  if not SdkAvailable then Exit;
  my := GameAPI.MySelf();
  if my = nil then Exit;
  pId := ActorAPI.m_nRecogId(my);
  if (pId = nil) or (pId^ = 0) then Exit;
  myId := pId^;
  { v2.1.6: 自己施法采样(m_boUseMagic) — 法/道输出证据(SM_STRUCK覆盖命中, 此兜底被抗/miss) }
  pMag := ActorAPI.m_boUseMagic(my);
  if (pMag <> nil) and pMag^ then g_LastUseMagicTick := GetTickCount;
  pX := ActorAPI.m_nCurrX(my);
  pY := ActorAPI.m_nCurrY(my);
  if (pX = nil) or (pY = nil) then Exit;
  myX := pX^;  myY := pY^;
  list := GameAPI.ActorList();
  if list = nil then Exit;
  n := ListAPI.Count(list);
  if n > 500 then n := 500;
  bestD2 := 0;
  for i := 0 to n - 1 do
  try
    act := ListAPI.Get(list, i);
    if act = nil then Continue;
    pRace := ActorAPI.m_btRace(act);
    if pRace = nil then Continue;
    pX := ActorAPI.m_nCurrX(act);
    pY := ActorAPI.m_nCurrY(act);
    if (pX = nil) or (pY = nil) then Continue;
    d2 := Dist2(pX^, pY^, myX, myY);
    case pRace^ of
      RC_PLAYOBJECT, RC_HEROOBJECT:
        begin
          pId := ActorAPI.m_nRecogId(act);
          if (pId <> nil) and (pId^ = myId) then Continue;  { skip self }
          { v3: 「有人」(NearestPl)只统计真玩家 RC_PLAYOBJECT —— 英雄/分身(RC_HEROOBJECT)不再计入,
                修复"自己的分身/英雄被当成玩家"导致有人随机误触发 }
          if pRace^ = RC_PLAYOBJECT then
            if (bestD2 = 0) or (d2 < bestD2) then bestD2 := d2;
          { 攻击证据(BeAtk/AtkId)仍保留英雄/分身 —— 英雄/分身打我也要能识别 }
          pTgt := ActorAPI.m_nTargetRecog(act);
          if (pTgt <> nil) and (pTgt^ = myId) then
          begin
            g_MainScan.BeAtk := True;
            if pId <> nil then g_MainScan.AtkId := DWORD(pId^);
            g_MainScan.AtkX := pX^;  g_MainScan.AtkY := pY^;
          end;
        end;
      19,                { v1.4.28: 翎风引擎怪物race=19(RaceDIAG实测'19 x10') }
      RC_MONSTER..255:   { v1.4.25: GEE标准怪物race=80..255区间(鸡81鹿82...) }
        begin
          { v2.1.4: 死怪判定(口径同 SdkListMonsters): m_nState bit0=死亡, 或 MaxHP>0且HP<=0 }
          { AliveMon/TotalMonHP 只算活怪 — 修复"周围没怪还显示有怪"(尸体/残留actor被计入) }
          dead := False;
          mobHP := 0;
          pAb := ActorAPI.m_Abil(act);
          pnSt := ActorAPI.m_nState(act);
          if pAb <> nil then
            mobHP := pAb.HP;
          if pnSt <> nil then
            dead := (pnSt^ and 1) <> 0
          else
            dead := (pAb <> nil) and (pAb.MaxHP > 0) and (pAb.HP <= 0);
          { v1.4.30: 一屏半径400->550 — 1024x768可视区约±10格(480px), 原值漏掉屏幕边缘的怪 }
          { v1.4.43: 550->200(约4格) — 用户反馈范围太大(屏幕外怪/尸体也算"有怪"不切图), 只算贴身怪 }
          { v1.4.51: 嘲讽目标收集 400->1000px(约20格) — 用户要求嘲讽范围扩到1000 }
          if d2 <= Int64(1000) * 1000 then
          begin
            { v1.4.50: 怪坐标入缓存(嘲讽上报用, 上限24只, 含尸体) }
            if g_MainScan.MonCnt < 24 then
            begin
              g_MainScan.MonXY[g_MainScan.MonCnt].X := pX^;
              g_MainScan.MonXY[g_MainScan.MonCnt].Y := pY^;
              Inc(g_MainScan.MonCnt);
            end;
            { v2.1.5: 活怪统计拆两口径 — Atk(550px)=第5段输出证据(覆盖法/道射程);
              AliveMon(200px)=无怪检测原口径(v1.4.43 行为不变)。均排死怪 }
            if not dead then
            begin
              if d2 <= Int64(550) * 550 then
              begin
                Inc(g_MainScan.AtkAliveMon);
                Inc(g_MainScan.AtkMonHP, mobHP);
              end;
              if d2 <= Int64(200) * 200 then
              begin
                Inc(g_MainScan.AliveMon);
                Inc(g_MainScan.TotalMonHP, mobHP);
              end;
            end;
          end;
        end;
    end;
  except
    Break;
  end;
  if bestD2 > 0 then
    g_MainScan.NearestPl := Trunc(Sqrt(bestD2));

end;

function SdkReadPlayer(out me: TPlayerState): Boolean;
var
  my: TActor;
  pX, pY: PInteger;
  pAb: pTAbility;
  pnState: PInteger;
  pId: PInt64;
  pTgt: PInt64;
  bag: pTClientBagItems;
  i, hpCount, mpCount: Integer;
  sdkBagCount: Integer;
  pItems: PTClientItem;
  wOff: Integer;                    { v1.4.26: 实时HP扫描命中偏移(字节) }
  vHP, vMP, vMHP, vMMP: Int64;      { 候选值(64位血量) }
  s0, s1, s2, s3: Int64;            { 原始槽位 +136/+144/+152/+160 }
  Order: Integer;                   { 本次采用的字段顺序 }
  nSt: Integer;                     { v1.4.29: m_nState原始值(死亡诊断) }
begin
  FillChar(me, SizeOf(me), 0);
  Result := False;
  if not SdkAvailable then Exit;
  try
    my := GameAPI.MySelf();
    if my = nil then Exit;

    pX := ActorAPI.m_nCurrX(my);
    pY := ActorAPI.m_nCurrY(my);
    pAb := ActorAPI.m_Abil(my);
    pId := ActorAPI.m_nRecogId(my);
    pTgt := ActorAPI.m_nTargetRecog(my);
    if (pX=nil) or (pY=nil) or (pAb=nil) then Exit;

    me.MyId    := DWORD(pId^);
    me.X       := pX^;
    me.Y       := pY^;
    { v2.3.3: 原始属性块有两种字段顺序(引擎/客户端版本差异):
        A: HP@+136 MP@+144 MaxHP@+152 MaxMP@+160
        B: MP@+136 HP@+144 MaxMP@+152 MaxHP@+160
      按 A 读 B 会得到 HP/MP 对调(例: HP 显示 1/17383, MP 显示 62816/62816)。
      BotConfig.ini [General] HpMpOrder: 0=自动 1=强制A 2=强制B。
      自动: 按 MaxHP 更大的一侧判定(挂机角色通常 MaxHP>MaxMP), 每个角色只判一次。 }
    wOff := 136;
    s0 := PInt64(Cardinal(pAb) + wOff)^;
    s1 := PInt64(Cardinal(pAb) + wOff + 8)^;
    s2 := PInt64(Cardinal(pAb) + wOff + 16)^;
    s3 := PInt64(Cardinal(pAb) + wOff + 24)^;

    Order := HpMpOrder;
    if Order = 0 then
    begin
      if (g_HpMpOrder = 0) or (g_HpMpOrderId <> me.MyId) then
      begin
        g_HpMpOrderId := me.MyId;
        if (s2 >= 10) and (s3 > s2 + (s2 div 5)) then
          g_HpMpOrder := 2
        else
          g_HpMpOrder := 1;
        if g_HpMpOrder = 2 then
          WriteLog('[Mem] HP/MP order=MP-first (raw+152=%d raw+160=%d)', [s2, s3])
        else
          WriteLog('[Mem] HP/MP order=HP-first (raw+152=%d raw+160=%d)', [s2, s3]);
      end;
      Order := g_HpMpOrder;
    end;

    if Order = 2 then
    begin
      vMP := s0; vHP := s1; vMMP := s2; vMHP := s3;
    end
    else
    begin
      vHP := s0; vMP := s1; vMHP := s2; vMMP := s3;
    end;

    if (vMHP >= 10) and (vHP <= vMHP) and (vMMP >= 10) and (vMP <= vMMP) then
    begin
      g_RealHpOff := wOff;
      me.HP    := vHP;
      me.MP    := vMP;
      me.MaxHP := vMHP;
      me.MaxMP := vMMP;
    end
    else
    begin
      { 两种顺序都不成立(死亡/属性区异常) -> 回退 SDK 字段 }
      me.HP := pAb.HP;  me.MaxHP := pAb.MaxHP;
      me.MP := pAb.MP;  me.MaxMP := pAb.MaxMP;
    end;

    { v1.4.41: 统一死亡确认 — 原HP=0路(streak>=3)与属性失效路(garbage>=8)两个
      计数器互相清零: 死亡时属性区在"HP=0但MaxHP有效"与"整体失效(MaxHP<10)"间
      摆动, 两计数此消彼长永远到不了阈值 -> 实测HP%=0持续8秒仍未判死不发@ZYREVIVE.
      修复: 任一死亡特征(HP≤1%含0 / 属性区失效)累计同一g_HpDeadStreak, 仅健康
      读数(HP>1%且MaxHP有效)才清零; 连续5帧(~50ms)确认 }
    nSt := -1;
    pnState := ActorAPI.m_nState(my);
    if pnState <> nil then nSt := pnState^;
    if (nSt >= 0) and ((nSt and 1) <> 0) then
    begin
      me.Dead := True;
      g_HpDeadStreak := 0;
    end
    else if ((me.MaxHP >= 10) and (me.HP = 0)) or
            ((me.MaxHP < 10) and (g_LastGoodMaxHP >= 10)) then
    begin
      { HP==0(真死亡) 或 属性区整体失效 — 均为死亡特征; 不再把≤1%低血当死亡 }
      Inc(g_HpDeadStreak);
      me.Dead := (g_HpDeadStreak >= 5);
    end
    else
    begin
      me.Dead := False;
      g_HpDeadStreak := 0;
      if me.MaxHP >= 10 then g_LastGoodMaxHP := me.MaxHP;   { 记住有效值 }
    end;
    { v1.4.29: 死亡/复活跳变日志(链路确认) }
    if me.Dead and (not g_WasDeadLogged) then
    begin
      g_WasDeadLogged := True;
      if me.MaxHP < 10 then
        WriteLog('[Death] 检测到死亡: 属性区失效(上次有效MaxHP=%d) -> 发@ZYREVIVE', [g_LastGoodMaxHP])
      else
        WriteLog('[Death] 检测到死亡: state=%d HP=%d/%d (发@ZYREVIVE)',
          [nSt, me.HP, me.MaxHP]);
    end
    else if (not me.Dead) and g_WasDeadLogged then
    begin
      g_WasDeadLogged := False;
      WriteLog('[Death] 已复活: HP=%d/%d', [me.HP, me.MaxHP]);
    end;

    me.TargetId := DWORD(pTgt^);
    me.Invincible := False;   { SDK 没开放这个状态位; 保持false }

{ --- Bag potions: iterate bag items, detect HP/MP potions by StdMode/Shape heuristic --- }
    hpCount := 0; mpCount := 0;
    if Assigned(GameAPI.ItemBag) then
    begin
      bag := GameAPI.ItemBag();
      if bag <> nil then
      begin
        sdkBagCount := DEF_MAX_BAG_ITEM;  // 默认46, 引擎若有扩展包再追加
        { �?ALL_BAG_ITEM_COUNT > sdkBagCount 用大�?}
        if ALL_BAG_ITEM_COUNT > sdkBagCount then sdkBagCount := ALL_BAG_ITEM_COUNT;

        for i := 0 to sdkBagCount - 1 do
        begin
          pItems := @bag[i];
          if (pItems = nil) then Continue;
          if (pItems.MakeIndex = 0) and (pItems.s.Weight = 0) then Continue;  // 空格
          if (pItems.MakeIndex = IdItemRecall) or (pItems.MakeIndex = IdItemRandom) then Continue;
          if pItems.s.HP > 0 then Inc(hpCount, 1);
          if pItems.s.MP > 0 then Inc(mpCount, 1);
        end;
      end;
    end;
    me.HpPotionCount := hpCount;
    me.MpPotionCount := mpCount;

    { IsAttackedByPlayer: SDK has no direct API; read from render-thread scan cache g_BeAtkCache }
    me.IsAttackedByPlayer := g_MainScan.BeAtk;  { main-thread scan cache }

    Result := True;
  except
    on E: Exception do WriteLog('[Sdk] SafeReadPlayer 异常: ' + E.Message);
  end;
end;

{ --- ListNearbyMonsters SDK ver (GameAPI.ActorList + ActorAPI.btRace=RC_MONSTER etc) --- }
function SdkListMonsters(const me: TPlayerState; radiusPixels: Integer): TArray<TMonsterState>;
var
  list: TList;
  i, n: Integer;
  act, my: TActor;
  myId: Int64;
  pRace: PByte;
  pX, pY: PInteger;
  pAb: pTAbility;
  pId: PInt64;
  pTgt: PInt64;
  pState: PInteger;
  mob: TMonsterState;
  r2: Int64;
  rLimit2: Int64;
begin
  SetLength(Result, 0);
  if not SdkAvailable then Exit;
  if not Assigned(GameAPI.ActorList) then Exit;
  if not Assigned(ListAPI.Count) then Exit;
  list := GameAPI.ActorList();
  if list = nil then Exit;

  rLimit2 := -1;
  if radiusPixels > 0 then rLimit2 := Int64(radiusPixels) * radiusPixels;

  n := ListAPI.Count(list);
  if n < 0 then Exit;
  if n > 500 then n := 500;   { 防死循环上限 }

  for i := 0 to n - 1 do
  try
    act := ListAPI.Get(list, i);
    if act = nil then Continue;

    pRace := ActorAPI.m_btRace(act);
    if pRace = nil then Continue;

    { 只选怪类: RC_MONSTER(80) / RC_ANIMAL(50) / RC_PLAYMOSTER(150=JS人形�?
      排除玩家/英雄/NPC }
    case pRace^ of
      RC_MONSTER, RC_ANIMAL, RC_PLAYMOSTER: ;
      else Continue;
    end;

    pX := ActorAPI.m_nCurrX(act);
    pY := ActorAPI.m_nCurrY(act);
    if (pX=nil) or (pY=nil) then Continue;

    { 距离过滤 }
    if rLimit2 > 0 then
    begin
      r2 := Dist2(pX^, pY^, me.X, me.Y);
      if r2 > rLimit2 then Continue;
    end;

    FillChar(mob, SizeOf(mob), 0);
    pId := ActorAPI.m_nRecogId(act);
    pTgt := ActorAPI.m_nTargetRecog(act);
    pAb := ActorAPI.m_Abil(act);
    pState := ActorAPI.m_nState(act);

    if pId <> nil then mob.Id := DWORD(pId^);
    mob.X := pX^;
    mob.Y := pY^;
    if pAb <> nil then begin
      mob.HP    := pAb.HP;
      mob.MaxHP := pAb.MaxHP;
    end;
    if pState <> nil then
      mob.Dead := (pState^ and 1) <> 0
    else
      mob.Dead := (mob.MaxHP > 0) and (mob.HP <= 0);
    mob.Invincible := False;
    if pTgt <> nil then mob.TargetId := DWORD(pTgt^);

    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := mob;
  except
    { 单个读崩, 继续下一�?细粒度门�? }
  end;
end;

{ --- ListNearbyDrops SDK ver (DropItemsMgr + PointDropItemList) --- }
function SdkListDrops(const me: TPlayerState; radiusPixels: Integer): TArray<TDroppedItem>;
var
  mgr: TDropItemsMgr;
  total, i, j, ptCount: Integer;
  pointList: TPointDropItemList;
  pdi: pTDropItem;
  di: TDroppedItem;
  uni: string;
  k: Integer;
  r2, rLimit2: Int64;
  ptX, ptY: Word;
begin
  SetLength(Result, 0);
  if (not g_UseSdk) or (g_pClientApi = nil) then Exit;
  if (not Assigned(g_pClientApi.DropItemsMgr.Count)) or
     (not Assigned(g_pClientApi.DropItemsMgr.Get)) then Exit;

  mgr := GameAPI.DropedItemList();
  if mgr = nil then Exit;

  total := g_pClientApi.DropItemsMgr.Count(mgr);
  if total < 0 then Exit;
  if total > 500 then total := 500;

  rLimit2 := -1;
  if radiusPixels > 0 then rLimit2 := Int64(radiusPixels) * radiusPixels;

  for i := 0 to total - 1 do
  try
    pointList := g_pClientApi.DropItemsMgr.Get(mgr, i);
    if pointList = nil then Continue;

    ptX := g_pClientApi.PointDropItemList.X(pointList);
    ptY := g_pClientApi.PointDropItemList.Y(pointList);
    if (rLimit2 > 0) then
    begin
      r2 := Dist2(Integer(ptX), Integer(ptY), me.X, me.Y);
      if r2 > rLimit2 then Continue;  { 该坐标整个点都远, 跳过 }
    end;

    ptCount := g_pClientApi.PointDropItemList.Count(pointList);
    if ptCount < 0 then Continue;
    if ptCount > 20 then ptCount := 20;

    for j := 0 to ptCount - 1 do
    try
      pdi := g_pClientApi.PointDropItemList.Get(pointList, j);
      if pdi = nil then Continue;

      FillChar(di, SizeOf(di), 0);
      di.Id := DWORD(pdi.id);
      di.X  := pdi.x;
      di.Y  := pdi.y;
      { 物品颜色/外观 �?估算品质档位 }
      if pdi.Color = 0 then di.Quality := 0
      else if pdi.Color = 1 then di.Quality := 1
      else if pdi.Color = 2 then di.Quality := 2
      else di.Quality := 3;

      uni := ShortStringToWide(pdi.Name);
      if Length(uni) > 63 then SetLength(uni, 63);
      for k := 1 to Length(uni) do
        di.Name[k-1] := WideChar(uni[k]);
      di.Name[Length(uni)] := #0;

      { 距离过滤 }
      if rLimit2 > 0 then
      begin
        r2 := Dist2(di.X, di.Y, me.X, me.Y);
        if r2 > rLimit2 then Continue;
      end;

      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := di;
    except end;
  except
  end;
end;

{ --- ListNearbyPlayers SDK ver (ActorList filter RC_PLAYOBJECT / RC_HEROOBJECT) --- }
function SdkListPlayers(const me: TPlayerState; radiusPixels: Integer): TArray<TPlayerStateExt>;
var
  list: TList;
  i, n: Integer;
  act, my: TActor;
  myId: Int64;
  pRace: PByte;
  pX, pY: PInteger;
  pAb: pTAbility;
  pId: PInt64;
  pState: PInteger;
  pl: TPlayerStateExt;
  r2, rLimit2: Int64;
  myName, hisName: string;
  myHeroId: Int64;   { v3: 自己英雄/分身的 recogId, 从"附近玩家"里排除 }
  pNameFunc: function(Actor: TActor): PChar; stdcall;
begin
  SetLength(Result, 0);
  if not SdkAvailable then Exit;
  list := GameAPI.ActorList();
  if list = nil then Exit;
  n := ListAPI.Count(list);
  if n > 500 then n := 500;

  rLimit2 := -1;
  if radiusPixels > 0 then rLimit2 := Int64(radiusPixels) * radiusPixels;

  { 先拿自己�? 过滤自己 }
  myName := '';
  try
    if Assigned(ActorAPI.m_sUserName) and (GameAPI.MySelf<>nil) then
    begin
      pNameFunc := @ActorAPI.m_sUserName;
      if Assigned(pNameFunc) then
        myName := string(AnsiString(pNameFunc(GameAPI.MySelf())));
    end;
  except end;

  { v3: 记录自己英雄/分身的 recogId, 循环里跳过 —— 修复"自己的分身被当成玩家" }
  myHeroId := 0;
  try
    if (GameAPI.MyHero <> nil) and Assigned(ActorAPI.m_nRecogId) then
    begin
      pId := ActorAPI.m_nRecogId(GameAPI.MyHero());
      if pId <> nil then myHeroId := pId^;
    end;
  except end;

  for i := 0 to n - 1 do
  try
    act := ListAPI.Get(list, i);
    if act = nil then Continue;

    pRace := ActorAPI.m_btRace(act);
    if pRace = nil then Continue;
    { 只看玩家/英雄 }
    case pRace^ of
      RC_PLAYOBJECT, RC_HEROOBJECT: ;
      else Continue;
    end;

    pX := ActorAPI.m_nCurrX(act);
    pY := ActorAPI.m_nCurrY(act);
    if (pX=nil) or (pY=nil) then Continue;

    { 过滤自己 }
    if Assigned(ActorAPI.m_sUserName) then
    try
      hisName := string(AnsiString(ActorAPI.m_sUserName(act)));
      if (hisName <> '') and (myName <> '') and
         (CompareText(hisName, myName) = 0) then Continue;
    except end;

    if rLimit2 > 0 then
    begin
      r2 := Dist2(pX^, pY^, me.X, me.Y);
      if r2 > rLimit2 then Continue;
    end;

    FillChar(pl, SizeOf(pl), 0);
    pId := ActorAPI.m_nRecogId(act);
    if pId <> nil then pl.Id := DWORD(pId^);
    { v3: 跳过自己的英雄/分身 —— 避免自己的分身被 PK 模块当成敌人 }
    if (pId <> nil) and (myHeroId <> 0) and (pId^ = myHeroId) then Continue;
    pl.X := pX^; pl.Y := pY^;
    pAb := ActorAPI.m_Abil(act);
    if pAb <> nil then pl.HP := pAb.HP;
    pState := ActorAPI.m_nState(act);
    if pState <> nil then pl.Dead := (pState^ and 1) <> 0
                      else pl.Dead := (pAb<>nil) and (pAb.MaxHP>0) and (pAb.HP<=0);

    pl.IsEnemy := True;   { 保守: 所有非自己玩家都视为潜在敌, PK自卫模块再细筛灰�?}

    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := pl;
  except
  end;
end;

{ --- ReadBagUsedSlots / ReadBagTotalSlots SDK --- }
function SdkBagUsed: Integer;
var
  bag: pTClientBagItems;
  total, i: Integer;
  pItem: PTClientItem;
begin
  Result := 0;
  if not Assigned(GameAPI.ItemBag) then Exit;
  bag := GameAPI.ItemBag();
  if bag = nil then Exit;
  total := ALL_BAG_ITEM_COUNT;
  for i := 0 to total - 1 do
  begin
    pItem := @bag[i];
    if pItem = nil then Continue;
    { 非空判定: MakeIndex或Shape或Name都非0 }
    if (pItem.MakeIndex <> 0) or (pItem.s.Shape <> 0) then
      if (Length(pItem.s.Name) > 0) or (pItem.MakeIndex <> 0) then
        Inc(Result);
  end;
end;

function SdkBagTotal: Integer;
begin
  Result := ALL_BAG_ITEM_COUNT;
  if Result < DEF_MAX_BAG_ITEM then Result := DEF_MAX_BAG_ITEM;
end;

{ --- �?MakeIndex 数背包物�?(用于HasRandomScroll/HasRecallScroll) --- }
function SdkCountByItemId(id: Integer): Integer;
var
  bag: pTClientBagItems;
  i, total: Integer;
begin
  Result := 0;
  if id <= 0 then Exit;
  if not Assigned(GameAPI.ItemBag) then Exit;
  bag := GameAPI.ItemBag();
  if bag = nil then Exit;
  total := ALL_BAG_ITEM_COUNT;
  for i := 0 to total - 1 do
    if bag[i].MakeIndex = id then Inc(Result);
end;

{ --- v1.4.43: 按物品名数背包(TClientItem.s.Name 是唯一可靠标识, MakeIndex是实例流水号) --- }
function SdkCountByName(const nm: string): Integer;
var
  bag: pTClientBagItems;
  i, total: Integer;
begin
  Result := 0;
  if nm = '' then Exit;
  if not Assigned(GameAPI.ItemBag) then Exit;
  bag := GameAPI.ItemBag();
  if bag = nil then Exit;
  total := ALL_BAG_ITEM_COUNT;
  for i := 0 to total - 1 do
    if SameText(Trim(ShortStringToWide(bag[i].s.Name)), nm) then Inc(Result);
end;

{ ==============================================================================
  ====== 旧偏移后端实�?回退, 保留原uMemScan实现的精简�? ======
  ============================================================================== }
function SafePDWORD(p: DWORD): PDWORD;
begin
  Result := nil;
  if (p < $10000) or (p > $7FFF0000) then Exit;
  try
    Result := PDWORD(p);
  except
    Result := nil;
  end;
end;

{ 玩家状�?偏移�? }
function OffReadPlayer(out me: TPlayerState): Boolean;
var
  pb: PDWORD;
begin
  FillChar(me, SizeOf(me), 0);
  Result := False;
  if not g_layout.Valid then Exit;
  pb := SafePDWORD(g_layout.PlayerBase); if pb=nil then Exit;
  try
    pb := SafePDWORD(pb^); if pb=nil then Exit;
    me.MyId   := PDWORD(DWORD(pb) + g_layout.OffMyId)^;
    me.X      := PInteger(DWORD(pb) + g_layout.OffX)^;
    me.Y      := PInteger(DWORD(pb) + g_layout.OffY)^;
    me.HP     := PInteger(DWORD(pb) + g_layout.OffHP)^;
    me.MaxHP  := PInteger(DWORD(pb) + g_layout.OffMaxHP)^;
    me.MP     := PInteger(DWORD(pb) + g_layout.OffMP)^;
    me.MaxMP  := PInteger(DWORD(pb) + g_layout.OffMaxMP)^;
    me.Dead   := PInteger(DWORD(pb) + g_layout.OffDeadFlag)^ <> 0;
    me.TargetId := PDWORD(DWORD(pb) + g_layout.OffTargetId)^;
    me.HpPotionCount := PInteger(DWORD(pb) + g_layout.OffHpPot)^;
    me.MpPotionCount := PInteger(DWORD(pb) + g_layout.OffMpPot)^;
    me.Invincible    := (PDWORD(DWORD(pb) + g_layout.OffInv)^ <> 0);
    me.IsAttackedByPlayer := (PDWORD(DWORD(pb) + g_layout.OffBeAtk)^ > Integer(GetTickCount - 5000));
    Result := True;
  except
    on E: Exception do WriteLog('[Off] SafeReadPlayer异常: ' + E.Message);
  end;
end;

function OffListMonsters(const me: TPlayerState; r: Integer): TArray<TMonsterState>;
var
  plist, pn: PDWORD;
  i: Integer;
  mob: TMonsterState;
  r2: Int64;
  rl2: Int64;
begin
  SetLength(Result, 0);
  if not g_layout.Valid then Exit;
  plist := SafePDWORD(g_layout.MonsterList); if plist=nil then Exit;
  rl2 := -1; if r > 0 then rl2 := Int64(r)*r;
  try
    for i := 0 to 200 - 1 do
    try
      pn := SafePDWORD(DWORD(plist) + i*4); if (pn=nil) or (pn^=0) then Continue;
      FillChar(mob, SizeOf(mob), 0);
      mob.Id := PDWORD(pn^ + $00)^;
      mob.X  := PInteger(pn^ + g_layout.OffX)^;
      mob.Y  := PInteger(pn^ + g_layout.OffY)^;
      mob.HP := PInteger(pn^ + g_layout.OffHP)^;
      mob.MaxHP := PInteger(pn^ + g_layout.OffMaxHP)^;
      mob.Dead := PInteger(pn^ + g_layout.OffDeadFlag)^ <> 0;
      mob.Invincible := PInteger(pn^ + g_layout.OffInv)^ <> 0;
      mob.TargetId := PDWORD(pn^ + g_layout.OffTargetId)^;
      if rl2 > 0 then
      begin
        r2 := Dist2(mob.X, mob.Y, me.X, me.Y);
        if r2 > rl2 then Continue;
      end;
      SetLength(Result, Length(Result)+1);
      Result[High(Result)] := mob;
    except end;
  except end;
end;

function OffListDrops(const me: TPlayerState; r: Integer): TArray<TDroppedItem>;
var
  plist, pn: PDWORD;
  i: Integer;
  di: TDroppedItem;
  rl2, r2: Int64;
begin
  SetLength(Result, 0);
  if not g_layout.Valid then Exit;
  plist := SafePDWORD(g_layout.DropList); if plist=nil then Exit;
  rl2 := -1; if r > 0 then rl2 := Int64(r)*r;
  try
    for i := 0 to 400 - 1 do
    try
      pn := SafePDWORD(DWORD(plist) + i*4); if (pn=nil) or (pn^=0) then Continue;
      FillChar(di, SizeOf(di), 0);
      di.Id := PDWORD(pn^ + $00)^;
      di.X  := PInteger(pn^ + g_layout.OffX)^;
      di.Y  := PInteger(pn^ + g_layout.OffY)^;
      di.Quality := PInteger(pn^ + $30)^;
      try CopyMemory(@di.Name, Pointer(pn^ + $34), SizeOf(di.Name)-2); except end;
      if rl2 > 0 then
      begin
        r2 := Dist2(di.X, di.Y, me.X, me.Y);
        if r2 > rl2 then Continue;
      end;
      SetLength(Result, Length(Result)+1);
      Result[High(Result)] := di;
    except end;
  except end;
end;

function OffListPlayers(const me: TPlayerState; r: Integer): TArray<TPlayerStateExt>;
var
  plist, pn: PDWORD;
  i: Integer;
  pl: TPlayerStateExt;
  rl2, r2: Int64;
begin
  SetLength(Result, 0);
  if not g_layout.Valid then Exit;
  plist := SafePDWORD(g_layout.PlayerList); if plist=nil then Exit;
  rl2 := -1; if r > 0 then rl2 := Int64(r)*r;
  try
    for i := 0 to 200 - 1 do
    try
      pn := SafePDWORD(DWORD(plist) + i*4); if (pn=nil) or (pn^=0) then Continue;
      FillChar(pl, SizeOf(pl), 0);
      pl.Id     := PDWORD(pn^ + $00)^;
      pl.X      := PInteger(pn^ + g_layout.OffX)^;
      pl.Y      := PInteger(pn^ + g_layout.OffY)^;
      pl.HP     := PInteger(pn^ + g_layout.OffHP)^;
      pl.Dead   := PInteger(pn^ + g_layout.OffDeadFlag)^ <> 0;
      pl.IsEnemy := True;
      if pl.Id = me.MyId then Continue;
      if rl2 > 0 then
      begin
        r2 := Dist2(pl.X, pl.Y, me.X, me.Y);
        if r2 > rl2 then Continue;
      end;
      SetLength(Result, Length(Result)+1);
      Result[High(Result)] := pl;
    except end;
  except end;
end;

function OffBagUsed: Integer;
var
  pb: PDWORD;
begin
  Result := 0;
  if not g_layout.Valid then Exit;
  pb := SafePDWORD(g_layout.PlayerBase); if pb=nil then Exit;
  try Result := PInteger(PDWORD(pb)^ + g_layout.OffBagCount)^; except end;
end;

function OffBagTotal: Integer;
var
  pb: PDWORD;
begin
  Result := 80;
  if not g_layout.Valid then Exit;
  pb := SafePDWORD(g_layout.PlayerBase); if pb=nil then Exit;
  try
    Result := PInteger(PDWORD(pb)^ + g_layout.OffBagMax)^;
    if Result <= 0 then Result := 80;
  except end;
end;

{ ==============================================================================
  Probe后端选择: 优先SDK
  ============================================================================== }
function FindAOB(pattern: PByte; mask: PAnsiChar; plen: Integer;
  startAddr, endAddr: DWORD): DWORD;
var
  i: DWORD; j: Integer; ok: Boolean;
begin
  VMProtectBeginMutation('proj5bot.uMemScan.FindAOB');
  try
  Result := 0;
  for i := startAddr to endAddr - plen do
  try
    ok := True;
    for j := 0 to plen - 1 do
    begin
      if mask[j] = '?' then Continue;
      if PByte(i)[j] <> pattern[j] then begin ok := False; Break; end;
    end;
    if ok then begin Result := i; Exit; end;
  except Break; end;
  finally
    VMProtectEnd;
  end;
end;

function ProbeGeeSignature: Boolean; stdcall;
var
  me: TActor;
  pb: PDWORD;
  aob: DWORD;
begin
  VMProtectBeginVirtualization('proj5bot.uMemScan.ProbeGeeSignature');
  try
  Result := False;
  g_UseSdk := False;

  { ---------- 1) 优先探测 SDK 后端 ---------- }
  try
    if Assigned(GameAPI.MySelf) and Assigned(ActorAPI.m_nCurrX)
       and Assigned(ActorAPI.m_Abil) then
    begin
      me := GameAPI.MySelf();
      if me <> nil then
      begin
        { 尝试读一下X坐标/Y坐标/HP, 没崩→SDK后端可用 }
        if (ActorAPI.m_nCurrX(me) <> nil) and
           (ActorAPI.m_Abil(me)  <> nil) then
        begin
          g_UseSdk := True;
          DebugLog('[Probe] SDK后端可用 �?启用官方API读数�?偏移无效)');
          Exit(True);
        end;
      end
      else
      begin
        { 我还没进角色但引擎API非空 �?视为SDK可用, 等进角色了再�?}
        g_UseSdk := True;
        DebugLog('[Probe] SDK后端可用(还未选角�?, 启动后可正常读取');
        Exit(True);
      end;
    end;
  except
    on E: Exception do
      WriteLog('[Probe] SDK探测异常, 回退偏移: ' + E.Message);
  end;

  { ---------- 2) SDK不可 �?回退偏移后端 ---------- }
  WriteLog('[Probe] SDK不可, 回退MemoryLayout.ini偏移读模式');
  if not g_layoutFileLoaded then
  begin
    g_layout := LoadMemLayout;
    g_layoutFileLoaded := True;
    if g_layout.Valid then Exit(True);
  end;

  FillChar(g_layout, SizeOf(g_layout), 0);
  aob := 0;
  try
    aob := FindAOB(@SIGN_PLAYER[0], 'xx??xx??xx??xx??xx??xx', 16, $401000, $20000000);
  except end;
  if aob = 0 then
  begin
    g_layout.Valid        := True;
    g_layout.PlayerBase   := 0;
    g_layout.MonsterList  := 0;
    g_layout.DropList     := 0;
    g_layout.PlayerList   := 0;
    g_layout.OffX := $34;  g_layout.OffY := $38;
    g_layout.OffHP := $40; g_layout.OffMaxHP := $44;
    g_layout.OffMP := $48; g_layout.OffMaxMP := $4C;
    g_layout.OffDeadFlag := $50; g_layout.OffTargetId := $54;
    g_layout.OffBagCount := $100; g_layout.OffBagMax := $104;
    g_layout.OffHpPot := $140; g_layout.OffMpPot := $144;
    g_layout.OffInv := $148; g_layout.OffBeAtk := $14C;
    g_layout.OffMyId := $150;
    SaveMemLayout(g_layout);
    WriteLog('[Probe] 写入默认偏移模板, 请用CE覆盖 MemoryLayout.ini');
    Exit(True);  { 占位: 让用户填完偏移下次就能跑 }
  end;

  { aob找到时的解析(预留) }
  pb := SafePDWORD(aob + 2);
  if pb <> nil then g_layout.PlayerBase := pb^;
  g_layout.Valid := (g_layout.PlayerBase <> 0);
  SaveMemLayout(g_layout);
  Result := g_layout.Valid;
  finally
    VMProtectEnd;
  end;
end;

{ ==============================================================================
  对外 统一 路由函数 (SDK or 偏移)
  ============================================================================== }
function SafeReadPlayer(out me: TPlayerState): Boolean; stdcall;
begin
{ Startup probe: if CInit-time probe incomplete (engine not ready, API table empty), retry probe }
  if EngineBusy then Exit(False);  { map-switch freeze window }
  if InterlockedExchange(g_Probed, 1) = 0 then
    ProbeGeeSignature;
  if g_UseSdk then Result := SdkReadPlayer(me)
              else Result := OffReadPlayer(me);
end;

function ListNearbyMonsters(const me: TPlayerState; radiusPixels: Integer): TArray<TMonsterState>; stdcall;
begin
  if EngineBusy then begin SetLength(Result, 0); Exit; end;  { map-switch freeze }
  if g_UseSdk then Result := SdkListMonsters(me, radiusPixels)
              else Result := OffListMonsters(me, radiusPixels);
end;

function ListNearbyDrops(const me: TPlayerState; radiusPixels: Integer): TArray<TDroppedItem>; stdcall;
begin
  if EngineBusy then begin SetLength(Result, 0); Exit; end;  { map-switch freeze }
  if g_UseSdk then Result := SdkListDrops(me, radiusPixels)
              else Result := OffListDrops(me, radiusPixels);
end;

function ListNearbyPlayers(const me: TPlayerState; radiusPixels: Integer): TArray<TPlayerStateExt>; stdcall;
begin
  if EngineBusy then begin SetLength(Result, 0); Exit; end;  { map-switch freeze }
  if g_UseSdk then Result := SdkListPlayers(me, radiusPixels)
              else Result := OffListPlayers(me, radiusPixels);
end;

function GetMonsterById(id: DWORD; out mob: TMonsterState): Boolean;
var
  list: TArray<TMonsterState>; i: Integer; me: TPlayerState;
begin
  Result := False;
  FillChar(mob, SizeOf(mob), 0);
  FillChar(me, SizeOf(me), 0);
  list := ListNearbyMonsters(me, 0);
  for i := 0 to High(list) do
    if list[i].Id = id then begin mob := list[i]; Exit(True); end;
end;

function GetDropById(id: DWORD; out di: TDroppedItem): Boolean;
var
  list: TArray<TDroppedItem>; i: Integer; me: TPlayerState;
begin
  Result := False;
  FillChar(di, SizeOf(di), 0);
  FillChar(me, SizeOf(me), 0);
  list := ListNearbyDrops(me, 0);
  for i := 0 to High(list) do
    if list[i].Id = id then begin di := list[i]; Exit(True); end;
end;

function GetPlayerById(id: DWORD; out pl: TPlayerStateExt): Boolean;
var
  list: TArray<TPlayerStateExt>; i: Integer; me: TPlayerState;
begin
  Result := False;
  FillChar(pl, SizeOf(pl), 0);
  FillChar(me, SizeOf(me), 0);
  list := ListNearbyPlayers(me, 0);
  for i := 0 to High(list) do
    if list[i].Id = id then begin pl := list[i]; Exit(True); end;
end;

function ReadBagUsedSlots: Integer; stdcall;
begin
  if g_UseSdk then Result := SdkBagUsed
              else Result := OffBagUsed;
end;

function ReadBagTotalSlots: Integer; stdcall;
begin
  if g_UseSdk then Result := SdkBagTotal
              else Result := OffBagTotal;
end;

function HasRandomScroll: Boolean; stdcall;
var
  n: Integer;
begin
  if g_UseSdk then
    n := SdkCountByName(RandomItemName)
  else
  begin
    { 偏移版兜�? 扫描背包格子计数(通用保守实现) }
    n := 0;
  end;
  Result := n > 0;
end;

function HasRecallScroll: Boolean; stdcall;
var
  n: Integer;
begin
  if g_UseSdk then
    n := SdkCountByName(RecallItemName)
  else
    n := 0;
  Result := n > 0;
end;

function CountBagItemByName(const ItemName: string): Integer; stdcall;
begin
  if g_UseSdk then Result := SdkCountByName(ItemName)
              else Result := 0;  { 偏移后端无背包结构 }
end;

end.
