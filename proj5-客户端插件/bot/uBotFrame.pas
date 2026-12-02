unit uBotFrame;
{ ==============================================================================
  v4.1  融合单页面板: 挂机设置 + 巡航地图 一体化
  ------------------------------------------------------------------------------
  v4.0 双页(挂机设置/巡航地图) → v4.1 单页融合(用户要求):
    ┌──────────────────────────────────────┐
    │ ★ 志远智能挂机              [收起 ?] │
    │ ── 挂机设置 ─────── 巡航设置 ────── │
    │ HP阈值 [-] 50% [+]   无怪随机 [-] 15 [+] 秒│
    │ MP阈值 [-] 80% [+]   单图时长 [-] 600 [+] 秒│
    │ 挂机半径 [-] 3格 [+]  ?死后继续 ?残血回城│
    │ ── 巡航地图(记录当前地图) ────────── │
    │ 1.xxx [记][清]  2.xxx [记][清]  3.xxx [记][清]│
    │ ...9 槽三列                          │
    │ [保存设置][▲启动挂机][★启动巡航]    │
    │ 挂机:OFF 阶段:待机 | 巡航: 停止      │
    └──────────────────────────────────────┘
  ============================================================================== }
interface
uses
  Windows, Messages, SysUtils, Classes;

{ 面板控制(uPlugApi 调用) }
procedure BotPanelBindHwnd(hw: HWND);
procedure BotPanelSetScreen(W, H: Integer);
procedure BotPanelToggle;
function  BotPanelVisible: Boolean;
procedure BotPanelMouseDown(X, Y: Integer);
procedure BotPanelMouseMove(X, Y: Integer);
procedure BotPanelTick;
procedure RefreshCruiseUI;   { v1.4.42 exported for uBotBridge }

implementation
uses
  uBotState, uConfig, uUtils, uCruise, ClientAPI, ClientType;

const
  PANEL_CLASS = 'ZhiYuanBotPanel32';
  IDT_FOLLOW  = 7932;
  FOLLOW_MS   = 250;

  IDC_HPMIN = 1001;  IDC_HPPLUS = 1002;
  IDC_MPMIN = 1003;  IDC_MPPLUS = 1004;
  IDC_RMIN  = 1005;  IDC_RPLUS  = 1006;
  IDC_SAVE  = 1007;  IDC_START = 1008;
  IDC_COLLAPSE = 1010;

  IDC_MAPREC0 = 2000;
  IDC_MAPCLR0 = 2100;
  IDC_NM_MIN = 2201;  IDC_NM_PLUS = 2202;
  IDC_PM_MIN = 2203;  IDC_PM_PLUS = 2204;
  IDC_CK_DEATH = 2210;  IDC_CK_LOWHP = 2211;
  IDC_CK_PLAYER = 2212; IDC_CK_TAUNT = 2213; IDC_CK_COUNTER = 2214;
  IDC_CK_IDLEHIT = 2215;  { v2.1.1: 空闲无攻击随机飞开关(计时固定10秒, 加减按钮已移除) }
  IDC_CRUISE_START = 2220;

  IDC_TABBTN = 3001;

  PW = 400;
  PH = 312;

type
  TSetSubclassFunc = function(hWnd: HWND; pfnSubclass: Pointer; uIdSubclass: UINT_PTR; dwRefData: DWORD): BOOL; stdcall;
  TRemoveSubclassFunc = function(hWnd: HWND; uIdSubclass: UINT_PTR): BOOL; stdcall;
  TDefSubclassFunc = function(hWnd: HWND; uMsg: UINT; wp: WPARAM; lp: LPARAM): LRESULT; stdcall;

var
  g_Main    : HWND = 0;
  g_Panel   : HWND = 0;
  g_Inner   : HWND = 0;
  g_TabBtn  : HWND = 0;
  g_Timer   : UINT_PTR = 0;
  g_LookFor : Boolean = False;
  g_LogCnt  : Integer = 0;

  g_hValHp  : HWND = 0;
  g_hValMp  : HWND = 0;
  g_hStat   : HWND = 0;

  g_MapLbl  : array[0..7] of HWND;
  g_hValNm  : HWND = 0;
  g_hValPm  : HWND = 0;
  g_hCruise : HWND = 0;
  g_hCStat  : HWND = 0;

  g_ActiveSheet: HWND = 0;
  g_FoundSheet : HWND = 0;

  g_hComctl   : THandle = 0;
  g_SetSub    : TSetSubclassFunc = nil;
  g_RemSub    : TRemoveSubclassFunc = nil;
  g_DefSub    : TDefSubclassFunc = nil;
  g_Subclassed: Boolean = False;

{ ==============================================================================
  子控件创建辅助
  ============================================================================== }
procedure _SetDefFont(h: HWND);
begin
  SendMessage(h, WM_SETFONT, GetStockObject(DEFAULT_GUI_FONT), 1);
end;

function _Btn(id: Integer; const cap: string; x, y, w, h: Integer): HWND;
begin
  Result := CreateWindowEx(0, 'BUTTON', PChar(cap),
    WS_CHILD or WS_VISIBLE or WS_TABSTOP,
    x, y, w, h, g_Panel, id, HInstance, nil);
  if Result <> 0 then _SetDefFont(Result);
end;

function _Chk(id: Integer; const cap: string; x, y, w, h: Integer; on: Boolean): HWND;
begin
  Result := CreateWindowEx(0, 'BUTTON', PChar(cap),
    WS_CHILD or WS_VISIBLE or BS_AUTOCHECKBOX,
    x, y, w, h, g_Panel, id, HInstance, nil);
  if Result <> 0 then
  begin
    _SetDefFont(Result);
    if on then SendMessage(Result, BM_SETCHECK, BST_CHECKED, 0);
  end;
end;

function _Lbl(const cap: string; x, y, w, h: Integer): HWND;
begin
  Result := CreateWindowEx(0, 'STATIC', PChar(cap),
    WS_CHILD or WS_VISIBLE or SS_LEFT,
    x, y, w, h, g_Panel, 0, HInstance, nil);
  if Result <> 0 then _SetDefFont(Result);
end;

function _Val(const cap: string; x, y, w, h: Integer): HWND;
begin
  Result := CreateWindowEx(0, 'STATIC', PChar(cap),
    WS_CHILD or WS_VISIBLE or SS_LEFT,
    x, y, w, h, g_Panel, 0, HInstance, nil);
  if Result <> 0 then _SetDefFont(Result);
end;

{ ==============================================================================
  值刷新
  ============================================================================== }
{ v1.4.38: _PhaseName 删除 — 打怪交给系统内挂后插件Phase恒Idle/Wait, 阶段待机无信息量; }
{ 状态行改为实时血量(由BotPanelTick 250ms刷新) }

procedure RefreshValues;
var
  s: string;
begin
  if g_Panel = 0 then Exit;
  s := IntToStr(Round(HpThreshold * 100)) + '%';
  SetWindowText(g_hValHp, PChar(s));
  s := IntToStr(Round(MpThreshold * 100)) + '%';
  SetWindowText(g_hValMp, PChar(s));
  if BotState.BotOn then s := 'ON' else s := 'OFF';
  s := Format('挂机:%s', [s]);   { v1.4.38: 血量由Tick刷新, 此处仅置开关 }
  SetWindowText(g_hStat, PChar(s));
end;

procedure RefreshCruiseUI;
var
  s: string;
  i: Integer;
begin
  if g_Panel = 0 then Exit;
  for i := 0 to 7 do
  begin
    s := CruiseGetMap(i);
    if s = '' then s := IntToStr(i + 1) + '.(空)'
    else s := IntToStr(i + 1) + '.' + Copy(s, 1, 10);
    if g_MapLbl[i] <> 0 then SetWindowText(g_MapLbl[i], PChar(s));
  end;
  if g_hValNm <> 0 then SetWindowText(g_hValNm, PChar(IntToStr(CruiseNoMonsterSec)));
  if g_hValPm <> 0 then SetWindowText(g_hValPm, PChar(IntToStr(CruisePerMapSec)));
  if g_hCruise <> 0 then
  begin
    if CruiseActive then s := '■ 停止挂机巡航' else s := '★ 启动挂机巡航';
    SetWindowText(g_hCruise, PChar(s));
  end;
end;

{ ==============================================================================
  EnumWindows: 按标题找"功能设置"窗口
  ============================================================================== }
function _EnumFindInner(Wnd: HWND; lParam: LPARAM): BOOL; stdcall;
var
  buf: array[0..255] of Char;
  s: string;
  pid: DWORD;
begin
  Result := True;
  if (Wnd = g_Panel) or (Wnd = g_Main) then Exit;
  if not IsWindowVisible(Wnd) then Exit;
  if GetWindowText(Wnd, buf, 255) <= 0 then Exit;
  s := PChar(@buf[0]);
  if Pos('功能设置', s) > 0 then
  begin
    g_Inner := Wnd;
    GetWindowThreadProcessId(Wnd, @pid);
    if pid = GetCurrentProcessId then
      DebugLog('[Panel] 找到内挂窗口 hwnd=%d (本进程)', [Wnd])
    else
      DebugLog('[Panel] 找到内挂窗口 hwnd=%d (PID=%d 外部)', [Wnd, pid]);
    Result := False;
  end;
end;

{ ==============================================================================
  枚举: 当前可见的 TRzTabSheet = 内挂活动页签
  ============================================================================== }
function _EnumFindActiveSheet(Wnd: HWND; lParam: LPARAM): BOOL; stdcall;
var
  cls: array[0..63] of Char;
begin
  Result := True;
  GetClassName(Wnd, cls, 63);
  if string(PChar(@cls[0])) = 'TRzTabSheet' then
    if IsWindowVisible(Wnd) then
    begin
      g_FoundSheet := Wnd;
      Result := False;
    end;
end;

function _GetActiveSheet: HWND;
begin
  g_FoundSheet := 0;
  if (g_Inner <> 0) and IsWindow(g_Inner) then
    EnumChildWindows(g_Inner, @_EnumFindActiveSheet, 0);
  Result := g_FoundSheet;
end;

{ ==============================================================================
  内挂窗口子类过程: 拦截页签栏"挂机"按钮点击
  ============================================================================== }
procedure _TogglePanelShow;
var
  cr: Windows.TRect;
begin
  if (g_Panel = 0) or (g_Inner = 0) then Exit;
  if IsWindowVisible(g_Panel) then
    ShowWindow(g_Panel, SW_HIDE)
  else
  begin
    g_ActiveSheet := _GetActiveSheet;
    Windows.GetClientRect(g_Inner, cr);
    SetWindowPos(g_Panel, HWND_TOP,
      4, 25, cr.Right - 8, cr.Bottom - 30,
      SWP_SHOWWINDOW or SWP_NOACTIVATE);
    RefreshValues;
    RefreshCruiseUI;
  end;
end;

function _InnerSubclassProc(hw: HWND; uMsg: UINT; wp: WPARAM; lp: LPARAM;
  uIdSubclass: UINT_PTR; dwRefData: DWORD): LRESULT; stdcall;
begin
  if (uMsg = WM_COMMAND) and (LOWORD(wp) = IDC_TABBTN) and (HIWORD(wp) = BN_CLICKED) then
  begin
    _TogglePanelShow;
    Result := 0;
    Exit;
  end;
  Result := g_DefSub(hw, uMsg, wp, lp);
end;

function _LoadSubclassApi: Boolean;
begin
  Result := False;
  if g_Subclassed then begin Result := True; Exit; end;
  if g_hComctl = 0 then
  begin
    g_hComctl := LoadLibrary('comctl32.dll');
    if g_hComctl = 0 then Exit;
    @g_SetSub := GetProcAddress(g_hComctl, 'SetWindowSubclass');
    @g_RemSub := GetProcAddress(g_hComctl, 'RemoveWindowSubclass');
    @g_DefSub := GetProcAddress(g_hComctl, 'DefSubclassProc');
    if (@g_SetSub = nil) or (@g_RemSub = nil) or (@g_DefSub = nil) then Exit;
  end;
  Result := True;
end;
procedure _SubclassInner;
begin
  if (g_Inner = 0) or g_Subclassed then Exit;
  if not _LoadSubclassApi then
  begin
    WriteLog('[Panel] comctl32 subclass 加载失败(按钮将无响应)');
    Exit;
  end;
  if g_SetSub(g_Inner, @_InnerSubclassProc, 777, 0) then
  begin
    g_Subclassed := True;
    DebugLog('[Panel] 内挂窗口已子类化(拦截页签栏按钮)');
  end;
end;

procedure _UnsubclassInner;
begin
  if g_Subclassed and (g_Inner <> 0) and IsWindow(g_Inner) then
  begin
    try
      g_RemSub(g_Inner, 777);
    except
    end;
  end;
  g_Subclassed := False;
end;

{ ==============================================================================
  面板窗口过程
  ============================================================================== }
procedure _DoClick(id: Integer);
var
  h: HWND;
  v: Integer;
begin
  { ---- 挂机设置 ---- }
  case id of
    IDC_HPMIN: begin HpThreshold := HpThreshold - 0.05; if HpThreshold < 0.10 then HpThreshold := 0.10; end;
    IDC_HPPLUS: begin HpThreshold := HpThreshold + 0.05; if HpThreshold > 0.95 then HpThreshold := 0.95; end;
    IDC_MPMIN: begin MpThreshold := MpThreshold - 0.05; if MpThreshold < 0.10 then MpThreshold := 0.10; end;
    IDC_MPPLUS: begin MpThreshold := MpThreshold + 0.05; if MpThreshold > 0.95 then MpThreshold := 0.95; end;
    IDC_SAVE:
      begin
        try
          SaveToIni;
          DebugLog('[Panel] Save: HP=%d MP=%d R=%d',
            [Round(HpThreshold*100), Round(MpThreshold*100), RadiusPixels div 32]);
        except
        end;
      end;
    { v1.4.18: IDC_START(旧独立挂机按钮)已移除 — 唯一入口=★启动挂机巡航 }
  end;

  { ---- 巡航地图记录/清除 ---- }
  if (id >= IDC_MAPREC0) and (id < IDC_MAPREC0 + 8) then
  begin
    CruiseRecMap(id - IDC_MAPREC0);
    RefreshCruiseUI;
    Exit;
  end;
  if (id >= IDC_MAPCLR0) and (id < IDC_MAPCLR0 + 8) then
  begin
    CruiseClearMap(id - IDC_MAPCLR0);
    RefreshCruiseUI;
    Exit;
  end;

  { ---- 巡航步进 ---- }
  { v2.2.9 FIX: 步进只改对应数值, 三个开关传当前全局值 —— 原实现硬编码 True,
    会把用户在复选框上取消的"死后继续/残血回城/有人随机"强行打开 }
  if id = IDC_NM_MIN then
  begin
    v := CruiseNoMonsterSec - 5; if v < 15 then v := 15;
    CruiseApplySettings(v, -1, CruiseContinueAfterDeath, CruiseLowHpRecall,
      CruisePlayerAvoid, CruiseAutoTaunt, -1);
    RefreshCruiseUI; Exit;
  end;
  if id = IDC_NM_PLUS then
  begin
    v := CruiseNoMonsterSec + 5; if v > 60 then v := 60;
    CruiseApplySettings(v, -1, CruiseContinueAfterDeath, CruiseLowHpRecall,
      CruisePlayerAvoid, CruiseAutoTaunt, -1);
    RefreshCruiseUI; Exit;
  end;
  if id = IDC_PM_MIN then
  begin
    v := CruisePerMapSec - 60; if v < 60 then v := 60;
    CruiseApplySettings(-1, v, CruiseContinueAfterDeath, CruiseLowHpRecall,
      CruisePlayerAvoid, CruiseAutoTaunt, -1);
    RefreshCruiseUI; Exit;
  end;
  if id = IDC_PM_PLUS then
  begin
    v := CruisePerMapSec + 60; if v > 3600 then v := 3600;
    CruiseApplySettings(-1, v, CruiseContinueAfterDeath, CruiseLowHpRecall,
      CruisePlayerAvoid, CruiseAutoTaunt, -1);
    RefreshCruiseUI; Exit;
  end;
  { ---- 复选框(点击后读状态写配置) ---- }
  if (id >= IDC_CK_DEATH) and (id <= IDC_CK_IDLEHIT) then
  begin
    h := GetDlgItem(g_Panel, id);
    if h <> 0 then
    begin
      v := SendMessage(h, BM_GETCHECK, 0, 0);
      case id of
        IDC_CK_DEATH : CruiseContinueAfterDeath := (v = BST_CHECKED);
        IDC_CK_LOWHP : CruiseLowHpRecall := (v = BST_CHECKED);
        IDC_CK_PLAYER: CruisePlayerAvoid := (v = BST_CHECKED);
        IDC_CK_TAUNT : CruiseAutoTaunt := (v = BST_CHECKED);
        IDC_CK_COUNTER: PkCounterAttack := (v = BST_CHECKED);
        IDC_CK_IDLEHIT: CruiseIdleNoAtkFly := (v = BST_CHECKED);   { v2.1.0 }
      end;
    end;
    Exit;
  end;

  { ---- 巡航启停 ---- }
  if id = IDC_CRUISE_START then
  begin
    { v1.4.47: M2门禁 — 服务端禁用巡航时拒绝启动, 弹窗提示(状态未知默认放行) }
    if not CruiseSrvEnabled then
    begin
      MessageBox(0, '智能挂机未开启', '智能挂机', MB_OK or MB_ICONINFORMATION or MB_TOPMOST);
      Exit;
    end;
    if CruiseActive then CruiseStop else CruiseStart;
    RefreshCruiseUI;
    Exit;
  end;

  RefreshValues;
end;

function _PanelProc(hw: HWND; uMsg: UINT; wp: WPARAM; lp: LPARAM): LRESULT; stdcall;
begin
  { uCruise 异步桥: Worker线程经PostMessage请求UI线程执行引擎调用 }
  if (uMsg = CRUISE_WM_MAP) or (uMsg = CRUISE_WM_CMD) then
  begin
    CruiseHandleUiMsg(uMsg);
    Result := 0;
    Exit;
  end;
  case uMsg of
    WM_TIMER:   { v1.4.30: 命令队列节流续发(uCruise调度器) }
      begin
        if wp = 7935 then
        begin
          KillTimer(hw, 7935);
          CruiseHandleUiMsg(CRUISE_WM_CMD);
          Result := 0;
          Exit;
        end;
        Result := DefWindowProc(hw, uMsg, wp, lp);
      end;
    WM_COMMAND:
      begin
        if HIWORD(wp) = BN_CLICKED then
        begin
          _DoClick(LOWORD(wp));
          try SaveToIni; except end;   { v3: 勾选/步进等改动即时存盘(重启不丢, 也不被ini旧值覆盖) }
        end;
        Result := 0;
      end;
  else
    Result := DefWindowProc(hw, uMsg, wp, lp);
  end;
end;

procedure _EnsurePanelClass;
var
  wc: TWndClass;
begin
  FillChar(wc, SizeOf(wc), 0);
  wc.style := CS_HREDRAW or CS_VREDRAW;
  wc.lpfnWndProc := @_PanelProc;
  wc.hInstance := HInstance;
  wc.hCursor := LoadCursor(0, IDC_ARROW);
  wc.hbrBackground := COLOR_BTNFACE + 1;
  wc.lpszClassName := PANEL_CLASS;
  Windows.RegisterClass(wc);
end;

{ ==============================================================================
  创建: 页签栏按钮 + 融合单页面板
  ============================================================================== }
procedure CreatePanel;
var
  cr: Windows.TRect;
  bx, i, x, y: Integer;
begin
  if (g_Panel <> 0) or (g_Inner = 0) then Exit;
  _EnsurePanelClass;
  GetClientRect(g_Inner, cr);

  { 1. 内挂页签栏"挂机"按钮 }
  bx := cr.Right - 80;
  if bx < 4 then bx := 4;
  g_TabBtn := CreateWindowEx(0, 'BUTTON', '智能挂机',
    WS_CHILD or WS_VISIBLE or BS_PUSHBUTTON,
    bx, 2, 74, 18,
    g_Inner, IDC_TABBTN, HInstance, nil);
  if g_TabBtn <> 0 then _SetDefFont(g_TabBtn);
  _SubclassInner;

  { 2. 面板主窗口(默认隐藏) }
  g_Panel := CreateWindowEx(WS_EX_NOACTIVATE,
    PANEL_CLASS, '',
    WS_CHILD or WS_BORDER,
    4, 25, PW, PH,
    g_Inner,
    0, HInstance, nil);
  if g_Panel = 0 then
  begin
    WriteLog('[Panel] CreateWindow FAIL err=%d', [GetLastError]);
    Exit;
  end;

  { ===== 标题 + 收起 ===== }

  { ===== 分区标题 ===== }
  _Lbl('── 残血回城 ──', 8, 8, 90, 14);
  _Lbl('── 巡航设置 ──', 172, 8, 90, 14);

  { ===== 左列: 挂机参数 ===== }
  _Lbl('回城HP(%)', 12, 28, 56, 16);
  _Btn(IDC_HPMIN, '-', 72, 24, 24, 20);
  g_hValHp := _Val('--', 98, 28, 36, 16);
  _Btn(IDC_HPPLUS, '+', 136, 24, 24, 20);

  _Lbl('回城MP(%)', 12, 54, 56, 16);
  _Btn(IDC_MPMIN, '-', 72, 50, 24, 20);
  g_hValMp := _Val('--', 98, 54, 36, 16);
  _Btn(IDC_MPPLUS, '+', 136, 50, 24, 20);


  { ===== 右列: 巡航参数 ===== }
  _Lbl('无怪随机', 172, 28, 60, 14);
  _Btn(IDC_NM_MIN, '-', 234, 24, 22, 20);
  g_hValNm := _Val('15', 258, 28, 36, 14);
  _Btn(IDC_NM_PLUS, '+', 296, 24, 22, 20);
  _Lbl('秒', 322, 28, 16, 14);

  _Lbl('单图时长', 172, 54, 60, 14);
  _Btn(IDC_PM_MIN, '-', 234, 50, 22, 20);
  g_hValPm := _Val('600', 258, 54, 36, 14);
  _Btn(IDC_PM_PLUS, '+', 296, 50, 22, 20);
  _Lbl('秒', 322, 54, 16, 14);

  { v1.4.35: 开关4个一排; v1.4.49: 第二排补回"定时嘲讽"(走M2端ZYTAUNT扣血路径) }
  _Chk(IDC_CK_DEATH, '死后继续', 8, 78, 88, 16, CruiseContinueAfterDeath);
  _Chk(IDC_CK_LOWHP, '残血回城', 100, 78, 88, 16, CruiseLowHpRecall);
  _Chk(IDC_CK_PLAYER, '有人随机', 192, 78, 88, 16, CruisePlayerAvoid);
  _Chk(IDC_CK_COUNTER, '被打反击', 284, 78, 88, 16, PkCounterAttack);
  _Chk(IDC_CK_TAUNT, '定时嘲讽', 8, 97, 88, 16, CruiseAutoTaunt);
  _Chk(IDC_CK_IDLEHIT, '无攻击随机飞', 100, 97, 104, 16, CruiseIdleNoAtkFly);

  { ===== 地图槽区标题 ===== }
  _Lbl('── 巡航地图 (进图后点[记]记录当前地图) ──', 8, 118, 280, 14);

  { 8 槽两列 (列宽190, 行高28) }
  for i := 0 to 7 do
  begin
    x := 8 + (i mod 2) * 174;
    y := 136 + (i div 2) * 28;
    g_MapLbl[i] := _Lbl(IntToStr(i + 1) + '.(空)', x, y, 100, 16);
    _Btn(IDC_MAPREC0 + i, '记', x + 102, y - 2, 24, 18);
    _Btn(IDC_MAPCLR0 + i, '清', x + 128, y - 2, 24, 18);
  end;

  { ===== 底部按钮区 ===== }
  _Btn(IDC_SAVE, '保存设置', 8, 248, 102, 28);
  g_hCruise := _Btn(IDC_CRUISE_START, '★ 启动挂机巡航', 118, 248, 234, 28);

  { ===== 状态行 ===== }
  g_hStat := _Lbl('挂机:OFF 阶段:待机', 8, 284, 170, 16);
  g_hCStat := _Lbl('巡航: 停止', 182, 284, 210, 16);

  { 热键提示 }

  { 注册uCruise异步消息目标(Worker→UI引擎调用桥) }
  CruiseSetUiWnd(g_Panel);

  RefreshValues;
  RefreshCruiseUI;
  { v1.4.48: 开面板时查一次M2状态(启动按钮门禁依据); 周期轮询已删,
    状态变化由M2保存配置时主动广播推送 }
  CruiseQuerySrvStatus;
  DebugLog('[Panel] 嵌入OK v4.2(融合页): 页签按钮=%d 面板=%d',
    [g_TabBtn, g_Panel]);
end;

procedure _ResetPanelHandles;
var
  i: Integer;
begin
  g_Panel := 0;
  g_TabBtn := 0;
  g_hValHp := 0;
  g_hValMp := 0;
  g_hStat := 0;
  g_hValNm := 0;
  g_hValPm := 0;
  g_hCruise := 0;
  g_hCStat := 0;
  for i := 0 to 7 do g_MapLbl[i] := 0;
  g_ActiveSheet := 0;
end;

{ ==============================================================================
  Tick: 状态机(寻找内挂 → 嵌入 → 自愈 + 页签切换检测 + 状态刷新)
  ============================================================================== }
procedure BotPanelTick;
var
  sheet: HWND;
  s2: string;
  bh: TBotHud;
  hpP, mpP: Integer;
begin
  if g_Inner <> 0 then
  begin
    if not IsWindow(g_Inner) then
    begin
      DebugLog('[Panel] 内挂窗口已销毁, 重置(自动重找)');
      _UnsubclassInner;
      _ResetPanelHandles;
      g_Inner := 0;
      g_LogCnt := 0;
      g_LookFor := True;
    end
    else
    begin
      if (g_TabBtn <> 0) and IsWindow(g_TabBtn) then
        SetWindowPos(g_TabBtn, HWND_TOP, 0, 0, 0, 0,
          SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)
      else
      begin
        DebugLog('[Panel] 页签按钮失效, 重建');
        _UnsubclassInner;
        _ResetPanelHandles;
        CreatePanel;
        Exit;
      end;

      { 页签切换检测: 内挂活动页变化 = 用户点了别的页签 → 收起 }
      if (g_Panel <> 0) and IsWindowVisible(g_Panel) then
      begin
        sheet := _GetActiveSheet;
        if (sheet <> 0) and (sheet <> g_ActiveSheet) then
        begin
          ShowWindow(g_Panel, SW_HIDE);
          DebugLog('[Panel] 用户切换页签, 智能挂机页收起');
        end
        else
        begin
          { v1.4.38: 状态行实时血量(250ms) — 替代无意义的阶段待机 }
          if g_hStat <> 0 then
          begin
            bh := BotHudSnapshot;
            if bh.MaxHP > 0 then hpP := Integer(Int64(bh.HP) * 100 div bh.MaxHP) else hpP := 0;
            if bh.MaxMP > 0 then mpP := Integer(Int64(bh.MP) * 100 div bh.MaxMP) else mpP := 0;
            if bh.BotOn then s2 := 'ON' else s2 := 'OFF';
            s2 := Format('挂机:%s HP:%d%% MP:%d%%', [s2, hpP, mpP]);
            SetWindowText(g_hStat, PChar(s2));
          end;
          if g_hCStat <> 0 then
            SetWindowText(g_hCStat, PChar(CruiseStatusLine));
          { v1.4.25: HUD停止按钮改变巡航状态后, 面板按钮文本同步刷新 }
          if g_hCruise <> 0 then
          begin
            if CruiseActive then s2 := '■ 停止挂机巡航' else s2 := '★ 启动挂机巡航';
            SetWindowText(g_hCruise, PChar(s2));
          end;
        end;
      end;
      Exit;
    end;
  end;

  if g_LookFor then
  begin
    EnumWindows(@_EnumFindInner, 0);
    if g_Inner <> 0 then
    begin
      g_LookFor := False;
      g_LogCnt := 0;
      CreatePanel;
    end
    else
    begin
      Inc(g_LogCnt);
      if g_LogCnt <= 3 then
        DebugLog('[Panel] (等待)未见"功能设置"窗口 tick=%d', [g_LogCnt]);
      if g_LogCnt > 25 then
      begin
        g_LookFor := False;
        DebugLog('[Panel] 10秒未见内挂, 停止寻找(等下次F12)');
      end;
    end;
  end;
end;

{ ==============================================================================
  对外接口
  ============================================================================== }
procedure BotPanelBindHwnd(hw: HWND);
begin
  g_Main := hw;
end;

procedure BotPanelSetScreen(W, H: Integer);
begin
end;

procedure BotPanelToggle;
begin
  if (g_Inner <> 0) and IsWindow(g_Inner) then Exit;
  if g_LookFor then Exit;

  g_LookFor := True;
  g_LogCnt := 0;
  if (g_Main <> 0) and (g_Timer = 0) then
    g_Timer := SetTimer(g_Main, IDT_FOLLOW, FOLLOW_MS, nil);
  DebugLog('[Panel] F12 → 寻找内挂窗口(融合页模式)');
end;

function BotPanelVisible: Boolean;
begin
  Result := (g_Panel <> 0) and IsWindowVisible(g_Panel);
end;

procedure BotPanelMouseDown(X, Y: Integer);
begin
end;

procedure BotPanelMouseMove(X, Y: Integer);
begin
end;

initialization
finalization
  if (g_Timer <> 0) and (g_Main <> 0) then
  begin
    KillTimer(g_Main, g_Timer);
    g_Timer := 0;
  end;
  _UnsubclassInner;
  if (g_Panel <> 0) and IsWindow(g_Panel) then
    DestroyWindow(g_Panel);
  if g_hComctl <> 0 then
  begin
    FreeLibrary(g_hComctl);
    g_hComctl := 0;
  end;
end.
