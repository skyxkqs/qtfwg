unit AntiCheatPlugMain;

interface

uses
  Windows, Messages, SysUtils, Classes, System.JSON, System.Net.HttpClient,
  System.NetEncoding, System.ZLib, System.Hash, System.Generics.Collections,
  System.DateUtils,
  WinSock, TlHelp32, PsAPI, Winapi.WinSvc, System.AnsiStrings,
  Vcl.Graphics, Vcl.Imaging.Jpeg,
  ClientAPI, ClientType, uAntiDebug;

procedure InitAntiCheat;
procedure UnInitAntiCheat;
{ v2.2.9: 对外日志入口 —— 与内部 PlugLog 共用同一把锁、写同一文件, 供 DPR 的
  WriteLog 转调; 消除两处并发写 AntiCheatPlug_log.txt 的句柄冲突/交叉覆盖 }
procedure AcPluginLog(const Msg: string);
{ 定位游戏主窗口并记录句柄(仅定位不改标题, 供区服名提取/弹窗用) }
procedure SetGameTitleMark;

const
  { 插件自身版本号(与 M2 端 uAuthCore.pas 的 M2PLUGIN_VERSION_TEXT 同步维护;
    同时与 AntiCheatPlug_template.rc 的 VERSIONINFO/FileVersion 保持一致)
    v2.2.6: 进程详情上报(路径/描述/公司名/窗口标题, 需网关 2.2.6+ 配套解析)
    v2.2.7: 封挂开关改由【网关】下发(register/heartbeat 的 ac_on/ac_known),
            废弃 @ZYAC 链路; 未知/未开启一律不注册不工作。
            ⚠ 需网关 2.2.9+ 与 M2 插件 2.2.6+ 先部署, 且必须最后部署本客户端
    v2.2.8: 【死循环修复】回到门禁时重置 FRegistered —— v2.2.7 在"封挂被关闭"
            后会跳过注册直接打印提示, 形成无 Sleep 的 CPU 空转 + 聊天框刷屏。
            另加"启动提示每进程只打一次"的防御保护。 }
  PLUGIN_VERSION_TEXT = '2.3.2-ctfix';

implementation

uses
  uPureAes, uCruise;

var
  { v3: 全量取证: 窗口采集临时表 + 缓存 }
  G_WinCollect: System.Classes.TStringList = nil;
  G_WindowListCache: string = '';
  G_WindowListTick: Integer = 0;

type
  TAcConfig = record
    ServerIP: string;
    ServerPort: Integer;
    EncryptKey: string;   { 已废弃(v1.5), 字段占位 }
    ClientToken: string;  { v2.2 P0-1: 客户端部署令牌(AC_CONFIG的client_token), 仅用于注册会话 }
    DisableVM: Boolean;   { v2.0.9: gateway-pack disable-vm flag -> block running inside a VM }
  end;

  TSignatureRule = record
    RuleID: string;
    RuleName: string;
    Kind: string;
    Value: string;
  end;

  TAcThread = class(TThread)
  private
    FConfig: TAcConfig;
    FRegistered: Boolean;
    FStopFlag: Boolean;
    FCharacterName: string;
    FServerName: string;
    FLastRefresh: Integer;
    FSignatures: array of TSignatureRule;
    FSigVersion: Integer;
    FLastSigFetch: Integer;
    FCheatDetected: Boolean;
    FClientWhitelisted: Boolean;   { v2.0.9: gateway said this char is client-release (skip local scan) }
    FMachineCode: string;
  FClientToken: string;     { v2.2: 客户端部署令牌(仅用于 /v1/client/session 注册) }
  { v2.2 P0-1 会话态: 注册成功后由网关随机下发, 不落资源不落盘 }
  FSessionId: string;       { 会话id(32hex), 请求头 X-AC-Session }
  FSessionKey: TBytes;      { 会话密钥(32字节): A2信封加密+请求签名 }
  FSessionKeyHex: string;   { 同上密钥的hex(网关下发64hex) }
  FReqSeq: Integer;         { 本进程请求序号: 参与nonce保证唯一性 }
  FLastChallenge: string;   { v1.4.1 网关下发的最新挑战(下一次心跳须应答) }
  FModuleListCache: string; { v1.4.1 游戏模块候选缓存("name|md5;...") }
  FModuleTick: Integer;     { 模块缓存采集tick(10分钟刷新) }
  FDriverListCache: string; { v1.4.1 非Windows目录内核驱动缓存 }
  FDriverTick: Integer;     { 驱动缓存采集tick(60分钟刷新) }
  FHbFailStreak: Integer;   { 连续心跳失败计数(用于状态变化时记日志) }
    FProcessListCache: string;            { 进程列表缓存 "名称|MD5;..." 供按需拉取上报 }
    FProcListTick: Integer;               { 上次进程列表采集时刻(秒); 普通心跳不再刷新, 仅命令触发或每5分钟保活一次 }
    FProcessCountCache: Integer;          { 进程数缓存, 与 FProcessListCache 同步刷新, 避免再次解析字符串 }
    FPathMd5Cache: TDictionary<string, string>;  { EXE路径→MD5 缓存(避免反复算哈希) }
    FVerInfoCache: TDictionary<string, string>;  { v2.2.6 EXE路径→"描述|公司"缓存(VERSIONINFO每文件只读一次) }
    { SYS_PROC_BLACKLIST lowercase: known Windows / driver / common-sys
      process names to drop before any proclist upload, keeping the list short
      and focused on user-launched applications / injected cheat modules.
      Mir2 client, common game launchers and plug loaders are deliberately NOT
      listed so they remain visible in the management UI. }
    function IsSystemProcess(const LoweredName: string): Boolean;
    { v2.2.6 进程详情: 每次采集 EnumWindows 一次建 PID→可见窗口标题映射,
      循环内查表; VERSIONINFO(描述/公司名)按路径缓存。
      SanitizeProcField 为单元级函数(实现区, 全局窗口回调也复用) }
    procedure BuildPidTitleMap;
    function GetProcWindowTitle(const Pid: DWORD): string;
    function GetFileVerInfo(const ExePath: string; out Desc, Company: string): Boolean;
    { v1.4.1 二期: 模块/驱动采集(注入式与内核驱动的候选特征来源) }
    function FindGamePid: DWORD;
    function CollectGameModuleList(const GamePid: DWORD): string;
    function CollectDriverList: string;
    procedure GameMsg(const Msg: string);  { 弹窗提示(踢人/封禁/检测等强提醒) }
    function EncryptWithKey(const Key: TBytes; const PlainText: string): string;
    function Encrypt(const PlainText: string): string;
    function DecryptWithKey(const Key: TBytes; const Envelope: string): string;
    function DecryptResp(const Envelope: string): string;
    function PostHttp(const URL, JsonData: string): string;
    { v2.2 P0-1 会话通道: 注册/续期/辅助 }
    function GatewaySessionRegister: Boolean;
    function EnsureChannelSession: Boolean;
    procedure InvalidateChannelSession(const Reason: string);
    function CurUnixTs: Int64;
    function MakeNonce: string;
    function GetPlayerName: string;
    function GetServerName: string;
    function RegisterSession: Boolean;
    procedure SendHeartbeat;
    function CollectProcessList: string;
    procedure CaptureAndUploadScreenshot;
    { Collect process list (system-process filtered) now and upload it to
      /v1/client/proclist.  Used both as a response to the gateway's
      proclist_req command AND as a periodic (5-min) keepalive cache refresh
      so the gateway online list shows a non-zero process count even if the
      admin never opens the view dialog. }
    procedure UploadProcessList(ImmediateCollect: Boolean = True);
    function FetchSignatures: Boolean;
    function ScanProcesses: string;
    function ScanWindows: string;
    procedure ReportCheat(const RuleName, Detail: string;
      const AAction: string = 'kick'; const AType: string = ''; const APattern: string = '';
      const ATitle: string = ''; const AClass: string = ''; const ASize: string = '';
      const AMd5U: string = ''; const AMd5G: string = ''; const ASource: string = '');
    function CalcFileMD5(const FilePath: string): string;
    function GetLocalIP: string;
    function GetMachineCode: string;
  protected
    procedure Execute; override;
  public
    constructor Create(const AConfig: TAcConfig);
    destructor Destroy; override;
    procedure Stop;
  end;

var
  AcThread: TAcThread;

{ 引擎主窗口句柄: HookInitialize回调时引擎传入, 比EnumWindows可靠 }
var
  g_MainWnd: HWND = 0;
  { v2.2.8: "安全防护已启动"提示是否已发过 —— 每进程只提示一次,
    防止任何意外的循环路径把聊天框刷爆(2026-09-29 事故防御补丁) }
  g_StartMsgShown: Boolean = False;

{ ===== v2.2.6 进程详情采集: 窗口标题 / 文件描述 / 公司名 / 字段清洗 ===== }

{ version.dll W 系列: 读 PE VERSIONINFO (免编码转换, 中文路径亦安全) }
function GetFileVersionInfoSizeW(lptstrFilename: PWideChar; var dwHandle: DWORD): DWORD; stdcall; external 'version.dll';
function GetFileVersionInfoW(lptstrFilename: PWideChar; dwHandle: DWORD; dwLen: DWORD; lpData: Pointer): BOOL; stdcall; external 'version.dll';
function VerQueryValueW(pBlock: Pointer; lpSubBlock: PWideChar; var lplpBuffer: Pointer; var puLen: UINT): BOOL; stdcall; external 'version.dll';

{ 字段值清洗: process_list 用 ';' 分条 '|' 分字段(网关与UI按 Pos('|') 解析),
  值内出现 | ; " 或换行/制表会错位破坏整表 —— 统一替换为空格 }
function SanitizeProcField(const S: string): string;
begin
  Result := StringReplace(S, '|', ' ', [rfReplaceAll]);
  Result := StringReplace(Result, ';', ' ', [rfReplaceAll]);
  Result := StringReplace(Result, '"', ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #13, ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #10, ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #9, ' ', [rfReplaceAll]);
  Result := Trim(Result);
end;

{ PID→可见主窗口标题映射: EnumWindows 按 Z 序返回, 同进程多窗口取最前面的(已清洗) }
var
  G_PidTitleMap: TDictionary<Cardinal, string>;

function PidTitleEnumProc(hWnd: HWND; lParam: LPARAM): BOOL; stdcall;
var
  Pid: DWORD;
  Buf: array[0..256] of Char;
  Title: string;
  Len: Integer;
begin
  Result := True;
  if not IsWindowVisible(hWnd) then Exit;
  Len := GetWindowText(hWnd, Buf, 256);
  if Len = 0 then Exit;
  SetString(Title, Buf, Len);
  Title := SanitizeProcField(Title);
  if Title = '' then Exit;
  GetWindowThreadProcessId(hWnd, Pid);
  if (Pid <> 0) and (G_PidTitleMap <> nil) and not G_PidTitleMap.ContainsKey(Pid) then
    G_PidTitleMap.AddOrSetValue(Pid, Title);
end;

{ 线程安全日志: 与DPR的WriteLog写同一文件(AntiCheatPlug_log.txt)
  注意: 消息一律用ASCII英文 —— Writeln按系统代码页(GBK)写文件,
  查看器按UTF-8打开中文会显示乱码, 干扰排查 }
const
  PLUG_LOG_MAX = 8 * 1024 * 1024;   { 单个日志上限 8MB, 超过直接清空 }
var
  g_PlugLogLock: TRTLCriticalSection;

procedure PlugLog(const Msg: string);
var
  f: TextFile;
  LogPath: string;
  hf: THandle;
  fsz: TLargeInteger;
begin
  try
    EnterCriticalSection(g_PlugLogLock);
    try
      LogPath := ExtractFilePath(ParamStr(0)) + 'AntiCheatPlug_log.txt';
      { 日志上限: 超过 8MB 直接清空, 避免 200MB 大文件拖慢游戏 }
      hf := CreateFileA(PAnsiChar(AnsiString(LogPath)), GENERIC_WRITE,
        FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
      if hf <> INVALID_HANDLE_VALUE then
      begin
        if GetFileSizeEx(hf, fsz) and (fsz >= PLUG_LOG_MAX) then
        begin
          SetFilePointer(hf, 0, nil, FILE_BEGIN);
          SetEndOfFile(hf);
        end;
        CloseHandle(hf);
      end;
      AssignFile(f, LogPath);
      try Append(f); except Rewrite(f); end;
      Writeln(f, FormatDateTime('hh:nn:ss ', Now) + Msg);
      CloseFile(f);
    finally
      LeaveCriticalSection(g_PlugLogLock);
    end;
  except
  end;
end;

{ v2.2.9: 对外日志入口 —— DPR 的 WriteLog 转调此处, 与 PlugLog 共用 g_PlugLogLock,
  保证全进程只有一条写 AntiCheatPlug_log.txt 的加锁路径 }
procedure AcPluginLog(const Msg: string);
begin
  PlugLog(Msg);
end;

{ TAcThread }

{ ==================== v1.5 A2客户端通道加密 ====================
  通道密钥 K = SHA256('QS-AC-CHNL' + auth_token) —— 每部署唯一,
  由打包时嵌入的随机token派生, 与已作废的静态TRANSFER_KEY无关。
  信封 = 'A2:' + Base64(IV + AES256CBC(K,JSON)) + #10 + HMAC-SHA256hex(K, 信封)
  上行/下行同一密钥, HMAC强制校验: 公网中间人无法解密/伪造/注入kick。
  AES为纯Pascal实现(uPureAes, FIPS-197, NIST/.NET向量验证通过):
  实测登录器自定义加载器环境下bcrypt.dll静态导入thunk为nil, 且
  动态解析(LoadLibrary+GetProcAddress)后调用虽成功但函数收尾阶段
  仍EIP=0崩溃(独立EXE同样复现), 故彻底弃用CNG, 网关端BCrypt不受影响。 }

const
  AES_BLOCK_SIZE       = 16;

{ AES-256-CBC单次加/解(PKCS7填充) —— 纯Pascal实现 }
function Aes256CbcCrypt(const Key, Iv, Data: TBytes; Encrypt: Boolean): TBytes;
begin
  if Encrypt then
    Result := PureAes256CbcEncrypt(Key, Iv, Data)
  else
    Result := PureAes256CbcDecrypt(Key, Iv, Data);
end;

{ auth_token → 32字节通道密钥 }
function A2ChannelKey(const AuthToken: string): TBytes;
begin
  Result := THashSHA2.GetHashBytes('QS-AC-CHNL' + AuthToken,
    THashSHA2.TSHA2Version.SHA256);
  if Length(Result) <> 32 then
    SetLength(Result, 0);
end;

{ HMAC-SHA256(key:bytes, msg:string) → 小写hex }
function A2HmacHex(const Key: TBytes; const Msg: string): string;
var
  Mac: TBytes;
  I: Integer;
begin
  Result := '';
  Mac := THashSHA2.GetHMACAsBytes(Msg, Key);
  for I := 0 to Length(Mac) - 1 do
    Result := Result + IntToHex(Mac[I], 2);
  Result := LowerCase(Result);
end;

{ 随机16字节IV(GetTickCount+随机数混合, 用于CBC初始化向量) }
function A2RandomIV: TBytes;
var
  I: Integer;
  Seed: UInt64;
begin
  SetLength(Result, AES_BLOCK_SIZE);
  Seed := UInt64(GetTickCount64) xor (UInt64(GetCurrentProcessId) shl 32);
  for I := 0 to AES_BLOCK_SIZE - 1 do
  begin
    Seed := Seed * 6364136223846793005 + 1442695040888963407;
    Result[I] := Byte(Seed shr 33);
  end;
end;

{ v2.2 P0-1: hex字符串 -> 字节数组(网关下发的64hex会话密钥) }
function AcHexToBytes(const S: string): TBytes;
var
  I, N: Integer;
begin
  N := Length(S) div 2;
  SetLength(Result, N);
  for I := 0 to N - 1 do
    Result[I] := StrToIntDef('$' + Copy(S, I * 2 + 1, 2), 0);
end;

{ ---- 客户端SDK字符串编码转换 ----
  GEE客户端引擎是Delphi 7编译(官方demo .dof Version=7.0), 其SDK的PChar
  实为PAnsiChar, 返回/接收的都是GBK字节。本项目用现代Delphi编译(PChar=
  宽字符), 直接按PChar读写会把GBK字节当UTF16解释 → 中文乱码。
  正确做法: 读=按PAnsiChar取原始字节再GBK解码; 写=GBK编码后按指针传。 }

{ SDK返回的GBK字节串 → UnicodeString(空指针/空串返回'') }
function GbkPtrToStr(const P: PChar): string;
var
  A: AnsiString;
  b: TBytes;
  Enc: TEncoding;
begin
  Result := '';
  if P = nil then Exit;
  if PAnsiChar(P)^ = #0 then Exit;  { 空串: 单字节0判定 }
  A := AnsiString(PAnsiChar(P));    { 原始字节拷贝, 无代码页转换 }
  if A = '' then Exit;
  SetLength(b, Length(A));
  Move(A[1], b[0], Length(A));
  Enc := TEncoding.GetEncoding(936);
  try
    Result := Enc.GetString(b);
  finally
    Enc.Free;
  end;
end;

{ UnicodeString → GBK字节串(发给SDK用) }
function StrToGbkPtr(const S: string): AnsiString;
var
  b: TBytes;
  Enc: TEncoding;
begin
  Result := '';
  if S = '' then Exit;
  Enc := TEncoding.GetEncoding(936);
  try
    b := Enc.GetBytes(S);
  finally
    Enc.Free;
  end;
  if Length(b) > 0 then
    SetString(Result, PAnsiChar(@b[0]), Length(b));
end;

{ ==================== 引擎初始化钩子 ==================== }
{ HookInitialize是引擎初始化回调(官方demo标准做法), 参数Handle=引擎主窗口。
  通过它拿真实主窗口句柄(枚举窗口在D7引擎下不可靠)。
  SetGameTitleMark已在interface声明(仅定位窗口, 不改标题), 此处无需forward }

var
  OldHookInitialize: TInitialize = nil;

{ 聊天框钩子挂载/摘除: 定义在后面, 此处forward供AcHookInitialize调用 }
procedure InstallChatHook; forward;
procedure UninstallChatHook; forward;

procedure AcHookInitialize(Handle: THandle; FirstInit: Boolean;
  WindowMode: Boolean; ScreenWidth, ScreenHeight: Word;
  ClientVersion: TClientVersion); stdcall;
begin
  { 记录引擎主窗口句柄 }
  if (Handle <> 0) and IsWindow(Handle) then
  begin
    g_MainWnd := Handle;
    SetGameTitleMark;
    { 窗口就绪: 挂聊天框消息钩子(主线程投递通道) }
    InstallChatHook;
  end;
  { 链式转发原钩子, 保证引擎原有初始化流程不受影响 }
  if Assigned(OldHookInitialize) then
    OldHookInitialize(Handle, FirstInit, WindowMode,
      ScreenWidth, ScreenHeight, ClientVersion);
end;

constructor TAcThread.Create(const AConfig: TAcConfig);
begin
  inherited Create(True);
  FConfig := AConfig;
  FRegistered := False;
  FStopFlag := False;
  FCharacterName := '';
  FServerName := '';
  FLastRefresh := 0;
  FSigVersion := 0;
  FLastSigFetch := 0;
  FCheatDetected := False;
  FMachineCode := '';
  FClientToken := AConfig.ClientToken;
  { v2.2 P0-1: 会话态清零, 首次请求前向网关注册 }
  FSessionId := '';
  SetLength(FSessionKey, 0);
  FSessionKeyHex := '';
  FReqSeq := 0;
  FLastChallenge := '';
  FModuleListCache := '';
  FModuleTick := 0;
  FDriverListCache := '';
  FDriverTick := 0;
  FHbFailStreak := 0;
  FProcessListCache := '';
  FProcListTick := 0;
  FProcessCountCache := 0;
  FPathMd5Cache := TDictionary<string, string>.Create;
  FVerInfoCache := TDictionary<string, string>.Create;  { v2.2.6 }
  SetLength(FSignatures, 0);
  { False: UnInitAntiCheat 里 WaitFor 后手动 Free。
    旧值True会让 UnInit 里的指针悬空(FreeOnTerminate自释放后指针仍非nil),
    且DLL卸载时线程可能还活着 —— 两头都不安全 }
  FreeOnTerminate := False;
end;

destructor TAcThread.Destroy;
begin
  try
    FPathMd5Cache.Free;
  except
  end;
  try
    FVerInfoCache.Free;  { v2.2.6 }
  except
  end;
  try
    G_PidTitleMap.Free;  { v2.2.6 全局窗口映射, 线程已停时可安全释放 }
    G_PidTitleMap := nil;
  except
  end;
  inherited;
end;

procedure TAcThread.Stop;
begin
  FStopFlag := True;
end;

{ 用户提示弹窗: 独立线程执行MessageBoxA, 不阻塞反挂线程的检测/心跳循环。
  游戏是D7程序, 文本按GBK编码; MB_TOPMOST保证游戏全屏时弹窗可见。
  标题与文案与旧版插件.dll保持一致 }
procedure MsgBoxThread(p: Pointer); stdcall;
var
  S: PAnsiChar;
begin
  S := PAnsiChar(p);
  MessageBoxA(0, S, '反外挂系统提示', MB_OK or MB_ICONWARNING or
    MB_TOPMOST or MB_SETFOREGROUND);
  System.AnsiStrings.StrDispose(S);
end;

procedure TAcThread.GameMsg(const Msg: string);
var
  GbkMsg: AnsiString;
  hThread: THandle;
  ThreadId: DWORD;
begin
  try
    GbkMsg := StrToGbkPtr(Msg);
    if GbkMsg = '' then Exit;
    { StrNew复制一份, 弹窗线程用完自释放 }
    hThread := CreateThread(nil, 0, @MsgBoxThread,
      Pointer(System.AnsiStrings.StrNew(PAnsiChar(GbkMsg))), 0, ThreadId);
    if hThread <> 0 then
      CloseHandle(hThread);
  except
  end;
end;

{ ---- 聊天框提示(主线程投递, 置顶+普通双输出) ----
  AddChatBoardString/AddTopChatBoardString是引擎UI函数, 只能在游戏主线程调,
  从反挂工作线程直接调有崩溃风险。做法: PostMessage自定义消息到引擎主窗口,
  由子类化窗口过程在主线程执行, 输出后释放堆串。DLL为32位(Win32), 用
  GetWindowLong/SetWindowLong即可。 }
const
  WM_AC_CHAT = UINT(WM_APP) + 1;  { UINT类型: 与uMsg比较无符号一致, 避免W1023 }
  AC_CHAT_FCOLOR = 250;          { 字色: 引擎调色板 250 = #00FF00 绿 }
  AC_CHAT_BCOLOR = 0;            { 描边/底色: 0 = 黑, 绿字配黑底更干净(原 253=洋红偏花) }
  { 置顶秒数: 引擎无"永久"专用值, 给一年(86400*365)等效永久 }
  AC_CHAT_TOP_TIMEOUT = 86400 * 365;

var
  g_OldWndProc: TFarProc = nil;

{ 主线程执行: 聊天框置顶 + 普通各一条, 然后释放堆串 }
procedure DoChatMessage(lParam: LPARAM);
var
  S: PAnsiChar;
begin
  S := PAnsiChar(lParam);
  try
    if (S <> nil) and (S^ <> #0) and Assigned(GameAPI.AddTopChatBoardString) then
      { v3.4: 只在聊天框上方留一行固顶提示(不再额外刷一条普通行, 避免重复) }
      GameAPI.AddTopChatBoardString(PChar(S), AC_CHAT_FCOLOR, AC_CHAT_BCOLOR,
        AC_CHAT_TOP_TIMEOUT);
  finally
    System.AnsiStrings.StrDispose(S);
  end;
end;

{ 子类化窗口过程: 拦截WM_AC_CHAT在主线程输出聊天框, 其余转发原过程 }
function AcWndProc(hWnd: HWND; uMsg: UINT; wParam: WPARAM;
  lParam: LPARAM): LRESULT; stdcall;
begin
  if uMsg = WM_AC_CHAT then
  begin
    DoChatMessage(lParam);
    Result := 0;
  end
  else
    Result := CallWindowProc(g_OldWndProc, hWnd, uMsg, wParam, lParam);
end;

procedure InstallChatHook;
begin
  if (g_MainWnd <> 0) and IsWindow(g_MainWnd) and (g_OldWndProc = nil) then
  begin
    g_OldWndProc := TFarProc(GetWindowLong(g_MainWnd, GWL_WNDPROC));
    SetWindowLong(g_MainWnd, GWL_WNDPROC, Longint(@AcWndProc));
  end;
end;

procedure UninstallChatHook;
begin
  if (g_MainWnd <> 0) and (g_OldWndProc <> nil) then
  begin
    SetWindowLong(g_MainWnd, GWL_WNDPROC, Longint(g_OldWndProc));
    g_OldWndProc := nil;
  end;
end;

{ 聊天框提示(置顶+普通): 工作线程安全。GBK编码后堆分配, PostMessage投主窗口 }
procedure ChatTopMsg(const Msg: string);
var
  GbkMsg: AnsiString;
  P: PAnsiChar;
begin
  try
    if (g_MainWnd = 0) or not IsWindow(g_MainWnd) then Exit;
    if g_OldWndProc = nil then
      InstallChatHook;  { 窗口就绪后首调时挂钩 }
    if g_OldWndProc = nil then Exit;
    GbkMsg := StrToGbkPtr(Msg);
    if GbkMsg = '' then Exit;
    P := System.AnsiStrings.StrNew(PAnsiChar(GbkMsg));
    if not PostMessage(g_MainWnd, WM_AC_CHAT, 0, LPARAM(P)) then
      System.AnsiStrings.StrDispose(P);  { 投递失败回收 }
  except
  end;
end;

{ v1.5 A2信封加密: 明文JSON →
  'A2:' + Base64(IV+AES密文) + #10 + HMAChex。旧XOR/TRANSFER_KEY已淘汰。
  v2.2 P0-1: 密钥参数化 —— 会话通道用网关下发的 FSessionKey,
  会话注册通道用 A2ChannelKey(FClientToken) }
function TAcThread.EncryptWithKey(const Key: TBytes; const PlainText: string): string;
var
  Iv, Cipher, PlainBytes, All: TBytes;
  Envelope: string;
begin
  Result := '';
  if Length(Key) <> 32 then
  begin
    PlugLog('[ENC] e1 fail: keylen=' + IntToStr(Length(Key)));
    Exit;
  end;
 Iv := A2RandomIV;
 PlainBytes := TEncoding.UTF8.GetBytes(PlainText);
 Cipher := Aes256CbcCrypt(Key, Iv, PlainBytes, True);
  if Length(Cipher) = 0 then
  begin
    PlugLog('[ENC] e3 fail: cipher empty');
    Exit;
  end;
 { v2.0.5: IV与密文先拼成单一字节流再整体Base64编码 —— 分开编码后字符串拼接
    会因IV(16B)非3的倍数产生填充错位: Base64(IV)+Base64(密文)≠Base64(IV+密文),
    解码侧整体解码得到错位垃圾, 解密必败(网关回400) }
  SetLength(All, AES_BLOCK_SIZE + Length(Cipher));
  Move(Iv[0], All[0], AES_BLOCK_SIZE);
  Move(Cipher[0], All[AES_BLOCK_SIZE], Length(Cipher));
  Envelope := 'A2:' + StringReplace(TNetEncoding.Base64.EncodeBytesToString(All), #13#10, '', [rfReplaceAll]);

  Result := Envelope + #10 + A2HmacHex(Key, Envelope);
end;

{ 会话通道加密(无有效会话时失败) }
function TAcThread.Encrypt(const PlainText: string): string;
begin
  if Length(FSessionKey) <> 32 then
  begin
    PlugLog('[ENC] no channel session key');
    Exit('');
  end;
  Result := EncryptWithKey(FSessionKey, PlainText);
end;

{ v1.5 A2信封解密(网关响应)。HMAC校验失败返回''(调用方按失败处理)。
  审计#17修复: 客户端对"解密失败的响应"不再执行任何命令。
  v2.2 P0-1: 密钥参数化(会话密钥 / 注册通道的部署令牌派生密钥) }
function TAcThread.DecryptWithKey(const Key: TBytes; const Envelope: string): string;
var
  P: Integer;
  Body, Hmac: string;
  All, Iv, Cipher, Plain: TBytes;
begin
  Result := '';
  if Length(Key) <> 32 then Exit;
  if Pos('A2:', Envelope) <> 1 then Exit;
  P := Pos(#10, Envelope);
  if P <= 4 then Exit;
  Body := Copy(Envelope, 1, P - 1);
  Hmac := LowerCase(Trim(Copy(Envelope, P + 1, MaxInt)));
  if Hmac = '' then Exit;
  if A2HmacHex(Key, Body) <> Hmac then Exit;
  try
    All := TNetEncoding.Base64.DecodeStringToBytes(StringReplace(Copy(Body, 4, MaxInt), #13#10, '', [rfReplaceAll]));
    if Length(All) <= AES_BLOCK_SIZE then Exit;
    Iv := Copy(All, 0, AES_BLOCK_SIZE);
    Cipher := Copy(All, AES_BLOCK_SIZE, Length(All) - AES_BLOCK_SIZE);
    Plain := Aes256CbcCrypt(Key, Iv, Cipher, False);
    if Length(Plain) = 0 then Exit;
    Result := TEncoding.UTF8.GetString(Plain);
  except
    Result := '';
  end;
end;

{ 会话通道解密 }
function TAcThread.DecryptResp(const Envelope: string): string;
begin
  if Length(FSessionKey) <> 32 then Exit('');
  Result := DecryptWithKey(FSessionKey, Envelope);
end;

{ v2.2 P0-1 会话化请求:
  1) 无有效会话先调 /v1/client/session 注册(失败放弃本轮)
  2) 请求头带会话四头: X-AC-Session / X-AC-Ts / X-AC-Nonce / X-AC-Sig
     sig = HMAC-SHA256hex(session_key, path:ts:nonce) —— 防重放+防跨端点挪用;
     body 完整性由 A2 信封 HMAC(同一会话密钥) 保证
  3) 401 = 会话过期/被吊销/网关重启: 清态重注册后重试一次 }
function TAcThread.PostHttp(const URL, JsonData: string): string;
const
  MAX_ATTEMPTS = 2;
var
  HttpClient: THTTPClient;
  Response: IHTTPResponse;
  PostStream: TMemoryStream;
  PostBytes: TBytes;
  PostStr, PathPart, Ts, Nonce: string;
  Attempt: Integer;
begin
  Result := '';
  if not EnsureChannelSession then
  begin
    PlugLog('[HTTP] no channel session, drop request: ' + URL);
    Exit;
  end;
  PathPart := LowerCase(Copy(URL, Pos('/v1/', URL), MaxInt));
  for Attempt := 1 to MAX_ATTEMPTS do
  begin
    if FStopFlag then Exit;
  HttpClient := THTTPClient.Create;
  try
    HttpClient.ConnectionTimeout := 5000;
    HttpClient.ResponseTimeout := 5000;
    HttpClient.ContentType := 'text/plain';   { v2.3.2: 禁用表单解析 —— 否则 base64 里的 '+' 被网关当空格, 解密失败回 400 bad envelope }
    { 会话四头 }
    Inc(FReqSeq);
    Ts := IntToStr(CurUnixTs);
    Nonce := MakeNonce;
    HttpClient.CustomHeaders['X-AC-Session'] := FSessionId;
    HttpClient.CustomHeaders['X-AC-Ts'] := Ts;
    HttpClient.CustomHeaders['X-AC-Nonce'] := Nonce;
    HttpClient.CustomHeaders['X-AC-Sig'] :=
      A2HmacHex(FSessionKey, PathPart + ':' + Ts + ':' + Nonce);
     PostStr := 'data=' + Encrypt(JsonData);
     PostBytes := TEncoding.UTF8.GetBytes(PostStr);
    PostStream := TMemoryStream.Create;
    try
      if Length(PostBytes) > 0 then
        PostStream.WriteBuffer(PostBytes[0], Length(PostBytes));
      PostStream.Position := 0;
         try
        Response := HttpClient.Post(URL, PostStream);
             if Response.StatusCode = 200 then
        begin
          { 响应为A2信封(会话密钥), 解密+HMAC校验; 失败返回''按网络失败处理 }
          Result := DecryptResp(Trim(Response.ContentAsString));
          if Result = '' then
            PlugLog('[HTTP] response A2 decrypt/hmac failed: ' + URL);
          Exit;
        end
        else if Response.StatusCode = 401 then
        begin
          { 会话失效: 重注册后最多重试一次 }
          InvalidateChannelSession('http 401');
          if (Attempt < MAX_ATTEMPTS) and EnsureChannelSession then
            Continue;
          PlugLog('[HTTP] session re-register failed, drop: ' + URL);
          Exit;
        end
        else
        begin
          PlugLog(Format('[HTTP] %s -> status %d (403=token/signature mismatch, 404=no such api)',
            [URL, Response.StatusCode]));
          PlugLog('[HTTP] body=' + Copy(Response.ContentAsString, 1, 400));
          Exit;
        end;
      except
        on E: Exception do
        begin
          PlugLog(Format('[HTTP] %s -> exception: %s', [URL, E.Message]));
          Exit;
        end;
      end;
    finally
      PostStream.Free;
    end;
  finally
    HttpClient.Free;
  end;
  end;
end;

{ ==================== v2.2 P0-1 会话注册 ==================== }

function TAcThread.CurUnixTs: Int64;
begin
  Result := DateTimeToUnix(TTimeZone.Local.ToUniversalTime(Now));
end;

{ nonce: tick + 请求序号 + LCG 混合, 16hex。
  唯一性由 tick64+序号保证, 随机位防规律; 网关按 会话+nonce 幂等去重 }
function TAcThread.MakeNonce: string;
var
  Seed: UInt64;
  I: Integer;
  B: array[0..7] of Byte;
begin
  Seed := UInt64(GetTickCount64) xor (UInt64(Cardinal(FReqSeq)) shl 40);
  for I := 0 to 7 do
  begin
    Seed := Seed * 6364136223846793005 + 1442695040888963407;
    B[I] := Byte(Seed shr 33);
  end;
  Result := '';
  for I := 0 to 7 do
    Result := Result + IntToHex(B[I], 2);
  Result := LowerCase(Result);
end;

{ 会话失效: 清空会话态(下一次 PostHttp 自动重新注册) }
procedure TAcThread.InvalidateChannelSession(const Reason: string);
begin
  if FSessionId <> '' then
    PlugLog('[SES] session invalidated: ' + Reason + ' (' + FSessionId + ')');
  FSessionId := '';
  FSessionKeyHex := '';
  SetLength(FSessionKey, 0);
end;

function TAcThread.EnsureChannelSession: Boolean;
begin
  Result := (FSessionId <> '') and (Length(FSessionKey) = 32);
  if not Result then
    Result := GatewaySessionRegister;
end;

{ 向网关注册会话: POST /v1/client/session
  鉴权: X-AC-Token = 部署令牌; body = A2信封(部署令牌派生密钥)
  成功: 保存网关随机下发的 session_id + session_key(32字节, hex64) }
function TAcThread.GatewaySessionRegister: Boolean;
var
  URL, PostStr, Resp, Json, Ts, Nonce: string;
  HttpClient: THTTPClient;
  Response: IHTTPResponse;
  PostStream: TMemoryStream;
  PostBytes: TBytes;
  JSONObj: TJSONObject;
  RegKey: TBytes;
begin
  Result := False;
  if FClientToken = '' then
  begin
    PlugLog('[SES] client token empty (plugin not packed by v2.2 gateway?)');
    Exit;
  end;
  URL := Format('http://%s:%d/v1/client/session', [FConfig.ServerIP, FConfig.ServerPort]);
  Ts := IntToStr(CurUnixTs);
  Inc(FReqSeq);
  Nonce := MakeNonce;
  JSONObj := TJSONObject.Create;
  try
    JSONObj.AddPair('machine_code', FMachineCode);
    JSONObj.AddPair('ts', Ts);
    JSONObj.AddPair('nonce', Nonce);
    Json := JSONObj.ToString;
  finally
    JSONObj.Free;
  end;
  { 注册通道密钥 = 部署令牌派生(会话未建立前的唯一合法通道) }
  RegKey := A2ChannelKey(FClientToken);
  if Length(RegKey) <> 32 then
  begin
    PlugLog('[SES] deploy channel key fail');
    Exit;
  end;
  PostStr := 'data=' + EncryptWithKey(RegKey, Json);
  HttpClient := THTTPClient.Create;
  try
    HttpClient.ConnectionTimeout := 5000;
    HttpClient.ResponseTimeout := 5000;
    HttpClient.ContentType := 'text/plain';   { v2.3.2: 禁用表单解析 —— 否则 base64 里的 '+' 被网关当空格, 解密失败回 400 bad envelope }
    HttpClient.CustomHeaders['X-AC-Token'] := FClientToken;
    PostBytes := TEncoding.UTF8.GetBytes(PostStr);
    PostStream := TMemoryStream.Create;
    try
      if Length(PostBytes) > 0 then
        PostStream.WriteBuffer(PostBytes[0], Length(PostBytes));
      PostStream.Position := 0;
      try
        Response := HttpClient.Post(URL, PostStream);
      except
        on E: Exception do
        begin
          PlugLog('[SES] register exception: ' + E.Message);
          Exit;
        end;
      end;
      if Response.StatusCode <> 200 then
      begin
        PlugLog(Format('[SES] register http %d (403=token mismatch, 429=rate limited, 503=gateway client-token not configured)',
          [Response.StatusCode]));
        PlugLog('[SES] register body=' + Copy(Response.ContentAsString, 1, 400));
        Exit;
      end;
      { 响应用部署令牌通道加密 }
      Resp := DecryptWithKey(RegKey, Trim(Response.ContentAsString));
      if Resp = '' then
      begin
        PlugLog('[SES] register resp decrypt/hmac failed');
        Exit;
      end;
      JSONObj := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
      if JSONObj = nil then
      begin
        PlugLog('[SES] register resp bad json');
        Exit;
      end;
      try
        if JSONObj.GetValue<Integer>('code', -1) <> 0 then
        begin
          PlugLog('[SES] register rejected: ' + JSONObj.GetValue<string>('msg', ''));
          Exit;
        end;
        FSessionId := JSONObj.GetValue<string>('session_id', '');
        FSessionKeyHex := JSONObj.GetValue<string>('session_key', '');
        if (FSessionId = '') or (Length(FSessionKeyHex) <> 64) then
        begin
          FSessionId := '';
          FSessionKeyHex := '';
          PlugLog('[SES] register bad payload');
          Exit;
        end;
        FSessionKey := AcHexToBytes(FSessionKeyHex);
        if Length(FSessionKey) <> 32 then
        begin
          FSessionId := '';
          FSessionKeyHex := '';
          PlugLog('[SES] session key decode fail');
          Exit;
        end;
        PlugLog('[SES] session ok: ' + FSessionId);
        Result := True;
      finally
        JSONObj.Free;
      end;
    finally
      PostStream.Free;
    end;
  finally
    HttpClient.Free;
  end;
end;

function TAcThread.GetPlayerName: string;
var
  MyActor: TActor;
  PName: PChar;
begin
  Result := '';
  try
    { 检查API是否有效 }
    if not Assigned(GameAPI.MySelf) then Exit;
    if not Assigned(ActorAPI.m_sUserName) then Exit;

    MyActor := GameAPI.MySelf;
    if MyActor = nil then Exit;  { 玩家还没进游戏, 返回空等待下次 }

    PName := ActorAPI.m_sUserName(MyActor);
    if PName = nil then Exit;

    { 引擎返回GBK字节(D7 SDK), 按PAnsiChar读原始字节再GBK解码 }
    Result := GbkPtrToStr(PName);
  except
    Result := '';
  end;
end;

function TAcThread.GetServerName: string;
var
  Buf: array[0..511] of AnsiChar;
  Raw: AnsiString;
  Title, Fallback: string;
  Len, SepPos: Integer;
begin
  Result := '';
  try
    { 区服名多级兜底(与旧版插件显示行为对齐):
      ① 游戏主窗口标题" - "分隔的第一段(客户端标题格式"区服名 - 游戏名")
      ② 窗口标题全文
      ③ ClientName(EXE名)去掉.exe及"-"后的尾部修饰(如"区服名-微端版.exe"→"区服名") }
    if (g_MainWnd <> 0) and IsWindow(g_MainWnd) then
    begin
      Len := GetWindowTextA(g_MainWnd, Buf, SizeOf(Buf));
      if Len > 0 then
      begin
        { AnsiString←AnsiChar数组 = 纯字节拷贝, 不做任何转码 }
        SetString(Raw, Buf, Len);
        Title := Trim(GbkPtrToStr(PChar(PAnsiChar(Raw))));
        SepPos := Pos(' - ', Title);
        if SepPos > 1 then
          Result := Trim(Copy(Title, 1, SepPos - 1))
        else if Title <> '' then
          Result := Title;
      end;
    end;
    if Result <> '' then Exit;

    { 兜底③: EXE名裁剪 —— "传奇实测-微端版.exe" → "传奇实测" }
    if Assigned(GameAPI.ClientName) then
    begin
      Fallback := GbkPtrToStr(GameAPI.ClientName);
      Fallback := Trim(Fallback);
      if Fallback = '' then Exit;
      if LowerCase(Copy(Fallback, Length(Fallback) - 3, 4)) = '.exe' then
        Delete(Fallback, Length(Fallback) - 3, 4);
      SepPos := Pos('-', Fallback);
      if SepPos > 1 then
        Fallback := Trim(Copy(Fallback, 1, SepPos - 1));
      if Fallback <> '' then
        Result := Fallback;
    end;
  except
  end;
end;

function TAcThread.RegisterSession: Boolean;
var
  URL, Json, Resp, PlayerName, ServerName, LocalIP: string;
  JSONObj: TJSONObject;
  Code: Integer;
  { v2.2.7: 网关下发的封挂开关状态 }
  AcKnown, AcOn: Boolean;
begin
  Result := False;
  { 注册时获取玩家角色名 }
 FCharacterName := GetPlayerName;
  FServerName := GetServerName;
  PlayerName := FCharacterName;
  ServerName := FServerName;
  URL := Format('http://%s:%d/v1/client/register', [FConfig.ServerIP, FConfig.ServerPort]);
 LocalIP := GetLocalIP;
  if FMachineCode = '' then
    FMachineCode := GetMachineCode;
 // 用 TJSONObject 构造
  JSONObj := TJSONObject.Create;
  try
    JSONObj.AddPair('server', ServerName);
    JSONObj.AddPair('character', PlayerName);
    JSONObj.AddPair('ip', LocalIP);
    JSONObj.AddPair('machine_code', FMachineCode);
    JSONObj.AddPair('process_count', TJSONNumber.Create(0));
    Json := JSONObj.ToString;
  finally
    JSONObj.Free;
  end;
 Resp := PostHttp(URL, Json);
 if Resp = '' then Exit;
  JSONObj := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
  if JSONObj <> nil then
  try
    Code := JSONObj.GetValue<Integer>('code', -1);
    { v1.4.1: 记录网关下发的挑战, 下一次心跳携带应答 SHA256hex(challenge:token) }
    FLastChallenge := JSONObj.GetValue<string>('challenge', '');
    { v2.2.7: 解析网关下发的封挂开关状态(替代 @ZYAC)。
      网关侧: ac_known = M2 在有效期内上报过; ac_on = 其上报的开关值。
      未知(旧网关/M2 未升级)一律按【关闭】—— 客户端不注册、不工作。 }
    AcKnown := JSONObj.GetValue<Boolean>('ac_known', False);
    AcOn := JSONObj.GetValue<Boolean>('ac_on', False);
    CruiseApplyGatewayAcState(AcKnown, AcOn);
    if Code = 0 then
      PlugLog(Format('[REG] ok: server=%s character=%s ac_known=%s ac_on=%s',
        [ServerName, PlayerName, BoolToStr(AcKnown, True), BoolToStr(AcOn, True)]))
    else
      PlugLog(Format('[REG] rejected: code=%d msg=%s', [Code,
        JSONObj.GetValue<string>('msg', '')]));
    { v2.2.7: 只有网关明确"已开启"才算注册成功 —— 未开启/未知时不进入保护循环 }
    Result := (Code = 0) and AcKnown and AcOn;
    if Code = 2 then
    begin
      { 未授权, 强制退出游戏 }
      PlugLog('[REG] code=2 (unauthorized/ip banned), exit game');
      GameMsg('账号已被封禁：' + JSONObj.GetValue<string>('msg', ''));
      Sleep(1500);
      ExitProcess(0);
    end;
  finally
    JSONObj.Free;
  end;
end;

{ 采集全量进程列表: "名称|MD5;名称|MD5;..." (由 proclist_req 命令即时触发,
  或每 5 分钟保活刷新一次, 不再塞进每 15 秒一次的心跳里——带宽节省)。
  MD5按EXE路径缓存, 同一路径整个会话只算一次; 打不开的系统进程只报名称。
  系统进程(Windows 内核/驱动/公共服务)在 IsSystemProcess 中判定, 直接丢弃,
  列表只保留用户级应用(微信、输入法、外挂程序、登录器等), 既精简带宽又
  方便管理端排查。 }
{ v1.4.1 二期: 定位游戏进程PID。
  插件若捆绑在游戏客户端内, 本进程即游戏进程; 否则用已记录的游戏主窗口反查。 }
function TAcThread.FindGamePid: DWORD;
var
  Pid: DWORD;
begin
  Result := GetCurrentProcessId;
  if (g_MainWnd <> 0) and IsWindow(g_MainWnd) then
  begin
    GetWindowThreadProcessId(g_MainWnd, Pid);
    if Pid <> 0 then Result := Pid;
  end;
end;

{ v1.4.1 二期: 枚举游戏进程加载的模块(注入式加速的外挂DLL就在其中)。
  过滤: 路径在Windows目录下的系统/官方模块跳过; 上限40个; 文件MD5哈希。
  跨位数枚举会失败(x86插件↔x64游戏), 此时返回空串即跳过, 不报错。 }
function TAcThread.CollectGameModuleList(const GamePid: DWORD): string;
const
  MAX_MODULES = 40;
var
  Snap: THandle;
  ME: TModuleEntry32;
  WinDir: string;
  Path, Name: string;
  Count: Integer;
  Md5: string;
begin
  Result := '';
  SetLength(WinDir, MAX_PATH);
  SetLength(WinDir, GetWindowsDirectory(PChar(WinDir), MAX_PATH));
  WinDir := IncludeTrailingPathDelimiter(LowerCase(WinDir));

  Snap := CreateToolhelp32Snapshot(TH32CS_SNAPMODULE, GamePid);
  if Snap = INVALID_HANDLE_VALUE then Exit;   { 跨位数枚举失败: 静默跳过 }
  try
    FillChar(ME, SizeOf(ME), 0);
    ME.dwSize := SizeOf(ME);
    Count := 0;
    if not Module32First(Snap, ME) then Exit;
    repeat
      Path := LowerCase(string(ME.szExePath));
      Name := string(ME.szModule);
      { Windows目录下的模块=系统/官方库, 跳过; 其余(游戏目录/临时目录)为候选 }
      if (Path <> '') and (Pos(WinDir, Path) = 1) then Continue;
      Md5 := CalcFileMD5(string(ME.szExePath));
      if Md5 = '' then Continue;
      if Result <> '' then Result := Result + ';';
      Result := Result + Name + '|' + Md5;
      Inc(Count);
    until (Count >= MAX_MODULES) or (not Module32Next(Snap, ME));
  finally
    CloseHandle(Snap);
  end;
end;

{ v1.4.1 二期: 枚举"加载路径在Windows目录之外"的活动内核驱动。
  正规驱动都在 \Windows\System32\drivers\ 下; 装在游戏目录/临时目录的
  .sys 是强特征。读取服务清单无需管理员权限。上限20个。 }
{ v1.4.1 二期: psapi.dll 内核驱动枚举(无需管理员权限) —— 本地声明避免单元参数风格差异 }
function _psapi_EnumDeviceDrivers(lvDrivers: PPointer; cb: DWORD; var Needed: DWORD): BOOL; stdcall;
  external 'psapi.dll' name 'EnumDeviceDrivers';
function _psapi_GetDeviceDriverFileNameA(ImageBase: Pointer; FileName: PAnsiChar; Size: DWORD): DWORD; stdcall;
  external 'psapi.dll' name 'GetDeviceDriverFileNameA';
function _psapi_GetDeviceDriverBaseNameA(ImageBase: Pointer; BaseName: PAnsiChar; Size: DWORD): DWORD; stdcall;
  external 'psapi.dll' name 'GetDeviceDriverBaseNameA';
function _psapi_GetWindowsDirectoryW(pBuffer: PWideChar; uSize: UINT): UINT; stdcall;
  external 'kernel32.dll' name 'GetWindowsDirectoryW';

{ v1.4.1 二期: 收集"加载路径在Windows目录之外"的活动内核驱动。
  正规驱动都在 \Windows\System32\drivers\ 下; 装在游戏目录/临时目录的
  .sys 是强特征。返回格式: "BaseName|MD5;BaseName|MD5;..." 上限20个。 }
function TAcThread.CollectDriverList: string;
const
  MAX_DRIVERS = 20;
var
  Drivers: array[0..255] of Pointer;
  Needed: DWORD;
  Count, I: Integer;
  FileNameA, BaseNameA: AnsiString;
  FileName, BaseName, Md5, WinDir: string;
begin
  Result := '';
  SetLength(WinDir, MAX_PATH);
  SetLength(WinDir, _psapi_GetWindowsDirectoryW(PWideChar(WinDir), MAX_PATH));
  WinDir := IncludeTrailingPathDelimiter(LowerCase(WinDir));

  FillChar(Drivers, SizeOf(Drivers), 0);
  Needed := 0;
  if not _psapi_EnumDeviceDrivers(@Drivers[0], SizeOf(Drivers), Needed) then Exit;
  Count := Needed div SizeOf(Pointer);
  if (Count = 0) or (Count > Length(Drivers)) then Count := Length(Drivers);

  SetLength(FileNameA, MAX_PATH + 1);
  SetLength(BaseNameA, MAX_PATH + 1);

  for I := 0 to Count - 1 do
  begin
    if Drivers[I] = nil then Continue;
    FillChar(FileNameA[1], MAX_PATH, 0);
    FillChar(BaseNameA[1], MAX_PATH, 0);
    if (_psapi_GetDeviceDriverFileNameA(Drivers[I], PAnsiChar(FileNameA), MAX_PATH) = 0) or
       (_psapi_GetDeviceDriverBaseNameA(Drivers[I], PAnsiChar(BaseNameA), MAX_PATH) = 0) then
      Continue;
    FileName := LowerCase(Trim(string(AnsiString(PAnsiChar(FileNameA)))));
    BaseName := Trim(string(AnsiString(PAnsiChar(BaseNameA))));
    if (FileName = '') or (BaseName = '') then Continue;
    { 只收 Windows 目录之外的驱动 —— 正规驱动都在 drivers 目录下 }
    if Pos(WinDir, FileName) = 1 then Continue;
    Md5 := CalcFileMD5(FileName);
    if Md5 = '' then Continue;
    if Result <> '' then Result := Result + ';';
    Result := Result + BaseName + '|' + Md5;
    if Length(Result) > 4096 then Break;
  end;
end;

function Md5HexOf(const S: string; AUtf8: Boolean): string;
var
  B: TBytes; H: THashMD5; E: TEncoding;
begin
  if AUtf8 then
    B := TEncoding.UTF8.GetBytes(S)
  else
  begin
    E := TEncoding.GetEncoding(936);
    try B := E.GetBytes(S); finally E.Free; end;
  end;
  H := THashMD5.Create;
  H.Update(B);
  Result := UpperCase(H.HashAsString);
end;

function CollectWinProc(hWnd: HWND; lParam: LPARAM): BOOL; stdcall;
var
  Buf: array[0..511] of Char;
  Cls: array[0..255] of Char;
  R: Windows.TRect;
  Title, ClsName, SizeStr, Txt: string;
  pid: DWORD;
begin
  Result := True;
  if (G_WinCollect = nil) or (G_WinCollect.Count >= 40) then Exit;
  if not IsWindowVisible(hWnd) then Exit;
  if GetWindowTextLength(hWnd) <= 0 then Exit;
  if GetWindowText(hWnd, Buf, 512) <= 0 then Exit;
  Title := string(Buf);
  GetWindowThreadProcessId(hWnd, pid);
  if pid = GetCurrentProcessId then Exit;
  if GetClassName(hWnd, Cls, SizeOf(Cls)) <= 0 then Exit;
  ClsName := string(Cls);
  if GetWindowRect(hWnd, R) then
    SizeStr := IntToStr(R.Right - R.Left) + 'x' + IntToStr(R.Bottom - R.Top)
  else
    SizeStr := '';
  Txt := StringReplace(Title, ';', ' ', [rfReplaceAll]);
  Txt := StringReplace(Txt, '|', ' ', [rfReplaceAll]);
  G_WinCollect.Add(ClsName + '|' + SizeStr + '|' + Md5HexOf(Title, True) + '|' +
    Md5HexOf(Title, False) + '|' + Txt);
end;

{ v3: 采集本机可见顶层窗口, 供"全量取证"候选: "类名|WxH|md5u|md5g|标题;..." }
function CollectWindowList: string;
var
  i: Integer;
begin
  Result := '';
  G_WinCollect := System.Classes.TStringList.Create;
  try
    try
      EnumWindows(@CollectWinProc, 0);
    except
    end;
    for i := 0 to G_WinCollect.Count - 1 do
    begin
      if Result = '' then Result := G_WinCollect[i]
      else Result := Result + ';' + G_WinCollect[i];
    end;
  finally
    FreeAndNil(G_WinCollect);
  end;
end;

function TAcThread.CollectProcessList: string;
var
  hSnap: THandle;
  PE: TProcessEntry32;
  ProcName, LoweredProc, ExePath, FileMD5: string;
  FileDesc, FileCompany, WndTitle, Entry: string;
  hProc: THandle;
  PathBuf: array[0..MAX_PATH] of Char;
  Pid: DWORD;
begin
  Result := '';
  BuildPidTitleMap;  { v2.2.6: 一次 EnumWindows 建 PID→可见窗口标题映射, 循环内查表 }
  hSnap := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if hSnap = INVALID_HANDLE_VALUE then Exit;
  try
    PE.dwSize := SizeOf(TProcessEntry32);
    if Process32First(hSnap, PE) then
    begin
      repeat
        ProcName := string(PE.szExeFile);
        if ProcName = '' then Continue;
        LoweredProc := LowerCase(ProcName);
        { 丢弃系统进程: 保留 Mir2 主程序/登录器/外挂/输入法等用户级应用 }
        if IsSystemProcess(LoweredProc) then Continue;
        Pid := PE.th32ProcessID;
        ExePath := ''; FileMD5 := '';
        FileDesc := ''; FileCompany := ''; WndTitle := '';
        hProc := OpenProcess(PROCESS_QUERY_INFORMATION, False, Pid);
        if hProc <> 0 then
        begin
          try
            if GetModuleFileNameEx(hProc, 0, PathBuf, MAX_PATH) > 0 then
            begin
              ExePath := string(PathBuf);
              if not FPathMd5Cache.TryGetValue(ExePath, FileMD5) then
              begin
                FileMD5 := CalcFileMD5(ExePath);
                if FileMD5 <> '' then
                  FPathMd5Cache.Add(ExePath, FileMD5);
              end;
              { v2.2.6: 文件描述/公司名(VERSIONINFO, 函数内部按路径缓存) }
              GetFileVerInfo(ExePath, FileDesc, FileCompany);
            end;
          finally
            CloseHandle(hProc);
          end;
        end;
        { v2.2.6: 该进程的可见主窗口标题(回调内已清洗) }
        WndTitle := GetProcWindowTitle(Pid);
        { v2.2.6 六段格式: Name|MD5|Path|Desc|Company|Title
          兼容: 老格式为 Name 或 Name|MD5, 网关解析按段数自适应(网关须先升级部署)。
          各字段值经 SanitizeProcField 清洗, | ; " 换行一律换空格防错位 }
        Entry := SanitizeProcField(ProcName) + '|' + FileMD5 + '|' +
                 SanitizeProcField(ExePath) + '|' + FileDesc + '|' +
                 FileCompany + '|' + WndTitle;
        { v3.x 8-field format: append fields 7~8 = window-title MD5 (UTF8/GBK, same algo
          as window-capture flow), so ONE process candidate carries all four:
          name / MD5 / window-title / window-MD5. Empty when no visible title. }
        if WndTitle <> '' then
          Entry := Entry + '|' + Md5HexOf(WndTitle, True) + '|' + Md5HexOf(WndTitle, False)
        else
          Entry := Entry + '||';
        if Result <> '' then Result := Result + ';';
        Result := Result + Entry;
      until not Process32Next(hSnap, PE);
    end;
  finally
    CloseHandle(hSnap);
  end;
end;

{ Windows 系统进程黑名单 (不区分大小写): 这些内核/驱动/服务/通用壳进程
  每次都出现, 对排查外挂没有帮助, 统一丢弃以精简上报列表。
  匹配方式: 给每个名前后加分隔符, 用 Pos 精确命中, 避免 case 重复标签警告。
  ⚠ 注意: 任何可能被用作"外挂载体"的程序都不应该加进此表, 例如 mir.exe /
  登录器 / 各种辅助 / 注入器 / 第三方输入法 / 远程协助软件 都必须保留。 }
function TAcThread.IsSystemProcess(const LoweredName: string): Boolean;
const
  { 前后加 ';' 做定界符: 防止 "notepad.exe" 错误匹配到 "mynotepad.exe" 这类情况 }
  SYS_LIST: string = ';system;registry;secure system;memory compression;vmmem;'
    + 'smss.exe;csrss.exe;wininit.exe;winlogon.exe;services.exe;lsass.exe;'
    + 'lsm.exe;svchost.exe;fontdrvhost.exe;dwm.exe;runtimebroker.exe;explorer.exe;'
    + 'searchindexer.exe;searchhost.exe;taskhostw.exe;taskhostex.exe;sihost.exe;'
    + 'dashost.exe;audiodg.exe;securityhealthservice.exe;sppsvc.exe;wmiprvse.exe;'
    + 'wudfsvc.exe;wudfhost.exe;dllhost.exe;sppextcomobj.exe;backgroundtaskhost.exe;'
    + 'nvcontainer.exe;nvdisplay.container.exe;nvxdsync.exe;mcuicnt.exe;'
    + 'msmpeng.exe;msmpengsetup.exe;sgrmbroker.exe;conhost.exe;cmd.exe;'
    + 'powershell.exe;pwsh.exe;dmwappushservice.exe;searchui.exe;'
    + 'shellexperiencehost.exe;startmenuexperiencehost.exe;textinputhost.exe;'
    + 'ctfmon.exe;gamepanel.exe;gamingservices.exe;gamingservicesnet.exe;'
    + 'service host.exe;spoolsv.exe;mpdefendercoreservice.exe;'
    + 'securityhealthsystray.exe;systemsettings.exe;taskmgr.exe;notepad.exe;'
    + 'calc.exe;mspaint.exe;winstore.app.exe;regsvr32.exe;'
    + 'userinit.exe;win32calc.exe;winver.exe;mmc.exe;gpedit.exe;regedit.exe;';
begin
  Result := Pos(';' + LoweredName + ';', SYS_LIST) > 0;
end;

{ ===== v2.2.6 进程详情采集(实现) =====
  version.dll 声明/字段清洗/G_PidTitleMap/窗口回调 已前移到本单元实现区顶部
  (TAcThread.Destroy 先于本处使用 G_PidTitleMap, Delphi 先声明后使用)。 }

procedure TAcThread.BuildPidTitleMap;
begin
  if G_PidTitleMap = nil then
    G_PidTitleMap := TDictionary<Cardinal, string>.Create
  else
    G_PidTitleMap.Clear;
  EnumWindows(@PidTitleEnumProc, 0);
end;

function TAcThread.GetProcWindowTitle(const Pid: DWORD): string;
begin
  if (G_PidTitleMap <> nil) and not G_PidTitleMap.TryGetValue(Pid, Result) then
    Result := '';
end;

{ 读 EXE 的 VERSIONINFO FileDescription/CompanyName(已清洗), 结果按路径缓存
  (空结果也缓存, 避免每轮反复读失败文件)。Result=是否拿到任一信息 }
function TAcThread.GetFileVerInfo(const ExePath: string; out Desc, Company: string): Boolean;
var
  Cached, LangCode, Key: string;
  Size: DWORD;
  H: DWORD;
  Buf, P: Pointer;
  Len: UINT;
  Langs: PDWORD;
  PW: PWideChar;
  I: Integer;
begin
  Desc := ''; Company := '';
  if ExePath = '' then Exit(False);
  if FVerInfoCache.TryGetValue(ExePath, Cached) then
  begin
    I := Pos('|', Cached);
    if I > 0 then
    begin
      Desc := Copy(Cached, 1, I - 1);
      Company := Copy(Cached, I + 1, MaxInt);
    end;
    Result := (Desc <> '') or (Company <> '');
    Exit;
  end;
  Size := GetFileVersionInfoSizeW(PWideChar(ExePath), H);
  if (Size > 0) and (Size < 64 * 1024) then
  begin
    GetMem(Buf, Size);
    try
      if GetFileVersionInfoW(PWideChar(ExePath), 0, Size, Buf) then
      begin
        { 先读 Translation 拿语言代码页(中英文系统不同), 再拼 StringFileInfo 键 }
        if VerQueryValueW(Buf, '\VarFileInfo\Translation', P, Len) and (Len >= 4) then
        begin
          Langs := P;
          LangCode := IntToHex(LoWord(Langs^), 4) + IntToHex(HiWord(Langs^), 4);
          Key := '\StringFileInfo\' + LangCode + '\FileDescription';
          if VerQueryValueW(Buf, PWideChar(Key), P, Len) and (Len > 0) then
          begin
            PW := P;
            Desc := SanitizeProcField(PW);
          end;
          Key := '\StringFileInfo\' + LangCode + '\CompanyName';
          if VerQueryValueW(Buf, PWideChar(Key), P, Len) and (Len > 0) then
          begin
            PW := P;
            Company := SanitizeProcField(PW);
          end;
        end;
      end;
    finally
      FreeMem(Buf);
    end;
  end;
  Result := (Desc <> '') or (Company <> '');
  FVerInfoCache.AddOrSetValue(ExePath, Desc + '|' + Company);
end;

{ 取主屏物理分辨率: 宿主(D7游戏)未声明DPI感知, GetSystemMetrics/GetDeviceCaps
  在DPI虚拟化下都返回缩放后的逻辑值(如150%缩放的1920屏返回1280), 截屏只
  能拷到左上角一块。EnumDisplaySettings读的是显卡驱动当前模式, 永远是
  物理像素, 不受进程DPI上下文影响。失败时回退到HORZRES。 }
function GetPhysicalScreenSize(out W, H: Integer): Boolean;
const
  { ENUM_CURRENT_SETTINGS = DWORD(-1), 部分SDK未定义, 直接写字面量 }
  ENUM_CURRENT = DWORD($FFFFFFFF);
var
  DM: TDeviceMode;
begin
  Result := False;
  FillChar(DM, SizeOf(DM), 0);
  DM.dmSize := SizeOf(DM);
  if EnumDisplaySettings(nil, ENUM_CURRENT, DM) then
  begin
    W := DM.dmPelsWidth;
    H := DM.dmPelsHeight;
    if (W > 0) and (H > 0) then
      Result := True;
  end;
end;

{ 截屏并上传网关: 全屏BitBlt→JPEG(质量40)→Base64→POST /v1/client/screenshot。
  由心跳应答的 screenshot 命令触发, 管理端"截图客户端屏幕"主动查看用 }
procedure TAcThread.CaptureAndUploadScreenshot;
var
  ScreenDC: HDC;
  BMP: TBitmap;
  JPG: TJPEGImage;
  MS: TMemoryStream;
  W, H: Integer;
  URL, Json, Resp: string;
  JSONObj: TJSONObject;
begin
  PlugLog('[SHOT] screenshot command received, capturing...');
  try
    { 优先EnumDisplaySettings物理分辨率(DPI虚拟化免疫), 失败回退DC尺寸 }
    if not GetPhysicalScreenSize(W, H) then
    begin
      ScreenDC := GetDC(0);
      try
        W := GetDeviceCaps(ScreenDC, HORZRES);
        H := GetDeviceCaps(ScreenDC, VERTRES);
      finally
        ReleaseDC(0, ScreenDC);
      end;
    end;
    if (W <= 0) or (H <= 0) then Exit;
    PlugLog(Format('[SHOT] screen %dx%d', [W, H]));

    BMP := TBitmap.Create;
    JPG := TJPEGImage.Create;
    MS := TMemoryStream.Create;
    try
      BMP.PixelFormat := pf24bit;
      BMP.SetSize(W, H);
      ScreenDC := GetDC(0);
      try
        BitBlt(BMP.Canvas.Handle, 0, 0, W, H, ScreenDC, 0, 0, SRCCOPY);
      finally
        ReleaseDC(0, ScreenDC);
      end;
      JPG.CompressionQuality := 40;
      JPG.Assign(BMP);
      JPG.SaveToStream(MS);

      URL := Format('http://%s:%d/v1/client/screenshot',
        [FConfig.ServerIP, FConfig.ServerPort]);
      JSONObj := TJSONObject.Create;
      try
        JSONObj.AddPair('server', FServerName);
        JSONObj.AddPair('character', FCharacterName);
        JSONObj.AddPair('image', TNetEncoding.Base64.EncodeBytesToString(MS.Memory, MS.Size));
        Json := JSONObj.ToString;
      finally
        JSONObj.Free;
      end;
      Resp := PostHttp(URL, Json);
      PlugLog(Format('[SHOT] uploaded %dx%d jpeg=%d bytes resp=%s',
        [W, H, MS.Size, Resp]));
    finally
      MS.Free;
      JPG.Free;
      BMP.Free;
    end;
  except
    on E: Exception do
      PlugLog('[SHOT] exception: ' + E.Message);
  end;
end;

{ On-demand (or every 5 min keepalive) process list upload to /v1/client/proclist.
  When ImmediateCollect=True (default, triggered by gateway proclist_req command
  from UI) we always re-collect so the list shown to the admin is fresh.
  When ImmediateCollect=False (periodic keepalive inside Execute loop) we re-use
  any cache less than 30 seconds old to avoid redundant scanning. }
procedure TAcThread.UploadProcessList(ImmediateCollect: Boolean);
var
  URL, Json, Resp: string;
  JSONObj: TJSONObject;
  NowTick: Integer;
  NeedCollect: Boolean;
begin
  NowTick := GetTickCount div 1000;
  NeedCollect := ImmediateCollect;
  if (not NeedCollect) and ((FProcessListCache = '') or (NowTick - FProcListTick > 30)) then
    NeedCollect := True;

  if NeedCollect then
  begin
    try
      FProcessListCache := CollectProcessList;
      if FProcessListCache = '' then
        FProcessCountCache := 0
      else
        FProcessCountCache := Length(FProcessListCache) -
          Length(StringReplace(FProcessListCache, ';', '', [rfReplaceAll])) + 1;
      FProcListTick := NowTick;

      { v1.4.1 二期: 游戏模块(10分钟缓存) + 非Windows目录内核驱动(60分钟缓存)。
        随 proclist 一起上报, 供网关做候选差集提取(注入式/驱动类外挂线索) }
      if (FModuleListCache = '') or (NowTick - FModuleTick > 600) then
      begin
        FModuleListCache := CollectGameModuleList(FindGamePid);
        FModuleTick := NowTick;
      end;
      if (FDriverListCache = '') or (NowTick - FDriverTick > 3600) then
      begin
        FDriverListCache := CollectDriverList;
        FDriverTick := NowTick;
      end;
      { v3: 全量取证补窗口列表(60秒缓存) }
      if (G_WindowListCache = '') or (NowTick - G_WindowListTick > 60) then
      begin
        G_WindowListCache := CollectWindowList;
        G_WindowListTick := NowTick;
      end;
    except
      on E: Exception do
      begin
        PlugLog('[PROC] collect exception: ' + E.Message);
        Exit;
      end;
    end;
  end;

  if (FCharacterName = '') or (FServerName = '') then Exit;
  try
    URL := Format('http://%s:%d/v1/client/proclist', [FConfig.ServerIP, FConfig.ServerPort]);
    JSONObj := TJSONObject.Create;
    try
      JSONObj.AddPair('server', FServerName);
      JSONObj.AddPair('character', FCharacterName);
      JSONObj.AddPair('process_count', TJSONNumber.Create(FProcessCountCache));
      if FProcessListCache <> '' then
        JSONObj.AddPair('process_list', FProcessListCache);
      if FModuleListCache <> '' then
        JSONObj.AddPair('module_list', FModuleListCache);
      if FDriverListCache <> '' then
        JSONObj.AddPair('driver_list', FDriverListCache);
      if G_WindowListCache <> '' then
        JSONObj.AddPair('window_list', G_WindowListCache);
      Json := JSONObj.ToString;
    finally
      JSONObj.Free;
    end;
    Resp := PostHttp(URL, Json);
    PlugLog(Format('[PROC] uploaded count=%d bytes=%d resp=%s',
      [FProcessCountCache, Length(FProcessListCache), Resp]));
  except
    on E: Exception do
      PlugLog('[PROC] upload exception: ' + E.Message);
  end;
end;

procedure TAcThread.SendHeartbeat;
var
  URL, Json, Resp, PlayerName, ServerName: string;
  JSONObj: TJSONObject;
  ReqObj: TJSONObject;
  Cmd: string;
  NowTick: Integer;
  s: string;
  LocalIP: string;
begin
  { 角色名获取: 失败时返回空, 下次继续获取(玩家可能还在加载) }
  NowTick := GetTickCount div 1000;
  if (FCharacterName = '') or (NowTick - FLastRefresh > 60) then
  begin
    FCharacterName := GetPlayerName;
    if FCharacterName = '' then
      FCharacterName := '加载中...';  { 临时显示, 下次再取真实 }
    FServerName := GetServerName;
    FLastRefresh := NowTick;
  end
  else if FCharacterName = '加载中...' then
  begin
    { 上次没获取到, 再试一次 }
    s := GetPlayerName;
    if s <> '' then
      FCharacterName := s;
  end;
  PlayerName := FCharacterName;
  ServerName := FServerName;
  if FMachineCode = '' then
    FMachineCode := GetMachineCode;
  URL := Format('http://%s:%d/v1/client/heartbeat', [FConfig.ServerIP, FConfig.ServerPort]);
  LocalIP := GetLocalIP;
  // 用 TJSONObject 构造
  JSONObj := TJSONObject.Create;
  try
    JSONObj.AddPair('server', ServerName);
    JSONObj.AddPair('character', PlayerName);
    JSONObj.AddPair('ip', LocalIP);
    JSONObj.AddPair('machine_code', FMachineCode);
    { v1.4.1 挑战应答: 对上一轮网关下发的挑战回 SHA256hex(challenge:token),
      防止离线重放的伪造心跳; 网关响应会带新挑战供下一轮使用 }
    if FLastChallenge <> '' then
      { v2.2: 应答密钥 = 客户端部署令牌(与网关 FClientToken 校验一致) }
      JSONObj.AddPair('resp', THashSHA2.GetHashString(FLastChallenge + ':' + FClientToken));
    { 心跳已不再携带 process_list / process_count: 这两项数据大(每玩家约 6-10 KB)
      且实时性要求不高, 统一改为网关 RequestProcList → 客户端上传 /v1/client/proclist
      的"按需拉取"模式, 带宽减少约 85-90%。 }
    Json := JSONObj.ToString;
  finally
    JSONObj.Free;
  end;
  Resp := PostHttp(URL, Json);
  if Resp = '' then
  begin
    Inc(FHbFailStreak);
    if FHbFailStreak = 1 then
    begin
      PlugLog('[Heartbeat] 网关无响应,启动60秒缓冲计时...');
      PlugLog('[HB] send failed (gateway unreachable?), will not repeat log');
    end;
    { 网关掉线超过60秒(12次心跳), 强制踢下线(旧版同款策略) }
    if FHbFailStreak >= 12 then
    begin
      PlugLog('[Heartbeat] 网关掉线超过60秒,强制踢下线');
      GameMsg('封挂网关连接超时,请检查网络后重新登录');
      Sleep(1500);
      ExitProcess(0);
    end;
    Exit;
  end;
  if FHbFailStreak > 0 then
  begin
    PlugLog('[Heartbeat] 网关恢复连接,取消踢人计时');
    PlugLog(Format('[HB] recovered (after %d consecutive failures)', [FHbFailStreak]));
    FHbFailStreak := 0;
  end;
  JSONObj := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
  if JSONObj <> nil then
  try
    { v1.4.1: 取新一轮挑战, 下一次心跳应答它 }
    FLastChallenge := JSONObj.GetValue<string>('challenge', '');
    { v2.0.9: gateway marks whitelisted account's online chars -> skip local cheat scan }
    FClientWhitelisted := JSONObj.GetValue<Boolean>('client_wl', False);
    { v2.2.7: 每轮心跳都刷新封挂开关状态 —— 管理员运行中切开关可实时生效
      (顺带修掉旧 @ZYAC 链路"收到过一次回复就永不重查"的缺陷)。
      主循环下一轮 if not CruiseSrvAcEnabled then Break 会据此退出/继续。 }
    CruiseApplyGatewayAcState(
      JSONObj.GetValue<Boolean>('ac_known', False),
      JSONObj.GetValue<Boolean>('ac_on', False));
    Cmd := JSONObj.GetValue<string>('command', '');
    if Cmd = 'kick' then
    begin
      PlugLog('[HB] received kick command from gateway, exiting game');
      GameMsg('您被系统踢出游戏。' + #13#10#13#10 + '如有疑问请联系客服。');
      { 踢下线: 强制退出游戏, 不弹确认框 }
      Sleep(1000);
      ExitProcess(0);
    end
    else if Cmd = 'screenshot' then
      { 管理端主动截屏: 截全屏并上传, 玩家无感知 }
      CaptureAndUploadScreenshot
    else if Cmd = 'proclist_req' then
      { 管理端按需拉取进程: 立即采集(系统进程已过滤)并 POST /v1/client/proclist,
        上传成功后网关在线页会即时刷新进程数字段, 并弹出"查看进程列表"对话框 }
      UploadProcessList;
    // ban 分支已移除, 统一由 kick 处理
  finally
    JSONObj.Free;
  end;
end;

{ 窗口扫描用全局状态 (必须先于 Execute/EnumWindowsProc 声明) }
var
  G_WindowResult: string;
  { v3: 命中窗口的上下文(供上报候选/待审核) }
  G_WindowTitle, G_WindowValue, G_WindowClass, G_WindowSize: string;
  G_WindowMd5U, G_WindowMd5G: string;
  { 窗口判定级别: 0=无 1=仅标题命中(弱) 2=标题+MD5双命中(强) 3=仅MD5命中(强) }
  G_WindowVerdict: Integer;
  G_Signatures: array of TSignatureRule;

procedure TAcThread.Execute;
var
  TickCount: Integer;
  CheatName: string;
  NowTick: Integer;
  DbgName: string;
  RegAttempts: Integer;
  WaitLoops: Integer;
  Diag: string;
  DiagActor: TActor;
begin
  { v2.0.2诊断: 带进程ID+exe名 —— 登录器进程和游戏进程都会加载本DLL,
    只有游戏进程的引擎API有效; 静默等待时据此区分是哪个进程在等 }
  PlugLog(Format('[THREAD] started v%s pid=%d exe=%s gateway=%s:%d token=%d',
    [PLUGIN_VERSION_TEXT, GetCurrentProcessId, ExtractFileName(ParamStr(0)),
     FConfig.ServerIP, FConfig.ServerPort, Length(FClientToken)]));
  TickCount := 0;

  { 注册会话: 等玩家真正进入游戏(角色名非空)再发请求, 失败退避重试不放弃。
    旧逻辑3次重试(~6秒)后线程永久退出 —— DLL在客户端启动时加载, 玩家还在
    登录界面角色名为空, 注册必失败; 等玩家进游戏时线程已死, 网关从此无心跳
    (即"DLL已加载占用但无心跳"的根因) }
  { v2.1.2: 外层循环 — 封挂开关关闭后回到门禁等待; 重新打开则再次注册(双向实时切换) }
  repeat
  { ========================================================================
    v2.2.8 【死循环修复·重要】回到本层循环时必须重置 FRegistered。
    背景(2026-09-29 用户实测): v2.2.7 把"开关关闭后的等待"从门禁挪进了
    下方 register 循环(靠 30 秒退避)。但 register 循环的条件是
    `not FRegistered` —— 若不在每次回到 repeat 时把它清掉, 则主循环因
    "封挂被关闭" Break 回来后会【整个跳过注册】, 直接打印"安全防护已启动"
    → 主循环又立刻 Break → 无限空转(无 Sleep, CPU 打满 + 聊天框刷屏)。
    清零后: 关闭状态下会正常走 RegisterSession(返回 False) → 30 秒退避重查,
    既安静又不刷屏。 }
  FRegistered := False;

  { ========================================================================
    v2.2.7 【门禁】开关状态由网关下发(替代 v2.2.4 的 @ZYAC 链路)。
    ① 仍需先等玩家进游戏 —— register 要带角色名, 且网关按
       (server, character) 建会话; 角色名为空时不发请求只等待。
    ② 之后由下方 register 循环反复查询: 只有网关明确回 ac_on=true
       才算注册成功并进入保护循环; 未开启/未知时 30 秒退避重查。
    ③ 不再有"15 秒未应答就保守放行"—— 未知即【关闭】(用户 2026-09-28 拍板)。
    ======================================================================== }
  WaitLoops := 0;
  while not FStopFlag do
  begin
    FCharacterName := GetPlayerName;
    if FCharacterName <> '' then Break;
    Inc(WaitLoops);
    if WaitLoops mod 10 = 1 then
      PlugLog(Format('[GATE] waiting player in game #%d (聊天未就绪, 暂不发查询)',
        [WaitLoops]));
    Sleep(3000);
  end;
  if FStopFlag then Exit;

  { ========================================================================
    v2.2.7 【架构变更】开关状态改由【网关】下发(替代 @ZYAC 游戏聊天链路):
      M2 每 30s 把本服开关状态上报给网关, 网关在 register/heartbeat 响应里
      回 ac_known/ac_on, 客户端据此决定是否工作。
    语义(用户 2026-09-28 拍板): 未知/未开启一律【不注册、不工作】——
      ① 只有网关明确回 ac_known=true 且 ac_on=true 才注册并进入保护循环;
      ② ac_on=false(管理员关了) / ac_known=false(M2 未升级或网关刚重启)
         都只做等待 + 定期重新查询(下方 register 循环内 30s 退避);
      ③ 因此本段不再需要 @ZYAC 的"15s 未应答就保守放行"兜底逻辑。
    部署铁律: 必须先升级网关 + M2 插件(v2.2.6+), 最后升客户端 ——
      否则客户端拿不到 ac_on, 全服客户端都会停止工作。
    ======================================================================== }
  PlugLog('[GATE] player in game, query anti-cheat switch via gateway (register)...');

  RegAttempts := 0;
  WaitLoops := 0;
  while not FStopFlag and not FRegistered do
  begin
    FCharacterName := GetPlayerName;
    if FCharacterName = '' then
    begin
      { 玩家未进游戏(登录/选人界面), 不发请求只等待 }
      Inc(WaitLoops);
      { v2.0.2诊断: 每10轮(约30秒)输出等待原因, 定位"加载后静默"卡点 }
      if WaitLoops mod 10 = 1 then
      begin
        Diag := 'MySelfAPI=' + IntToStr(Ord(Assigned(GameAPI.MySelf))) +
                ' NameAPI=' + IntToStr(Ord(Assigned(ActorAPI.m_sUserName)));
        if Assigned(GameAPI.MySelf) then
        begin
          try
            DiagActor := GameAPI.MySelf();
            if DiagActor = nil then
              Diag := Diag + ' Actor=nil(still not in game)'
            else
              Diag := Diag + ' Actor=OK';
          except
            Diag := Diag + ' Actor=CRASH';
          end;
        end;
        PlugLog(Format('[REG] waiting player name #%d (%s)', [WaitLoops, Diag]));
      end;
      Sleep(3000);
      Continue;
    end;
    PlugLog('[REG] player name acquired: ' + FCharacterName);
    Inc(RegAttempts);
    try
      FRegistered := RegisterSession;
    except
      on E: Exception do
      begin
        PlugLog('[REG] exception: ' + E.ClassName + ' - ' + E.Message);
        FRegistered := False;
      end;
    end;
    if FRegistered then
      Break;
    { v2.2.7: 未注册成功时的退避重查。间隔按原因区分(重要!):
      - "未知"(ac_known=False): 常见于网关刚重启/M2 刚重启(状态表被清空) ——
        必须【快查 10s】尽快恢复注册。否则网关重启后本服长时间没有会话,
        M2 反向校验看到空名单, 连续 2 轮(约60s)可能把全服玩家误踢下线。
      - "明确关闭"(ac_known=True, ac_on=False): 管理员主动关的, 慢查 30s 足够。 }
    if CruiseSrvAcKnown then
      Sleep(30000)
    else
      Sleep(10000);
    if (RegAttempts mod 5 = 0) or (RegAttempts = 1) then
    begin
      if CruiseSrvAcKnown then
        PlugLog(Format('[REG] not active after %d tries (server AC switch is OFF), retrying...',
          [RegAttempts]))
      else
        PlugLog(Format('[REG] not active after %d tries (state unknown: M2/gateway not ready), retrying...',
          [RegAttempts]));
    end;
  end;

  { 注册成功: 聊天框置顶提示(不弹窗, 不打扰玩家)
    v2.2.8: 加"每进程只提示一次"保护 —— 即便将来再出现意外的循环路径,
    也绝不把聊天框刷爆(2026-09-29 刷屏事故的防御性补丁)。 }
  PlugLog('[REG] session active, anti-cheat running');
  if not g_StartMsgShown then
  begin
    g_StartMsgShown := True;
    ChatTopMsg('AntiCheat v' + PLUGIN_VERSION_TEXT + '  PROTECTED');
  end;

  { 注册成功后立即拉取特征库 }
  FetchSignatures;
  FLastSigFetch := GetTickCount div 1000;  { 避免首轮循环再拉一次 }

  TickCount := 0;
  while not FStopFlag do
  begin
    { v2.1.2: 在线中途切换 — 网关下发 ac_on=false 后立即停止心跳/扫描/上报,
      跳出主循环回到门禁等待; 心跳停发后网关 30s 自动清理会话。
      v2.2.7: 开关状态由每轮 SendHeartbeat 的响应自动刷新(见其内部
      CruiseApplyGatewayAcState 调用), 不再需要 @ZYAC 低频重查。 }
    if not CruiseSrvAcEnabled then Break;
    try
      SendHeartbeat;
    except
    end;

    { 每3次心跳(15秒)扫描一次外挂 }
    if (TickCount mod 3 = 0) and not FCheatDetected and not FClientWhitelisted then
    begin
      try
        { 反调试检测(方案①+②): 检测到静默上报, 走与外挂相同的踢人流程,
          攻击者视角与普通外挂检测无异, 无法定位到"哪一步暴露" }
        DbgName := DetectDebugger;
        if DbgName <> '' then
        begin
          FCheatDetected := True;
          ReportCheat('DebuggerDetected', DbgName);
          GameMsg('您因使用外挂程序被系统踢出游戏。' + #13#10#13#10 +
                  '检测原因：' + DbgName);
          GameMsg('请关闭外挂程序后重新登录。');
          Sleep(3000);
          ExitProcess(0);
        end;
        CheatName := ScanProcesses;
        if CheatName <> '' then
        begin
          FCheatDetected := True;
          ReportCheat(CheatName, '');
          GameMsg('您因使用外挂程序被系统踢出游戏。' + #13#10#13#10 +
                  '检测原因：' + CheatName);
          GameMsg('请关闭外挂程序后重新登录。');
          { 上报后等待服务端下发kick指令, 约3秒后强制退出 }
          Sleep(3000);
          ExitProcess(0);
        end
        else
        begin
          { 窗口检测: 窗口标题关键词 + 窗口标题MD5 【捆绑判定】
              - 标题+MD5 双命中 / 仅MD5命中 (G_WindowVerdict>=2) → 踢下线
              - 仅标题关键词命中 (G_WindowVerdict=1) → 隐形上报网关, 不打断玩家 }
          CheatName := ScanWindows;
          if CheatName <> '' then
          begin
            if G_WindowVerdict >= 2 then
            begin
              FCheatDetected := True;
              ReportCheat(CheatName, 'window-strong', 'kick', 'window', G_WindowValue,
                G_WindowTitle, G_WindowClass, G_WindowSize, G_WindowMd5U, G_WindowMd5G, 'window_scan');
              GameMsg('您因使用外挂程序被系统踢出游戏。' + #13#10#13#10 +
                      '检测原因：' + CheatName);
              GameMsg('请关闭外挂程序后重新登录。');
              Sleep(3000);
              ExitProcess(0);
            end
            else
              ReportCheat(CheatName, 'window-title-only', 'warn', 'window', G_WindowValue,
                G_WindowTitle, G_WindowClass, G_WindowSize, G_WindowMd5U, G_WindowMd5G, 'window_scan');   { v3: warn → 只记录/入候选, 不踢 }  { 隐形上报, 不踢 }
          end;
        end;
      except
      end;
    end;

    { 每12次心跳(60秒)重新拉取特征库; 顺带确保主窗口句柄有效(区服名提取用) }
    NowTick := GetTickCount div 1000;
    if NowTick - FLastSigFetch > 60 then
    begin
      try
        FetchSignatures;
        FLastSigFetch := NowTick;
      except
      end;
      SetGameTitleMark;
    end;

    { 保活进程数: 每 5 分钟上报一次, 让在线列表有当前进程数;
      真正的完整列表仅在网关 UI "查看进程列表" 时按需拉取 (省带宽)。
      ImmediateCollect=False 允许复用 30s 内的缓存避免重复采集。 }
    NowTick := GetTickCount div 1000;
    if (NowTick - FProcListTick > 300) or (FProcessCountCache = 0) then
    begin
      try
        UploadProcessList(False);
      except
      end;
    end;

    Inc(TickCount);
    Sleep(5000);
  end;
  until FStopFlag;
end;

{ ② gzip 辅助: 把服务端下发的 signatures_gz(=base64(gzip UTF-8 JSON))还原为明文 JSON 串。
  与网关 GzipUtf8 对称: windowBits=31 表示输入是 gzip 格式。 }
function GunzipUtf8(const B64: string): string;
var
  InBytes, OutBytes: TBytes;
  InStream: TBytesStream;
  Z: TZDecompressionStream;
  OutStream: TMemoryStream;
begin
  Result := '';
  InBytes := TNetEncoding.Base64.DecodeStringToBytes(B64);
  if Length(InBytes) = 0 then Exit;
  InStream := TBytesStream.Create(InBytes);
  try
    Z := TZDecompressionStream.Create(InStream, 31);
    try
      OutStream := TMemoryStream.Create;
      try
        OutStream.CopyFrom(Z, 0);
        SetLength(OutBytes, OutStream.Size);
        if OutStream.Size > 0 then
          Move(OutStream.Memory^, OutBytes[0], OutStream.Size);
        Result := TEncoding.UTF8.GetString(OutBytes);
      finally
        OutStream.Free;
      end;
    finally
      Z.Free;
    end;
  finally
    InStream.Free;
  end;
end;

{ 特征库获取 }

function TAcThread.FetchSignatures: Boolean;
var
  URL, Resp: string;
  JSONObj: TJSONObject;
  JSONArr: TJSONArray;
  i: Integer;
  Code: Integer;
  GzB64, GzJson: string;
  GzOwned: Boolean;
begin
  Result := False;
  GzOwned := False;
  JSONArr := nil;
  URL := Format('http://%s:%d/v1/client/signatures', [FConfig.ServerIP, FConfig.ServerPort]);
  Resp := PostHttp(URL, Format('{"version":%d,"gz":1}', [FSigVersion]));
  if Resp = '' then Exit;
  JSONObj := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
  if JSONObj = nil then Exit;
  try
    Code := JSONObj.GetValue<Integer>('code', -1);
    if Code <> 0 then Exit;
    FSigVersion := JSONObj.GetValue<Integer>('version', 0);
    JSONArr := JSONObj.GetValue('signatures') as TJSONArray;
    if JSONArr = nil then
    begin
      { ② 服务端可能回 signatures_gz(压缩); 解压后按同样结构填充 }
      GzB64 := JSONObj.GetValue<string>('signatures_gz', '');
      if GzB64 = '' then Exit;   { 无 signatures 也无 gz => 条件响应, 保留本地库 }
      GzJson := GunzipUtf8(GzB64);
      if GzJson = '' then
      begin
        PlugLog('[SIG] gzip decode failed, keep local');
        Exit;
      end;
      JSONArr := TJSONObject.ParseJSONValue(GzJson) as TJSONArray;
      if JSONArr = nil then Exit;
      GzOwned := True;   { 该数组由解压串新建, 需手动释放 }
    end;
    SetLength(FSignatures, JSONArr.Count);
    for i := 0 to JSONArr.Count - 1 do
    begin
      { id可能是数字或字符串 }
      try
        FSignatures[i].RuleID := IntToStr(JSONArr.Items[i].GetValue<Integer>('id', 0));
      except
        FSignatures[i].RuleID := JSONArr.Items[i].GetValue<string>('id', '');
      end;
      FSignatures[i].RuleName := JSONArr.Items[i].GetValue<string>('name', '');
      { kind对应type字段 }
      FSignatures[i].Kind := JSONArr.Items[i].GetValue<string>('kind', '');
      if FSignatures[i].Kind = '' then
        FSignatures[i].Kind := JSONArr.Items[i].GetValue<string>('type', '');
      { value对应pattern字段 }
      FSignatures[i].Value := JSONArr.Items[i].GetValue<string>('value', '');
      if FSignatures[i].Value = '' then
        FSignatures[i].Value := JSONArr.Items[i].GetValue<string>('pattern', '');
    end;
    PlugLog(Format('[SIG] fetched %d rules, version=%d',
      [Length(FSignatures), FSigVersion]));
    Result := True;
  finally
    if GzOwned then JSONArr.Free;
    JSONObj.Free;
  end;
end;

{ 计算文件MD5 }

function TAcThread.CalcFileMD5(const FilePath: string): string;
var
  fs: TFileStream;
  hash: THashMD5;
  buf: TBytes;
begin
  Result := '';
  if not FileExists(FilePath) then Exit;
  try
    fs := TFileStream.Create(FilePath, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(buf, fs.Size);
      if fs.Size > 0 then
        fs.ReadBuffer(buf[0], fs.Size);
    finally
      fs.Free;
    end;
    hash := THashMD5.Create;
    hash.Update(buf);
    Result := UpperCase(hash.HashAsString);
  except
  end;
end;

{ 获取本机IP }

function TAcThread.GetLocalIP: string;
var
  WSAData: TWSAData;
  HostEnt: PHostEnt;
  HostName: array[0..255] of AnsiChar;
  InAddr: TInAddr;
  pAddr: PAnsiChar;
begin
  Result := '127.0.0.1';
  try
    if WSAStartup($0202, WSAData) = 0 then
    begin
      try
        if gethostname(@HostName[0], 255) = 0 then
        begin
          HostEnt := gethostbyname(@HostName[0]);
          if HostEnt <> nil then
          begin
            if HostEnt.h_addr_list <> nil then
            begin
              pAddr := HostEnt.h_addr_list^;
              if pAddr <> nil then
              begin
                Move(pAddr^, InAddr, SizeOf(TInAddr));
                Result := string(inet_ntoa(InAddr));
              end;
            end;
          end;
        end;
      finally
        WSACleanup;
      end;
    end;
  except
    Result := '127.0.0.1';
  end;
end;

{ 获取机器码: CPU序列号 + 硬盘序列号 + MAC地址 }

function TAcThread.GetMachineCode: string;
var
  HddSerial: DWORD;
  VolumeFlags: DWORD;
  MaxCompLen: DWORD;
  VolName: array[0..255] of Char;
  FileSysName: array[0..255] of Char;
  CompName: array[0..255] of Char;
  CompNameSize: DWORD;
  Raw: string;
  hash: THashMD5;
  bytes: TBytes;
begin
  if FMachineCode <> '' then
  begin
    Result := FMachineCode;
    Exit;
  end;

  Result := 'UNKNOWN';
  try
    { 1. 硬盘序列号 (C盘卷序列号) }
    HddSerial := 0;
    FillChar(VolName, SizeOf(VolName), 0);
    FillChar(FileSysName, SizeOf(FileSysName), 0);
    if GetVolumeInformation('C:\', VolName, 256, @HddSerial,
       MaxCompLen, VolumeFlags, FileSysName, 256) then
    begin
      { 获取成功 }
    end;

    { 2. 计算机名 }
    CompNameSize := 256;
    FillChar(CompName, SizeOf(CompName), 0);
    GetComputerName(CompName, CompNameSize);

    { 3. 合并MD5 }
    Raw := Format('%08X', [HddSerial]) + '|' + string(CompName);
    bytes := TEncoding.UTF8.GetBytes(Raw);
    hash := THashMD5.Create;
    hash.Update(bytes);
    Result := UpperCase(hash.HashAsString);
    FMachineCode := Result;
  except
    Result := 'UNKNOWN';
  end;
end;

{ 进程扫描: processName + fileMd5 }

function TAcThread.ScanProcesses: string;
var
  hSnap: THandle;
  PE: TProcessEntry32;
  i: Integer;
  ProcName: string;
  ExePath: string;
  FileMD5: string;
  hProc: THandle;
  PathBuf: array[0..MAX_PATH] of Char;
  Md5Cache: TDictionary<string, string>;  // 单次扫描MD5缓存
begin
  Result := '';
  Md5Cache := TDictionary<string, string>.Create;
  try
    hSnap := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if hSnap = INVALID_HANDLE_VALUE then Exit;
  try
    PE.dwSize := SizeOf(TProcessEntry32);
    if Process32First(hSnap, PE) then
    begin
      repeat
        ProcName := string(PE.szExeFile);
        for i := 0 to High(FSignatures) do
        begin
          { processName: 精确匹配进程名 }
          if ((FSignatures[i].Kind = 'processName') or (FSignatures[i].Kind = 'process')) and
             SameText(ProcName, FSignatures[i].Value) then
          begin
            Result := FSignatures[i].RuleName + ' (进程:' + ProcName + ')';
            Exit;
          end;
          { fileMd5: 计算目标EXE的MD5 }
          if (FSignatures[i].Kind = 'fileMd5') or (FSignatures[i].Kind = 'file_hash') then
          begin
            hProc := OpenProcess(PROCESS_QUERY_INFORMATION, False, PE.th32ProcessID);
            if hProc <> 0 then
            begin
              try
                if GetModuleFileNameEx(hProc, 0, PathBuf, MAX_PATH) > 0 then
                begin
                  ExePath := string(PathBuf);
                  // MD5缓存: 同一路径只算一次
                  if not Md5Cache.TryGetValue(ExePath, FileMD5) then
                  begin
                    FileMD5 := CalcFileMD5(ExePath);
                    if FileMD5 <> '' then
                      Md5Cache.Add(ExePath, FileMD5);
                  end;
                  if (FileMD5 <> '') and SameText(FileMD5, FSignatures[i].Value) then
                  begin
                    Result := FSignatures[i].RuleName + ' (文件MD5匹配)';
                    Exit;
                  end;
                end;
              finally
                CloseHandle(hProc);
              end;
            end;
          end;
        end;
      until not Process32Next(hSnap, PE);
    end;
  finally
    CloseHandle(hSnap);
  end;
  finally
    Md5Cache.Free;
  end;
end;

{ 窗口扫描回调 }

function EnumWindowsProc(hWnd: HWND; lParam: LPARAM): BOOL; stdcall;
var
  TitleBuf: array[0..512] of Char;
  Title: string;
  TitleLen: Integer;
  i: Integer;
  TitleMD5, TitleMD5Gbk: string;
  bytes: TBytes;
  hash: THashMD5;
  UpperTitle, UpperVal: string;
  Enc: TEncoding;
  titleHit, md5Hit: Boolean;
  titleName, md5Name: string;
  titleVal, md5Val, ClsName, SizeStr: string;   { v3: 命中值 + 窗口类名/尺寸 }
  ClsBuf: array[0..255] of Char;
  R: Windows.TRect;
begin
  Result := True;
  if not IsWindowVisible(hWnd) then Exit;
  TitleLen := GetWindowText(hWnd, TitleBuf, 512);
  if TitleLen = 0 then Exit;
  SetString(Title, TitleBuf, TitleLen);

  if Length(G_Signatures) = 0 then Exit;

  UpperTitle := UpperCase(Title);
  titleHit := False; md5Hit := False;
  titleName := ''; md5Name := '';
  TitleMD5 := ''; TitleMD5Gbk := '';

  for i := 0 to High(G_Signatures) do
  begin
    { controlTitle / window / blacklist: 窗口标题关键词(子串) —— 弱信号 }
    if (G_Signatures[i].Kind = 'controlTitle') or (G_Signatures[i].Kind = 'window')
       or (G_Signatures[i].Kind = 'blacklist') then
    begin
      UpperVal := UpperCase(G_Signatures[i].Value);
      if (UpperVal <> '') and (Pos(UpperVal, UpperTitle) > 0) then
      begin
        titleHit := True;
        titleVal := G_Signatures[i].Value;
        if titleName = '' then
          titleName := G_Signatures[i].RuleName;
      end;
    end
    { windowMd5: 窗口标题MD5 —— 强信号(精确). UTF-8 优先, 不中再 GBK }
    else if (G_Signatures[i].Kind = 'windowMd5') or (G_Signatures[i].Kind = 'window_md5') then
    begin
      if TitleMD5 = '' then   { 同一窗口只算一次 MD5 }
      begin
        bytes := TEncoding.UTF8.GetBytes(Title);
        hash := THashMD5.Create;
        hash.Update(bytes);
        TitleMD5 := UpperCase(hash.HashAsString);

        Enc := TEncoding.GetEncoding(936);
        try
          bytes := Enc.GetBytes(Title);
        finally
          Enc.Free;
        end;
        hash := THashMD5.Create;
        hash.Update(bytes);
        TitleMD5Gbk := UpperCase(hash.HashAsString);
      end;
      if SameText(TitleMD5, G_Signatures[i].Value) or
         SameText(TitleMD5Gbk, G_Signatures[i].Value) then
      begin
        md5Hit := True;
        md5Val := G_Signatures[i].Value;
        md5Name := G_Signatures[i].RuleName;
      end;
    end;
  end;

  { v3: 命中即采集上下文: 窗口类名 + 尺寸 + 标题MD5(U8/GBK, 供候选上报) }
  ClsName := ''; SizeStr := '';
  if titleHit or md5Hit then
  begin
    if GetClassName(hWnd, ClsBuf, SizeOf(ClsBuf)) > 0 then ClsName := string(ClsBuf);
    if GetWindowRect(hWnd, R) then
      SizeStr := IntToStr(R.Right - R.Left) + 'x' + IntToStr(R.Bottom - R.Top);
    if TitleMD5 = '' then
    begin
      bytes := TEncoding.UTF8.GetBytes(Title);
      hash := THashMD5.Create; hash.Update(bytes); TitleMD5 := UpperCase(hash.HashAsString);
      Enc := TEncoding.GetEncoding(936);
      try bytes := Enc.GetBytes(Title); finally Enc.Free; end;
      hash := THashMD5.Create; hash.Update(bytes); TitleMD5Gbk := UpperCase(hash.HashAsString);
    end;
  end;

  { 标题关键词 + 标题MD5 双命中 → 强, 直接踢; 停止枚举 }
  if titleHit and md5Hit then
  begin
    G_WindowVerdict := 2;
    G_WindowResult := md5Name + ' + ' + titleName + ' (窗口:' + Title + ')';
    G_WindowTitle := Title; G_WindowValue := md5Val; G_WindowClass := ClsName; G_WindowSize := SizeStr;
    G_WindowMd5U := TitleMD5; G_WindowMd5G := TitleMD5Gbk;
    Result := False;
    Exit;
  end;

  { 仅 MD5 命中(精确) → 强, 踢; 停止枚举 }
  if md5Hit then
  begin
    G_WindowVerdict := 3;
    G_WindowResult := md5Name + ' (窗口MD5匹配:' + Title + ')';
    G_WindowTitle := Title; G_WindowValue := md5Val; G_WindowClass := ClsName; G_WindowSize := SizeStr;
    G_WindowMd5U := TitleMD5; G_WindowMd5G := TitleMD5Gbk;
    Result := False;
    Exit;
  end;

  { 仅标题关键词命中 → 弱, 只记录, 继续枚举找更强的窗口 }
  if titleHit and (G_WindowVerdict < 1) then
  begin
    G_WindowVerdict := 1;
    G_WindowResult := titleName + ' (仅标题命中:' + Title + ')';
    G_WindowTitle := Title; G_WindowValue := titleVal; G_WindowClass := ClsName; G_WindowSize := SizeStr;
    G_WindowMd5U := TitleMD5; G_WindowMd5G := TitleMD5Gbk;
  end;
end;

{ 窗口扫描: controlTitle + windowMd5 + blacklist }

function TAcThread.ScanWindows: string;
var
  i: Integer;
begin
  Result := '';
  G_WindowResult := '';
  G_WindowVerdict := 0;
  G_WindowTitle := ''; G_WindowValue := ''; G_WindowClass := ''; G_WindowSize := '';
  G_WindowMd5U := ''; G_WindowMd5G := '';
  { 复制特征到全局供回调使用 }
  SetLength(G_Signatures, Length(FSignatures));
  for i := 0 to High(FSignatures) do
    G_Signatures[i] := FSignatures[i];
  EnumWindows(@EnumWindowsProc, 0);
  Result := G_WindowResult;
end;

{ 上报外挂检测 }

procedure TAcThread.ReportCheat(const RuleName, Detail: string;
  const AAction: string = 'kick'; const AType: string = ''; const APattern: string = '';
  const ATitle: string = ''; const AClass: string = ''; const ASize: string = '';
  const AMd5U: string = ''; const AMd5G: string = ''; const ASource: string = '');
var
  URL, Json: string;
  JSONObj: TJSONObject;
begin
  URL := Format('http://%s:%d/v1/client/report', [FConfig.ServerIP, FConfig.ServerPort]);
  // 用 TJSONObject 构造, 自动处理转义
  JSONObj := TJSONObject.Create;
  try
    JSONObj.AddPair('character', FCharacterName);
    JSONObj.AddPair('server', FServerName);
    JSONObj.AddPair('rule', RuleName);
    JSONObj.AddPair('detail', Detail);
    JSONObj.AddPair('machine_code', FMachineCode);
    JSONObj.AddPair('action', AAction);   { v3: warn=网关只记录/入候选, 不踢 }
    { v3: 命中特征上下文(供网关→PHP待审核候选) }
    if AType <> ''    then JSONObj.AddPair('type', AType);
    if APattern <> '' then JSONObj.AddPair('pattern', APattern);
    if ATitle <> ''   then JSONObj.AddPair('window_title', ATitle);
    if AClass <> ''   then JSONObj.AddPair('window_class', AClass);
    if ASize <> ''    then JSONObj.AddPair('window_size', ASize);
    if AMd5U <> ''    then JSONObj.AddPair('window_md5_utf8', AMd5U);
    if AMd5G <> ''    then JSONObj.AddPair('window_md5_gbk', AMd5G);
    if ASource <> ''  then JSONObj.AddPair('source', ASource);
    Json := JSONObj.ToString;
  finally
    JSONObj.Free;
  end;
  PostHttp(URL, Json);
end;

{ ==================== 游戏主窗口定位 ==================== }
{ 枚举兜底: HookInitialize未回调前按进程查找主窗口 }
function EnumFindMainWindow(Wnd: HWND; lParam: LPARAM): BOOL; stdcall;
var
  PID: DWORD;
begin
  Result := True;
  GetWindowThreadProcessId(Wnd, PID);
  if (PID = GetCurrentProcessId) and IsWindowVisible(Wnd) and
     (GetWindow(Wnd, GW_OWNER) = 0) then
  begin
    HWND(Pointer(lParam)^) := Wnd;
    Result := False;  { 找到即停 }
  end;
end;

{ 定位并记录游戏主窗口句柄(不改窗口标题, 避免污染区服名提取) }
procedure SetGameTitleMark;
var
  MainWnd: HWND;
begin
  try
    MainWnd := g_MainWnd;
    if (MainWnd <> 0) and IsWindow(MainWnd) then Exit;  { 已有有效句柄 }
    MainWnd := 0;
    EnumWindows(@EnumFindMainWindow, LPARAM(@MainWnd));
    if MainWnd <> 0 then
      g_MainWnd := MainWnd;
  except
  end;
end;

{ 加载配置 }

{ v1.5: 旧静态传输密钥(XOR/TRANSFER_KEY)已淘汰作废——
  客户端通道密钥改由auth_token派生(见上方A2ChannelKey), 此处不再嵌入任何静态密钥 }

function LoadAcConfig: TAcConfig;
var
  hRes: THandle;
  hGlobal: THandle;
  pData: Pointer;
  DataSize: DWORD;
  Content: string;
  ConfigBytes: TBytes;
  JSONObj: TJSONObject;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.ServerIP := '127.0.0.1';
  Result.ServerPort := 25702;
  Result.EncryptKey := '';  { v1.5: 已废弃, 不再使用(通道密钥从auth_token派生) }

  { 从DLL资源段读取配置 }
  hRes := FindResource(HInstance, 'AC_CONFIG', PChar(10));
  if hRes = 0 then Exit;
  DataSize := SizeofResource(HInstance, hRes);
  if DataSize = 0 then Exit;
  hGlobal := LoadResource(HInstance, hRes);
  if hGlobal = 0 then Exit;
  pData := LockResource(hGlobal);
  if pData = nil then Exit;

  { resource bytes are UTF-8 JSON; decode via TBytes to avoid
    SetString PAnsiChar/UnicodeString overload mismatch }
  SetLength(ConfigBytes, Integer(DataSize));
  if DataSize > 0 then
    Move(pData^, ConfigBytes[0], DataSize);
  Content := TEncoding.UTF8.GetString(ConfigBytes);
  JSONObj := TJSONObject.ParseJSONValue(Content) as TJSONObject;
  if JSONObj <> nil then
  try
    Result.ServerIP := JSONObj.GetValue<string>('server_ip', '127.0.0.1');
    Result.ServerPort := JSONObj.GetValue<Integer>('server_port', 25702);
    { v2.2 P0-1: 新打包器写 client_token(客户端部署令牌); 兼容读旧 auth_token 字段。
      该令牌仅用于向网关注册会话, 不再作为 M2 凭据 }
    Result.ClientToken := JSONObj.GetValue<string>('client_token', '');
    if Result.ClientToken = '' then
      Result.ClientToken := JSONObj.GetValue<string>('auth_token', '');
    Result.DisableVM := JSONObj.GetValue<Boolean>('disable_vm', False);
  finally
    JSONObj.Free;
  end;
end;

{ 初始化入口 }

function VmCpuVendor: string;
var
  a, b, c, d: Cardinal;
begin
  { v1.6: 移除 x86 内嵌 asm(mov eax/CPUID), Win64/dcc64 不支持 asm 语法.
    x64 下用系统 cpuid 接口不可内联, 改为: 调用底层辅助, 取不到则返回空串.
    反VM判定仍由 uAntiDebug 的 PEB/调试口检测兜底, 该函数仅用于附加签名.
    注: 旧 32 位实现已不可用; 64 位直接经 GetArch/厂商字符串近似, 无则走通用. }
  a := $40000000; b := 0; c := 0; d := 0;
  {$IF defined(WIN64)}
    { 64位下不再内联cpuid; 通过 Win32_Processor 类近似不可靠, 直接返回空串
      (VM vendor 不作为上线硬块, 仅日志/诱饵; 丢功能换取可编译与稳定) }
    Result := '';
  {$ELSE}
    asm
      mov eax, a
      xor ecx, ecx
      cpuid
      mov b, ebx
      mov c, ecx
      mov d, edx
    end;
    SetLength(Result, 12);
    Move(b, Result[1], 4);
    Move(d, Result[5], 4);
    Move(c, Result[9], 4);
  {$ENDIF}
end;

type
  PVmAdapter = ^TVmAdapter;
  TVmAdapter = record
    Next: Pointer;
    ComboIndex: DWORD;
    AdapterName: array[0..127] of AnsiChar;
    Description: array[0..127] of AnsiChar;
    AddressLength: UINT;
    Address: array[0..15] of Byte;
  end;

function GetAdaptersInfo(AdapterInfo: Pointer; SizePointer: PDWORD): DWORD; stdcall;
  external 'iphlpapi.dll' name 'GetAdaptersInfo';

function VmMacHit: Boolean;
const
  ERR_BUF_OVERFLOW = 111;
var
  Size: DWORD;
  Buf: array of Byte;
  A: PVmAdapter;
begin
  Result := False;
  Size := 0;
  if GetAdaptersInfo(nil, @Size) <> ERR_BUF_OVERFLOW then Exit;
  if Size = 0 then Exit;
  SetLength(Buf, Size);
  if GetAdaptersInfo(Pointer(Buf), @Size) <> 0 then Exit;
  A := PVmAdapter(Pointer(Buf));
  while A <> nil do
  begin
    if A.AddressLength = 6 then
    begin
      if ((A.Address[0] = $00) and (A.Address[1] = $50) and (A.Address[2] = $56)) or { VMware }
         ((A.Address[0] = $00) and (A.Address[1] = $0C) and (A.Address[2] = $29)) or { VMware }
         ((A.Address[0] = $00) and (A.Address[1] = $05) and (A.Address[2] = $69)) or { VMware }
         ((A.Address[0] = $08) and (A.Address[1] = $00) and (A.Address[2] = $27)) or { VirtualBox }
         ((A.Address[0] = $52) and (A.Address[1] = $54) and (A.Address[2] = $00)) or { QEMU/KVM }
         ((A.Address[0] = $00) and (A.Address[1] = $1C) and (A.Address[2] = $42)) or { Parallels }
         ((A.Address[0] = $00) and (A.Address[1] = $16) and (A.Address[2] = $3E)) then  { Xen }
      begin
        Result := True;
        Exit;
      end;
    end;
    A := A.Next;
  end;
end;

function IsVirtualMachine: Boolean;
var
  v: string;
  cnt: Integer;
  hSnap: THandle;
  PE: TProcessEntry32;
  pn: string;
begin
  Result := False;
  { CPUID hypervisor vendor (Microsoft Hv = Win11 VBS/Hyper-V, excluded to avoid false positives) }
  v := LowerCase(VmCpuVendor);
  if (v = 'vmwarevmware') or (v = 'vboxvboxvbox') or (v = 'kvmkvmkvm') or
     (v = 'tcgctcgtcg') or (v = 'xenvmmxenvmm') or (v = 'prl hyperv') or
     (v = 'bochsbochs') then
  begin
    Result := True;
    Exit;
  end;
  { MAC OUI prefix }
  if VmMacHit then
  begin
    Result := True;
    Exit;
  end;
  { known VM guest process names }
  cnt := 0;
  hSnap := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if hSnap <> INVALID_HANDLE_VALUE then
  try
    PE.dwSize := SizeOf(TProcessEntry32);
    if Process32First(hSnap, PE) then
    repeat
      pn := LowerCase(string(PE.szExeFile));
      if (pn = 'vmtoolsd.exe') or (pn = 'vmwaretray.exe') or (pn = 'vmwareuser.exe') or
         (pn = 'vboxservice.exe') or (pn = 'vboxtray.exe') or (pn = 'vboxsvc.exe') or
         (pn = 'xenservice.exe') or (pn = 'prl_tools.exe') or (pn = 'prlcc.exe') or
         (pn = 'qemu-ga.exe') then Inc(cnt);
    until not Process32Next(hSnap, PE);
  finally
    CloseHandle(hSnap);
  end;
  if cnt >= 2 then Result := True;
end;
procedure InitAntiCheat;
var
  Config: TAcConfig;
begin
  Config := LoadAcConfig;
  PlugLog(Format('[INIT] gw=%s:%d tokenLen=%d disableVM=%d',
    [Config.ServerIP, Config.ServerPort, Length(Config.ClientToken), Ord(Config.DisableVM)]));

  { 虚拟机检测(打包页勾选 disable_vm 时): 计算异常不影响后续 }
  if Config.DisableVM then
  begin
    try
      if IsVirtualMachine then
      begin
        MessageBox(0, PChar('检测到虚拟机环境，为保障游戏公平，请使用实体机登录游戏！'), 'ACMsg', MB_OK or MB_ICONWARNING or MB_TOPMOST);
        ExitProcess(1);
      end;
    except
      on E: Exception do PlugLog('[INIT] vm-check exception: ' + E.Message);
    end;
  end;

  { 挂引擎初始化钩子: 失败仅降级(跳过标题钩子), 绝不阻断上线线程 }
  try
    if Assigned(HookAPI.GetHookInitialize) and Assigned(HookAPI.SetHookInitialize) then
    begin
      OldHookInitialize := HookAPI.GetHookInitialize();
      HookAPI.SetHookInitialize(AcHookInitialize);
      PlugLog('[INIT] engine hook installed');
    end;
  except
    on E: Exception do PlugLog('[INIT] engine-hook exception (degraded): ' + E.Message);
  end;

  { 上线/心跳线程: 必须保证一定启动。
    否则插件初始化里引擎侧偶发 AV(nil 解引用)会拖死注册线程, 造成"DLL已加载但不上线" }
  AcThread := nil;
  try
    AcThread := TAcThread.Create(Config);
    AcThread.Start;
    PlugLog('[INIT] ac-thread started');
  except
    on E: Exception do
    begin
      PlugLog('[INIT] ac-thread start exception: ' + E.ClassName + ' - ' + E.Message);
      AcThread := nil;
    end;
  end;

  { 窗口标题标记: 仅定位窗口, 失败无影响 }
  try
    SetGameTitleMark;
  except
  end;
end;

procedure UnInitAntiCheat;
var
  T: TAcThread;
begin
  T := AcThread;
  AcThread := nil;
  if T <> nil then
  begin
    T.Stop;
    { 等线程真正退出(最多5秒)再继续卸载: 线程可能正睡在心跳/检测循环里,
      DLL卸载后线程仍引用已卸载的代码段会直接崩溃。
      带超时: 线程卡死时宁可放弃Free也不能卡死M2的卸载流程 }
    if WaitForSingleObject(T.Handle, 5000) = WAIT_OBJECT_0 then
      T.Free;
  end;
  { 摘除聊天框窗口过程钩子, 防止DLL卸载后调用悬空指针导致崩溃 }
  UninstallChatHook;
end;

initialization
  InitializeCriticalSection(g_PlugLogLock);

finalization
  DeleteCriticalSection(g_PlugLogLock);

end.
