unit uConfig;
{ ==============================================================================
  配置持久化 (MemoryLayout.ini / BotConfig.ini)
  放在 DLL 同目录下, 黑月加载器 Plug\xxx.dll 旁边就是 Plug\BotConfig.ini
  ============================================================================== }
interface
uses
  Windows, Types, SysUtils, Classes, IniFiles;

function HexToIntDef(const s: string; Def: DWORD): DWORD; inline;

type
  TQualityFlags = set of 0..7; // 0白..7特殊

  TCallFnAddresses = record
    AddrMoveTo      : DWORD;
    AddrAttackTarget: DWORD;
    AddrCastSkill   : DWORD;
    AddrDrinkQuick  : DWORD;
    AddrPickDrop    : DWORD;
    AddrUseItemById : DWORD;
    AddrClickNpc    : DWORD;
  end;

  TMemoryLayout = record
    Valid      : Boolean;
    PlayerBase : DWORD;
    MonsterList: DWORD;
    DropList   : DWORD;
    PlayerList : DWORD;
    OffMyId,
    OffX, OffY,
    OffHP, OffMaxHP,
    OffMP, OffMaxMP,
    OffDeadFlag,
    OffTargetId,
    OffBagCount, OffBagMax,
    OffHpPot, OffMpPot,
    OffInv, OffBeAtk: Integer;
  end;

var
  { --- 总开关 --- }
  ForceAnyTitle    : Boolean;    // False=只认志远标题
  ShowHud          : Boolean;    // 画HUD
  GlobalToggle     : Boolean;    // Ctrl+Alt+Z 切开关
  HpMpOrder        : Integer;    // v2.3.3: 0=自动 1=HP,MP,MaxHP,MaxMP 2=MP,HP,MaxMP,MaxHP

  { --- 自动打怪 --- }
  AttackRange      : Integer;    // 选怪搜索半径(像素)
  MeleeDist        : Integer;    // 普攻距离(像素/2tile=~48)
  IgnoreOtherTarget: Boolean;    // 不抢别人在打的怪
  SkillLoop        : array[0..7] of Integer; // 技能循环(以快捷栏位存储)
  SkillLoopCount   : Integer;

  { --- 自动拾取 --- }
  AutoPickup        : Boolean;
  PickupRadius      : Integer;
  PickupQualities   : TQualityFlags;
  PickupBlacklist   : TStringList;
  { v1.4.38: 巡航记录黑名单 — BotConfig.ini [Cruise] RecordBlacklist=图1,图2 (明文可编辑) }
  { 黑名单内的地图禁止[记]录(防误把安全区/主城记成挂机图) }
  CruiseRecordBlacklist: TStringList;

  { --- 补给 --- }
  HpThreshold     : Double;    // 0.0 ~ 1.0  例: 0.35 = 35%以下喝药
  MpThreshold     : Double;
  HpSlot          : Integer;   // 1..6
  MpSlot          : Integer;
  ReturnNoPotion  : Boolean;   // 药空回城
  ReturnBagFull   : Boolean;   // 背包满回城
  BagFullPercent  : Integer;   // 95 = 用了95%

  { --- 挂机范围 --- }
  RadiusPixels    : Integer;   // 默认 500

  { --- 死亡 --- }
  DeathRandomFirst: Boolean;   // 先随机飞防连杀
  ResAutoBack     : Boolean;   // 复活后自动回点

  { --- PK 自卫 --- }
  PkEnabled       : Boolean;
  PkPolicy        : Integer;   // 0关 1飞 2回城 3反杀
  PkScanRange     : Integer;
  PkSkillLoop     : array[0..7] of Integer;

  { --- 快捷键 --- }
  EmergencyHotkey : Boolean;   // F11紧急回城
  RecallHotSlot   : Integer;   // 回城卷快捷栏位
  RandomHotSlot   : Integer;   // 随机卷快捷栏位
  IdItemRecall    : Integer;   // 回城卷 StdItems ID
  IdItemRandom    : Integer;   // 随机卷 StdItems ID
  RecallItemName   : string;    // v1.4.43: 回城卷物品名(按名识别背包, 数字ID比对MakeIndex无效)
  RandomItemName   : string;    // v1.4.43: 随机卷物品名

  { --- Cruise v4.0 (GBK converted) --- }
  CruiseMaps               : array[0..7] of string;
  CruiseNoMonsterSec      : Integer;
  CruiseIdleNoAtkFly      : Boolean;   { v2.1.1: 开启后空闲飞按"我没在攻击"(me.TargetId)判定, 优先于无怪判断(怪在墙那头也生效); 计时固定 CRUISE_NOATK_SEC=10秒 }
  CruisePerMapSec         : Integer;
  CruiseContinueAfterDeath: Boolean;
  CruiseLowHpRecall       : Boolean;
  CruisePlayerAvoid       : Boolean;
  CruiseAutoTaunt         : Boolean;
  CruiseTauntSkillId     : Integer;
  CruiseSwitchCmd         : string;
  CruisePlayerAvoidRange   : Integer;
  CruisePlayerAvoidCooldown: Integer;
  CruiseLowHpPct           : Integer;
  CruiseRespawnMinHpPct    : Integer;
  CruiseRespawnMinMpPct    : Integer;
  PkCounterAttack          : Boolean;

function PickupBlacklistIndexOf(const name: string): Integer;
procedure LoadFromIni;
procedure SaveToIni;

{ MemoryLayout.ini 读写 }
function  LoadMemLayout: TMemoryLayout;
procedure SaveMemLayout(const L: TMemoryLayout);

{ CallFnAddresses.ini 功能地址 }
function  LoadFnAddresses: TCallFnAddresses;

implementation

uses
  uUtils, uVmpMark;

function HexToIntDef(const s: string; Def: DWORD): DWORD;
var
  i: Integer; ok: Boolean; ss: string;
begin
  Result := Def;
  ss := Trim(s);
  if ss = '' then Exit;
  if Copy(ss, 1, 2) <> '$' then ss := '$' + ss;
  ok := True;
  try
    val(ss, Result, i);
    if i <> 0 then Result := Def;
  except ok := False; end;
  if not ok then Result := Def;
end;


var
  g_ini: string;
  g_ml : string;
  g_fn : string;

function DllDir: string;
var
  buf: array[0..MAX_PATH-1] of Char;
begin
  GetModuleFileName(HInstance, buf, MAX_PATH);
  Result := ExtractFileDir(string(buf));
end;

function PickupBlacklistIndexOf(const name: string): Integer;
begin
  Result := -1;
  if PickupBlacklist = nil then Exit;
  Result := PickupBlacklist.IndexOf(name);
end;

procedure LoadFromIni;
var
  ini: TIniFile;
  q, i: Integer; s: string;
begin
  g_ini := DllDir + '\BotConfig.ini';
  ini := TIniFile.Create(g_ini);
  try
    ForceAnyTitle     := ini.ReadBool('General', 'ForceAnyTitle', False);
    ShowHud           := ini.ReadBool('General', 'ShowHud', True);
    GlobalToggle      := ini.ReadBool('General', 'GlobalToggle', True);
    HpMpOrder         := ini.ReadInteger('General', 'HpMpOrder', 0);
    uUtils.DebugLogEnabled := ini.ReadBool('General', 'DebugLog', False);
    EmergencyHotkey   := ini.ReadBool('General', 'EmergencyHotkey', True);

    AttackRange       := ini.ReadInteger('Attack', 'SearchRange', 400);
    MeleeDist         := ini.ReadInteger('Attack', 'MeleePixelDist', 60);
    IgnoreOtherTarget := ini.ReadBool('Attack', 'IgnoreOtherTarget', True);
    SkillLoopCount    := ini.ReadInteger('Attack', 'SkillCount', 0);
    for i := 0 to 7 do SkillLoop[i] := ini.ReadInteger('Attack', 'Skill' + IntToStr(i), 0);

    AutoPickup        := ini.ReadBool('Pickup', 'Enable', True);
    PickupRadius      := ini.ReadInteger('Pickup', 'Radius', 150);
    q := ini.ReadInteger('Pickup', 'QualitiesMask', 1 or 2 or 4); // 白+蓝+紫
    PickupQualities := [];
    for i := 0 to 7 do if (q and (1 shl i)) <> 0 then Include(PickupQualities, i);
    if PickupBlacklist = nil then PickupBlacklist := TStringList.Create;
    PickupBlacklist.CommaText := ini.ReadString('Pickup', 'Blacklist', '金币,太阳水');
    if CruiseRecordBlacklist = nil then CruiseRecordBlacklist := TStringList.Create;
    CruiseRecordBlacklist.CommaText := ini.ReadString('Cruise', 'RecordBlacklist', '');

    HpThreshold       := ini.ReadFloat('Supply', 'HpRatio', 0.35);
    MpThreshold       := ini.ReadFloat('Supply', 'MpRatio', 0.30);
    HpSlot            := ini.ReadInteger('Supply', 'HpQuickSlot', 1);
    MpSlot            := ini.ReadInteger('Supply', 'MpQuickSlot', 2);
    ReturnNoPotion    := ini.ReadBool('Supply', 'ReturnWhenNoPotion', True);
    ReturnBagFull     := ini.ReadBool('Supply', 'ReturnWhenBagFull', True);
    BagFullPercent    := ini.ReadInteger('Supply', 'BagFullPct', 95);

    RadiusPixels      := ini.ReadInteger('Range', 'Radius', 600);

    DeathRandomFirst  := ini.ReadBool('Death', 'RandomFirst', True);
    ResAutoBack       := ini.ReadBool('Death', 'AutoBack', True);

    PkEnabled         := ini.ReadBool('Pk', 'Enable', False);
    PkPolicy          := ini.ReadInteger('Pk', 'Policy', 0);
    PkScanRange       := ini.ReadInteger('Pk', 'ScanRange', 250);
    for i := 0 to 7 do PkSkillLoop[i] := ini.ReadInteger('Pk', 'Skill' + IntToStr(i), 0);

    RecallHotSlot     := ini.ReadInteger('Hot', 'RecallSlot', 0);
    RandomHotSlot     := ini.ReadInteger('Hot', 'RandomSlot', 0);
    IdItemRecall      := ini.ReadInteger('Hot', 'RecallItemId', 1001);
    IdItemRandom      := ini.ReadInteger('Hot', 'RandomItemId', 1002);
    RecallItemName     := ini.ReadString('Hot', 'RecallItemName', '回城卷');
    RandomItemName     := ini.ReadString('Hot', 'RandomItemName', '随机传送卷');

    { --- Cruise --- }
    for i := 0 to 7 do CruiseMaps[i] := ini.ReadString('Cruise', 'Map' + IntToStr(i + 1), '');
    CruiseNoMonsterSec       := ini.ReadInteger('Cruise', 'NoMonsterSec', 15);
    CruiseIdleNoAtkFly       := ini.ReadBool('Cruise', 'IdleNoAtkFly', True);
    CruisePerMapSec          := ini.ReadInteger('Cruise', 'PerMapSec', 600);
    CruiseContinueAfterDeath := ini.ReadBool('Cruise', 'ContinueAfterDeath', True);
    CruiseLowHpRecall        := ini.ReadBool('Cruise', 'LowHpRecall', True);
    CruisePlayerAvoid        := ini.ReadBool('Cruise', 'PlayerAvoid', False);
    CruiseAutoTaunt          := ini.ReadBool('Cruise', 'AutoTaunt', False);
    CruiseTauntSkillId      := ini.ReadInteger('Cruise', 'TauntSkillId', 0);
    CruiseSwitchCmd          := ini.ReadString('Cruise', 'SwitchCmd', '@ZYCRUISE {MAP}');
    CruisePlayerAvoidRange   := ini.ReadInteger('Cruise', 'PlayerAvoidRange', 200);
    if CruisePlayerAvoidRange < 50 then CruisePlayerAvoidRange := 200;
    if CruisePlayerAvoidRange > 3000 then CruisePlayerAvoidRange := 3000;
    CruisePlayerAvoidCooldown:= ini.ReadInteger('Cruise', 'PlayerAvoidCooldown', 30000);
    if CruisePlayerAvoidCooldown < 1000 then CruisePlayerAvoidCooldown := 30000;
    CruiseLowHpPct           := ini.ReadInteger('Cruise', 'LowHpPct', 20);
    if CruiseLowHpPct < 1 then CruiseLowHpPct := 1;
    if CruiseLowHpPct > 80 then CruiseLowHpPct := 80;
    CruiseRespawnMinHpPct    := ini.ReadInteger('Cruise', 'RespawnMinHpPct', 80);
    if CruiseRespawnMinHpPct < 1 then CruiseRespawnMinHpPct := 1;
    if CruiseRespawnMinHpPct > 100 then CruiseRespawnMinHpPct := 100;
    CruiseRespawnMinMpPct    := ini.ReadInteger('Cruise', 'RespawnMinMpPct', 30);
    if CruiseRespawnMinMpPct < 0 then CruiseRespawnMinMpPct := 0;
    if CruiseRespawnMinMpPct > 100 then CruiseRespawnMinMpPct := 100;
    PkCounterAttack          := ini.ReadBool('Pk', 'CounterAttack', False);
  finally
    ini.Free;
  end;
end;

procedure SaveToIni;
var
  ini: TIniFile;
  q, i: Integer;
begin
  g_ini := DllDir + '\BotConfig.ini';
  ini := TIniFile.Create(g_ini);
  try
    ini.WriteBool('General', 'ForceAnyTitle', ForceAnyTitle);
    ini.WriteBool('General', 'ShowHud', ShowHud);
    ini.WriteBool('General', 'GlobalToggle', GlobalToggle);
    ini.WriteInteger('General', 'HpMpOrder', HpMpOrder);
    ini.WriteBool('General', 'DebugLog', uUtils.DebugLogEnabled);
    ini.WriteBool('General', 'EmergencyHotkey', EmergencyHotkey);

    ini.WriteInteger('Attack', 'SearchRange', AttackRange);
    ini.WriteInteger('Attack', 'MeleePixelDist', MeleeDist);
    ini.WriteBool('Attack', 'IgnoreOtherTarget', IgnoreOtherTarget);
    ini.WriteInteger('Attack', 'SkillCount', SkillLoopCount);
    for i := 0 to 7 do ini.WriteInteger('Attack', 'Skill' + IntToStr(i), SkillLoop[i]);

    ini.WriteBool('Pickup', 'Enable', AutoPickup);
    ini.WriteInteger('Pickup', 'Radius', PickupRadius);
    q := 0;
    for i := 0 to 7 do if i in PickupQualities then Inc(q, 1 shl i);
    ini.WriteInteger('Pickup', 'QualitiesMask', q);
    if PickupBlacklist <> nil then
      ini.WriteString('Pickup', 'Blacklist', PickupBlacklist.CommaText);
    if CruiseRecordBlacklist <> nil then
      ini.WriteString('Cruise', 'RecordBlacklist', CruiseRecordBlacklist.CommaText);

    ini.WriteFloat('Supply', 'HpRatio', HpThreshold);
    ini.WriteFloat('Supply', 'MpRatio', MpThreshold);
    ini.WriteInteger('Supply', 'HpQuickSlot', HpSlot);
    ini.WriteInteger('Supply', 'MpQuickSlot', MpSlot);
    ini.WriteBool('Supply', 'ReturnWhenNoPotion', ReturnNoPotion);
    ini.WriteBool('Supply', 'ReturnWhenBagFull', ReturnBagFull);
    ini.WriteInteger('Supply', 'BagFullPct', BagFullPercent);

    ini.WriteInteger('Range', 'Radius', RadiusPixels);

    ini.WriteBool('Death', 'RandomFirst', DeathRandomFirst);
    ini.WriteBool('Death', 'AutoBack', ResAutoBack);

    ini.WriteBool('Pk', 'Enable', PkEnabled);
    ini.WriteInteger('Pk', 'Policy', PkPolicy);
    ini.WriteInteger('Pk', 'ScanRange', PkScanRange);
    for i := 0 to 7 do ini.WriteInteger('Pk', 'Skill' + IntToStr(i), PkSkillLoop[i]);

    ini.WriteInteger('Hot', 'RecallSlot', RecallHotSlot);
    ini.WriteInteger('Hot', 'RandomSlot', RandomHotSlot);
    ini.WriteInteger('Hot', 'RecallItemId', IdItemRecall);
    ini.WriteInteger('Hot', 'RandomItemId', IdItemRandom);
    ini.WriteString('Hot', 'RecallItemName', RecallItemName);
    ini.WriteString('Hot', 'RandomItemName', RandomItemName);

    { --- Cruise --- }
    for i := 0 to 7 do ini.WriteString('Cruise', 'Map' + IntToStr(i + 1), CruiseMaps[i]);
    ini.WriteInteger('Cruise', 'NoMonsterSec', CruiseNoMonsterSec);
    ini.WriteBool('Cruise', 'IdleNoAtkFly', CruiseIdleNoAtkFly);
    ini.WriteInteger('Cruise', 'PerMapSec', CruisePerMapSec);
    ini.WriteBool('Cruise', 'ContinueAfterDeath', CruiseContinueAfterDeath);
    ini.WriteBool('Cruise', 'LowHpRecall', CruiseLowHpRecall);
    ini.WriteBool('Cruise', 'PlayerAvoid', CruisePlayerAvoid);
    ini.WriteBool('Cruise', 'AutoTaunt', CruiseAutoTaunt);
    ini.WriteInteger('Cruise', 'TauntSkillId', CruiseTauntSkillId);
    ini.WriteString('Cruise', 'SwitchCmd', CruiseSwitchCmd);
    ini.WriteInteger('Cruise', 'PlayerAvoidRange', CruisePlayerAvoidRange);
    ini.WriteInteger('Cruise', 'PlayerAvoidCooldown', CruisePlayerAvoidCooldown);
    ini.WriteInteger('Cruise', 'LowHpPct', CruiseLowHpPct);
    ini.WriteInteger('Cruise', 'RespawnMinHpPct', CruiseRespawnMinHpPct);
    ini.WriteInteger('Cruise', 'RespawnMinMpPct', CruiseRespawnMinMpPct);
    ini.WriteBool('Pk', 'CounterAttack', PkCounterAttack);
  finally
    ini.Free;
  end;
end;

{ ============ MemoryLayout ============ }
function LoadMemLayout: TMemoryLayout;
var
  ini: TIniFile;
begin
  VMProtectBeginVirtualization('proj5bot.uConfig.LoadMemLayout');
  try
  FillChar(Result, SizeOf(Result), 0);
  g_ml := DllDir + '\MemoryLayout.ini';
  if not FileExists(g_ml) then Exit;
  ini := TIniFile.Create(g_ml);
  try
    Result.Valid       := ini.ReadBool('Valid', 'Ok', False);
    Result.PlayerBase  := HexToIntDef(ini.ReadString('Bases', 'Player',  ''), 0);
    Result.MonsterList := HexToIntDef(ini.ReadString('Bases', 'Monster', ''), 0);
    Result.DropList    := HexToIntDef(ini.ReadString('Bases', 'Drop',    ''), 0);
    Result.PlayerList  := HexToIntDef(ini.ReadString('Bases', 'Players', ''), 0);
    Result.OffMyId     := ini.ReadInteger('Offsets', 'MyId',      $150);
    Result.OffX        := ini.ReadInteger('Offsets', 'X',         $34);
    Result.OffY        := ini.ReadInteger('Offsets', 'Y',         $38);
    Result.OffHP       := ini.ReadInteger('Offsets', 'HP',        $40);
    Result.OffMaxHP    := ini.ReadInteger('Offsets', 'MaxHP',     $44);
    Result.OffMP       := ini.ReadInteger('Offsets', 'MP',        $48);
    Result.OffMaxMP    := ini.ReadInteger('Offsets', 'MaxMP',     $4C);
    Result.OffDeadFlag := ini.ReadInteger('Offsets', 'DeadFlag',  $50);
    Result.OffTargetId := ini.ReadInteger('Offsets', 'TargetId',  $54);
    Result.OffBagCount := ini.ReadInteger('Offsets', 'BagCount',  $100);
    Result.OffBagMax   := ini.ReadInteger('Offsets', 'BagMax',    $104);
    Result.OffHpPot    := ini.ReadInteger('Offsets', 'HpCount',   $140);
    Result.OffMpPot    := ini.ReadInteger('Offsets', 'MpCount',   $144);
    Result.OffInv      := ini.ReadInteger('Offsets', 'InvTs',     $148);
    Result.OffBeAtk    := ini.ReadInteger('Offsets', 'BeAtkTs',   $14C);
  finally
    ini.Free;
  end;
  finally
    VMProtectEnd;
  end;
end;

procedure SaveMemLayout(const L: TMemoryLayout);
var
  ini: TIniFile;
begin
  VMProtectBeginMutation('proj5bot.uConfig.SaveMemLayout');
  try
  g_ml := DllDir + '\MemoryLayout.ini';
  ini := TIniFile.Create(g_ml);
  try
    ini.WriteBool('Valid', 'Ok', L.Valid);
    ini.WriteString('Bases', 'Player',  Format('%.8x', [L.PlayerBase]));
    ini.WriteString('Bases', 'Monster', Format('%.8x', [L.MonsterList]));
    ini.WriteString('Bases', 'Drop',    Format('%.8x', [L.DropList]));
    ini.WriteString('Bases', 'Players', Format('%.8x', [L.PlayerList]));
    ini.WriteInteger('Offsets', 'MyId',     L.OffMyId);
    ini.WriteInteger('Offsets', 'X',        L.OffX);
    ini.WriteInteger('Offsets', 'Y',        L.OffY);
    ini.WriteInteger('Offsets', 'HP',       L.OffHP);
    ini.WriteInteger('Offsets', 'MaxHP',    L.OffMaxHP);
    ini.WriteInteger('Offsets', 'MP',       L.OffMP);
    ini.WriteInteger('Offsets', 'MaxMP',    L.OffMaxMP);
    ini.WriteInteger('Offsets', 'DeadFlag', L.OffDeadFlag);
    ini.WriteInteger('Offsets', 'TargetId', L.OffTargetId);
    ini.WriteInteger('Offsets', 'BagCount', L.OffBagCount);
    ini.WriteInteger('Offsets', 'BagMax',   L.OffBagMax);
    ini.WriteInteger('Offsets', 'HpCount',  L.OffHpPot);
    ini.WriteInteger('Offsets', 'MpCount',  L.OffMpPot);
    ini.WriteInteger('Offsets', 'InvTs',    L.OffInv);
    ini.WriteInteger('Offsets', 'BeAtkTs',  L.OffBeAtk);
  finally
    ini.Free;
  end;
  finally
    VMProtectEnd;
  end;
end;

{ ============ CallFnAddresses ============ }
function LoadFnAddresses: TCallFnAddresses;
var
  ini: TIniFile;
begin
  VMProtectBeginVirtualization('proj5bot.uConfig.LoadFnAddresses');
  try
  FillChar(Result, SizeOf(Result), 0);
  g_fn := DllDir + '\CallFnAddresses.ini';
  if not FileExists(g_fn) then Exit;
  ini := TIniFile.Create(g_fn);
  try
    Result.AddrMoveTo       := HexToIntDef(ini.ReadString('Fn', 'MoveTo',       ''), 0);
    Result.AddrAttackTarget := HexToIntDef(ini.ReadString('Fn', 'AttackTarget', ''), 0);
    Result.AddrCastSkill    := HexToIntDef(ini.ReadString('Fn', 'CastSkill',    ''), 0);
    Result.AddrDrinkQuick   := HexToIntDef(ini.ReadString('Fn', 'DrinkQuick',   ''), 0);
    Result.AddrPickDrop     := HexToIntDef(ini.ReadString('Fn', 'PickDrop',     ''), 0);
    Result.AddrUseItemById  := HexToIntDef(ini.ReadString('Fn', 'UseItemById',  ''), 0);
    Result.AddrClickNpc     := HexToIntDef(ini.ReadString('Fn', 'ClickNpc',     ''), 0);
  finally
    ini.Free;
  end;
  finally
    VMProtectEnd;
  end;
end;

initialization
  PickupBlacklist := TStringList.Create;
  PickupBlacklist.CaseSensitive := False;
  CruiseRecordBlacklist := TStringList.Create;
  CruiseRecordBlacklist.CaseSensitive := False;
  // 先填默认, 等 LoadFromIni 覆盖
  AttackRange      := 400;
  MeleeDist        := 60;
  IgnoreOtherTarget:= True;
  AutoPickup       := True;
  PickupRadius     := 150;
  PickupQualities  := [0,1,2];  // 默认只捡白/蓝/紫
  HpThreshold      := 0.35;
  MpThreshold      := 0.30;
  HpSlot           := 1;
  MpSlot           := 2;
  ReturnNoPotion   := True;
  ReturnBagFull    := True;
  BagFullPercent   := 95;
  RadiusPixels     := 600;
  DeathRandomFirst := True;
  ResAutoBack      := True;
  PkEnabled        := False;
  PkPolicy         := 0;   // v3: 默认关(原1=遇玩家飞随机); 由面板/ini显式开启才飞
  PkScanRange      := 250;
  PkCounterAttack  := False;
  CruisePlayerAvoidRange  := 200;
  CruisePlayerAvoidCooldown:= 30000;
  CruiseLowHpPct           := 20;
  CruiseRespawnMinHpPct    := 80;
  CruiseRespawnMinMpPct    := 30;
  EmergencyHotkey  := True;
  ShowHud          := True;
  GlobalToggle     := True;
  IdItemRecall     := 1001;
  IdItemRandom     := 1002;
  RecallItemName   := '回城卷';
  RandomItemName   := '随机传送卷';
finalization
  PickupBlacklist.Free;
  CruiseRecordBlacklist.Free;
end.
