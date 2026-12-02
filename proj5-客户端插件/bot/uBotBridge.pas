{ ==============================================================================
  uPlugApi.pas  —  GEE 官方客户端插件适配层(替换原 uBmApi.pas 黑月版)
  功能:
    · BotCInitImpl: HookAPI.SetHookInitialize 挂 PlugInitialize 回调取主窗口句柄
    · PlugInitialize: 子类化主窗体(GWLP_WNDPROC)、启停Bot工作线程、注入挂机Tab、
                     挂DrawScene3绘制HUD
    · BotCUnInitImpl: 停止线程、卸钩子、释放单例
    · 暴露给UI/外部:SetCenterPoint/EmergencyReturn/PkEnabled 等 (v1.4.18: StartBot/StopBot已移除)
  设计(细粒度门禁经验 100031343):
    · 钩子不做全局return, 每个消息case各自Exit或chain
    · 每个动作NeedSubmit() + cooling 避免同帧重复提交
  ============================================================================== }
unit uBotBridge;

interface

uses
  Windows, Messages, SysUtils, Classes,
  ClientAPI;   { 引擎TClientAPI函数指针表, 内部uses ClientType (不用直接引用避免TPoint/TFontStyles/TSet等与VCL同名冲突) }

{ DPR入口调用 }
procedure BotCInitImpl;
procedure BotCUnInitImpl;

{ UI/外部指令(对应旧S:Send cmd 1..5) }
procedure SetCenterPoint(const Center: Windows.TPoint);
procedure EmergencyReturn;
function  GetPkEnabled: Boolean;
procedure SetPkEnabled(Value: Boolean);

{ 当前是否在跑 }
function  IsWorking: Boolean;

implementation
uses
  uUtils, uConfig, uBotState, uSimInput, uBotFrame, uCruise, uMemScan, ClientType, uVmpMark;

type
  TZhiYuanPlug = class
  private
    FWorking     : Boolean;
    FInited      : Boolean;
    FMainWnd     : HWND;
    FOldMainProc : TFNWndProc;
    FStopEvent   : THandle;
    FThread      : TThread;
    FHookWnd     : HHOOK;
    { 引擎Hook回调链式转发: Old* 保存原回调 }
    FOldHookInitialize  : TInitialize;
    FOldHookDrawScene3  : TStartPro;
    FOldHookFormKeyDown : TFormKeyDown;
    FOldHookFormMouseDown: TFormMouseDown;
    FOldHookFormMouseMove: TFormMouseMove;
    FOldHookDecodeMsg  : TDecodeMessagePacket;   { v1.4.42: 网络消息解码原钩子 }
  FOldHookDecodeMsgStart: TDecodeMessagePacket;   { v1.4.43: 消息解码Start变体原钩子 }
  FOldHookDecodeMsgStop : TDecodeMessagePacket;   { v1.4.43: 消息解码Stop变体原钩子 }

    procedure SubclassInstall;
    procedure SubclassRemove;
    function  DoSubclass(hw:HWND; uMsg:UINT; wp:WPARAM; lp:LPARAM):LRESULT;

    procedure HooksInstall;
    procedure HooksRemove;

    procedure ThreadStart;
    procedure ThreadStop;

    { 手动把 hw 当初始化句柄跑一遍 PlugInitialize 的核心流程(晚加载兜底用) }
    procedure ManualInitFromHandle(hw: HWND);
  public
    constructor Create;
    destructor Destroy; override;
    property  MainWnd: HWND read FMainWnd write FMainWnd;
    property  Working: Boolean read FWorking;
  end;

var
  g_Plug: TZhiYuanPlug = nil;
  { v1.4.39: 屏幕尺寸(PlugInitialize存入) — HUD右侧锚定用 }
  g_ScrW: Integer = 1024;
  g_ScrH: Integer = 768;
  { v1.4.17: HUD停止按钮命中区(渲染线程写/鼠标线程读; 4个Integer读写原子) }
  g_HudStopBtn: ClientType.TRect;
  { v3.2.0: HUD 新版面板 — 折叠按钮命中区 / 面板区域 / 折叠状态 }
  g_HudFoldBtn: ClientType.TRect;
  g_HudPanelRc: ClientType.TRect;
  g_HudCollapsed: Boolean = False;

{ ================ 全局前向声明(类外 flat stdcall 过程供引擎/子类化调用) ================ }
function _FlatMainProc(hw:HWND; uMsg:UINT; wp:WPARAM; lp:LPARAM):LRESULT; stdcall; forward;
procedure PlugInitialize(Handle: THandle; FirstInit: Boolean; WindowMode: Boolean;
  ScreenWidth, ScreenHeight: Word; ClientVersion: TClientVersion); stdcall; forward;
procedure PlugDrawScene3; stdcall; forward;
procedure PlugFormKeyDown(Sender: TObject; var Key: Word; Shift: ClientType.TShiftState); stdcall; forward;
procedure PlugFormMouseDown(Sender: TObject; Button: ClientType.TMouseButton; Shift: ClientType.TShiftState; X, Y: Integer); stdcall; forward;
procedure PlugFormMouseMove(Sender: TObject; Shift: ClientType.TShiftState; X, Y: Integer); stdcall; forward;
procedure PlugDecodeMessagePacket(DefMsg: ClientType.pTDefaultMessage; sData: PChar); stdcall; forward;
procedure PlugDecodeMessagePacketStart(DefMsg: ClientType.pTDefaultMessage; sData: PChar); stdcall; forward;
procedure PlugDecodeMessagePacketStop(DefMsg: ClientType.pTDefaultMessage; sData: PChar); stdcall; forward;

{ ==============================================================================
  TZhiYuanPlug
  ============================================================================== }
constructor TZhiYuanPlug.Create;
begin
  inherited Create;
  FWorking     := False;
  FInited      := False;
  FMainWnd     := 0;
  FOldMainProc := nil;
  FHookWnd     := 0;
  FStopEvent   := CreateEvent(nil, True, True, nil);
  FThread      := nil;
  FOldHookInitialize  := nil;
  FOldHookDrawScene3  := nil;
  { v2.2.9: 删除两段死代码 —— 构造期 FOldHookFormMouseMove/MouseDown 均为 nil,
    Assigned 恒为 False, 原"恢复旧钩子"分支永不执行(且随后又显式置 nil, 自相矛盾) }
  FOldHookFormKeyDown := nil;
  FOldHookFormMouseDown := nil;
  FOldHookFormMouseMove := nil;
end;

destructor TZhiYuanPlug.Destroy;
begin
  ThreadStop;
  HooksRemove;
  SubclassRemove;
  if FStopEvent <> 0 then begin CloseHandle(FStopEvent); FStopEvent := 0; end;
  inherited Destroy;
end;

{ -------- 子类化(经典 GWLP_WNDPROC / GWLP_USERDATA) -------- }
procedure TZhiYuanPlug.SubclassInstall;
var
  pvNew: Pointer;
  lpNew: LONG_PTR;
begin
  if (FMainWnd = 0) or Assigned(FOldMainProc) then Exit;
  SetLastError(0);
  SetWindowLongPtr(FMainWnd, GWLP_USERDATA, LONG_PTR(Pointer(Self)));
  pvNew := @_FlatMainProc;
  lpNew := LONG_PTR(pvNew);
  FOldMainProc := TFNWndProc(SetWindowLongPtr(FMainWnd, GWLP_WNDPROC, lpNew));
end;

procedure TZhiYuanPlug.SubclassRemove;
var
  pvOld: Pointer;
  lpOld: LONG_PTR;
begin
  if (FMainWnd = 0) or not Assigned(FOldMainProc) then Exit;
  pvOld := @FOldMainProc;
  lpOld := LONG_PTR(PPointer(pvOld)^);
  SetWindowLongPtr(FMainWnd, GWLP_WNDPROC, lpOld);
  SetWindowLongPtr(FMainWnd, GWLP_USERDATA, 0);
  FOldMainProc := nil;
end;

function TZhiYuanPlug.DoSubclass(hw:HWND; uMsg:UINT; wp:WPARAM; lp:LPARAM):LRESULT;
begin
  case uMsg of
    { ===== 键盘热键观察 / 拦截 =====
      OnHotKey 内部已硬守卫: F1..F12 一律不拦截(False), 仅识别Ctrl+Alt+字母组合
      所以即便用户按 F12 开内挂, OnHotKey直接返回False, 完整交给 FOldMainProc(引擎) }
    { v3.1: 面板跟随定时器(找内挂窗口+定位) }
    WM_TIMER:
      begin
        if WPARAM(wp) = 7932 then
        begin
          BotPanelTick;
          Result := 0;
          Exit;
        end;
        { HUD be-attacked scan: main-thread 1000ms timer (v1.4.20), NOT in render hook (breaks rendering) }
        if WPARAM(wp) = 7933 then
        begin
          SdkMainThreadScan;  { unified main-thread ActorList scan }
          Result := 0;
          Exit;
        end;
      end;
    WM_KEYDOWN, WM_SYSKEYDOWN:
      begin
        { ? F12: 不拦截, 只是让B计划立刻扫一次(比等定时器到点快0.3~1秒) }
        if WPARAM(wp) = VK_F12 then
          BotPanelBindHwnd(hw);
          BotPanelToggle;

        if OnHotKey(uMsg, wp, lp) then begin Result := 0; Exit; end;
      end;
    { HUD 优先用 HookDrawScene3 引擎绘制钩子(比WM_PAINT更准确), 这里仅保留兜底 }
  end;
  Result := CallWindowProc(FOldMainProc, hw, uMsg, wp, lp);
end;

{ ----- 晚加载/手动兜底: 手动把 hw 当主窗口跑一遍完整初始化 ----- }
procedure TZhiYuanPlug.ManualInitFromHandle(hw: HWND);
begin
  if (FInited) or (hw = 0) or (not IsWindow(hw)) then Exit;
  FMainWnd := hw;

  SubclassInstall;

  try
    ThreadStart;
    FWorking := True;
    FInited  := True;
  except
    on E: Exception do WriteLog('[Fallback] ThreadStart exception: ' + E.Message);
  end;

  SetHotkeysReady(True);
  DebugLog('[Fallback] ManualInitFromHandle(hw=%d) OK', [hw]);
end;

{ -------- v1.4.42: 网络消息解码钩子 — 截M2 SysMsg文本(记录确认, 全链最快路径) -------- }
procedure _DecodeFeed(DefMsg: ClientType.pTDefaultMessage; sData: PChar; const chan: string);
var
  pa, pAt: PAnsiChar;
  len, wlen, k, scanMax: Integer;
  wbuf: string;
  hex: string;
  n, len2: Integer; dec, decHex: string; decbuf: array[0..255] of AnsiChar;
begin
  try
    if DefMsg = nil then Exit;
    { v2.1.6: SM_STRUCK(被击中回执) -> 输出证据。被击=自己(怪打我)在NotifyStruckIfNotSelf内排除;
      走位/待机零误报, 空砍够不着的怪服务端不下发。uCruise第5段读LastMonStruckTick }
    if DefMsg.wIdent = ClientType.SM_STRUCK then
      NotifyStruckIfNotSelf(DefMsg.nRecog);
    { v2.1.7: 切图消息即时冻结。SM_NEWMAP/SM_CHANGEMAP到达 = 真实切图时刻,
      主线程(消息钩)ForceEngineBusy(2500)精确覆盖ActorList重建窗, 并截断
      发切图命令时预留的长冻结。原方案靠Worker缓存链检测换图, 滞后1-1.5秒
      且检测块被冻结挡住(SafeReadPlayer=False提前Exit), 恢复被拖到5-6秒;
      现在冻结起点精确, uCruise快速通道冻结期即可确认+重arm, 恢复约2.5秒。 }
    if (DefMsg.wIdent = ClientType.SM_NEWMAP) or (DefMsg.wIdent = ClientType.SM_CHANGEMAP) then
    begin
      ForceEngineBusy(2500);
      hex := ''; dec := ''; decHex := ''; len2 := 0; n := 0;
      if sData <> nil then
      begin
        len2 := lstrlenA(PAnsiChar(sData));
        if len2 > 63 then len2 := 63;
        for k := 0 to len2 - 1 do
          hex := hex + IntToHex(Byte((PAnsiChar(sData) + k)^), 2) + ' ';
        if (len2 > 0) and Assigned(@GameAPI.DecodeBuffer) then
        try
          FillChar(decbuf, SizeOf(decbuf), 0);
          n := GameAPI.DecodeBuffer(PChar(sData), len2, PChar(Pointer(@decbuf[0])));
          if (n > 0) and (n <= 128) then
          begin
            for k := 0 to n - 1 do
              decHex := decHex + IntToHex(Byte(decbuf[k]), 2) + ' ';
            wlen := MultiByteToWideChar(936, 0, @decbuf[0], n, nil, 0);
            if wlen > 0 then
            begin
              SetLength(dec, wlen);
              MultiByteToWideChar(936, 0, @decbuf[0], n, PChar(dec), wlen);
            end;
          end;
        except
        end;
      end;
      if dec <> '' then CruiseNoteMapKey(dec);
      DebugLog('[MapPkt] ident=%d len=%d hex=%s', [DefMsg.wIdent, len2, hex]);
      DebugLog('[MapPkt]   dec n=%d bytes=%s text=[%s]', [n, decHex, dec]);
    end;
    if sData = nil then Exit;
    pa := PAnsiChar(sData);                        { 引擎侧为GBK字节(旧Delphi AnsiChar) }
    if pa^ = #0 then Exit;
    len := lstrlenA(pa);
    if len < 4 then Exit;
    { 预滤放宽 — 消息前可能带颜色/类型前缀字节, 在前24字节内搜'[' }
    pAt := nil;
    scanMax := len;
    if scanMax > 24 then scanMax := 24;
    for k := 0 to scanMax - 1 do
      if (pa + k)^ = '[' then begin pAt := pa + k; Break; end;
    if pAt = nil then Exit;
    len := len - Integer(pAt - pa);
    if len < 8 then Exit;
    wlen := MultiByteToWideChar(936, 0, pAt, len, nil, 0);
    if wlen <= 0 then Exit;
    SetLength(wbuf, wlen);
    MultiByteToWideChar(936, 0, pAt, len, PChar(wbuf), wlen);
    CruiseRecMsgText(wbuf);                        { 喂给记录确认状态机 }
  except
  end;
end;

{ v1.4.43: 三个钩子变体全挂 — 官方Demo用Stop变体截SM_NEWMAP, 用户商店插件用主变体; }
{ 实测主变体在本引擎上不响(v1.4.42日志无RecMsg), Start/Stop补上, 反正状态机幂等 }
procedure PlugDecodeMessagePacket(DefMsg: ClientType.pTDefaultMessage; sData: PChar); stdcall;
begin
  if Assigned(g_Plug) and Assigned(g_Plug.FOldHookDecodeMsg) then
    g_Plug.FOldHookDecodeMsg(DefMsg, sData);
  _DecodeFeed(DefMsg, sData, 'M');
end;

procedure PlugDecodeMessagePacketStart(DefMsg: ClientType.pTDefaultMessage; sData: PChar); stdcall;
begin
  if Assigned(g_Plug) and Assigned(g_Plug.FOldHookDecodeMsgStart) then
    g_Plug.FOldHookDecodeMsgStart(DefMsg, sData);
  _DecodeFeed(DefMsg, sData, 'S');
end;

procedure PlugDecodeMessagePacketStop(DefMsg: ClientType.pTDefaultMessage; sData: PChar); stdcall;
begin
  if Assigned(g_Plug) and Assigned(g_Plug.FOldHookDecodeMsgStop) then
    g_Plug.FOldHookDecodeMsgStop(DefMsg, sData);
  _DecodeFeed(DefMsg, sData, 'T');
end;

{ -------- DrawScene3 render hook: HUD overlay only (no heavy work here!) -------- }
{ ===== v3.2.0: 新版 HUD 面板配色与尺寸 (Delphi TColor = $00BBGGRR: 低位 R / 高位 B) ===== }
const
  HUD_W      = 296;   { 面板宽度 }
  HUD_TOPH   = 26;    { 顶栏高度 }
  HUD_PAD    = 11;    { 内容左右内边距 }
  HUD_LBLW   = 48;    { 信息标签列宽 }
  HUD_LINEH  = 20;    { 信息行高 }
  HUD_BTN    = 21;    { 顶栏按钮边长 }
  HUD_BTNGAP = 4;
  HUD_EDGE   = 12;    { 面板距屏幕右缘 }

  HC_PANEL   = $1C150D;  { 面板底 }
  HC_PANEL_W = $100F16;  { 面板底(警戒) }
  HC_TOP     = $46361D;  { 顶栏 }
  HC_TOP_W   = $262A7A;  { 顶栏(警戒) }
  HC_BORDER  = $A08C5C;  { 描边 }
  HC_BORD_W  = $5A78D6;  { 描边(警戒) }
  HC_TITLE   = $EEE4CF;  { 标题文字 }
  HC_STATE   = $C5D14F;  { 状态大字(常态) }
  HC_STATE_W = $8181FC;  { 状态大字(警戒) }
  HC_LBL     = $AB997A;  { 标签(常态) }
  HC_LBL_W   = $7E85B8;  { 标签(警戒) }
  HC_VAL     = $F0E9DC;  { 值(常态) }
  HC_VAL_W   = $D6DCFF;  { 值(警戒) }
  HC_HL      = $DAC85B;  { 高亮: 地图名 }
  HC_ORANGE  = $3689ED;  { 倒计时橙 }
  HC_WHITE   = $FFFFFF;
  HC_BLACK   = $000000;
  HC_HP1     = $4A4AD1;  HC_HP2 = $8080F0;   { HP 渐变 }
  HC_MP1     = $C4823B;  HC_MP2 = $EDB363;   { MP 渐变 }

procedure PlugDrawScene3; stdcall;
var
  bh: TBotHud;
  ch: TCruiseHud;
  font: THGEFont;
  n, i: Integer;
  hudX, hudY, hudW, panelH, yy: Integer;
  barL, barR, tw: Integer;
  hpPct, mpPct, hpTh, mpTh: Integer;
  hh, mm2, ss: DWORD;
  stateTxt, s: string;
  rc: ClientType.TRect;
  danger, hpLow, mpLow: Boolean;
  colPanel, colTop, colBorder, colLbl, colVal, colState: TColor;

  { ---- 局部绘制辅助 (全部走 DrawAPI, 不依赖引擎外的绘制库) ---- }

  { 半透明填充矩形 }
  procedure FillA(const R: ClientType.TRect; C: TColor; A: Byte);
  begin
    if Assigned(DrawAPI.FillRectAlpha) then
      DrawAPI.FillRectAlpha(R, C, A, 0);
  end;

  { 按钮半透明底 }
  procedure BtnBg(const R: ClientType.TRect);
  begin
    FillA(R, HC_WHITE, 22);
  end;

  { 水平渐变: 用多段色块插值实现。
    不用 FillTri —— 因为无法在真机验证引擎的三顶点插值行为,
    多段色块是必定生效的做法, 12 段肉眼无接缝。 }
  procedure HGrad(const R: ClientType.TRect; C1, C2: TColor; Steps: Integer);
  var
    k, x1, x2: Integer;
    t: Single;
    r1, g1, b1, r2, g2, b2, cr, cg, cb: Integer;
    seg: ClientType.TRect;
  begin
    if (R.Right <= R.Left) or (R.Bottom <= R.Top) or (Steps < 2) then Exit;
    r1 := C1 and $FF;        g1 := (C1 shr 8) and $FF;  b1 := (C1 shr 16) and $FF;
    r2 := C2 and $FF;        g2 := (C2 shr 8) and $FF;  b2 := (C2 shr 16) and $FF;
    for k := 0 to Steps - 1 do
    begin
      t  := k / (Steps - 1);
      cr := Round(r1 + (r2 - r1) * t);
      cg := Round(g1 + (g2 - g1) * t);
      cb := Round(b1 + (b2 - b1) * t);
      x1 := R.Left + (R.Right - R.Left) * k div Steps;
      x2 := R.Left + (R.Right - R.Left) * (k + 1) div Steps;
      if x2 <= x1 then Continue;
      seg := R;
      seg.Left := x1;
      seg.Right := x2;
      FillA(seg, (cb shl 16) or (cg shl 8) or cr, 255);
    end;
  end;

  { 普通文字 }
  procedure Txt(const S: string; X, Y: Integer; C: TColor);
  begin
    if Assigned(DrawAPI.TextOut) then
      DrawAPI.TextOut(font, X, Y, PChar(PAnsiChar(AnsiString(S))), C, 0);
  end;

  { 描边文字 (浅底/渐变底上保证可读) }
  procedure TxtB(const S: string; X, Y: Integer; FC, BC: TColor);
  begin
    if Assigned(DrawAPI.BoldTextOut) then
      DrawAPI.BoldTextOut(font, X, Y, PChar(PAnsiChar(AnsiString(S))), FC, BC)
    else
      Txt(S, X, Y, FC);
  end;

  { 文字宽度 (拿不到就按 7px/字符估算) }
  function HudTW(const S: string): Integer;
  begin
    if Assigned(DrawAPI.TextWidth) then
      Result := DrawAPI.TextWidth(font, PChar(PAnsiChar(AnsiString(S))))
    else
      Result := Length(S) * 7;
  end;

  { 进度条: 底槽 + 渐变填充 + 阈值刻度线 + 条内数值 + 低值描边 }
  procedure DrawBar(const R: ClientType.TRect; Pct, ThreshPct: Integer;
    C1, C2: TColor; const NumTxt: string; IsLow: Boolean);
  var
    fill, mk: ClientType.TRect;
    kx: Integer;
  begin
    FillA(R, HC_WHITE, 26);                       { 底槽 rgba(255,255,255,0.10) }
    if Pct > 0 then
    begin
      fill := R;
      fill.Right := R.Left + (R.Right - R.Left) * Pct div 100;
      if fill.Right <= fill.Left then fill.Right := fill.Left + 1;
      HGrad(fill, C1, C2, 12);
    end;
    { 回城阈值刻度线 }
    if (ThreshPct > 0) and (ThreshPct < 100) then
    begin
      kx := R.Left + (R.Right - R.Left) * ThreshPct div 100;
      mk := R;
      mk.Left := kx;
      mk.Right := kx + 1;
      FillA(mk, HC_WHITE, 200);
    end;
    { 条内精确数值 (白字黑描边) }
    if NumTxt <> '' then
      TxtB(NumTxt, R.Left + 6, R.Top + 1, HC_WHITE, HC_BLACK);
    { 跌破阈值: 条体描红边 }
    if IsLow and Assigned(DrawAPI.FrameRect) then
      DrawAPI.FrameRect(R, HC_STATE_W, 0);
  end;

begin
  { chain old hook first }
  if Assigned(g_Plug) and Assigned(g_Plug.FOldHookDrawScene3) then
    g_Plug.FOldHookDrawScene3();

  { v1.4.42: 记录两阶段轮询(游戏线程): M2回复/2s超时 -> 落槽 + 面板刷新 }
  CruiseRecPoll;
  if CruiseRecTakeDirty then RefreshCruiseUI;

  { HUD overlay: 新版面板, 每帧重绘 }
  if not ShowHud then Exit;
  if (not Assigned(DrawAPI.CurrentFont)) or (not Assigned(DrawAPI.TextOut)) then Exit;
  bh := BotHudSnapshot;
  ch := CruiseHud;
  if (not bh.BotOn) and (not ch.Active) then Exit;

  font := DrawAPI.CurrentFont();
  if font = nil then Exit;

  { ---- 状态文本 ---- }
  case ch.TownState of
    1: stateTxt := '回城中';
    2: stateTxt := '恢复中';
    3: stateTxt := Format('CD等待%ds', [ch.TownCdSec]);
    else stateTxt := '战斗中';
  end;
  if not bh.Alive then stateTxt := '死亡复活'
  else if bh.Beatk then stateTxt := '被攻击 · 反击中';

  ss := bh.SessionMs div 1000;
  hh := ss div 3600;  mm2 := (ss mod 3600) div 60;  ss := ss mod 60;

  if bh.MaxHP > 0 then hpPct := bh.HP * 100 div bh.MaxHP else hpPct := 0;
  if bh.MaxMP > 0 then mpPct := bh.MP * 100 div bh.MaxMP else mpPct := 0;

  hpTh := Round(HpThreshold * 100);
  mpTh := Round(MpThreshold * 100);
  hpLow := (bh.MaxHP > 0) and (hpPct <= hpTh);
  mpLow := (bh.MaxMP > 0) and (mpPct <= mpTh);

  { ---- 危险态: 死亡 / 被攻击 / 跌破回城阈值 -> 整面板转警戒红 ---- }
  danger := (not bh.Alive) or bh.Beatk or hpLow or mpLow;

  if danger then
  begin
    colPanel := HC_PANEL_W;  colTop := HC_TOP_W;  colBorder := HC_BORD_W;
    colLbl := HC_LBL_W;      colVal := HC_VAL_W;  colState := HC_STATE_W;
  end
  else
  begin
    colPanel := HC_PANEL;    colTop := HC_TOP;    colBorder := HC_BORDER;
    colLbl := HC_LBL;        colVal := HC_VAL;    colState := HC_STATE;
  end;

  { ---- 信息行数(决定面板高度) ---- }
  n := 0;
  if ch.MapName <> '' then Inc(n);                                            { 地图 }
  if ch.Active and (ch.TargetMap <> '') and (ch.MapLeftSec >= 0) then Inc(n);  { 换图 }
  Inc(n);                                                                     { 周围(常显) }
  if ch.Active and (not ch.IdleNoAtkOn) then Inc(n);                          { 怪物 }
  if ch.NoAtkLeftSec >= 0 then Inc(n);                                        { 无攻飞 }
  if ch.PlayerAvoidLeftSec >= 0 then Inc(n);   { v3: 有人随机CD行 }

  { ---- 尺寸与位置: 屏幕右侧垂直居中 ---- }
  hudW := HUD_W;
  if hudW > g_ScrW - 8 then hudW := g_ScrW - 8;

  if g_HudCollapsed then
    panelH := HUD_TOPH
  else
    panelH := HUD_TOPH + 8 + 18 + 9 + 15 + 5 + 15 + 9 + 1 + 8 + n * HUD_LINEH + 11;

  hudX := g_ScrW - hudW - HUD_EDGE;
  if hudX < 8 then hudX := 8;
  hudY := (g_ScrH - panelH) div 2;
  if hudY < 80 then hudY := 80;
  if hudY + panelH > g_ScrH - 8 then hudY := g_ScrH - 8 - panelH;
  if hudY < 0 then hudY := 0;

  g_HudPanelRc.Left := hudX;            g_HudPanelRc.Top := hudY;
  g_HudPanelRc.Right := hudX + hudW;    g_HudPanelRc.Bottom := hudY + panelH;

  { === 1. 面板底 === }
  rc := g_HudPanelRc;
  FillA(rc, colPanel, 220);

  { === 2. 顶栏 === }
  rc.Left := hudX;                        rc.Top := hudY;
  rc.Right := hudX + hudW;                rc.Bottom := hudY + HUD_TOPH;
  FillA(rc, colTop, 240);

  { === 3. 状态灯 === }
  if Assigned(DrawAPI.Circle) then
    DrawAPI.Circle(hudX + 13, hudY + 13, 4, colState, True, 0);

  { === 4. 标题 === }
  Txt('擎天巡航', hudX + 23, hudY + 6, HC_TITLE);

  { === 5. 顶栏按钮: 折叠(最右) + 停止(其左) === }
  g_HudFoldBtn.Left := hudX + hudW - 6 - HUD_BTN;
  g_HudFoldBtn.Top := hudY + (HUD_TOPH - HUD_BTN) div 2;
  g_HudFoldBtn.Right := g_HudFoldBtn.Left + HUD_BTN;
  g_HudFoldBtn.Bottom := g_HudFoldBtn.Top + HUD_BTN;

  g_HudStopBtn.Left := g_HudFoldBtn.Left - HUD_BTNGAP - HUD_BTN;
  g_HudStopBtn.Top := g_HudFoldBtn.Top;
  g_HudStopBtn.Right := g_HudStopBtn.Left + HUD_BTN;
  g_HudStopBtn.Bottom := g_HudStopBtn.Top + HUD_BTN;

  { 停止按钮: 半透明底 + 橙色方块 }
  BtnBg(g_HudStopBtn);
  rc.Left := g_HudStopBtn.Left + 7;    rc.Top := g_HudStopBtn.Top + 7;
  rc.Right := rc.Left + 8;             rc.Bottom := rc.Top + 8;
  FillA(rc, HC_ORANGE, 235);

  { 折叠按钮: 半透明底 + 图标(展开态=三条横线, 折叠态=向下箭头) }
  BtnBg(g_HudFoldBtn);
  if g_HudCollapsed then
  begin
    rc.Left := g_HudFoldBtn.Left + 6;    rc.Top := g_HudFoldBtn.Top + 8;
    rc.Right := g_HudFoldBtn.Left + 15;  rc.Bottom := rc.Top + 1;
    FillA(rc, HC_TITLE, 235);
    rc.Left := g_HudFoldBtn.Left + 7;    rc.Top := g_HudFoldBtn.Top + 10;
    rc.Right := g_HudFoldBtn.Left + 14;  rc.Bottom := rc.Top + 1;
    FillA(rc, HC_TITLE, 235);
    rc.Left := g_HudFoldBtn.Left + 8;    rc.Top := g_HudFoldBtn.Top + 12;
    rc.Right := g_HudFoldBtn.Left + 13;  rc.Bottom := rc.Top + 1;
    FillA(rc, HC_TITLE, 235);
  end
  else
  begin
    for i := 0 to 2 do
    begin
      rc.Left := g_HudFoldBtn.Left + 6;    rc.Right := g_HudFoldBtn.Left + 15;
      rc.Top := g_HudFoldBtn.Top + 7 + i * 3;
      rc.Bottom := rc.Top + 1;
      FillA(rc, HC_TITLE, 225);
    end;
  end;

  { === 6. 折叠态: 一行摘要后收工 === }
  if g_HudCollapsed then
  begin
    s := Format('%s · %d%%', [stateTxt, hpPct]);
    Txt(s, g_HudStopBtn.Left - 10 - HudTW(s), hudY + 6, colVal);
    Exit;
  end;

  { === 7. 状态大字 + 计时 === }
  yy := hudY + HUD_TOPH + 8;
  TxtB(stateTxt, hudX + HUD_PAD, yy, colState, HC_BLACK);

  s := Format('%.2d:%.2d:%.2d', [hh, mm2, ss]);
  Txt(s, hudX + hudW - HUD_PAD - HudTW(s), yy + 3, colLbl);

  { === 8. HP / MP 条 === }
  barL := hudX + HUD_PAD + 27;
  barR := hudX + hudW - HUD_PAD - 41;
  if barR <= barL + 20 then barR := barL + 20;

  yy := hudY + HUD_TOPH + 8 + 18 + 9;
  Txt('HP', hudX + HUD_PAD, yy + 2, colLbl);
  rc.Left := barL;  rc.Top := yy;  rc.Right := barR;  rc.Bottom := yy + 15;
  DrawBar(rc, hpPct, hpTh, HC_HP1, HC_HP2,
    Format('%d/%d', [bh.HP, bh.MaxHP]), hpLow);
  s := Format('%d%%', [hpPct]);
  Txt(s, hudX + hudW - HUD_PAD - HudTW(s), yy + 2, colVal);

  yy := yy + 15 + 5;
  Txt('MP', hudX + HUD_PAD, yy + 2, colLbl);
  rc.Left := barL;  rc.Top := yy;  rc.Right := barR;  rc.Bottom := yy + 15;
  DrawBar(rc, mpPct, mpTh, HC_MP1, HC_MP2,
    Format('%d/%d', [bh.MP, bh.MaxMP]), mpLow);
  s := Format('%d%%', [mpPct]);
  Txt(s, hudX + hudW - HUD_PAD - HudTW(s), yy + 2, colVal);

  { === 9. 分隔线 === }
  yy := hudY + HUD_TOPH + 8 + 18 + 9 + 15 + 5 + 15 + 9;
  rc.Left := hudX + HUD_PAD;                rc.Top := yy;
  rc.Right := hudX + hudW - HUD_PAD;        rc.Bottom := yy + 1;
  FillA(rc, HC_WHITE, 40);

  { === 10. 信息区 === }
  yy := yy + 9;

  { 地图 }
  if ch.MapName <> '' then
  begin
    s := ch.MapName;
    if ch.Active then s := s + Format(' [%d/%d]', [ch.Slot, ch.SlotMax]);
    Txt('地图', hudX + HUD_PAD, yy, colLbl);
    Txt(s, hudX + HUD_PAD + HUD_LBLW, yy, HC_HL);
    Inc(yy, HUD_LINEH);
  end;

  { 换图: 有目标地图才显示 }
  if ch.Active and (ch.TargetMap <> '') and (ch.MapLeftSec >= 0) then
  begin
    Txt('换图', hudX + HUD_PAD, yy, HC_ORANGE);
    Txt(Format('%s  剩 %d 秒', [ch.TargetMap, ch.MapLeftSec]),
      hudX + HUD_PAD + HUD_LBLW, yy, HC_ORANGE);
    Inc(yy, HUD_LINEH);
  end;

  { 周围: 常显 }
  if ch.NearestPl > 0 then s := Format('有人 %dpx', [ch.NearestPl])
  else s := '无人';
  Txt('周围', hudX + HUD_PAD, yy, colLbl);
  Txt(s, hudX + HUD_PAD + HUD_LBLW, yy, colVal);
  Inc(yy, HUD_LINEH);

  { 怪物 / 无攻飞 —— 互斥: 开了无攻随机就不显示有怪没怪 }
  if ch.Active and (not ch.IdleNoAtkOn) then
  begin
    if ch.NoMonLeftSec >= 0 then
    begin
      Txt('怪物', hudX + HUD_PAD, yy, HC_ORANGE);
      Txt(Format('无怪 · 剩 %d 秒', [ch.NoMonLeftSec]),
        hudX + HUD_PAD + HUD_LBLW, yy, HC_ORANGE);
    end
    else
    begin
      Txt('怪物', hudX + HUD_PAD, yy, colLbl);
      Txt('有怪', hudX + HUD_PAD + HUD_LBLW, yy, colVal);
    end;
    Inc(yy, HUD_LINEH);
  end;

  if ch.NoAtkLeftSec >= 0 then
  begin
    Txt('无攻飞', hudX + HUD_PAD, yy, HC_ORANGE);
    Txt(Format('还剩 %d / 10 秒', [ch.NoAtkLeftSec]),
      hudX + HUD_PAD + HUD_LBLW, yy, HC_ORANGE);
    Inc(yy, HUD_LINEH);
  end;

  { === 11. 顶栏底部分隔 + 面板外描边 === }
  { v3: 有人随机 CD 剩余 }
  if ch.PlayerAvoidLeftSec >= 0 then
  begin
    Txt('有人随机', hudX + HUD_PAD, yy, HC_ORANGE);
    Txt(Format('CD 剩余 %d 秒', [ch.PlayerAvoidLeftSec]),
      hudX + HUD_PAD + HUD_LBLW, yy, HC_ORANGE);
    Inc(yy, HUD_LINEH);
  end;

  rc.Left := hudX;                          rc.Top := hudY + HUD_TOPH - 1;
  rc.Right := hudX + hudW;                  rc.Bottom := hudY + HUD_TOPH;
  FillA(rc, HC_WHITE, 30);

  if Assigned(DrawAPI.FrameRect) then
  begin
    rc := g_HudPanelRc;
    DrawAPI.FrameRect(rc, colBorder, 0);
  end;
end;

procedure PlugFormKeyDown(Sender: TObject; var Key: Word; Shift: ClientType.TShiftState); stdcall;
var
  blocked: Boolean;
  wp: WPARAM;
begin
  { 先走SimInput.OnHotKey(用VK映射成WM_KEYDOWN式调用), 若拦截则把Key:=0 }
  blocked := False;
  wp := WPARAM(Key);
  if OnHotKey(WM_KEYDOWN, wp, 0) then begin Key := 0; blocked := True; end;
  { 未拦截, 链原钩子 }
  if (not blocked) and Assigned(g_Plug) and Assigned(g_Plug.FOldHookFormKeyDown) then
    g_Plug.FOldHookFormKeyDown(Sender, Key, Shift);
end;


{ -------- v3.0: HUD panel mouse hooks -------- }
procedure PlugFormMouseDown(Sender: TObject; Button: ClientType.TMouseButton;
  Shift: ClientType.TShiftState; X, Y: Integer); stdcall;
begin
  { v3.2.0: HUD 折叠/展开按钮命中 }
  if (Button = mbLeft) and (g_HudFoldBtn.Right > g_HudFoldBtn.Left) and
     (X >= g_HudFoldBtn.Left) and (X <= g_HudFoldBtn.Right) and
     (Y >= g_HudFoldBtn.Top) and (Y <= g_HudFoldBtn.Bottom) then
  begin
    g_HudCollapsed := not g_HudCollapsed;
    Exit;   { 吞掉本次点击, 不转发引擎 }
  end;

  { v3.2.0: 折叠态下点标题条任意位置 = 原地展开 }
  if g_HudCollapsed and (Button = mbLeft) and
     (g_HudPanelRc.Right > g_HudPanelRc.Left) and
     (X >= g_HudPanelRc.Left) and (X <= g_HudPanelRc.Right) and
     (Y >= g_HudPanelRc.Top) and (Y <= g_HudPanelRc.Bottom) then
  begin
    g_HudCollapsed := False;
    Exit;
  end;

  { v1.4.17: HUD"停止挂机"按钮命中(仅左键; 按钮区非空=HUD在显示) }
  if (Button = mbLeft) and (g_HudStopBtn.Right > g_HudStopBtn.Left) and
     (X >= g_HudStopBtn.Left) and (X <= g_HudStopBtn.Right) and
     (Y >= g_HudStopBtn.Top) and (Y <= g_HudStopBtn.Bottom) then
  begin
    CruiseStop;   { v1.4.18: 停止=停巡航(内部BotCruiseOff+@ZYAUTOPLAY 0) }
    Exit;   { 吞掉本次点击, 不转发引擎 }
  end;
  if BotPanelVisible then
    BotPanelMouseDown(X, Y);
  if Assigned(g_Plug) and Assigned(g_Plug.FOldHookFormMouseDown) then
    g_Plug.FOldHookFormMouseDown(Sender, Button, Shift, X, Y);
end;

procedure PlugFormMouseMove(Sender: TObject; Shift: ClientType.TShiftState; X, Y: Integer); stdcall;
begin
  if BotPanelVisible then
    BotPanelMouseMove(X, Y);
  if Assigned(g_Plug) and Assigned(g_Plug.FOldHookFormMouseMove) then
    g_Plug.FOldHookFormMouseMove(Sender, Shift, X, Y);
end;
{ -------- 引擎初始化回调(和proj5 AcHookInitialize 同手法, 链式转发) -------- }
procedure PlugInitialize(Handle: THandle; FirstInit: Boolean; WindowMode: Boolean;
  ScreenWidth, ScreenHeight: Word; ClientVersion: TClientVersion); stdcall;
begin
  VMProtectBeginMutation('proj5bot.uBotBridge.PlugInitialize');
  try
  { 1) 记主窗口句柄(只在FirstInit或之前未取到时初始化) }
  if Assigned(g_Plug) and (g_Plug.FMainWnd = 0) and IsWindow(Handle) then
  begin
    g_Plug.FMainWnd := Handle;

    { 2) 子类化主窗口(截键盘/必要消息) }
    g_Plug.SubclassInstall;

    { 3) A计划: 引擎自动调扩页导出(P1~P8, 共28个函数名, uDxPlugPage里已导出).
         如果引擎不调 -> B计划兜底:
         1秒轮询+F12触发DxControl树找PageControl,找到手动插t_TabSheet=智能挂机 }
    try
      g_ScrW := ScreenWidth;  g_ScrH := ScreenHeight;   { v1.4.39: 存屏幕尺寸 }
      BotPanelBindHwnd(Handle);
      BotPanelSetScreen(ScreenWidth, ScreenHeight);
    except
    end;

    { 5) 热键开闸(之前所有按键直透引擎, 我们一律不拦) }
    try
      SetHotkeysReady(True);
    { v1.4.20: main-thread unified ActorList scan (1000ms, 降频省资源; 冷却均秒级无影响). }
    SetTimer(Handle, 7933, 1000, nil);
    { v1.4.13 CRITICAL FIX: normal path never started the Worker thread (fallback exits
      when FMainWnd set by PlugInitialize) => cruise logic totally dead. Start it here. }
    if (not g_Plug.FInited) then
    begin
      try
        g_Plug.ThreadStart;
        g_Plug.FWorking := True;
        g_Plug.FInited  := True;
        DebugLog('[Init] Worker thread started (normal path)');
      except
        on E: Exception do WriteLog('[Init] Worker start fail: ' + E.Message);
      end;
    end;
    except end;

    DebugLog(Format('PlugInitialize OK MainWnd=%d FirstInit=%d %dx%d',
      [Handle, Ord(FirstInit), ScreenWidth, ScreenHeight]));
  end;

  { 6) 链原钩子(绝不截断引擎行为) }
  if Assigned(g_Plug) and Assigned(g_Plug.FOldHookInitialize) then
    g_Plug.FOldHookInitialize(Handle, FirstInit, WindowMode,
      ScreenWidth, ScreenHeight, ClientVersion);
  finally
    VMProtectEnd;
  end;
end;

{ ======= 子类化入口: 极端情况(userdata=nil 或 g_Plug未就绪)下必须走 FOldMainProc, 绝不能DefWindowProc吞引擎原生消息 ======= }
function _FlatMainProc(hw:HWND; uMsg:UINT; wp:WPARAM; lp:LPARAM):LRESULT; stdcall;
var
  selfPtr: Pointer;
begin
  selfPtr := Pointer(GetWindowLongPtr(hw, GWLP_USERDATA));

  if (selfPtr = nil) or (g_Plug = nil) then
  begin
    { ??  正常情况下子类化成功后 g_Plug.FOldMainProc 非空 → CallWindowProc 转发给引擎原生窗口过程
      只有在"子类化了但GWLP_USERDATA没写进去"或 "g_Plug 被释放但子类化钩子残留" 这种极罕见窗口,
      才会落到 DefWindowProc() 作为保险. }
    if Assigned(g_Plug) and Assigned(g_Plug.FOldMainProc) then
      Result := CallWindowProc(g_Plug.FOldMainProc, hw, uMsg, wp, lp)
    else
      Result := DefWindowProc(hw, uMsg, wp, lp);
    Exit;
  end;
  Result := g_Plug.DoSubclass(hw, uMsg, wp, lp);
end;

{ -------- 安装/卸载引擎 HookAPI 链式钩子 -------- }
procedure TZhiYuanPlug.HooksInstall;
begin
  { 1. HookInitialize -> 拿引擎主窗口句柄 }
  if Assigned(HookAPI.SetHookInitialize) then
  begin
    FOldHookInitialize := HookAPI.GetHookInitialize();
    HookAPI.SetHookInitialize(@PlugInitialize);
  end;

  { 2. HookDrawScene3 -> 场景绘制完后画HUD }
  if Assigned(HookAPI.SetHookDrawScene3) then
  begin
    FOldHookDrawScene3 := HookAPI.GetHookDrawScene3();
    HookAPI.SetHookDrawScene3(@PlugDrawScene3);
  end;

  { 2.5 v1.4.42: HookDecodeMessagePacket -> 截M2 SysMsg回复(@ZYRECCHK记录确认) }
  if Assigned(HookAPI.SetHookDecodeMessagePacket) then
  begin
    FOldHookDecodeMsg := HookAPI.GetHookDecodeMessagePacket();
    HookAPI.SetHookDecodeMessagePacket(@PlugDecodeMessagePacket);
  end;
  if Assigned(HookAPI.SetHookDecodeMessagePacketStart) then
  begin
    FOldHookDecodeMsgStart := HookAPI.GetHookDecodeMessagePacketStart();
    HookAPI.SetHookDecodeMessagePacketStart(@PlugDecodeMessagePacketStart);
  end;
  if Assigned(HookAPI.SetHookDecodeMessagePacketStop) then
  begin
    FOldHookDecodeMsgStop := HookAPI.GetHookDecodeMessagePacketStop();
    HookAPI.SetHookDecodeMessagePacketStop(@PlugDecodeMessagePacketStop);
  end;

  { 3. HookFormKeyDown -> 引擎键盘按键(和子类化是双通道, 优先Engine那边拦截热键) }
  if Assigned(HookAPI.SetHookFormKeyDown) then
  begin
    FOldHookFormKeyDown := HookAPI.GetHookFormKeyDown();
    HookAPI.SetHookFormKeyDown(@PlugFormKeyDown);
  end;

  if Assigned(HookAPI.SetHookFormMouseDown) then
  begin
    FOldHookFormMouseDown := HookAPI.GetHookFormMouseDown();
    HookAPI.SetHookFormMouseDown(@PlugFormMouseDown);
  end;

  if Assigned(HookAPI.SetHookFormMouseMove) then
  begin
    FOldHookFormMouseMove := HookAPI.GetHookFormMouseMove();
    HookAPI.SetHookFormMouseMove(@PlugFormMouseMove);
  end;
end;

procedure TZhiYuanPlug.HooksRemove;
begin
  { 按安装反序恢复原钩子(若引擎已卸载我们就不要二次调) }
  try
    if Assigned(FOldHookFormKeyDown) and Assigned(HookAPI.SetHookFormKeyDown) then
      HookAPI.SetHookFormKeyDown(FOldHookFormKeyDown);
  except end;
  try
    if Assigned(FOldHookDrawScene3) and Assigned(HookAPI.SetHookDrawScene3) then
      HookAPI.SetHookDrawScene3(FOldHookDrawScene3);
  except end;
  try
    if Assigned(FOldHookInitialize) and Assigned(HookAPI.SetHookInitialize) then
      HookAPI.SetHookInitialize(FOldHookInitialize);
  except end;
  FOldHookInitialize  := nil;
  FOldHookDrawScene3  := nil;
  { v1.4.42: 恢复消息解码原钩子 }
  try
    if Assigned(FOldHookDecodeMsg) and Assigned(HookAPI.SetHookDecodeMessagePacket) then
      HookAPI.SetHookDecodeMessagePacket(FOldHookDecodeMsg);
  except end;
  FOldHookDecodeMsg := nil;
  try
    if Assigned(FOldHookDecodeMsgStart) and Assigned(HookAPI.SetHookDecodeMessagePacketStart) then
      HookAPI.SetHookDecodeMessagePacketStart(FOldHookDecodeMsgStart);
  except end;
  try
    if Assigned(FOldHookDecodeMsgStop) and Assigned(HookAPI.SetHookDecodeMessagePacketStop) then
      HookAPI.SetHookDecodeMessagePacketStop(FOldHookDecodeMsgStop);
  except end;
  FOldHookDecodeMsgStart := nil;
  FOldHookDecodeMsgStop := nil;
  try
    if Assigned(FOldHookFormMouseMove) and Assigned(HookAPI.SetHookFormMouseMove) then
      HookAPI.SetHookFormMouseMove(FOldHookFormMouseMove);
  except end;
  try
    if Assigned(FOldHookFormMouseDown) and Assigned(HookAPI.SetHookFormMouseDown) then
      HookAPI.SetHookFormMouseDown(FOldHookFormMouseDown);
  except end;
  FOldHookFormKeyDown := nil;
  FOldHookFormMouseDown := nil;
  FOldHookFormMouseMove := nil;
end;

{ -------- 工作线程(挂机内核) -------- }
procedure TZhiYuanPlug.ThreadStart;
begin
  if Assigned(FThread) then Exit;
  ResetEvent(FStopEvent);
  FThread := StartWorkerThread(FStopEvent);
end;

procedure TZhiYuanPlug.ThreadStop;
begin
  FWorking := False;
  if (FStopEvent <> 0) then SetEvent(FStopEvent);
  if Assigned(FThread) then
  begin
    FThread.WaitFor;
    FreeAndNil(FThread);
  end;
end;

{ ==============================================================================
  BotCInitImpl / BotCUnInitImpl  (DPR入口调用)
  ============================================================================== }
{ ==============================================================================
  晚加载兜底: BotCInitImpl 1.5s 后如果 FMainWnd 仍为 0 (说明引擎的 Initialize 回调已经在我们加载前就触发过了),
  我们主动 EnumWindows 找出当前进程的主可见窗口, 手动跑一遍初始化流程.
  ============================================================================== }
var
  g_FallbackThreadId: DWORD = 0;
  g_FallbackHandle  : THandle = 0;

{ 遍历: 属当前进程 + 可见 + 顶层(无父) + 非最小化 = 主窗口高概率 }
type
  TFindHwndCtx = record
    OurPid : DWORD;
    BestHw : HWND;
    BestSz : Integer;   { 窗口像素越大越像主游戏窗 }
  end;
  PFindHwndCtx = ^TFindHwndCtx;

function _EnumProcTopLevelWnds(Wnd: HWND; lParam: LPARAM): BOOL; stdcall;
var
  ctx: PFindHwndCtx;
  pid: DWORD;
  rct: Windows.TRect;
  sz: Integer;
begin
  Result := True;  { 继续 }
  ctx := PFindHwndCtx(lParam);
  if (Wnd = 0) or (not IsWindowVisible(Wnd)) or (GetWindow(Wnd, GW_OWNER) <> 0) then Exit;
  if (GetWindowLongPtr(Wnd, GWLP_HWNDPARENT) <> 0) then Exit;   { 子/拥有窗口跳过 }
  if IsIconic(Wnd) then Exit;                                    { 最小化跳过 }

  GetWindowThreadProcessId(Wnd, @pid);
  if pid <> ctx.OurPid then Exit;

  Windows.GetClientRect(Wnd, rct);
  sz := (rct.Right - rct.Left) * (rct.Bottom - rct.Top);
  if sz > ctx.BestSz then
  begin
    ctx.BestSz := sz;
    ctx.BestHw := Wnd;
  end;
end;

function _LateFallbackMain(Param: Pointer): DWORD; stdcall;
var
  ctx: TFindHwndCtx;
  hwFinal: HWND;
begin
  Result := 0;
  Sleep(1500);   { 等引擎启动事件跑完 }

  if not Assigned(g_Plug) then Exit;
  if g_Plug.FInited or (g_Plug.FMainWnd <> 0) then Exit;   { PlugInitialize 正常路径已经搞定, 不需要兜底 }

  ctx.OurPid := GetCurrentProcessId;
  ctx.BestHw := 0;
  ctx.BestSz := 0;
  EnumWindows(@_EnumProcTopLevelWnds, LPARAM(@ctx));

  hwFinal := ctx.BestHw;
  { 兜底: GetActiveWindow 作为第 2 选择 }
  if (hwFinal = 0) or (not IsWindow(hwFinal)) then
  begin
    hwFinal := GetActiveWindow;
    GetWindowThreadProcessId(hwFinal, @ctx.OurPid);
    if ctx.OurPid <> GetCurrentProcessId then hwFinal := 0;
  end;
  { 再兜底: GetForegroundWindow }
  if (hwFinal = 0) or (not IsWindow(hwFinal)) then
  begin
    hwFinal := GetForegroundWindow;
    GetWindowThreadProcessId(hwFinal, @ctx.OurPid);
    if ctx.OurPid <> GetCurrentProcessId then hwFinal := 0;
  end;

  if (hwFinal <> 0) and IsWindow(hwFinal) then
  begin
    DebugLog('[Fallback] Late-load using hwnd=%d pid=%d', [hwFinal, ctx.OurPid]);
    g_Plug.ManualInitFromHandle(hwFinal);
  end
  else
    WriteLog('[Fallback] Late-load: EnumWindows找不到主窗口. 请下次启动传奇时直接带本插件启动.');
end;

procedure EnsurePlug;
begin
  VMProtectBeginMutation('proj5bot.uBotBridge.EnsurePlug');
  try
  if g_Plug = nil then
    g_Plug := TZhiYuanPlug.Create;
  finally
    VMProtectEnd;
  end;
end;

procedure BotCInitImpl;
begin
  EnsurePlug;
  LoadFromIni;                       { uConfig: 读BotConfig.ini }
  g_Plug.HooksInstall;               { 挂HookInitialize/HookDrawScene3/HookFormKeyDown }
  DebugLog('BotCInitImpl done, waiting PlugInitialize...');

  { ---------- 启动晚加载兜底线程(1.5s 后如仍未PlugInitialize, 主动EnumWindows找主窗) ---------- }
  try
    g_FallbackHandle := CreateThread(nil, 0, @_LateFallbackMain, nil, 0, g_FallbackThreadId);
  except
    on E: Exception do WriteLog('Fallback thread create failed: %s', [E.Message]);
  end;
end;

procedure BotCUnInitImpl;
begin
  if g_Plug = nil then Exit;
  try
    g_Plug.ThreadStop;
    g_Plug.SubclassRemove;
    g_Plug.HooksRemove;
  except
    on E: Exception do WriteLog('BotCUnInitImpl cleanup: ' + E.Message);
  end;
  FreeAndNil(g_Plug);
end;

{ ==============================================================================
  外部指令(UI/脚本调用): Start/Stop/中心点/回程/PK自卫  (对应旧版S:Send cmd 1..5)
  ============================================================================== }
function  IsWorking: Boolean;
begin
  Result := Assigned(g_Plug) and g_Plug.Working;
end;

procedure SetCenterPoint(const Center: Windows.TPoint);
begin
  uBotState.SetCenterPoint(Center);
end;

procedure EmergencyReturn;
begin
  uBotState.EmergencyReturn;
end;

function GetPkEnabled: Boolean;
begin
  Result := PkEnabled;
end;

procedure SetPkEnabled(Value: Boolean);
begin
  PkEnabled := Value;
end;

end.
