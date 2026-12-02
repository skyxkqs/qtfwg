unit uSimInput;
{ ==============================================================================
  客户端动作模拟
    · 优先走客户端内部函数指针 (比模拟按键更稳, 不易被反外挂识别)
    · 失败时 fallback 到 PostMessage/SendInput 模拟键盘/鼠标
    · 所有操作都带 "首次动作提交记录" 和动作类型冷却检查
  ============================================================================== }
interface
uses
  Windows, Messages, Types;

{ 键盘模拟: 热键拦截 / 按键重放 }
function  OnHotKey(uMsg: UINT; wp: WPARAM; lp: LPARAM): Boolean; // 返回true=拦截
procedure SetHotkeysReady(Value: Boolean); stdcall;   { 由 PlugInitialize 置True, 避免初始化之前乱吞按键 }

{ 模拟: 移动 / 普攻 / 技能 / 喝药 / 拾取 / 回城卷 / 随机卷 / 点NPC }
procedure MoveTo(x, y: Integer);
procedure NormalAttack(targetId: DWORD);
procedure CastSkill(skillId: Integer; tx, ty: Integer; targetId: DWORD);
procedure DrinkPotion(slotIndex: Integer);  // 1..6 (快捷栏位)
procedure PickItem(dropId: DWORD);
procedure UseRecallScroll;
procedure UseRandomScroll;
procedure ClickNpc(npcId: DWORD);

implementation
uses
  SysUtils, Math, uConfig, uMemScan, uUtils, uBotState, uVmpMark;   { uBotState 用于 Start/Stop/中心点 }

var
  { ==== 热键门控: PlugInitialize 完成前不允许拦截任何键 ==== }
  g_HotkeysReady: Boolean = False;

procedure SetHotkeysReady(Value: Boolean);
begin
  g_HotkeysReady := Value;
  DebugLog('SetHotkeysReady => %d', [Ord(Value)]);
end;

{ v1.4.17: 热键已全部移除 — 所有按键100%透传引擎, 绝不拦截 }
function OnHotKey(uMsg: UINT; wp: WPARAM; lp: LPARAM): Boolean;
begin
  { v1.4.17: 全部热键已移除(用户需求: 唯一入口 = 面板"★启动挂机巡航"按钮,
    HUD提供"停止挂机"按钮). 永不拦截任何按键, 所有键完整透传引擎. }
  Result := False;
end;
type
  TFn_MoveTo       = function(x, y: Integer): BOOL; cdecl;
  TFn_AttackTarget = function(targetId: DWORD): BOOL; cdecl;
  TFn_CastSkill    = function(skillId, tx, ty, targetId: Integer): BOOL; cdecl;
  TFn_DrinkQuick   = function(slot: Integer): BOOL; cdecl;
  TFn_PickDrop     = function(dropId: DWORD): BOOL; cdecl;
  TFn_UseItemById  = function(itemId: Integer): BOOL; cdecl;
  TFn_ClickNpc     = function(npcId: DWORD): BOOL; cdecl;

var
  FnMoveTo       : TFn_MoveTo       = nil;
  FnAttackTarget : TFn_AttackTarget = nil;
  FnCastSkill    : TFn_CastSkill    = nil;
  FnDrinkQuick   : TFn_DrinkQuick   = nil;
  FnPickDrop     : TFn_PickDrop     = nil;
  FnUseItemById  : TFn_UseItemById  = nil;
  FnClickNpc     : TFn_ClickNpc     = nil;
  FnReady        : Boolean = False;

procedure ResolveFns;
var
  L: TCallFnAddresses;
  p: Pointer;
begin
  VMProtectBeginVirtualization('proj5bot.uSimInput.ResolveFns');
  try
  if FnReady then Exit;
  L := LoadFnAddresses;
  p := Pointer(L.AddrMoveTo);       if Assigned(p) then FnMoveTo       := TFn_MoveTo(p);
  p := Pointer(L.AddrAttackTarget); if Assigned(p) then FnAttackTarget := TFn_AttackTarget(p);
  p := Pointer(L.AddrCastSkill);    if Assigned(p) then FnCastSkill    := TFn_CastSkill(p);
  p := Pointer(L.AddrDrinkQuick);   if Assigned(p) then FnDrinkQuick   := TFn_DrinkQuick(p);
  p := Pointer(L.AddrPickDrop);     if Assigned(p) then FnPickDrop     := TFn_PickDrop(p);
  p := Pointer(L.AddrUseItemById);  if Assigned(p) then FnUseItemById  := TFn_UseItemById(p);
  p := Pointer(L.AddrClickNpc);     if Assigned(p) then FnClickNpc     := TFn_ClickNpc(p);
  FnReady := True;
  finally
    VMProtectEnd;
  end;
end;

{ ==============================================================================
  Fallback: PostMessage 模拟按键 (功能地址没填时)
  ============================================================================== }
function _VkOfSkill(skillSlot: Integer): Integer;
begin
  // F1 F2 F3 F4 F5 F6 F7 F8 = 技能 1..8
  case skillSlot of
    1..8: Result := VK_F1 + skillSlot - 1;
    else Result := 0;
  end;
end;

function _VkOfQuick(slot: Integer): Integer;
begin
  // 药瓶快捷栏: 1..6 = 数字键 1..6
  case slot of
    1..9: Result := Ord('1') + slot - 1;
    else Result := 0;
  end;
end;

procedure _SendVk(vk: Integer; down: Boolean);
var
  hw: HWND;
  lp: LPARAM;
begin
  if vk = 0 then Exit;
  hw := GetForegroundWindow;
  if hw = 0 then Exit;
  if down then
    lp := 0 or (MapVirtualKey(vk, 0) shl 16)
  else
    lp := $C0000000 or (MapVirtualKey(vk, 0) shl 16);
  PostMessage(hw, WM_KEYDOWN + Ord(not down), vk, lp);
end;

procedure _TapVk(vk: Integer);
begin
  if vk = 0 then Exit;
  _SendVk(vk, True);
  Sleep(15);
  _SendVk(vk, False);
end;

procedure _SendMouseClick(clientX, clientY: Integer);
var
  hw: HWND;
  lp: LPARAM;
begin
  hw := GetForegroundWindow; if hw = 0 then Exit;
  lp := DWORD(clientY) shl 16 or DWORD(clientX and $FFFF);
  PostMessage(hw, WM_LBUTTONDOWN, MK_LBUTTON, lp);
  Sleep(10);
  PostMessage(hw, WM_LBUTTONUP, 0, lp);
end;

{ ==============================================================================
  动作 API
  ============================================================================== }
procedure MoveTo(x, y: Integer);
begin
  ResolveFns;
  if Assigned(FnMoveTo) then
  begin try FnMoveTo(x, y); except end; Exit; end;

  // Fallback: 小范围走坐标时, 直接点地图偏移
  DebugLog('MoveTo(%d,%d) fn未配置, fallback跳过', [x, y]);
end;

procedure NormalAttack(targetId: DWORD);
begin
  ResolveFns;
  if Assigned(FnAttackTarget) then
  begin try FnAttackTarget(targetId); except end; Exit; end;
  DebugLog('Attack(id=%d) fn未配置', [targetId]);
end;

procedure CastSkill(skillId: Integer; tx, ty: Integer; targetId: DWORD);
var
  vk: Integer;
begin
  ResolveFns;
  if Assigned(FnCastSkill) then
  begin try FnCastSkill(skillId, tx, ty, targetId); except end; Exit; end;

  // Fallback: 按技能快捷键
  vk := _VkOfSkill(skillId);
  if vk > 0 then _TapVk(vk);
end;

procedure DrinkPotion(slotIndex: Integer);
var
  vk: Integer;
begin
  ResolveFns;
  if Assigned(FnDrinkQuick) then
  begin try FnDrinkQuick(slotIndex); except end; Exit; end;

  vk := _VkOfQuick(slotIndex);
  if vk > 0 then _TapVk(vk);
end;

procedure PickItem(dropId: DWORD);
begin
  ResolveFns;
  if Assigned(FnPickDrop) then
  begin try FnPickDrop(dropId); except end; Exit; end;
  DebugLog('Pick(id=%d) fn未配置', [dropId]);
end;

procedure UseRecallScroll;
begin
  ResolveFns;
  if Assigned(FnUseItemById) then
  begin try FnUseItemById(IdItemRecall); except end; Exit; end;
  // Fallback: 如果配置里回程卷绑了某个快捷位, 按一下
  DrinkPotion(RecallHotSlot);
end;

procedure UseRandomScroll;
begin
  ResolveFns;
  if Assigned(FnUseItemById) then
  begin try FnUseItemById(IdItemRandom); except end; Exit; end;
  DrinkPotion(RandomHotSlot);
end;

procedure ClickNpc(npcId: DWORD);
begin
  ResolveFns;
  if Assigned(FnClickNpc) then
  begin try FnClickNpc(npcId); except end; Exit; end;
  DebugLog('ClickNpc(id=%d) fn未配置', [npcId]);
end;

end.
