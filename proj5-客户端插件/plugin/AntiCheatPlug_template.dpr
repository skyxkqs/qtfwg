library AntiCheatPlug_template;

{.$DEFINE GATEWAY_DRYRUN}   // ★空跑诊断: 只定位API+打日志, 不装钩子/不起线程/不调用API

{$WARN UNSAFE_CODE OFF}
{$WARN UNSAFE_TYPE OFF}
{$WARN UNSAFE_CAST OFF}

{$D-}
{$L-}
{$Y-}
{$O+}
{$W-}
{$WEAKLINKRTTI ON}
{$RTTI EXPLICIT METHODS([]) PROPERTIES([]) FIELDS([])}

uses
  Windows,
  SysUtils,
  Classes,
  ClientAPI,
  ClientType,
  uPureAes,
  AntiCheatPlugMain,
  { 智能挂机单元 — 唯一来源: ..\bot, 不要在 plugin 目录再复制一份 }
  uSelfLock in '..\bot\uSelfLock.pas',
  uUtils in '..\bot\uUtils.pas',
  uSdkShare in '..\bot\uSdkShare.pas',
  uVmpMark in '..\bot\uVmpMark.pas',
  uMemScan in '..\bot\uMemScan.pas',
  uSimInput in '..\bot\uSimInput.pas',
  uConfig in '..\bot\uConfig.pas',
  uBotModules in '..\bot\uBotModules.pas',
  uBotState in '..\bot\uBotState.pas',
  uCruise in '..\bot\uCruise.pas',
  uBotFrame in '..\bot\uBotFrame.pas',
  uBotBridge in '..\bot\uBotBridge.pas';

{$R 'AntiCheatPlug_template.res' 'AntiCheatPlug_template.rc'}

{ v2.2.9: 与 AntiCheatPlugMain.PlugLog 合并 —— 原实现用无锁全局 TextFile 写
  AntiCheatPlug_log.txt, 而工作线程的 PlugLog 用临界区写同一文件, 二者并发会
  句柄冲突/交叉覆盖。改为统一转调 AcPluginLog(同一把锁)。 }
procedure WriteLog(const Msg: string);
begin
  AcPluginLog(Msg);
end;

// ============================================================================
// 引擎下发通道(反外挂流)适配层  ——  新增, 不影响原有 CInit/CUnInit 磁盘加载路径
//   客户端 ClMain.pas 收到网关下发的 DLL(内存加载)后调用:
//     Init(AppFunc)                        老客户端(本机实测只走这条, 且不传API表)
//     InitEx(AppFunc, ver, pApi, apiSize)  2023-07-03 之后的新客户端, pApi = @TClientAPI
//   通道只给 {AddChatText, SendSocket} 两个回调, 拿不到 pTClientAPI,
//   所以 Init 分支用 FindClientAPI 在客户端模块里自定位 PlugEngine 的全局 ClientAPI。
// ============================================================================
type
  TAddChatText    = procedure(Src: PAnsiChar; ForeColor: Integer; BackColor: Integer); stdcall;
  TSendSocketFunc = procedure(Msg: Pointer; AddData: PAnsiChar; AddDataLen: Integer); stdcall;
  TRgpAppFuncDef  = record
    AddChatText: TAddChatText;
    SendSocket:  TSendSocketFunc;
  end;
  PRgpAppFuncDef = ^TRgpAppFuncDef;

var
  g_AppFunc: PRgpAppFuncDef = nil;
  g_FromGateway: Boolean = False;

// 在客户端主模块里自定位 PlugEngine 的全局 ClientAPI: TClientAPI
//   特征: 整块 SizeOf(TClientAPI) 字节, 尾部 89 个 Integer(Reserveds) 全 0,
//         头部 12 个 dword 均为指向本模块内的指针; 必须唯一命中, 否则返回 nil
function FindClientAPI: pTClientAPI;
var
  Base: DWORD;
  Dos: PImageDosHeader;
  Nt: PImageNtHeaders32;
  ImgSize, A: Integer;
  pEnd: PByte;
  J, off, preOff: Integer;
  dw, candMax: DWORD;
  nCand, nWrCand, head, bad, ok: Integer;
  Sec: PImageSectionHeader;
  I, nExec, nWr: Integer;
  ExecLo, ExecHi: array[0..7] of DWORD;
  WrLo, WrHi: array[0..7] of DWORD;

  function InExec(v: DWORD): Boolean;
  var
    k: Integer;
  begin
    Result := False;
    for k := 0 to nExec - 1 do
      if (v >= ExecLo[k]) and (v < ExecHi[k]) then
      begin
        Result := True;
        Exit;
      end;
  end;

  function InWr(v: DWORD): Boolean;
  var
    k: Integer;
  begin
    Result := False;
    for k := 0 to nWr - 1 do
      if (v >= WrLo[k]) and (v < WrHi[k]) then
      begin
        Result := True;
        Exit;
      end;
  end;

begin
  Result := nil; candMax := 0;
  nCand := 0; nWrCand := 0; nExec := 0; nWr := 0;
  Base := DWORD(GetModuleHandle(nil));
  if Base = 0 then begin WriteLog('[网关] FindClientAPI: GetModuleHandle=0'); Exit; end;
  Dos := PImageDosHeader(Base);
  if Dos^.e_magic <> IMAGE_DOS_SIGNATURE then Exit;
  Nt := PImageNtHeaders32(Base + DWORD(Dos^._lfanew));
  if Nt^.Signature <> IMAGE_NT_SIGNATURE then Exit;
  ImgSize := Nt^.OptionalHeader.SizeOfImage;

  Sec := PImageSectionHeader(NativeUInt(@Nt^.OptionalHeader) + Nt^.FileHeader.SizeOfOptionalHeader);
  for I := 0 to Nt^.FileHeader.NumberOfSections - 1 do
  begin
    if ((Sec^.Characteristics and IMAGE_SCN_MEM_EXECUTE) <> 0) and (nExec <= 7) then
    begin
      ExecLo[nExec] := Base + Sec^.VirtualAddress;
      ExecHi[nExec] := ExecLo[nExec] + Sec^.Misc.VirtualSize;
      Inc(nExec);
    end;
    if ((Sec^.Characteristics and IMAGE_SCN_MEM_WRITE) <> 0) and (nWr <= 7) then
    begin
      WrLo[nWr] := Base + Sec^.VirtualAddress;
      WrHi[nWr] := WrLo[nWr] + Sec^.Misc.VirtualSize;
      Inc(nWr);
    end;
    Inc(Sec);
  end;
  for I := 0 to nExec - 1 do
    WriteLog('[网关] EXEC段[' + IntToStr(I) + '] 0x' + IntToHex(ExecLo[I], 8) + '-0x' + IntToHex(ExecHi[I], 8));
  WriteLog('[网关] Exec段数=' + IntToStr(nExec) + ' Wr段数=' + IntToStr(nWr) + ' ImgSize=0x' + IntToHex(DWORD(ImgSize), 8));

  preOff := SizeOf(TClientAPI) - 89 * 4 - 4;   // 零尾前一项 = DropItemsMgr 末字段
  A := 0;
  while A + SizeOf(TClientAPI) <= ImgSize do
  begin
    pEnd := PByte(Base + DWORD(A));
    ok := 1;
    for J := 0 to 88 do
    begin
      off := SizeOf(TClientAPI) - (J + 1) * 4;
      if PDWORD(pEnd + off)^ <> 0 then
      begin
        ok := 0;
        Break;
      end;
    end;
    if (ok = 1) and (PDWORD(pEnd + preOff)^ <> 0) then
    begin
      head := 0; bad := 0;
      for J := 0 to ((SizeOf(TClientAPI) - 89 * 4) div 4) - 1 do
      begin
        dw := PDWORD(pEnd + J * 4)^;
        if dw <> 0 then
        begin
          if InExec(dw) then Inc(head) else Inc(bad);
        end;
      end;
      if (bad = 0) and (head >= 30) then
      begin
        Inc(nCand);
        if InWr(DWORD(pEnd)) then Inc(nWrCand);
        if DWORD(pEnd) > candMax then candMax := DWORD(pEnd);
        if nCand <= 16 then
          WriteLog('[网关] cand#' + IntToStr(nCand) + ' addr=0x' + IntToHex(DWORD(pEnd), 8) + ' head=' + IntToStr(head) + ' Wr=' + IntToStr(Ord(InWr(DWORD(pEnd)))));
      end;
    end;
    Inc(A, 4);
  end;

  WriteLog('[网关] FindClientAPI: 命中=' + IntToStr(nCand) + ' 可写段=' + IntToStr(nWrCand) + ' 最大地址=0x' + IntToHex(candMax, 8));
  if candMax <> 0 then
  begin
    WriteLog('[网关] 选中候选前24项:');
    for J := 0 to 23 do
      WriteLog('   [' + IntToStr(J) + '] 0x' + IntToHex(PDWORD(PByte(candMax) + J * 4)^, 8));
  end;
  if (candMax <> 0) and InWr(candMax) then Result := pTClientAPI(candMax);
end;


function DoInitCore(ClientAPI: pTClientAPI; APISize: Integer): Integer;
var
  hRes: THandle;
begin
  WriteLog('=== DoInitCore: APISize=' + IntToStr(APISize) + ', expected=' + IntToStr(SizeOf(TClientAPI)) + ' ===');

  if ClientAPI = nil then
  begin
    WriteLog('ERROR: ClientAPI is nil');
    Result := SizeOf(TClientAPI);
    Exit;
  end;

  if APISize <> SizeOf(TClientAPI) then
    WriteLog('WARNING: APISize mismatch, continue loading anyway');

  ListAPI := ClientAPI.ListAPI;
  StringListAPI := ClientAPI.StringListAPI;
  ItemMenuListAPI := ClientAPI.ItemMenuListAPI;
  TextureAPI := ClientAPI.TextureAPI;
  ImagesAPI := ClientAPI.ImagesAPI;

  DControlAPI := ClientAPI.InterfaceAPI.DControl;
  DWindowAPI := ClientAPI.InterfaceAPI.DWindow;
  DButtonAPI := ClientAPI.InterfaceAPI.DButton;
  DEditAPI := ClientAPI.InterfaceAPI.DEdit;
  DGridAPI := ClientAPI.InterfaceAPI.DGrid;
  DComboBoxAPI := ClientAPI.InterfaceAPI.DComboBox;
  DPopupMenuAPI := ClientAPI.InterfaceAPI.DPopupMenu;

  DrawAPI := ClientAPI.DrawAPI;
  ActorAPI := ClientAPI.ActorAPI;
  SocketAPI := ClientAPI.SocketAPI;
  HookAPI := ClientAPI.HookAPI;
  GameAPI := ClientAPI.GameAPI;
  GameInterfaceAPI := ClientAPI.GameInterfaceAPI;

  { 合并ZhiYuanBot时丢失的两步: 原始指针共享 + 后端探测(决定SDK/偏移路由) }
  uSdkShare.g_pClientApi := ClientAPI;

  {$IFDEF GATEWAY_DRYRUN}
  if g_FromGateway then
  begin
    hRes := FindResource(HInstance, 'AC_CONFIG', RT_RCDATA);
    WriteLog('[网关] DRYRUN: HInstance=0x' + IntToHex(DWORD(HInstance), 8) + ' FindResource(AC_CONFIG)=0x' + IntToHex(DWORD(hRes), 8));
    WriteLog('[网关] DRYRUN: 跳过 ProbeGeeSignature / InitAntiCheat / BotCInitImpl (不装钩子/不起线程)');
    Result := SizeOf(TClientAPI);
    Exit;
  end;
  {$ENDIF}
  try
    if ProbeGeeSignature then
      WriteLog('Probe OK: backend ready (SDK or offsets)')
    else
      WriteLog('Probe FAIL: SDK unavailable AND no valid offsets');
  except
    on E: Exception do WriteLog('ProbeGeeSignature exception: ' + E.Message);
  end;

  WriteLog('API pointers assigned');

  try
    InitAntiCheat;
    WriteLog('Anti-cheat thread started successfully');
  except
    on E: Exception do
      WriteLog('InitAntiCheat exception: ' + E.Message);
  end;

  { 智能挂机初始化: 读BotConfig.ini + 挂钩子(Initialize/DrawScene3/键盘) }
  try
    BotCInitImpl;
    WriteLog('Smart-bot init OK');
  except
    on E: Exception do
      WriteLog('BotCInitImpl exception: ' + E.Message);
  end;


  Result := SizeOf(TClientAPI);
end;

// ---- 磁盘加载(CInit/CUnInit): 保持原样 ----
function CInit(ClientAPI: pTClientAPI; APISize: Integer): Integer; stdcall;
begin
  WriteLog('=== CInit called (disk plugin) ===');
  { 锁定自身文件, 防止被删除 }
  LockSelfFile;
  Result := DoInitCore(ClientAPI, APISize);
end;

// ---- 网关下发通道 ----
function InitEx(AppFunc: PRgpAppFuncDef; nClientVersion: Integer; pApi: Pointer; nApiRecSize: Integer): BOOL; stdcall;
var
  Api: pTClientAPI;
begin
  g_AppFunc := AppFunc;
  g_FromGateway := True;
  WriteLog('[网关] InitEx called  clientVer=' + IntToStr(nClientVersion) + ' apiRecSize=' + IntToStr(nApiRecSize) + ' pApi=0x' + IntToHex(DWORD(pApi), 8));
  if (pApi <> nil) and (nApiRecSize = SizeOf(TClientAPI)) then
    Api := pTClientAPI(pApi)
  else
    Api := FindClientAPI;
  Result := DoInitCore(Api, SizeOf(TClientAPI)) <> 0;
end;

function Init(AppFunc: PRgpAppFuncDef): BOOL; stdcall;
begin
  g_AppFunc := AppFunc;
  g_FromGateway := True;
  WriteLog('[网关] Init called (1-arg) -> FindClientAPI 自定位');
  Result := DoInitCore(FindClientAPI, SizeOf(TClientAPI)) <> 0;
end;

procedure CUnInit; stdcall;
begin
  WriteLog('CUnInit called');
  try
    UnInitAntiCheat;
  except
    on E: Exception do
      WriteLog('UnInitAntiCheat exception: ' + E.Message);
  end;
  { 智能挂机清理 }
  try
    BotCUnInitImpl;
  except
    on E: Exception do
      WriteLog('BotCUnInitImpl exception: ' + E.Message);
  end;
  { 解锁自身文件 }
  UnlockSelfFile;
end;

procedure UnInit; stdcall;
begin
  CUnInit;
end;

exports
  CInit,
  CUnInit,
  Init,
  InitEx,
  UnInit;

begin
  WriteLog('=== ZhiYuanBot client DLL loaded: v' + PLUGIN_VERSION_TEXT + ' (rec-two-phase/m2-msg-hook) ===');
  WriteLog('[网关] DLL attached (DllMain) ver=' + PLUGIN_VERSION_TEXT);
end.
