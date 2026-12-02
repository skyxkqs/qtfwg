unit uCruiseCmd;
// =============================================================================
//  智能挂机巡航 - 服务端命令处理单元 (uCruiseCmd)
//
//  处理客户端 ZhiYuanBot.dll 聊天命令 @ZYCRUISE 地图名:
//    1. 巡航门禁(CruiseGatePass): 物品/货币 两条件(v2.0.25 变量条件已移除)
//       - Logic=0: 全部启用条件须满足(AND)
//       - Logic=1: 任一启用条件满足即放行(OR)
//       - 条件留空/0 = 该项不参与判定
//       - 无任何启用条件 = 直接放行
//    2. 节流(同一玩家2秒内重复命令忽略)
//    3. FindMap 地图校验(防非法地图名落0地图)
//    4. MapRandomMove 随机坐标传送 + SysMsg 提示
//
//  配置: qsqtfg.ini [Cruise] 节(明文):
//    Enabled=1  ItemName=  ItemCount=0
//    CurrencyKind=0  CurrencyMin=0  Logic=0
//    CurrencyKind: 0不检 1金币 2元宝 3灵符 4游戏点 5金刚石 6荣誉 7充值点 8新游戏点
//  权限: 所有玩家可用; 未授权(g_IsAuthOK=False)时命令不响应
// =============================================================================

interface

uses
  Windows, SysUtils, Classes, Generics.Collections, System.IniFiles,
  PluginTypeDef, PluginInterface, PluginDelphiUtils,
  uUtils, uAuthCore, uAntiCheatSpeed, uVmpMark;

var
  g_CruiseEnabled : Boolean = True;
  g_CruiseItemName: string  = '';
  g_CruiseItemCount: Integer = 0;
  { v2.0.25: g_CruiseVarIndex/VarMin 已移除(变量条件取消) }
  g_CruiseCurKind : Integer = 0;    // 0=不检测 1=金币 2=元宝 3=灵符
  g_CruiseCurMin  : Int64   = 0;
  g_CruiseLogic   : Integer = 0;    // 0=全部满足 1=任一满足

function  CruiseGetEnabled: Boolean;
function  CruiseGetLogic: Integer;
procedure LoadCruiseConfig;
procedure SaveCruiseConfig(const AEnabled: Boolean;
  const AItemName: string; AItemCount: Integer;
  ACurrencyKind: Integer; ACurrencyMin: Int64;
  ALogic: Integer;
  const ARecordBlacklist: string = '');   { v2.0.26: 记录黑名单(逗号分隔, 空串=不改) }
function  CruiseGatePass(PlayObject: _TPlayObject): Boolean;
{ v2.1.2: 广播封挂检测开关到在线客户端(管理端保存配置时调用) }
procedure BroadcastAcStatus;
function  RecordBlacklistText: string;   { v2.0.26: 记录黑名单逗号串(界面回显) }
function  BlockedMapsText: string;       { v2.0.42: 挂机地图黑名单逗号串(界面回显) }

procedure HandleHomeCmd(PlayObject: _TPlayObject);
procedure HandleFlyCmd(PlayObject: _TPlayObject);
procedure HandleReviveCmd(PlayObject: _TPlayObject);
procedure HandleHealCmd(PlayObject: _TPlayObject; Full: Boolean);
procedure HandleRecChkCmd(PlayObject: _TPlayObject; const MapName: AnsiString);

{ v2.0.33: 攻击钩子链 — 封挂检测(uAntiCheatSpeed)原样直通 + 被打时刻记录(@ZYKILL反击用) }
procedure HookPkAttackChain(BaseObject: _TBaseObject; Target: _TBaseObject;
  MagicIdx: Integer; var nPower: Integer); stdcall;
procedure HookPkMagicChain(BaseObject: _TBaseObject; Target: _TBaseObject;
  MagicIdx: Integer; var nPower: Integer); stdcall;

function HookUserCommand(PlayObject: _TPlayObject; pCmd, pParam1, pParam2,
  pParam3, pParam4, pParam5, pParam6, pParam7: PAnsiChar): BOOL; stdcall;

implementation

const
  CRUISE_CMD   = 'ZYCRUISE';
  HOME_CMD     = 'ZYHOME';
  FLY_CMD      = 'ZYFLY';
  CMD_COOLDOWN = 2000;
  HEAL_CMD     = 'ZYHEAL';
  HEAL_KEY     = $7C2A5E1B;   // 恢复令牌密钥(与嘲讽不同盐, 客户端 _HealToken 同算法)
  REVIVE_CMD   = 'ZYREVIVE';               // 死亡复活(回城复活)
  REVIVE_KEY   = $9D4F73A8;   // 复活令牌密钥(客户端 _ReviveToken 同算法)
  HOME_KEY     = $4E8A6C1D;   // 回城令牌密钥(v2.0.19 客户端 _HomeToken 同算法)
  FLY_KEY      = $6B1F9E42;   // 随机飞令牌密钥(v2.0.19 客户端 _FlyToken 同算法)
  CRUISE_KEY   = $8C3D5A77;   // 换图令牌密钥(v2.0.19 客户端 _CruiseToken 同算法)
  RECCHK_CMD   = 'ZYRECCHK';               // 记录校验(v2.0.25): 客户端记录地图前查询M2黑名单
  RECCHK_KEY   = $A5E2C4F1;   // 记录校验令牌密钥(客户端 _RecChkToken 同算法)
  DEBUG_CMD    = 'ZYDEBUG';                // 调试开关(v2.0.20): GM切换令牌校验, 不依赖加密ini
  AUTOPLAY_CMD = 'ZYAUTOPLAY';            // 内挂自动挂机开关(开/关)
  AUTOPLAY_KEY = $3E7B5D2F;   // 自动挂机令牌密钥(客户端 _AutoPlayToken 同算法)
  STATUS_CMD   = 'ZYSTATUS';              // v2.0.32: 巡航开关状态查询(客户端面板显隐依据)
  STATUS_KEY   = $2F8E4B6A;   // 状态查询令牌密钥(客户端 _StatusToken 同算法)
  KILL_CMD     = 'ZYKILL';                // v2.0.33: 被打反击(GetLastHiter+SetTargetCret+AttackTarget)
  KILL_KEY     = $6D9C3E51;   // 反击令牌密钥(客户端 _KillToken 同算法)
  TAUNT_CMD    = 'ZYTAUNT';               // v2.0.41: 定时嘲讽(挂机号8格内怪每60s扣1血, DamageHealth拉仇恨)
  TAUNT_KEY    = $5A3C91F7;   // 嘲讽令牌密钥(客户端 _TauntToken 遗留同盐, 勿改)
  ACSTATUS_CMD = 'ZYAC';                   // v2.1.2: 封挂检测开关查询(客户端据此决定是否启封挂模块)
  ACSTATUS_KEY = $4A7D2E93;   // 封挂开关令牌密钥(客户端 _AcToken 同盐同日期)

var
  g_TokenDebug: Boolean = False;  { v2.0.18: True=允许手输命令调试(qsqtfg.ini [Cruise] TokenDebug=1) }
  g_LastCmdTick: TDictionary<AnsiString, DWORD> = nil;
  g_Lock       : TRTLCriticalSection;
  g_BlockedMaps: TDictionary<AnsiString, Boolean> = nil;   // 巡航禁止地图(大小写不敏感)
  g_RecordBlacklist: TDictionary<AnsiString, Boolean> = nil;  // v2.0.25 记录黑名单(禁止客户端记录)
  g_InCounter: Boolean = False;   { v2.0.37: counter re-entrancy guard }
  { v2.1.3: @ZYAC 回复去重(键=玩家对象指针, 值=已发送状态+时刻) —
    客户端关闭态每3秒轮询, 不去重会每3秒刷一条'[封挂] 检测已关闭'刷屏 }
  g_AcSent: TDictionary<NativeUInt, TPair<Boolean, DWORD>> = nil;

// -----------------------------------------------------------------------------
//  ValidReviveToken - 校验复活令牌 (仅客户端插件 @ZYREVIVE 可调用, 防手输)
// -----------------------------------------------------------------------------
function ValidReviveToken(pTok: PAnsiChar): Boolean;
var
  Tok: AnsiString;
  Day: Integer;
begin
  Result := False;
  VMProtectBeginVirtualization('proj1.ValidReviveToken');
  try
  if (pTok = nil) or (pTok^ = #0) then Exit;
  Tok := AnsiString(pTok);
  Day := Trunc(SysUtils.Date);
  Result := (Tok = AnsiString(IntToStr(Int64(Cardinal(Day) xor REVIVE_KEY))))
        or (Tok = AnsiString(IntToStr(Int64(Cardinal(Day - 1) xor REVIVE_KEY))))
        or (Tok = AnsiString(IntToStr(Int64(Cardinal(Day + 1) xor REVIVE_KEY))));
  finally
    VMProtectEnd;
  end;
end;

// -----------------------------------------------------------------------------
//  ValidTokenKey - 通用令牌校验 (v2.0.19: 盐+当日±1天, 7条命令共用)
// -----------------------------------------------------------------------------
function ValidTokenKey(pTok: PAnsiChar; AKey: DWORD): Boolean;
var
  Tok: AnsiString;
  Day: Integer;
begin
  Result := False;
  VMProtectBeginVirtualization('proj1.ValidTokenKey');
  try
  if (pTok = nil) or (pTok^ = #0) then Exit;
  Tok := AnsiString(pTok);
  Day := Trunc(SysUtils.Date);
  Result := (Tok = AnsiString(IntToStr(Int64(Cardinal(Day) xor AKey))))
        or (Tok = AnsiString(IntToStr(Int64(Cardinal(Day - 1) xor AKey))))
        or (Tok = AnsiString(IntToStr(Int64(Cardinal(Day + 1) xor AKey))));
  finally
    VMProtectEnd;
  end;
end;

function ValidHomeToken(pTok: PAnsiChar): Boolean;
begin
  Result := ValidTokenKey(pTok, HOME_KEY);
end;

function ValidFlyToken(pTok: PAnsiChar): Boolean;
begin
  Result := ValidTokenKey(pTok, FLY_KEY);
end;

function ValidCruiseToken(pTok: PAnsiChar): Boolean;
begin
  Result := ValidTokenKey(pTok, CRUISE_KEY);
end;

function ValidRecChkToken(pTok: PAnsiChar): Boolean;
begin
  Result := ValidTokenKey(pTok, RECCHK_KEY);
end;

//  ValidStatusToken - v2.0.32: 状态查询令牌(客户端 _StatusToken 同盐同日期)
function ValidStatusToken(pTok: PAnsiChar): Boolean;
begin
  Result := ValidTokenKey(pTok, STATUS_KEY);
end;


//  ValidAcStatusToken - v2.1.2: 封挂开关查询令牌(客户端 _AcToken 同盐同日期)
function ValidAcStatusToken(pTok: PAnsiChar): Boolean;
begin
  Result := ValidTokenKey(pTok, ACSTATUS_KEY);
end;

//  ValidKillToken - v2.0.33: 反击令牌(客户端 _KillToken 同盐同日期)
function ValidKillToken(pTok: PAnsiChar): Boolean;
begin
  Result := ValidTokenKey(pTok, KILL_KEY);
end;

//  ValidTauntToken - v2.0.41: 嘲讽令牌(客户端 _TauntToken 同盐同日期)
function ValidTauntToken(pTok: PAnsiChar): Boolean;
begin
  Result := ValidTokenKey(pTok, TAUNT_KEY);
end;

// -----------------------------------------------------------------------------
//  ValidHealToken - 校验恢复令牌 (仅客户端插件 @ZYHEAL 可调用, 防手输)
// -----------------------------------------------------------------------------
function ValidHealToken(pTok: PAnsiChar): Boolean;
var
  Tok: AnsiString;
  Day: Integer;
begin
  Result := False;
  VMProtectBeginVirtualization('proj1.ValidHealToken');
  try
  if (pTok = nil) or (pTok^ = #0) then Exit;
  Tok := AnsiString(pTok);
  Day := Trunc(SysUtils.Date);
  Result := (Tok = AnsiString(IntToStr(Int64(Cardinal(Day) xor HEAL_KEY))))
        or (Tok = AnsiString(IntToStr(Int64(Cardinal(Day - 1) xor HEAL_KEY))))
        or (Tok = AnsiString(IntToStr(Int64(Cardinal(Day + 1) xor HEAL_KEY))));
  finally
    VMProtectEnd;
  end;
end;

{ -----------------------------------------------------------------------------
  ValidAutoPlayToken - 校验自动挂机开关令牌 (仅客户端插件可调用, ±1天容差)
----------------------------------------------------------------------------- }
function ValidAutoPlayToken(pTok: PAnsiChar): Boolean;
var
  Tok: AnsiString;
  Day: Integer;
begin
  Result := False;
  VMProtectBeginVirtualization('proj1.ValidAutoPlayToken');
  try
  if (pTok = nil) or (pTok^ = #0) then Exit;
  Tok := AnsiString(pTok);
  Day := Trunc(SysUtils.Date);
  Result := (Tok = AnsiString(IntToStr(Int64(Cardinal(Day) xor AUTOPLAY_KEY))))
        or (Tok = AnsiString(IntToStr(Int64(Cardinal(Day - 1) xor AUTOPLAY_KEY))))
        or (Tok = AnsiString(IntToStr(Int64(Cardinal(Day + 1) xor AUTOPLAY_KEY))));
  finally
    VMProtectEnd;
  end;
end;

function CruiseGetEnabled: Boolean;
begin
  Result := g_CruiseEnabled;
end;

function CruiseGetLogic: Integer;
begin
  Result := g_CruiseLogic;
end;

function _IniPath: string;
begin
  Result := ExtractFilePath(GetModuleName(HInstance)) + 'qsqtfg.ini';
end;

{ v2.0.25: LoadCruiseConfigIniText — 解析ini文本(ACMC加密或明文)中的 [Cruise] 键值 }
function LoadCruiseConfigIniText: Boolean;
var
  fs: TFileStream;
  data, body: TBytes;
  text: string;
  sl: TStringList;
  i, eq: Integer;
  line, key, value, Sec: string;
  bArr: TStringList;
  bi: Integer;
  bn: string;
  IsEnc: Boolean;
begin
  Result := False;
  if not FileExists(_IniPath) then Exit;
  try
    fs := TFileStream.Create(_IniPath, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(data, fs.Size);
      if fs.Size > 0 then fs.ReadBuffer(data[0], fs.Size);
    finally
      fs.Free;
    end;
    IsEnc := (Length(data) >= 4) and (data[0] = $41) and (data[1] = $43)
      and (data[2] = $4D) and (data[3] = $43);
    if IsEnc then
    begin
      SetLength(body, Length(data) - 4);
      if Length(body) > 0 then Move(data[4], body[0], Length(body));
      text := DecryptBufToStr(body);
    end
    else
      text := TEncoding.UTF8.GetString(data);
  except
    Exit;   { 读取/解密失败: 保持默认值 }
  end;

  sl := TStringList.Create;
  bArr := TStringList.Create;
  try
    sl.Text := text;
    Sec := '';
    for i := 0 to sl.Count - 1 do
    begin
      line := Trim(sl[i]);
      if line = '' then Continue;
      if (line[1] = '[') and (line[Length(line)] = ']') then
      begin
        Sec := Copy(line, 2, Length(line) - 2);
        Continue;
      end;
      if not SameText(Sec, 'Cruise') then Continue;
      eq := Pos('=', line);
      if eq <= 1 then Continue;
      key := Trim(Copy(line, 1, eq - 1));
      { v2.0.39: 段落污染防御 — 授权反校验每次启动把 Gateway/Token/LastCheck/Enabled
        追加到文件尾, 落在[Cruise]段作用域内; 其 Enabled=0 覆盖巡航开关
        (勾选保存后重启丢失的根因). 遇白名单外的键=段落实质结束, 停止收集 }
      if not (SameText(key, 'Enabled') or SameText(key, 'ItemName') or
              SameText(key, 'ItemCount') or SameText(key, 'CurrencyKind') or
              SameText(key, 'CurrencyMin') or SameText(key, 'Logic') or
              SameText(key, 'TokenDebug') or SameText(key, 'BlockedMaps') or
              SameText(key, 'RecordBlacklist')) then
      begin
        Sec := '';
        Continue;
      end;
      value := Trim(Copy(line, eq + 1, MaxInt));
      if SameText(key, 'Enabled') then
        g_CruiseEnabled := SameText(value, '1') or SameText(value, 'True')
      else if SameText(key, 'ItemName') then
        g_CruiseItemName := value
      else if SameText(key, 'ItemCount') then
        g_CruiseItemCount := StrToIntDef(value, 0)
      else if SameText(key, 'CurrencyKind') then
        g_CruiseCurKind := StrToIntDef(value, 0)
      else if SameText(key, 'CurrencyMin') then
        g_CruiseCurMin := StrToInt64Def(value, 0)
      else if SameText(key, 'Logic') then
        g_CruiseLogic := StrToIntDef(value, 0)
      else if SameText(key, 'TokenDebug') then
        g_TokenDebug := SameText(value, '1') or SameText(value, 'True')
      else if SameText(key, 'BlockedMaps') then
      begin
        if g_BlockedMaps = nil then
          g_BlockedMaps := TDictionary<AnsiString, Boolean>.Create;
        g_BlockedMaps.Clear;
        value := StringReplace(value, '，', ',', [rfReplaceAll]);
        bArr.CommaText := value;
        for bi := 0 to bArr.Count - 1 do
        begin
          bn := Trim(bArr[bi]);
          if bn <> '' then g_BlockedMaps.AddOrSetValue(AnsiString(UpperCase(bn)), True);
        end;
      end
      else if SameText(key, 'RecordBlacklist') then
      begin
        if g_RecordBlacklist = nil then
          g_RecordBlacklist := TDictionary<AnsiString, Boolean>.Create;
        g_RecordBlacklist.Clear;
        value := StringReplace(value, '，', ',', [rfReplaceAll]);
        bArr.CommaText := value;
        for bi := 0 to bArr.Count - 1 do
        begin
          bn := Trim(bArr[bi]);
          if bn <> '' then g_RecordBlacklist.AddOrSetValue(AnsiString(UpperCase(bn)), True);
        end;
      end;
    end;
    Result := True;
  finally
    bArr.Free;
    sl.Free;
  end;
end;

{ v2.0.34: 取StringList第Index项(GBK转Unicode) }
function _CruiseListItem(List: _TStringList; Index: Integer): string;
var
  Buf: array[0..511] of AnsiChar;
  Len: DWORD;
begin
  Result := '';
  if (List = nil) or (not Assigned(g_AppFunc.StringList.GetItem)) then Exit;
  FillChar(Buf, SizeOf(Buf), 0);
  Len := SizeOf(Buf) - 1;
  try
    if g_AppFunc.StringList.GetItem(List, Index, Buf, Len) then
      Result := Trim(GbkDecodeStr(AnsiString(Buf)));
  except
  end;
end;

{ v2.0.34: 广播巡航开关状态到所有在线真实玩家(管理员保存配置时调用) —
  客户端消息钩子实时收状态, 不再周期轮询@ZYSTATUS }
procedure BroadcastCruiseStatus;
var
  PlayerList: _TStringList;
  i, Cnt: Integer;
  NameUS: string;
  PlayObj: _TPlayObject;
  MsgTxt: AnsiString;
begin
  if not Assigned(g_AppFunc.UserEngine.GetPlayerList) then Exit;
  if not Assigned(g_AppFunc.BaseObject.SysMsg) then Exit;
  try PlayerList := g_AppFunc.UserEngine.GetPlayerList(); except Exit; end;
  if PlayerList = nil then Exit;
  if not Assigned(g_AppFunc.StringList.Count) then Exit;
  Cnt := g_AppFunc.StringList.Count(PlayerList);
  if Cnt > 2000 then Cnt := 2000;
  if g_CruiseEnabled then
    MsgTxt := AnsiString('[巡航] 挂机已启用')
  else
    MsgTxt := AnsiString('[巡航] 挂机已禁用');
  for i := 0 to Cnt - 1 do
  begin
    NameUS := _CruiseListItem(PlayerList, i);
    if NameUS = '' then Continue;
    PlayObj := nil;
    if Assigned(g_AppFunc.UserEngine.GetPlayerByName) then
    begin
      try
        PlayObj := g_AppFunc.UserEngine.GetPlayerByName(PAnsiChar(AnsiEncodeGbk(NameUS)));
      except
        PlayObj := nil;
      end;
    end;
    if PlayObj = nil then Continue;
    if Assigned(g_AppFunc.BaseObject.IsDummyObject) then
    begin
      try
        if g_AppFunc.BaseObject.IsDummyObject(PlayObj) then Continue;
      except
      end;
    end;
    try
      g_AppFunc.BaseObject.SysMsg(PlayObj, PAnsiChar(MsgTxt), 250, 0, 2);
    except
    end;
  end;
end;


{ v2.1.2: 广播封挂检测开关到所有在线真实玩家(管理员保存配置时调用) —
  客户端线程据此切换行为: 关闭=不注册/不心跳/不扫描/不上报/不提示 }
procedure BroadcastAcStatus;
var
  PlayerList: _TStringList;
  i, Cnt: Integer;
  NameUS: string;
  PlayObj: _TPlayObject;
  MsgTxt: AnsiString;
begin
  if not Assigned(g_AppFunc.UserEngine.GetPlayerList) then Exit;
  if not Assigned(g_AppFunc.BaseObject.SysMsg) then Exit;
  try PlayerList := g_AppFunc.UserEngine.GetPlayerList(); except Exit; end;
  if PlayerList = nil then Exit;
  if not Assigned(g_AppFunc.StringList.Count) then Exit;
  Cnt := g_AppFunc.StringList.Count(PlayerList);
  if Cnt > 2000 then Cnt := 2000;
  if g_AcEnabled then
    MsgTxt := AnsiString('[封挂] 检测已启用')
  else
    MsgTxt := AnsiString('[封挂] 检测已关闭');
  for i := 0 to Cnt - 1 do
  begin
    NameUS := _CruiseListItem(PlayerList, i);
    if NameUS = '' then Continue;
    PlayObj := nil;
    if Assigned(g_AppFunc.UserEngine.GetPlayerByName) then
    begin
      try
        PlayObj := g_AppFunc.UserEngine.GetPlayerByName(PAnsiChar(AnsiEncodeGbk(NameUS)));
      except
        PlayObj := nil;
      end;
    end;
    if PlayObj = nil then Continue;
    if Assigned(g_AppFunc.BaseObject.IsDummyObject) then
    begin
      try
        if g_AppFunc.BaseObject.IsDummyObject(PlayObj) then Continue;
      except
      end;
    end;
    try
      g_AppFunc.BaseObject.SysMsg(PlayObj, PAnsiChar(MsgTxt), 250, 0, 2);
      { v2.1.3: 广播已覆盖此玩家, 顺手记入去重表, 下一轮轮询不再重复发 }
      EnterCriticalSection(g_Lock);
      try
        if g_AcSent <> nil then
          g_AcSent.AddOrSetValue(NativeUInt(PlayObj),
            TPair<Boolean, DWORD>.Create(g_AcEnabled, GetTickCount));
      finally
        LeaveCriticalSection(g_Lock);
      end;
    except
    end;
  end;
end;
procedure LoadCruiseConfig;
begin
  { v2.0.25: 改走ACMC解密通道(uAuthCore DecryptBufToStr) — 原TIniFile直读加密文件
    永远读默认值, BlockedMaps/门禁配置从未生效过; 兼容旧明文格式 }
  LoadCruiseConfigIniText;
end;

procedure SaveCruiseConfig(const AEnabled: Boolean;
  const AItemName: string; AItemCount: Integer;
  ACurrencyKind: Integer; ACurrencyMin: Int64;
  ALogic: Integer;
  const ARecordBlacklist: string = '');
var
  sl: TStringList;
  fs: TFileStream;
  data, body, encBuf: TBytes;
  magic: array[0..3] of Byte;
  text: string;
  i, eq: Integer;
  line, key, Sec: string;
  HasSection: Boolean;
  bkList: TStringList;
  bkPair: TPair<AnsiString, Boolean>;
  rbList: TStringList;
  rbStr: string;
  wlPair: TPair<string, Boolean>;
  SpeedWhitelistText: string;
  kv: string;
begin
  { v2.0.26: 原TIniFile直写加密文件=把ACMC密文当ini重写=整个配置毁档
    (保存后配置丢失的根因)! 改为: 解密读全文 -> 内存改Cruise键 -> 加密写回 }

  { 1) 读现有文件(加密/明文) }
  text := '';
  if FileExists(_IniPath) then
  try
    fs := TFileStream.Create(_IniPath, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(data, fs.Size);
      if fs.Size > 0 then fs.ReadBuffer(data[0], fs.Size);
    finally
      fs.Free;
    end;
    if (Length(data) >= 4) and (data[0] = $41) and (data[1] = $43)
      and (data[2] = $4D) and (data[3] = $43) then
    begin
      SetLength(body, Length(data) - 4);
      if Length(body) > 0 then Move(data[4], body[0], Length(body));
      text := DecryptBufToStr(body);
    end
    else
      text := TEncoding.UTF8.GetString(data);
  except
    text := '';
  end;

  { 2) 序列化黑名单 }
  bkList := TStringList.Create;
  rbList := TStringList.Create;
  try
    if g_BlockedMaps <> nil then
    begin
      bkPair := Default(TPair<AnsiString, Boolean>);
      for bkPair in g_BlockedMaps do
        bkList.Add(string(bkPair.Key));
    end;
    { v2.0.27: 界面文本即权威(清空输入框=清空黑名单); 原空串回读旧值导致无法清除 }
    rbStr := StringReplace(ARecordBlacklist, '，', ',', [rfReplaceAll]);

    { 3) 内存更新 [Cruise] 节 — 整节重建(8个键全由参数/全局提供, 无其它需保留的键):
      旧逻辑"只替换已有行"在"Cruise节存在但缺ItemName键"时不会新增写入,
      导致重启后 ItemName 丢失(本次重构根因). 改为移除整节后重建, 键必然落盘. }
    { 2.5) 构造 Speed 白名单文本 }
    SpeedWhitelistText := '';
    if g_SpeedWhitelist <> nil then
      for wlPair in g_SpeedWhitelist do begin kv := string(wlPair.Key); if SpeedWhitelistText <> '' then SpeedWhitelistText := SpeedWhitelistText + ','; SpeedWhitelistText := SpeedWhitelistText + kv; end;
    { 3) v2.0.39: 中心化重写全部配置 — 网关/封速/挂机三节一次落盘, 根治节错乱/重复踩踏 }
    RewriteAllConfig(
      g_AcGateway, g_AcEnabled, g_AcToken, g_AcLastCheck,
      g_SpeedEnabled, g_SpeedTolerance, g_SpeedThreshold, g_SpeedAction, g_SpeedNotifyMode,
      SpeedWhitelistText, g_SpeedWgcKnife,
      AEnabled, AItemName, AItemCount, ACurrencyKind, ACurrencyMin, ALogic,
      bkList.CommaText, rbStr);
  finally
    bkList.Free;
    rbList.Free;
  end;
  LoadCruiseConfig;
  { v2.0.34: 保存后广播新状态(客户端零轮询) }
  BroadcastCruiseStatus;
end;

// =============================================================================
//  巡航门禁: 三条件 + AND/OR 汇总
// =============================================================================
function RecordBlacklistText: string;
var
  p: TPair<AnsiString, Boolean>;
begin
  Result := '';
  if g_RecordBlacklist = nil then Exit;
  for p in g_RecordBlacklist do
  begin
    if Result <> '' then Result := Result + ',' + string(p.Key)
    else Result := string(p.Key);
  end;
end;

function BlockedMapsText: string;
var
  p: TPair<AnsiString, Boolean>;
begin
  Result := '';
  if g_BlockedMaps = nil then Exit;
  for p in g_BlockedMaps do
  begin
    if Result <> '' then Result := Result + ',' + string(p.Key)
    else Result := string(p.Key);
  end;
end;

{ v2.0.29: TUserItem.Name 是GBK ShortString; string()隐式转换依赖系统ACP,
  非中文区域M2上会乱码导致物品门禁恒失败(货币走Integer不受影响). 显式按936解码+Trim }
function _UserItemGbkName(UI: pTUserItem): string;
var
  sB: AnsiString;
  b: TBytes;
  enc: TEncoding;
begin
  Result := '';
  if UI = nil then Exit;
  { v2.0.30: 优先 wIndex -> 引擎DB查名(官方API, 不依赖TUserItem结构偏移);
    实测部分引擎 TUserItem.Name 偏移与SDK定义不符(读出恒空串) }
  if UI.wIndex > 0 then
  begin
    sB := UserEngine_GetStdItemName(UI.wIndex);
    if sB <> '' then
    begin
      Result := Trim(GbkDecodeStr(sB));
      Exit;
    end;
  end;
  { 回退: Name字段GBK显式解码(偏移正确时走这条) }
  if Length(UI.Name) = 0 then Exit;
  SetString(sB, PAnsiChar(@UI.Name[1]), Length(UI.Name));
  SetLength(b, Length(sB));
  if Length(b) > 0 then Move(sB[1], b[0], Length(sB));
  enc := TEncoding.GetEncoding(936);
  try
    Result := Trim(enc.GetString(b));
  finally
    enc.Free;
  end;
end;

{ v2.0.29: 门禁诊断 - 打印背包前10件物品名(排查名字空格/编码/偏移) }
function _BagItemNames(PlayObject: _TPlayObject): string;
var
  BagList: _TList;
  i, cnt: Integer;
  UI: pTUserItem;
begin
  Result := '';
  if not Assigned(g_AppFunc.BaseObject.GetBagItemList) then Exit('(GetBagItemList=nil)');
  BagList := g_AppFunc.BaseObject.GetBagItemList(_TBaseObject(PlayObject));
  if BagList = nil then Exit('(BagList=nil)');
  if (not Assigned(g_AppFunc.List.Count)) or (not Assigned(g_AppFunc.List.GetItem)) then
    Exit('(ListAPI=nil)');
  cnt := g_AppFunc.List.Count(BagList);
  Result := '(' + IntToStr(cnt) + '件)';
  for i := 0 to cnt - 1 do
  begin
    if i >= 10 then begin Result := Result + ' ...'; Break; end;
    UI := pTUserItem(g_AppFunc.List.GetItem(BagList, i));
    if UI <> nil then Result := Result + Format(' [%d:%s]', [UI.wIndex, _UserItemGbkName(UI)]);
  end;
end;

function CruiseGatePass(PlayObject: _TPlayObject): Boolean;
var
  BagList: _TList;
  i, Have: Integer;
  UI: pTUserItem;
  sReason, sFail: AnsiString;
  Conds: array[0..1] of Boolean;   // 0=物品 1=货币 (v2.0.25 变量条件已移除)
  ActiveCnt, PassCnt: Integer;
begin
  Result := True;
  sFail := '';
  FillChar(Conds, SizeOf(Conds), 0);
  ActiveCnt := 0;
  PassCnt := 0;

  // 条件1: 物品(背包数量 >= ItemCount)
  if (g_CruiseItemName <> '') and (g_CruiseItemCount > 0) then
  begin
    Inc(ActiveCnt);
    Have := 0;
    if Assigned(g_AppFunc.BaseObject.GetBagItemList) then
    begin
      BagList := g_AppFunc.BaseObject.GetBagItemList(_TBaseObject(PlayObject));
      if (BagList <> nil) and Assigned(g_AppFunc.List.Count) and
         Assigned(g_AppFunc.List.GetItem) then
      try
        for i := 0 to g_AppFunc.List.Count(BagList) - 1 do
        begin
          UI := pTUserItem(g_AppFunc.List.GetItem(BagList, i));
          if (UI <> nil) and SameText(_UserItemGbkName(UI), Trim(g_CruiseItemName)) then
            Inc(Have);
        end;
      except
      end;
    end;
    Conds[0] := Have >= g_CruiseItemCount;
    if not Conds[0] then
    begin
      sFail := AnsiString('物品 ' + g_CruiseItemName + ' x' +
        IntToStr(g_CruiseItemCount) + ' (仅' + IntToStr(Have) + ')');
      M2LogDebug(Format('[Cruise] 物品门禁失败: 配置[%s]需%d实得%d 背包:%s',
        [g_CruiseItemName, g_CruiseItemCount, Have, _BagItemNames(PlayObject)]));
    end;
  end;

  // 条件2: 货币 >= CurMin (v2.0.25: 原条件2 P变量已移除)
  if (g_CruiseCurKind > 0) and (g_CruiseCurMin > 0) then
  begin
    Inc(ActiveCnt);
    Conds[1] := False;
    Have := 0;
    case g_CruiseCurKind of
      1: if Assigned(g_AppFunc.Player.GetGold) then Have := g_AppFunc.Player.GetGold(PlayObject);
      2: if Assigned(g_AppFunc.Player.GetGameGold) then Have := g_AppFunc.Player.GetGameGold(PlayObject);
      3: if Assigned(g_AppFunc.Player.GetGameGird) then Have := g_AppFunc.Player.GetGameGird(PlayObject);
      { v2.0.31: 引擎其余货币全接入(插件API均可读, Assigned守卫=旧引擎无此函数时静默0) }
      4: if Assigned(g_AppFunc.Player.GetGamePoint) then Have := g_AppFunc.Player.GetGamePoint(PlayObject);
      5: if Assigned(g_AppFunc.Player.GetGameDiamond) then Have := g_AppFunc.Player.GetGameDiamond(PlayObject);
      6: if Assigned(g_AppFunc.Player.GetGameGlory) then Have := g_AppFunc.Player.GetGameGlory(PlayObject);
      7: if Assigned(g_AppFunc.Player.GetPayMentPoint) then Have := g_AppFunc.Player.GetPayMentPoint(PlayObject);
      8: if Assigned(g_AppFunc.Player.GetGameGoldEx) then Have := g_AppFunc.Player.GetGameGoldEx(PlayObject);
    end;
    Conds[1] := Have >= Integer(g_CruiseCurMin);
    if not Conds[1] then
      sFail := AnsiString('货币不足,需' + IntToStr(g_CruiseCurMin) +
        ' (仅' + IntToStr(Have) + ')');
  end;

  // 无启用条件 = 放行
  if ActiveCnt = 0 then Exit;

  // 汇总: Logic 0=AND 1=OR
  if Conds[0] then Inc(PassCnt);
  if Conds[1] then Inc(PassCnt);
  if g_CruiseLogic = 1 then
    Result := PassCnt > 0
  else
    Result := PassCnt = ActiveCnt;

  if not Result then
  begin
    sReason := AnsiString('[巡航] 条件不足: ' + sFail);
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject, PAnsiChar(sReason), 249, 0, 2);
  end;
end;

// =============================================================================
//  角色名(带异常保护)
// =============================================================================
function _GetChrName(PlayObject: _TPlayObject): AnsiString;
var
  Buf: array[0..255] of AnsiChar;
  Len: DWORD;
begin
  Result := '';
  if (not Assigned(g_AppFunc.BaseObject.GetChrName)) then Exit;
  FillChar(Buf, SizeOf(Buf), 0);
  Len := SizeOf(Buf) - 1;
  try
    if g_AppFunc.BaseObject.GetChrName(_TBaseObject(PlayObject), Buf, Len) then
      Result := Trim(AnsiString(Buf));
  except
  end;
end;

// -----------------------------------------------------------------------------
//  IsDeadObject - 死亡对象判定 (v2.0.17)
//  死亡玩家执行传送/改属性/自动挂机 = 本引擎死锁源(M2卡死重启根因)
//  GetDeath不可用/异常时返回False(保持旧行为, 不阻断)
// -----------------------------------------------------------------------------
function IsDeadObject(PlayObject: _TPlayObject): Boolean;
begin
  Result := False;
  if not Assigned(g_AppFunc.BaseObject.GetDeath) then Exit;
  try
    Result := g_AppFunc.BaseObject.GetDeath(PlayObject);
  except
    Result := False;
  end;
end;

// -----------------------------------------------------------------------------
//  HandleRecChkCmd - 记录校验 (v2.0.25)
//  客户端[记]录地图前发 @ZYRECCHK <t> 图名 查询; M2查记录黑名单回SysMsg:
//  黑名单内 -> 拒绝提示; 否则 -> 放行提示. 客户端收到拒绝提示即不记录
// -----------------------------------------------------------------------------
procedure HandleRecChkCmd(PlayObject: _TPlayObject; const MapName: AnsiString);
begin
  if MapName = '' then Exit;
  if (g_RecordBlacklist <> nil) and
     g_RecordBlacklist.ContainsKey(AnsiString(UpperCase(string(MapName)))) then
  begin
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject,
        PAnsiChar(AnsiString('[巡航] 该地图禁止记录: ' + string(MapName))), 249, 0, 2);
  end
  else
  begin
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject,
        PAnsiChar(AnsiString('[巡航] 记录成功: ' + string(MapName))), 250, 0, 2);
  end;
end;

// =============================================================================
//  @ZYHOME 回城: 引擎 MoveRandomToHome(随机传回城图)
// =============================================================================
procedure HandleHomeCmd(PlayObject: _TPlayObject);
begin
  if not g_CruiseEnabled then Exit;
  if not CruiseGatePass(PlayObject) then Exit;
  if Assigned(g_AppFunc.Player.MoveToHome) then
  try
    g_AppFunc.Player.MoveToHome(PlayObject);
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject,
        PAnsiChar(AnsiString('[巡航] 已回城')), 250, 0, 2);
  except
    on E: Exception do
      M2LogDebug('[Cruise] MoveToHome异常: ' + E.Message, True);
  end;
end;

// =============================================================================
//  @ZYFLY 随机飞: 读当前地图 → MapRandomMove 同图随机点
// =============================================================================
procedure HandleFlyCmd(PlayObject: _TPlayObject);
var
  Buf: array[0..127] of AnsiChar;
  Len: DWORD;
  MapName: AnsiString;
begin
  if not g_CruiseEnabled then Exit;
  if not CruiseGatePass(PlayObject) then Exit;

  MapName := '';
  if Assigned(g_AppFunc.BaseObject.GetMapName) then
  begin
    FillChar(Buf, SizeOf(Buf), 0);
    Len := SizeOf(Buf) - 1;
    try
      if g_AppFunc.BaseObject.GetMapName(_TBaseObject(PlayObject), Buf, Len) then
        SetString(MapName, PAnsiChar(@Buf[0]), Len);
    except
    end;
  end;
  if MapName = '' then Exit;

  if Assigned(g_AppFunc.BaseObject.MapRandomMove) then
  try
    g_AppFunc.BaseObject.MapRandomMove(PlayObject, PAnsiChar(MapName), 0);
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject,
        PAnsiChar(AnsiString('[巡航] 随机飞')), 250, 0, 2);
  except
    on E: Exception do
      M2LogDebug('[Cruise] MapRandomMove(Fly)异常: ' + E.Message, True);
  end;
end;

// =============================================================================
//  @ZYTAUNT 定时嘲讽 (v2.0.45): 挂机角色周围 20 格(≈1000px)内活怪, 仇恨拉向挂机号。
//  动作 = SetTargetCret(怪, 挂机号) 纯嘲讽(用户拍板, 不扣血)。
//  找怪 = Envir.GetBaseObjects 逐格枚举(v2.0.45): 以玩家为中心 ±20 格 41x41 格,
//  每格取真实对象列表 —— UserEngine.MonsterList 实测返回的 416 个对象全部
//  RaceServer=0 且非玩家地图(非活动怪表, 疑似 MonGen 配置表), 已弃用。
//  怪判定 = RaceServer (rs=19 或 rs>=80; 0=玩家); IncDeathObject=False 自动排尸体。
//  客户端勾选"定时嘲讽"+挂机开启时每 60s 自动发(带令牌); 服务端按角色 50s 节流。
//  0 命中回显 race 采样, 一次测试即可定位。
// =============================================================================
procedure HandleTauntCmd(PlayObject: _TPlayObject; const ATgt: PAnsiChar);

  procedure _Say(const s: string);
  begin
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject,
        PAnsiChar(AnsiString('[嘲讽] ' + s)), 250, 0, 2);
  end;

var
  tmpList: _TList;
  gx, gy, oi, n, MobSeen: Integer;
  HitCnt: Integer;
  Mon: _TBaseObject;
  Envir: _TEnvirnoment;
  ChrName: AnsiString;
  NowTick, OldTick: DWORD;
  MeX, MeY: Integer;
  rs: Byte;
  SampleRs: string;
  SampN: Integer;
begin
  if not g_CruiseEnabled then
  begin
    _Say('M2智能挂机总开关未开启(激活页)');
    Exit;
  end;
  if not CruiseGatePass(PlayObject) then
  begin
    _Say('挂机门禁未通过(物品/货币不达标)');
    Exit;
  end;
  if (not Assigned(g_AppFunc.Envir.GetBaseObjects)) or
     (not Assigned(g_AppFunc.List.Create)) or
     (not Assigned(g_AppFunc.List.Free)) or
     (not Assigned(g_AppFunc.List.Clear)) or
     (not Assigned(g_AppFunc.List.Count)) or
     (not Assigned(g_AppFunc.List.GetItem)) or
     (not Assigned(g_AppFunc.BaseObject.GetCurrX)) or
     (not Assigned(g_AppFunc.BaseObject.GetCurrY)) or
     (not Assigned(g_AppFunc.BaseObject.GetEnvir)) or
     (not Assigned(g_AppFunc.BaseObject.SetTargetCret)) then
  begin
    _Say('引擎API缺失: BO=' + IntToStr(Ord(Assigned(g_AppFunc.Envir.GetBaseObjects)))
      + ' LC=' + IntToStr(Ord(Assigned(g_AppFunc.List.Create)))
      + ' TC=' + IntToStr(Ord(Assigned(g_AppFunc.BaseObject.SetTargetCret))));
    Exit;
  end;

  { 按角色 50s 节流(客户端 60s 一发, 这里防重放/堆积) }
  ChrName := _GetChrName(PlayObject);
  NowTick := GetTickCount;
  if ChrName <> '' then
  begin
    EnterCriticalSection(g_Lock);
    try
      if g_LastCmdTick.TryGetValue('TA:' + ChrName, OldTick) then
      begin
        if NowTick - OldTick < 50000 then
        begin
          _Say('节流中(50秒内已触发过), 稍候再试');
          Exit;
        end;
        g_LastCmdTick['TA:' + ChrName] := NowTick;
      end
      else
        g_LastCmdTick.Add('TA:' + ChrName, NowTick);
    finally
      LeaveCriticalSection(g_Lock);
    end;
  end;

  MeX := g_AppFunc.BaseObject.GetCurrX(PlayObject);
  MeY := g_AppFunc.BaseObject.GetCurrY(PlayObject);
  Envir := g_AppFunc.BaseObject.GetEnvir(PlayObject);
  if (Envir = nil) or (MeX <= 0) or (MeY <= 0) then
  begin
    _Say('坐标/地图读取失败');
    Exit;
  end;

  { v2.0.45: 逐格枚举找怪 —— UserEngine.MonsterList 实测 416 个对象全
    RaceServer=0 且非玩家地图(非活动怪表), 弃用; Envir.GetBaseObjects
    按地图格子索引取真实对象, 同图/坐标天然保证。}
  tmpList := g_AppFunc.List.Create();
  if tmpList = nil then
  begin
    _Say('临时列表创建失败');
    Exit;
  end;
  HitCnt := 0;
  MobSeen := 0;
  SampleRs := '';
  SampN := 0;
  try
    for gy := MeY - 20 to MeY + 20 do
      for gx := MeX - 20 to MeX + 20 do
      try
        g_AppFunc.List.Clear(tmpList);
        n := g_AppFunc.Envir.GetBaseObjects(Envir, gx, gy, False, tmpList);
        if (n <= 0) and (g_AppFunc.List.Count(tmpList) <= 0) then Continue;
        for oi := 0 to g_AppFunc.List.Count(tmpList) - 1 do
        try
          Mon := _TBaseObject(g_AppFunc.List.GetItem(tmpList, oi));
          if Mon = nil then Continue;
          if Mon = _TBaseObject(PlayObject) then Continue;
          rs := 0;
          if Assigned(g_AppFunc.BaseObject.GetRaceServer) then
            rs := g_AppFunc.BaseObject.GetRaceServer(Mon);
          { 诊断采样: 前6个对象的 RaceServer(0命中时回显定位口径) }
          if SampN < 6 then
          begin
            if SampleRs <> '' then SampleRs := SampleRs + ',';
            SampleRs := SampleRs + IntToStr(rs);
            Inc(SampN);
          end;
          { 怪判定: 翎风19 / GEE 80..255; 0=玩家/高值NPC 排除 }
          if not ((rs = 19) or (rs >= 80)) then Continue;
          Inc(MobSeen);
          { 纯嘲讽: 直接设置怪的攻击目标为挂机角色(不扣血) }
          g_AppFunc.BaseObject.SetTargetCret(Mon, PlayObject);
          Inc(HitCnt);
        except
          Continue;
        end;
      except
        Continue;
      end;
  finally
    if Assigned(g_AppFunc.List.Free) then
      g_AppFunc.List.Free(tmpList);
  end;
  if HitCnt > 0 then
  begin
    M2LogDebug('[Cruise] 嘲讽: ' + string(ChrName) + ' 命中' + IntToStr(HitCnt)
      + '/怪' + IntToStr(MobSeen) + '只', True);
    _Say('命中' + IntToStr(HitCnt) + '只怪, 仇恨已拉向挂机号');
  end
  else
    _Say('扫描完成0命中: 遇怪' + IntToStr(MobSeen) + '只 race采样[' + SampleRs
      + '] (发我)');
end;

// =============================================================================
//  @ZYREVIVE 复活: 死亡玩家回城复活 (ReAlive满状态复活 + MoveToHome回城)
//  客户端智能挂机死亡时自动发送(带令牌), 不依赖回城卷道具
// =============================================================================
procedure HandleReviveCmd(PlayObject: _TPlayObject);
var
  ChrName: AnsiString;
  NowTick, OldTick: DWORD;
begin
  if not g_CruiseEnabled then Exit;
  { v2.0.28: 澶嶆椿璞佸厤闂ㄧ?? 鈥?鍏冨疂涓嶈冻鏃舵?讳?? @ZYREVIVE琚獵ruiseGatePass鎷︽埅浼?    灏镐綋鍗℃?绘棤娉曞洖鍩庡?嶆椿(鐢ㄦ埛瀹炴祴: 姝诲悗鎵嶆彁绀鸿揣甯佷笉瓒?100). 淇濆懡璺?寰勪笉璁惧??}

  { v2.0.17: 5s节流 — 死亡期间客户端每3s重发, 防重入堆积 }
  ChrName := _GetChrName(PlayObject);
  NowTick := GetTickCount;
  if ChrName <> '' then
  begin
    EnterCriticalSection(g_Lock);
    try
      if g_LastCmdTick.TryGetValue('RV:' + ChrName, OldTick) then
      begin
        if NowTick - OldTick < 5000 then Exit;
        g_LastCmdTick['RV:' + ChrName] := NowTick;
      end
      else
        g_LastCmdTick.Add('RV:' + ChrName, NowTick);
    finally
      LeaveCriticalSection(g_Lock);
    end;
  end;

  { 仅对死亡玩家生效(活着的人手输命令无效, 双保险) }
  if Assigned(g_AppFunc.BaseObject.GetDeath) then
  try
    if not g_AppFunc.BaseObject.GetDeath(PlayObject) then
    begin
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[巡航] 复活指令仅死亡时生效')), 249, 0, 2);
      Exit;
    end;
  except
  end;

  { v2.0.24: 死尸MoveToHome实测异常(复活失效人持续死亡, M2日志无痕=异常被吞);
    回退实测可行顺序: 1.ReAlive原地满血复活(用户手测OK) 2.确认活着 3.MoveToHome活人回城(安全) }
  if Assigned(g_AppFunc.BaseObject.ReAlive) then
  try
    g_AppFunc.BaseObject.ReAlive(PlayObject);          { 1. 先原地复活(满血, 实测OK) }
    if IsDeadObject(PlayObject) then
    begin
      M2LogDebug('[Cruise] ReAlive无效(复活后仍死亡): ' + string(ChrName), True);
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[巡航] 复活失败, 等待引擎自动复活')), 249, 0, 2);
      Exit;
    end;
    { 3. 活人回城(复活成功后传送, 安全路径) }
    if Assigned(g_AppFunc.Player.MoveToHome) then
    try
      g_AppFunc.Player.MoveToHome(PlayObject);
    except
      on E: Exception do
        M2LogDebug('[Cruise] MoveToHome(alive)异常: ' + E.Message, True);
    end;
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject,
        PAnsiChar(AnsiString('[巡航] 已复活并回城(满血)')), 250, 0, 2);
  except
    on E: Exception do
      M2LogDebug('[Cruise] ReAlive异常: ' + E.Message, True);
  end;
end;

// -----------------------------------------------------------------------------
//  ResolveMapName - 地图名解析 (v2.0.15)
//  客户端面板显示/发送的是中文标题(如"盟重省"), 但引擎地图代号是"3";
//  参数当代号查不到时, 遍历地图列表按描述(标题)匹配, 返回真实代号;
//  找不到返回空串
// -----------------------------------------------------------------------------
function ResolveMapName(const AName: AnsiString): AnsiString;
var
  EnvirList: _TList;
  i, Cnt: Integer;
  Env: _TEnvirnoment;
  Buf: array[0..127] of AnsiChar;
  Len: DWORD;
  Desc: AnsiString;
begin
  Result := '';
  if AName = '' then Exit;
  { 1) 直接当代号试 }
  if Assigned(g_AppFunc.MapManager.FindMap) then
    if g_AppFunc.MapManager.FindMap(PAnsiChar(AName)) <> nil then
      Exit(AName);
  { 2) 当标题试: 遍历地图列表比对描述 }
  if (not Assigned(g_AppFunc.MapManager.GetMapList)) or
     (not Assigned(g_AppFunc.Envir.GetMapName)) or
     (not Assigned(g_AppFunc.Envir.GetMapDesc)) then Exit;
  try
    EnvirList := g_AppFunc.MapManager.GetMapList();
  except
    Exit;
  end;
  if EnvirList = nil then Exit;
  Cnt := g_AppFunc.List.Count(EnvirList);
  for i := 0 to Cnt - 1 do
  begin
    Env := _TEnvirnoment(g_AppFunc.List.GetItem(EnvirList, i));
    if Env = nil then Continue;
    Desc := '';
    FillChar(Buf, SizeOf(Buf), 0); Len := SizeOf(Buf) - 1;
    try
      if g_AppFunc.Envir.GetMapDesc(Env, Buf, Len) then
        SetString(Desc, PAnsiChar(@Buf[0]), Len);
    except
    end;
    if (Desc <> '') and SameText(string(Desc), string(AName)) then
    begin
      FillChar(Buf, SizeOf(Buf), 0); Len := SizeOf(Buf) - 1;
      try
        if g_AppFunc.Envir.GetMapName(Env, Buf, Len) then
          SetString(Result, PAnsiChar(@Buf[0]), Len);
      except
      end;
      Exit;
    end;
  end;
end;

// =============================================================================
//  HookUserCommand - 玩家自定义聊天命令入口
//  返回 True = 已处理(引擎不再分发给其他插件)
// =============================================================================
{ v2.0.33: 记录玩家被打时刻(攻击钩子链调用, 引擎线程; g_Lock保护) }
procedure _TryAutoCounter(Victim, Attacker: _TBaseObject);
var
  Ok: BOOL;
begin
  if g_InCounter then Exit;
  if (Victim = nil) or (Attacker = nil) or (Victim = Attacker) then Exit;
  try
    if not Assigned(g_AppFunc.BaseObject.GetRaceServer) then Exit;
    if g_AppFunc.BaseObject.GetRaceServer(Victim) <> 0 then Exit;
    if g_AppFunc.BaseObject.GetRaceServer(Attacker) <> 0 then Exit;
    if not Assigned(g_AppFunc.Player.IsAutoPlayGame) then Exit;
    if not g_AppFunc.Player.IsAutoPlayGame(_TPlayObject(Victim)) then Exit;
    if Assigned(g_AppFunc.BaseObject.GetDeath) then
      if g_AppFunc.BaseObject.GetDeath(Victim) or g_AppFunc.BaseObject.GetDeath(Attacker) then Exit;
    if Assigned(g_AppFunc.BaseObject.SetTargetCret) then
      g_AppFunc.BaseObject.SetTargetCret(Victim, Attacker);
    if Assigned(g_AppFunc.Smarter.AttackTarget) then
    begin
      g_InCounter := True;
      try
        Ok := g_AppFunc.Smarter.AttackTarget(_TSmartObject(Victim), 0, 0);
        WriteDebugLog(Format('[ZYKILL] auto-counter AttackTarget=%d', [Ord(Ok)]));
      finally
        g_InCounter := False;
      end;
    end;
  except
  end;
end;

procedure HookPkAttackChain(BaseObject: _TBaseObject; Target: _TBaseObject;
  MagicIdx: Integer; var nPower: Integer); stdcall;
begin
  uAntiCheatSpeed.HookBaseObjectAttack(BaseObject, Target, MagicIdx, nPower);
  try _TryAutoCounter(Target, BaseObject); except end;
end;

procedure HookPkMagicChain(BaseObject: _TBaseObject; Target: _TBaseObject;
  MagicIdx: Integer; var nPower: Integer); stdcall;
begin
  uAntiCheatSpeed.HookBaseObjectMagicAttack(BaseObject, Target, MagicIdx, nPower);
  try _TryAutoCounter(Target, BaseObject); except end;
end;

{ v2.0.33: @ZYKILL 反击执行 — 10s内被打过 → GetLastHiter取攻击者 + SetTargetCret锁定 + AttackTarget攻击 }
function HookUserCommand(PlayObject: _TPlayObject; pCmd, pParam1, pParam2,
  pParam3, pParam4, pParam5, pParam6, pParam7: PAnsiChar): BOOL; stdcall;
var
  Cmd, MapName, RealMap, ChrName: AnsiString;
  NowTick: DWORD;
  OldTick: DWORD;
  WantOn: Boolean;
  APKey: AnsiString;
  Npc: _TNormNpc;
  NeedReply: Boolean;   { v2.1.3: @ZYAC 去重判定 }
  CurTick: DWORD;
  AcSent: TPair<Boolean, DWORD>;
begin
  Result := False;
  { v2.1.4: top-level try ---- engine API may raise AV on abnormal/offline objects; swallow it here so the engine does not log "HookUserCommand error" and does not cascade into the main loop }
  try

  if not g_IsAuthOK then Exit;
  if not Assigned(PlayObject) then Exit;
  if (pCmd = nil) or (pCmd^ = #0) then Exit;

  Cmd := AnsiString(UpperCase(string(AnsiString(pCmd))));

  { v2.0.17: 死亡对象统一拒绝巡航命令(尸体传送/恢复/自动挂机=引擎死锁源);
    ZYREVIVE除外(它就是为死亡设计的) }
  if (Cmd = HOME_CMD) or (Cmd = FLY_CMD) or
     (Cmd = HEAL_CMD) or (Cmd = AUTOPLAY_CMD) or (Cmd = CRUISE_CMD) or
     (Cmd = KILL_CMD) or (Cmd = TAUNT_CMD) then
    if IsDeadObject(PlayObject) then
    begin
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[巡航] 死亡状态, 等待复活后再操作')), 249, 0, 2);
      Result := True;
      Exit;
    end;

  { ---- v2.0.25: ZYRECCHK 记录校验 — 客户端记录地图前查M2记录黑名单, 回SysMsg ---- }
  if Cmd = RECCHK_CMD then
  begin
    Result := True;
    if not (g_TokenDebug or ValidRecChkToken(pParam1)) then Exit;
    if (pParam2 = nil) or (pParam2^ = #0) then Exit;
    HandleRecChkCmd(PlayObject, AnsiString(Trim(string(AnsiString(pParam2)))));
    Exit;
  end;

  { ---- v2.0.32: ZYSTATUS 巡航开关查询 — 客户端"智能挂机"按钮显隐依据;
      禁用时也必须回复(否则客户端无从得知), 不受 g_CruiseEnabled 门禁 ---- }
  if Cmd = STATUS_CMD then
  begin
    Result := True;
    if not (g_TokenDebug or ValidStatusToken(pParam1)) then Exit;
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
    begin
      if g_CruiseEnabled then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[巡航] 挂机已启用')), 250, 0, 2)
      else
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[巡航] 挂机已禁用')), 250, 0, 2);
    end;
    Exit;
  end;

  { ---- v2.1.2: ZYAC 封挂检测开关查询 — 客户端据此决定是否启动封挂模块;
      关闭时客户端不注册/不心跳/不扫描/不上报 ----
      v2.1.3: 关闭态客户端每3秒轮询一次, 同状态重复回复会刷屏 —
      仅 首次查询/状态翻转/距上次回复超30分钟 才发文本;
      状态翻转时客户端下一轮轮询(<=3秒)必收到, 双向切换实时性不变 }
  if Cmd = ACSTATUS_CMD then
  begin
    Result := True;
    if not (g_TokenDebug or ValidAcStatusToken(pParam1)) then Exit;
    NeedReply := True;
    EnterCriticalSection(g_Lock);
    try
      if g_AcSent = nil then
        g_AcSent := TDictionary<NativeUInt, TPair<Boolean, DWORD>>.Create;
      CurTick := GetTickCount;
      if not g_AcSent.TryGetValue(NativeUInt(PlayObject), AcSent) then
        AcSent := Default(TPair<Boolean, DWORD>);
      NeedReply := (AcSent.Value = 0) or (AcSent.Key <> g_AcEnabled) or
                   (CurTick - AcSent.Value > 1800000);
      AcSent.Key := g_AcEnabled;
      AcSent.Value := CurTick;
      g_AcSent.AddOrSetValue(NativeUInt(PlayObject), AcSent);
    finally
      LeaveCriticalSection(g_Lock);
    end;
    if NeedReply and Assigned(g_AppFunc.BaseObject.SysMsg) then
    begin
      if g_AcEnabled then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[封挂] 检测已启用')), 250, 0, 2)
      else
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[封挂] 检测已关闭')), 250, 0, 2);
    end;
    Exit;
  end;

  { ---- v2.0.33: ZYKILL 被打反击 — 客户端被打检测/5s心跳触发, M2端校验10s被打时效后执行反击 ---- }
  if Cmd = KILL_CMD then
  begin
    Result := True;
    if not (g_TokenDebug or ValidKillToken(pParam1)) then Exit;
    Exit;
  end;

  { ---- v2.0.20: ZYDEBUG 调试开关 — 仅管理模式(GM)可用, 切换令牌校验 ---- }
  if Cmd = DEBUG_CMD then
  begin
    Result := True;
    if not Assigned(g_AppFunc.BaseObject.GetAdminMode) then Exit;
    try
      if not g_AppFunc.BaseObject.GetAdminMode(PlayObject) then
      begin
        if Assigned(g_AppFunc.BaseObject.SysMsg) then
          g_AppFunc.BaseObject.SysMsg(PlayObject,
            PAnsiChar(AnsiString('[调试] 仅管理模式可用')), 249, 0, 2);
        Exit;
      end;
    except
      Exit;
    end;
    g_TokenDebug := not g_TokenDebug;
    if g_TokenDebug then
    begin
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[调试] 令牌校验已关闭: 手输命令可用(上线前请再输一次关闭)')), 250, 0, 2);
      M2LogDebug('[Cruise] ZYDEBUG: token-check OFF (manual commands allowed)', True);
    end
    else
    begin
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[调试] 令牌校验已开启: 命令仅限智能挂机插件')), 250, 0, 2);
      M2LogDebug('[Cruise] ZYDEBUG: token-check ON (plugin-only)', True);
    end;
    Exit;
  end;

  { ---- v2.0.19: HOME/FLY 也带令牌(7条命令全保护; TokenDebug=1 手输可用 ---- }
  if Cmd = HOME_CMD then
  begin
    if not (g_TokenDebug or ValidHomeToken(pParam1)) then
    begin
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[巡航] 回城指令仅限智能挂机插件自动触发')), 249, 0, 2);
    end
    else
      HandleHomeCmd(PlayObject);
    Result := True;
    Exit;
  end;
  if Cmd = FLY_CMD then
  begin
    if not (g_TokenDebug or ValidFlyToken(pParam1)) then
    begin
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[巡航] 随机飞指令仅限智能挂机插件自动触发')), 249, 0, 2);
    end
    else
      HandleFlyCmd(PlayObject);
    Result := True;
    Exit;
  end;
  { ---- ZYREVIVE: 死亡回城复活(仅插件Token, 手输拒绝) ---- }
  if Cmd = REVIVE_CMD then
  begin
    if not (g_TokenDebug or ValidReviveToken(pParam1)) then   { v2.0.18: TokenDebug=1 手输可用 }
    begin
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[巡航] 复活指令仅限智能挂机插件自动触发')), 249, 0, 2);
    end
    else
      HandleReviveCmd(PlayObject);
    Result := True;
    Exit;
  end;

  { ---- v2.0.41: ZYTAUNT 定时嘲讽(8格内怪扣1血+拉仇恨, 仅插件Token, 死亡已拦截) ---- }
  if Cmd = TAUNT_CMD then
  begin
    if not (g_TokenDebug or ValidTauntToken(pParam1)) then
    begin
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[巡航] 嘲讽指令仅限智能挂机插件自动触发')), 249, 0, 2);
    end
    else
      HandleTauntCmd(PlayObject, pParam2);
    Result := True;
    Exit;
  end;

  { ---- ZYHEAL: 每秒恢复1% (+300HP / +150MP, 900ms节流, 仅插件Token) ---- }
  if Cmd = HEAL_CMD then
  begin
    if not (g_TokenDebug or ValidHealToken(pParam1)) then     { v2.0.18: TokenDebug=1 手输可用 }
    begin
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar('[恢复] 命令仅由智能挂机插件自动调用'), 250, 0, 2);
      Result := True;
      Exit;
    end;
    
    
    
    ChrName := _GetChrName(PlayObject);
    NowTick := GetTickCount;
    EnterCriticalSection(g_Lock);
    try
      if (ChrName <> '') and (g_LastCmdTick <> nil) then
      begin
        OldTick := 0;
        if g_LastCmdTick.TryGetValue('HEAL:' + ChrName, OldTick) then
        begin
          if (NowTick <> 0) and (NowTick - OldTick < 900) then
          begin
            LeaveCriticalSection(g_Lock);
            Result := True;
            Exit;
          end;
          g_LastCmdTick['HEAL:' + ChrName] := NowTick;
        end else
          g_LastCmdTick.Add('HEAL:' + ChrName, NowTick);
      end;
    finally
      LeaveCriticalSection(g_Lock);
    end;
    HandleHealCmd(PlayObject, (pParam2 <> nil) and (pParam2^ = '2'));  { 2=回城/复活满血模式 }
    Result := True;
    Exit;
  end;

  { ---- ZYAUTOPLAY: 内挂自动挂机开关(StartAutoPlayGame/StopAutoPlayGame, 仅插件Token)
    参数2: 1=开启(默认) 0=停止; QF 段 [@ZYAUTOPLAY]/[@ZYSTOPPLAY] 执行 ---- }
  if Cmd = AUTOPLAY_CMD then
  begin
    M2LogDebug('[Cruise] 收到ZYAUTOPLAY命令: ' + string(pCmd), True);
    if not (g_TokenDebug or ValidAutoPlayToken(pParam1)) then { v2.0.18: TokenDebug=1 手输可用 }
    begin
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar('[挂机] 命令仅由智能挂机插件自动调用'), 249, 0, 2);
      Result := True;
      Exit;
    end;

    { v2.0.28: 开启挂机补门禁 — 原仅CRUISE/HOME/FLY/HEAL/REVIVE走CruiseGatePass,
      ZYAUTOPLAY漏检 -> 元宝0(设定>=2100)照样开引擎自动打怪(用户实测);
      仅拦开启, 停止(参数0)不拦保证随时能停 }
    if (pParam2 = nil) or (pParam2^ <> '0') then
      if not CruiseGatePass(PlayObject) then
      begin
        if Assigned(g_AppFunc.BaseObject.SysMsg) then
          g_AppFunc.BaseObject.SysMsg(PlayObject,
            PAnsiChar(AnsiString('[挂机] 门禁条件不足, 自动打怪未开启')), 249, 0, 2);
        Result := True;
        Exit;
      end;

    ChrName := _GetChrName(PlayObject);
    NowTick := GetTickCount;
    WantOn := not ((pParam2 <> nil) and (pParam2^ = '0'));  { requested autoplay state }
    APKey := 'AP' + AnsiString(IntToStr(Integer(WantOn))) + ':' + ChrName;  { state-aware key: only same-state spam is cooled down }
    EnterCriticalSection(g_Lock);
    try
      if (ChrName <> '') and (g_LastCmdTick <> nil) then
      begin
        OldTick := 0;
        if g_LastCmdTick.TryGetValue(APKey, OldTick) then
        begin
          if (NowTick <> 0) and (NowTick - OldTick < 1500) then
          begin
            LeaveCriticalSection(g_Lock);
            Result := True;
            Exit;
          end;
          g_LastCmdTick[APKey] := NowTick;
        end else
          g_LastCmdTick.Add(APKey, NowTick);
      end;
    finally
      LeaveCriticalSection(g_Lock);
    end;

    { 直调引擎内挂挂机API(PlayObject.StartAutoPlayGame/StopAutoPlayGame).
      不依赖QF标签/GotoLable/NPC归属 —— GotoLable拿不到QF归属NPC, 之前全失效 }
    if (pParam2 <> nil) and (pParam2^ = '0') then
    begin
      M2LogDebug('[Cruise] ZYAUTOPLAY停止: ' + string(ChrName), True);
      if Assigned(g_AppFunc.Player.StopAutoPlayGame) then
      try
        g_AppFunc.Player.StopAutoPlayGame(PlayObject);
        if Assigned(g_AppFunc.BaseObject.SysMsg) then
          g_AppFunc.BaseObject.SysMsg(PlayObject,
            PAnsiChar(AnsiEncodeGbk('[挂机] 自动打怪已停止')), 249, 0, 2);
      except
        on E: Exception do
          M2LogDebug('[Cruise] StopAutoPlayGame异常: ' + E.Message, True);
      end;
    end
    else
    begin
      M2LogDebug('[Cruise] ZYAUTOPLAY开启: ' + string(ChrName), True);
      if Assigned(g_AppFunc.Player.StartAutoPlayGame) then
      try
        g_AppFunc.Player.StartAutoPlayGame(PlayObject);
        if Assigned(g_AppFunc.BaseObject.SysMsg) then
          g_AppFunc.BaseObject.SysMsg(PlayObject,
            PAnsiChar(AnsiEncodeGbk('[挂机] 自动打怪已开启(CTRL+ALT+X可停止)')), 249, 0, 2);
      except
        on E: Exception do
          M2LogDebug('[Cruise] StartAutoPlayGame异常: ' + E.Message, True);
      end;
    end;
    Result := True;
    Exit;
  end;

  if Cmd <> CRUISE_CMD then Exit;

  { v2.0.19: 参数1=令牌, 参数2=地图名 }
  if not (g_TokenDebug or ValidCruiseToken(pParam1)) then
  begin
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject,
        PAnsiChar(AnsiString('[巡航] 换图指令仅限智能挂机插件自动触发')), 249, 0, 2);
    Result := True;
    Exit;
  end;

  // 巡航门禁
  if not g_CruiseEnabled then Exit;
  if not CruiseGatePass(PlayObject) then
  begin
    Result := True;
    Exit;
  end;

  // 参数2 = 目标地图名
  if (pParam2 = nil) or (pParam2^ = #0) then
  begin
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject,
        PAnsiChar(AnsiString('[巡航] 缺少地图名参数')), 249, 0, 2);
    Result := True;
    Exit;
  end;
  MapName := AnsiString(Trim(string(AnsiString(pParam2))));

  // 节流
  ChrName := _GetChrName(PlayObject);
  NowTick := GetTickCount;
  if ChrName <> '' then
  begin
    EnterCriticalSection(g_Lock);
    try
      if g_LastCmdTick.TryGetValue(ChrName, OldTick) then
      begin
        if NowTick - OldTick < CMD_COOLDOWN then
        begin
          Result := True;
          Exit;
        end;
        g_LastCmdTick[ChrName] := NowTick;
      end
      else
        g_LastCmdTick.Add(ChrName, NowTick);
    finally
      LeaveCriticalSection(g_Lock);
    end;
  end;

  { v2.0.15: 地图名解析 — 参数可能是中文标题(盟重省)或代号(3), 统一解析成代号传送
    (面板显示保持中文名, 传送走具体地图代码) }
  RealMap := ResolveMapName(MapName);
  if RealMap = '' then
  begin
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject,
        PAnsiChar(AnsiString('[巡航] 地图不存在: ' + string(MapName))), 249, 0, 2);
    Result := True;
    Exit;
  end;

  { 巡航黑名单: 禁止进入(原参数/解析代号任一命中即拒, 大小写不敏感) }
  if (g_BlockedMaps <> nil) and
     ( g_BlockedMaps.ContainsKey(AnsiString(UpperCase(string(MapName)))) or
       g_BlockedMaps.ContainsKey(AnsiString(UpperCase(string(RealMap)))) ) then
  begin
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject,
        PAnsiChar(AnsiString('[巡航] 禁止进入(黑名单): ' + string(MapName))), 249, 0, 2);
    Result := True;
    Exit;
  end;

  // 传送(用解析后的代号)
  if Assigned(g_AppFunc.BaseObject.MapRandomMove) then
  begin
    try
      g_AppFunc.BaseObject.MapRandomMove(PlayObject, PAnsiChar(RealMap), 0);
      if Assigned(g_AppFunc.BaseObject.SysMsg) then
        g_AppFunc.BaseObject.SysMsg(PlayObject,
          PAnsiChar(AnsiString('[巡航] 切换地图: ' + string(MapName) + ' (' + string(RealMap) + ')')), 250, 0, 2);
    except
      on E: Exception do
        M2LogDebug('[Cruise] MapRandomMove异常: ' + E.Message, True);
    end;
  end;

  Result := True;
  except
    Result := False;
  end;
end;


// -----------------------------------------------------------------------------
//  HandleHealCmd - 每秒恢复1%命令处理 (@ZYHEAL + Token)
//  直调引擎API: GetWAbility → HP+300/MP+150(不超上限) → SetWAbility
//  不依赖QF标签/GotoLable/NPC归属(那些路径拿不到QF归属NPC, 全部失效)
// -----------------------------------------------------------------------------
procedure HandleHealCmd(PlayObject: _TPlayObject; Full: Boolean);
begin
  if not g_CruiseEnabled then Exit;
  if not CruiseGatePass(PlayObject) then Exit;

  { v2.0.21: GetWAbility/SetWAbility 在本翎风引擎上崩溃(实测: @ZYHEAL一发M2即闪退,
    try/except救不回=错位API写入错误内存的延迟性死锁), 彻底弃用;
    改用 ReAlive(复活语义: HP/MP=Max满状态, 对活人等效满血),
    与ZYREVIVE同路径, 不触碰属性结构体; Full参数保留仅为命令格式兼容 }
  if IsDeadObject(PlayObject) then Exit;   { 尸体不处理(等ZYREVIVE) }

  { v2.0.35: ReAlive对活人无效. IncHealthSpell 扩Int64, 一次+5000W/+2500W, 客户端每秒发约5次满 }
  if (PlayObject <> nil) and Assigned(g_AppFunc.BaseObject.IncHealthSpell) then
  try
    g_AppFunc.BaseObject.IncHealthSpell(PlayObject, 50000000, 25000000, True);  { v2.0.35: 一次+5000W/+2500W(Int64通道), 客户端每秒发, 约5次满 }
    if Assigned(g_AppFunc.BaseObject.HealthSpellChanged) then
      g_AppFunc.BaseObject.HealthSpellChanged(PlayObject, 0);
    if Assigned(g_AppFunc.BaseObject.SysMsg) then
      g_AppFunc.BaseObject.SysMsg(PlayObject,
        PAnsiChar(AnsiEncodeGbk('[恢复] 已满血满蓝')), 250, 0, 2);
  except
    on E: Exception do
      M2LogDebug('[Cruise] IncHealth(HEAL)异常: ' + E.Message, True);
  end;
end;

initialization
  InitializeCriticalSection(g_Lock);
  g_LastCmdTick := TDictionary<AnsiString, DWORD>.Create;
  g_AcSent := TDictionary<NativeUInt, TPair<Boolean, DWORD>>.Create;  // v2.1.3 @ZYAC dedup
  if g_BlockedMaps = nil then g_BlockedMaps := TDictionary<AnsiString, Boolean>.Create;
finalization
  if g_LastCmdTick <> nil then
  begin
    g_LastCmdTick.Free;
    g_LastCmdTick := nil;
  end;
  if g_BlockedMaps <> nil then begin g_BlockedMaps.Free; g_BlockedMaps := nil; end;
  if g_RecordBlacklist <> nil then begin g_RecordBlacklist.Free; g_RecordBlacklist := nil; end;
  if g_AcSent <> nil then begin g_AcSent.Free; g_AcSent := nil; end;  // v2.1.3
  DeleteCriticalSection(g_Lock);
end.
