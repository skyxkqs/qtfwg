unit uHttpServer;

interface

uses
  Winapi.Windows,
  System.SysUtils, System.Classes, System.Generics.Collections,
  System.DateUtils, System.StrUtils, System.NetEncoding, System.ZLib, System.JSON,
  System.Hash,
  System.Net.HttpClient,
  IdHTTPServer, IdCustomHTTPServer, IdContext, IdSchedulerOfThread, uConfig, uCrypto,
  uSessions;

type
  TClientInfo = class
  public
    Server: string;
    Character: string;
    IP: string;
    MachineCode: string;
    ProcessCount: Integer;
    WindowList: string;
    DllList: string;
    ProcessList: string;
    LastHeartbeat: TDateTime;
    CreatedAt: TDateTime;
    PendingCommand: string;
    PendingCommandData: string;
    ProclistReqTick: Int64; { v2.1.7: tick when proclist_req was issued (cheat/manual); periodic auto-upload skips candidate collect }
    CandTickMs: Int64;   { v1.4.1 候选取证60秒冷却(每玩家) }
    { v1.4.1 挑战应答: 网关每次心跳响应下发随机challenge, 客户端下一次心跳必须
      携带 SHA256hex(challenge+':'+token) 应答 —— 离线重放的旧上报包无法应答
      当前挑战。ChallengeOK=True 表示该会话至少正确应答过一次 }
    Challenge: string;
    ChallengeOK: Boolean;
  end;

  { v2.2.9: 每个区服的"封挂开关"状态 —— 由 M2 插件在 /v1/m2/online 里主动上报
    (ac_enabled 字段)。网关据此回答客户端"本服封挂是否开启"。
    LastReportMs = GetTickCount64, 超过 AC_STATE_VALID_SEC 视为过期(=未知)。
    设计要点(用户 2026-09-28 拍板):
      - 未知/过期 一律按【关闭】处理 —— 只有 M2 明确上报"已开启"客户端才工作;
        彻底解决"M2 没开封挂、登录器捆了插件却仍注册"的问题。
      - 客户端不再走 @ZYAC(游戏聊天)问 M2, 开关状态统一以网关为准(可实时刷新)。 }
  TServerAcState = class
  public
    Enabled: Boolean;
    LastReportMs: UInt64;   { = GetTickCount64, 与 GetTickCount64 同宽避免混算警告 }
    Version: string;   { 上报的 M2 插件版本, 便于排查 }
  end;

  TDetectionLog = class
  public
    LogTime: TDateTime;
    Server: string;
    Account: string;
    IP: string;
    MachineCode: string;
    Character: string;
    Rule: string;
    Detail: string;
    Action: string;
  end;

  TBanEntry = class
  public
    BanType: string;   { 'event'=M2 speed-detect event ban (merged); 'ip'/'machine'/'account'=legacy (manually added) }
    Value: string;     { ban value for legacy types; account for event }
    Account: string;   { event: account }
    IP: string;        { event: banned IP }
    Machine: string;   { event: machine code }
    Reason: string;
    CreatedAt: TDateTime;
    IsWhitelist: Boolean;
  end;

  TSessionChangeEvent = procedure(Sender: TObject; Count: Integer) of object;
  { Detection event: Log is a TEMPORARY snapshot owned by the server and freed
    as soon as the handler returns. Handlers must read fields synchronously and
    must NOT store the pointer (the original lives inside FDetections and can be
    freed by a concurrent cleanup at any moment). }
  TDetectionEvent = procedure(Sender: TObject; Log: TDetectionLog) of object;
  TM2LogEvent = procedure(Sender: TObject; const Line: string) of object;
  TProcListReceivedEvent = procedure(Sender: TObject; const Server, Character,
    ProcessList: string; ProcessCount: Integer) of object;

  TAntiCheatServer = class
  private
    FHttpServer: TIdHTTPServer;
    FPort: Integer;
    FClients: TObjectDictionary<string, TClientInfo>;
    FDetections: TObjectList<TDetectionLog>;
    FBans: TObjectList<TBanEntry>;
    FActive: Boolean;
    FSignaturesJson: string;
    FSigVersion: Integer;
    FGzipSignatures: TBytes;
    FWhitelist: TStringList;   { v3: 进程白名单(每行 name|md5|path, 小写), 候选采集前过滤 }   { ② 特征库 gzip 预压缩缓存(SetSignatures 同步后刷新); HandleSignatures 在客户端请求 gz=1 时回 signatures_gz }
    FAuthToken: string;
    { v2.2 P0-1: 客户端部署令牌(打包进插件AC_CONFIG) —— 与FAuthToken(M2通道)分离。
      /v1/client/* 不再认 FAuthToken; 插件先用 deploy_token 注册会话, 之后凭
      session_key 签名通信。FClientToken 为空 = 未启用, 客户端端点 fail-close }
    FClientToken: string;
    FSessions: TACSessionManager;
    FClientWL: TDictionary<string, TDictionary<string, Boolean>>;   { server -> (character -> client-release) }
    FOnClientChange: TSessionChangeEvent;
    FOnDetection: TDetectionEvent;
    FOnM2Log: TM2LogEvent;
    FOnProcListReceived: TProcListReceivedEvent;
    FLock: TMultiReadExclusiveWriteSynchronizer;
    { Advert forwarding: PHP gateway credentials & cache }
    FAdLock: TRTLCriticalSection;
    FAdCache: TDictionary<string, string>;       { cache key -> full JSON response }
    FAdCacheExpire: TDictionary<string, TDateTime>;
    FPhpGatewayURL: string;
    FPhpCdk: string;
    FPhpMachine: string;
    { M2 endpoint source-IP whitelist (m2_allow.txt) with hot-reload cache }
    FM2AllowLock: TRTLCriticalSection;
    FM2AllowList: TList<string>;
    FM2AllowLoadTick: Int64;
    FM2AllowMissing: Boolean;  { v2.0: m2_allow.txt缺失标记(fail-close用) }
    { v1.4.1 候选特征收集: 待上报队列 + 特征库快速查表 + 客户密钥 }
    FCandLock: TRTLCriticalSection;
    FCandPending: TStringList;              { 每行: md5|name|server|character }
    FCandFlushing: Boolean;                 { v2.1.3: 候选上报在飞标志(互斥), 防止线程叠加 }
    FReportedMd5: TDictionary<string, Int64>;      { v2.1.6 dedup: md5 -> last-collect tick }
    FRuleMd5: TDictionary<string, Boolean>;   { 已知 fileMd5 特征(lowercase) }
    FRuleNames: TDictionary<string, Boolean>; { 已知 processName 特征(lowercase) }
    FCustomerKey: string;                     { 每客户HMAC密钥(激活后下发) }
    { v2.2.9: server -> 封挂开关状态(由 M2 /v1/m2/online 上报维护)。
      读写都走 FLock; 客户端 register/heartbeat 响应据此下发 ac_on/ac_known }
    FServersAc: TObjectDictionary<string, TServerAcState>;
    function MakeKey(const Server, Character: string): string;
    { v2.2.9: 查该服封挂开关是否"已知且开启"。
      返回 True = M2 在有效期内上报过, Enabled 输出其状态;
      返回 False = 未知/过期(调用方按【关闭】处理) }
    function ServerAcKnown(const Server: string; out Enabled: Boolean): Boolean;
    { v2.2.9: 生成 register/heartbeat 响应里的开关字段片段
      (如 ,"ac_on":true,"ac_known":true); 供两个 handler 复用 }
    function AcStateJsonFrag(const Server: string): string;
    function ClientWlContains(const Server, Character: string): Boolean;
    procedure HandleM2ClientWhitelist(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    procedure DoCommandGet(AContext: TIdContext;
      ARequestInfo: TIdHTTPRequestInfo; AResponseInfo: TIdHTTPResponseInfo);
    procedure HandleRegister(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    procedure HandleHeartbeat(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    procedure HandleReport(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    procedure HandleScreenshot(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    procedure HandleProcList(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    procedure HandleCommand(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    procedure HandleCheck(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    procedure HandleM2Online(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    procedure HandleM2SpeedDetect(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    procedure HandleSignatures(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    { Advert endpoint handlers (forwarded to PHP gateway api.php) }
    procedure HandleAdverts(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    procedure HandleM2Panel(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    function  ForwardPhpGet(const Action, ExtraQuery: string): string;
    { v1.5 R1混合信封往返: 对PHP网关api.php发一次加密请求并解密响应。
      淘汰XOR/TRANSFER_KEY(与uApiClient.PostApi同协议) }
    function  PhpRoundTrip(const URL, Json: string; out RespPlain: string): Boolean;
    procedure AdCacheSet(const Key: string; const Json: string);
    function  AdCacheGet(const Key: string; out Json: string): Boolean;
    function ParseJsonBody(ARequestInfo: TIdHTTPRequestInfo): string;
    function DecryptData(const ARequestInfo: TIdHTTPRequestInfo; const Encoded: string): string;
    function GetJsonValue(const Json, Key: string): string;
    function GetJsonInt(const Json, Key: string): Integer;
    { Fallback when client reports process_count=0 (old clients/upgrade window):
      count semicolons in process_list to derive a non-zero count.  Used for all
      four heartbeat endpoints. }
    function SafeProcessCount(Reported: Integer; const ProcessList: string): Integer;
    procedure CleanupExpired;
    procedure NotifyClientChange;
    function IsBanned(const IP, MachineCode: string): Boolean;
    procedure NotifyM2Log(const Line: string);
    { M2 endpoint source auth: whitelist m2_allow.txt (one IP per line, ; or # comments,
      empty/missing file = allow all for backward compatibility), reloaded at most every 60s }
    procedure RefreshM2AllowList;
    function IsM2SourceAllowed(const RemoteIP: string): Boolean;
    { v1.4.1 候选收集(调用方须持有FLock写锁) }
    procedure CollectCandidatesLocked(const Server, Character: string; Client: TClientInfo);
  public
    constructor Create(APort: Integer);
    destructor Destroy; override;
    function Start: Boolean;
    procedure Stop;
    function GetClientCount: Integer;
    { GetClients/GetClient return OWNED snapshot copies (deep-copied fields) made
      under the read lock. The original objects live inside FClients (doOwnsValues)
      and can be freed at any moment by an Indy thread via CleanupExpired, so the
      UI must never hold references to the originals. Caller is responsible for
      freeing every returned TClientInfo after use. }
    function GetClients: TArray<TClientInfo>;
    function GetClient(const Server, Character: string): TClientInfo;
    function GetDetections: TArray<TDetectionLog>;
    function GetBans: TArray<TBanEntry>;
    procedure KickClient(const Server, Character: string);
    procedure RequestScreenshot(const Server, Character: string);
    procedure RequestProcList(const Server, Character: string);
    function ClientExists(const Server, Character: string): Boolean;
    procedure KickByIP(const IP: string);
    procedure KickByMachine(const MachineCode: string);
    procedure BanClient(const Server, Character, Reason: string);
    procedure AddBan(const BanType, Value, Reason: string; IsWhitelist: Boolean; CreatedAt: TDateTime = 0);
    { M2 speed-detect event bans merge account/IP/machine into ONE record (keyed by account);
      repeat reports refresh CreatedAt instead of appending, so the list cannot grow unbounded }
    procedure AddBanEvent(const Account, IP, Machine, Reason: string; CreatedAt: TDateTime = 0);
    { ★死锁修复 v2.1.3: AddBanEvent 取 FLock 写锁; 已持 FLock 写锁的调用方必须用
      本 no-lock 变体, 否则同一线程二次 BeginWrite = MREW 永久死锁 = 网关假死 }
    procedure AddBanEventLocked(const Account, IP, Machine, Reason: string; CreatedAt: TDateTime = 0);
    { Remove one ban entry by index (order matches GetBans) }
    procedure RemoveBanAt(Index: Integer);
    procedure RemoveBan(const BanType, Value: string; IsWhitelist: Boolean = False);
    procedure ClearDetections;
    procedure SetSignatures(const SigJson: string; Version: Integer);
    procedure SetWhitelist(const AList: TStringList);   { v3: 同步进程白名单 }
    function IsWhitelisted(const AName, AMd5, APath: string): Boolean;   { v3: 是否命中白名单 }
    function IsWindowWhitelisted(const AClass, ATitle, AMd5U, AMd5G: string): Boolean;   { v3.x: 窗口维度白名单 }
    procedure SetAuthToken(const Token: string);
    { v2.2 P0-1: 客户端令牌与会话管理 }
    procedure SetClientToken(const Token: string);
    procedure RevokeClientSessions;
    { 会话鉴权+防重放: 校验 X-AC-Session/X-AC-Ts/X-AC-Nonce/X-AC-Sig 四头。
      命中输出会话密钥(响应加密用); 失败原因写入 Reason(日志用) }
    function VerifyClientSession(ARequestInfo: TIdHTTPRequestInfo;
      out SessKey: TBytes; out Reason: string): Boolean;
    procedure HandleClientSession(ARequestInfo: TIdHTTPRequestInfo;
      AResponseInfo: TIdHTTPResponseInfo);
    { v1.4.1 候选特征: 每客户密钥注入 + 待上报队列刷PHP }
    procedure SetCustomerKey(const Key: string);
    procedure FlushCandidates;
    { v2.2.10: 触发一次候选队列上传(后台匿名线程, 不阻塞调用方)。
      在飞互斥——已有上传线程未结束则本次直接返回。
      ⚠ 调用方必须在 FLock 之外(内部取 FCandLock 并做网络请求, 持 FLock 会阻塞服务) }
    procedure TriggerCandFlush;
    { Force an immediate reload of m2_allow.txt (called by the UI after saving,
      so new whitelist entries take effect right away instead of after 60s) }
    procedure ReloadM2AllowList;
    { Configure credentials for PHP-gateway advert forwarding }
    procedure SetGatewayForward(const GatewayUrl, Cdk, MachineCode: string);
    property Active: Boolean read FActive;
    property Port: Integer read FPort;
    property OnClientChange: TSessionChangeEvent
      read FOnClientChange write FOnClientChange;
    property OnDetection: TDetectionEvent
      read FOnDetection write FOnDetection;
    property OnM2Log: TM2LogEvent
      read FOnM2Log write FOnM2Log;
    property OnProcListReceived: TProcListReceivedEvent
      read FOnProcListReceived write FOnProcListReceived;
  end;

implementation

{ TAntiCheatServer }

{ Reload m2_allow.txt at most once per 60s. All HTTP threads share this cache;
  guarded by FM2AllowLock.
  v2.0: 文件缺失 = fail-close(M2端点全部拒绝) —— 旧版缺失=放行全部IP,
  白名单形同虚设; 删文件绕过白名单的攻击路径被堵死。 }
procedure TAntiCheatServer.RefreshM2AllowList;
var
  Path: string;
  NowTick: Int64;
  sl: TStringList;
  S: string;
  i: Integer;
  NeedLoad: Boolean;
begin
  { v2.0.2: m2_allow.txt 移入 data\ 目录(GetDataDir首次调用会自动迁移旧文件) }
  Path := GetDataDir + 'm2_allow.txt';
  NowTick := GetTickCount64;
  NeedLoad := False;
  EnterCriticalSection(FM2AllowLock);
  try
    if (FM2AllowLoadTick = 0) or (NowTick - FM2AllowLoadTick > 60000) then
      NeedLoad := True;
    if NeedLoad then
    begin
      FM2AllowLoadTick := NowTick;
      FM2AllowList.Clear;
      { v2.0.2: m2_allow.txt不存在时自动创建并预置本机IP(127.0.0.1),
        同机部署(M2与网关同服务器)开箱即用, 免去忘写本机IP导致上报被拒。
        只在文件缺失时创建, 已存在的文件绝不重写 —— 服主已配置的其他IP不会丢。
        创建失败(目录只读等)则维持fail-close, 不放行。 }
      if not FileExists(Path) then
      begin
        sl := TStringList.Create;
        try
          sl.Add('127.0.0.1');
          try
            sl.SaveToFile(Path);
          except
            { 写失败: 保持缺失状态走fail-close }
          end;
        finally
          sl.Free;
        end;
      end;
      FM2AllowMissing := not FileExists(Path);
      if not FM2AllowMissing then
      begin
        sl := TStringList.Create;
        try
          sl.LoadFromFile(Path);
          for i := 0 to sl.Count - 1 do
          begin
            S := Trim(sl[i]);
            if (S = '') or (S[1] = '#') or (S[1] = ';') then Continue;
            FM2AllowList.Add(LowerCase(S));
          end;
        finally
          sl.Free;
        end;
      end;
    end;
  finally
    LeaveCriticalSection(FM2AllowLock);
  end;
end;

procedure TAntiCheatServer.ReloadM2AllowList;
begin
  EnterCriticalSection(FM2AllowLock);
  try
    FM2AllowLoadTick := 0;  { reset stamp: next check reloads immediately }
  finally
    LeaveCriticalSection(FM2AllowLock);
  end;
  RefreshM2AllowList;
end;

function TAntiCheatServer.IsM2SourceAllowed(const RemoteIP: string): Boolean;
var
  S: string;
begin
  Result := False;
  RefreshM2AllowList;
  EnterCriticalSection(FM2AllowLock);
  try
    { v2.0 fail-close: m2_allow.txt 缺失或为空 = 拒绝全部
      (旧版缺失=放行全部, 删文件即可绕过白名单) }
    if FM2AllowMissing or (FM2AllowList.Count = 0) then
      Exit(False);
    for S in FM2AllowList do
      if S = LowerCase(Trim(RemoteIP)) then
        Exit(True);
  finally
    LeaveCriticalSection(FM2AllowLock);
  end;
end;

constructor TAntiCheatServer.Create(APort: Integer);
begin
  FPort := APort;
  FActive := False;
  FClients := TObjectDictionary<string, TClientInfo>.Create([doOwnsValues]);
  FDetections := TObjectList<TDetectionLog>.Create(True);
  FBans := TObjectList<TBanEntry>.Create;
  FLock := TMultiReadExclusiveWriteSynchronizer.Create;
  { Advert forward cache }
  InitializeCriticalSection(FAdLock);
  FAdCache := TDictionary<string, string>.Create;
  FAdCacheExpire := TDictionary<string, TDateTime>.Create;
  FPhpGatewayURL := '';
  FPhpCdk := '';
  FPhpMachine := '';
  FHttpServer := TIdHTTPServer.Create(nil);
  FHttpServer.DefaultPort := FPort;
  FHttpServer.OnCommandGet := DoCommandGet;
  { v2.1.4: KeepAlive 改 True —— 原 False 每请求新建连接+线程(Indy TIdThreadMgrDefault),
    客户端心跳(每5秒×N玩家)高频建连导致连接线程/句柄只增不减(线程16→321)。长连接复用连接线程。 }
  { v2.1.5: KeepAlive=True is KEPT. Although the client creates a new THTTPClient per request and
    closes it after each response (no server-side reuse), empirical run showed KeepAlive=False caused
    steady sustained thread growth in this env (16 -> 80+ within ~5 min after restart), while
    KeepAlive=True held ~16 threads. So True stays. The real backstop against unbounded growth is the
    MaxThreads hard cap applied in Start(). }
  FHttpServer.KeepAlive := True;
  FAuthToken := '';
  { v2.2 P0-1: 客户端会话表(nonce去重/限速都在内) }
  FSessions := TACSessionManager.Create;
  FClientToken := '';
  InitializeCriticalSection(FM2AllowLock);
  FM2AllowList := TList<string>.Create;
  FM2AllowLoadTick := 0;
  FM2AllowMissing := False;
  { v2.0.2: 构造时即初始化m2白名单 —— m2_allow.txt不存在则落盘预置127.0.0.1,
    不管激活与否文件都已就位; 已存在的文件绝不重写, 服主配置的其他IP不会丢 }
  RefreshM2AllowList;
  { v1.4.1 候选特征收集 }
  FCustomerKey := '';
  FCandPending := TStringList.Create;
  FRuleMd5 := TDictionary<string, Boolean>.Create;
  FRuleNames := TDictionary<string, Boolean>.Create;
  FReportedMd5 := TDictionary<string, Int64>.Create;
  { v2.2.9: 区服封挂开关状态表(由 M2 上报维护)。
    ⚠ 区服隔离铁律: key 一律用 LowerCase(Trim(server)) 归一化(与 MakeKey 同规),
    保持与现有 SameText(Client.Server, Server) 过滤语义一致 —— 否则
    "踏天行" / "TianXing" 会被当成两个服, 状态互相覆盖/取不到。 }
  FServersAc := TObjectDictionary<string, TServerAcState>.Create([doOwnsValues]);
  InitializeCriticalSection(FCandLock);
  FClientWL := TDictionary<string, TDictionary<string, Boolean>>.Create;
  FWhitelist := TStringList.Create;   { v3: 进程白名单 }
end;

destructor TAntiCheatServer.Destroy;
begin
  Stop;
  FHttpServer.Free;
  FClients.Free;
  FDetections.Free;
  FBans.Free;
  { v2.2.9: 开关状态表(在 FLock 释放前销毁) }
  FServersAc.Free;
  FLock.Free;
  FSessions.Free;
  { Advert forward cache cleanup }
  EnterCriticalSection(FAdLock);
  try
    FAdCache.Free;
    FAdCacheExpire.Free;
  finally
    LeaveCriticalSection(FAdLock);
  end;
  DeleteCriticalSection(FAdLock);
  FM2AllowList.Free;
  DeleteCriticalSection(FM2AllowLock);
  FCandPending.Free;
  FWhitelist.Free;
  FRuleMd5.Free;
  FRuleNames.Free;
  FReportedMd5.Free;
  { free client-release whitelist inner maps }
  for var SWL in FClientWL.Keys do FClientWL[SWL].Free;
  FClientWL.Free;
  DeleteCriticalSection(FCandLock);
  inherited;
end;

function TAntiCheatServer.MakeKey(const Server, Character: string): string;
begin
  Result := LowerCase(Trim(Server)) + '|' + LowerCase(Trim(Character));
end;

const
  { Heartbeat freshness threshold (seconds) — single source of truth shared by
    session/check, the M2 online filter and CleanupExpired (was 30/30/20) }
  HEARTBEAT_TIMEOUT_SEC = 30;
  { v2.1.6: per-submit candidate cap. PHP rejects a batch above its limit ('candidates ... too many');
    sending the whole growing queue once + re-queue-on-failure made the batch grow unboundedly (dead loop).
    Take at most this many per flush and drain incrementally. }
  MAX_CAND_PER_SUBMIT_LIMIT = 30;
  { v2.1.6: report-dedup TTL - after an md5 is queued/uploaded, do not recollect/re-upload it
    within this window. Ends the 'successful upload -> 5-min proclist recollects it -> re-upload' noise.
    Trade-off: PHP hit_count no longer grows every 10 min. }
  CAND_REPORT_DEDUP_MS = 6 * 60 * 60 * 1000;
  { v2.1.7: only collect candidates in HandleProcList when a proclist_req was issued within this window }
  PROC_LIST_COLLECT_WINDOW_MS = 60000;
  { Max stored length for client-supplied text fields (bytes/chars) }
  MAX_LEN_SERVER    = 64;
  MAX_LEN_CHARACTER = 64;
  MAX_LEN_MACHINE   = 64;
  MAX_LEN_ACCOUNT   = 64;
  MAX_LEN_WINDOW    = 32;
  MAX_LEN_ACTION    = 16;
  MAX_LEN_EVENT     = 32;
  MAX_LEN_DETAIL    = 2048;
  MAX_LEN_PROCLIST  = 32768;  { v2.2.6: 6段条目(Name|MD5|Path|Desc|Company|Title)约200B/条, 放宽到32768容~150条 }
  MAX_LEN_WINLIST   = 8192;
  MAX_LEN_DLLLIST   = 16384;
  { v2.2.9: M2 上报的"封挂开关"状态有效期(秒)。
    M2 每 30 秒拉一次 /v1/m2/online 并带上 ac_enabled; 90 秒 = 容忍连丢两轮。
    超过此期限未再上报 -> 视为未知 -> 客户端按【关闭】处理(用户 2026-09-28 拍板)。 }
  AC_STATE_VALID_SEC = 90;

{ v2.2.9: 查该服封挂开关是否"已知且开启"。
  返回 True = M2 在有效期(AC_STATE_VALID_SEC)内上报过, Enabled 输出其状态;
         False = 未知/过期/该服从未上报 —— 调用方一律按【关闭】处理。
  ⚠ 区服隔离: key 统一用 LowerCase(Trim(Server)) 归一化(与 MakeKey 同规),
    只查该服自己的条目, 绝不跨服回退/取"全局最近一条" —— 否则 A 服开、
    B 服没开时会互相污染(B 服客户端被 A 服状态放行)。 }
function TAntiCheatServer.ServerAcKnown(const Server: string;
  out Enabled: Boolean): Boolean;
var
  S: string;
  St: TServerAcState;
begin
  Enabled := False;
  Result := False;
  S := LowerCase(Trim(Server));
  if S = '' then Exit;
  FLock.BeginRead;
  try
    if FServersAc.TryGetValue(S, St) then
      if (St <> nil) and
         (GetTickCount64 - St.LastReportMs <= UInt64(AC_STATE_VALID_SEC) * 1000) then
      begin
        Enabled := St.Enabled;
        Result := True;
      end;
  finally
    FLock.EndRead;
  end;
end;

{ v2.2.9: 客户端 register/heartbeat 响应里追加的开关字段片段。
  已知: ,"ac_on":true|false,"ac_known":true
  未知: ,"ac_on":false,"ac_known":false   (客户端按关闭处理, 不注册)
  ⚠ JSON 布尔必须小写 true/false(BoolToStr 会给 'True' 导致客户端解析失败)。 }
function TAntiCheatServer.AcStateJsonFrag(const Server: string): string;
var
  On_, Known: Boolean;
begin
  Known := ServerAcKnown(Server, On_);
  if not Known then On_ := False;
  Result := Format(',"ac_on":%s,"ac_known":%s',
    [IfThen(On_, 'true', 'false'), IfThen(Known, 'true', 'false')]);
end;

function TAntiCheatServer.ParseJsonBody(ARequestInfo: TIdHTTPRequestInfo): string;
var
  Stream: TStringStream;
  Raw, EncData: string;
begin
  Result := '';
  Raw := '';
  // request body size limit: reject above 8MB
  // (screenshot upload carries base64 JPEG ~0.5MB; others are <16KB)
  if ARequestInfo.ContentLength > 8388608 then
    Exit;

  // 1. try to get "data" from Params (Indy parses x-www-form-urlencoded into Params)
  EncData := ARequestInfo.Params.Values['data'];
  if EncData <> '' then
  begin
    Result := DecryptData(ARequestInfo, EncData);
    Exit;
  end;

  // 2. read raw body from PostStream
  if ARequestInfo.PostStream <> nil then
  begin
    Stream := TStringStream.Create('', TEncoding.UTF8);
    try
      Stream.CopyFrom(ARequestInfo.PostStream, 0);
      Raw := Stream.DataString;
    finally
      Stream.Free;
    end;
  end;

  // 3. fall back to UnparsedParams
  if Raw = '' then
    Raw := ARequestInfo.UnparsedParams;

  // supported formats: data=A2信封(v1.5客户端上行)
  if Pos('data=', Raw) = 1 then
  begin
    Result := DecryptData(ARequestInfo, Copy(Raw, 6, MaxInt));
  end
  else
  begin
    Result := Raw;
  end;
end;

{ v1.5: A2信封解密(客户端插件上行)。
  v2.2 P0-1 通道选择:
    - 请求带 X-AC-Session 且会话有效 -> 用该会话 session_key 解密(常规客户端端点)
    - 否则用 FClientToken 派生密钥(仅 /v1/client/session 注册端点使用)
    - FAuthToken 旧通道已废除: 客户端持旧令牌一律解密失败(fail-close)。
      M2 通道(/v1/m2/*, /v1/session/*)走 body token 明文, 不经过本函数 }
function TAntiCheatServer.DecryptData(const ARequestInfo: TIdHTTPRequestInfo;
  const Encoded: string): string;
var
  Sid: string;
  SessKey: TBytes;
begin
  Result := '';
  if Trim(Encoded) = '' then Exit;
  { 会话通道优先: 插件注册成功后所有请求都携带 X-AC-Session }
  if FSessions <> nil then
  begin
    Sid := Trim(ARequestInfo.RawHeaders.Values['X-AC-Session']);
    if (Sid <> '') and FSessions.Lookup(Sid, SessKey) then
    begin
      Result := DecA2Envelope(SessKey, Encoded);
      Exit;
    end;
  end;
  { 注册通道: client_token 派生密钥(未配置 = 未启用, 拒绝) }
  if FClientToken = '' then Exit;
  Result := DecA2Envelope(A2ChannelKey(FClientToken), Encoded);
end;

function TAntiCheatServer.GetJsonValue(const Json, Key: string): string;
var
  V: TJSONValue;
  JSONObj: TJSONObject;
begin
  Result := '';
  V := TJSONObject.ParseJSONValue(Json);
  { 加固: 用 is 判断而非裸 as —— ParseJSONValue 对数组/标量返回非对象, 裸 as 抛 EInvalidCast }
  if (V <> nil) and (V is TJSONObject) then
  begin
    JSONObj := TJSONObject(V);
    try
      Result := JSONObj.GetValue<string>(Key, '');
    finally
      JSONObj.Free;
    end;
  end
  else if V <> nil then
    V.Free;
end;

function TAntiCheatServer.GetJsonInt(const Json, Key: string): Integer;
var
  V: TJSONValue;
  JSONObj: TJSONObject;
begin
  Result := 0;
  V := TJSONObject.ParseJSONValue(Json);
  { 加固: is 判断而非裸 as, 防 EInvalidCast }
  if (V <> nil) and (V is TJSONObject) then
  begin
    JSONObj := TJSONObject(V);
    try
      Result := JSONObj.GetValue<Integer>(Key, 0);
    finally
      JSONObj.Free;
    end;
  end
  else if V <> nil then
    V.Free;
end;

function TAntiCheatServer.SafeProcessCount(Reported: Integer; const ProcessList: string): Integer;
begin
  Result := Reported;
  if (Result = 0) and (ProcessList <> '') then
    { process_list format: "name[|MD5];name[|MD5];..." — count ';' + 1 }
    Result := Length(ProcessList) - Length(StringReplace(ProcessList, ';', '', [rfReplaceAll])) + 1;
end;

{ Cap client-supplied strings to a sane length: a forged report could otherwise
  carry megabyte-size fields into TClientInfo/TDetectionLog (memory blow-up). }
function CapStr(const S: string; MaxLen: Integer): string;
begin
  Result := S;
  if Length(Result) > MaxLen then
    Result := Copy(Result, 1, MaxLen);
end;

function TAntiCheatServer.ClientWlContains(const Server, Character: string): Boolean;
var
  Inner: TDictionary<string, Boolean>;
begin
  Result := False;
  if (Server = '') or (Character = '') then Exit;
  FLock.BeginRead;
  try
    if FClientWL.TryGetValue(LowerCase(Server), Inner) and (Inner <> nil) and
       Inner.ContainsKey(LowerCase(Character)) then Result := True;
  finally
    FLock.EndRead;
  end;
end;

procedure TAntiCheatServer.HandleM2ClientWhitelist(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Body, Token, Server, Chr: string;
  V: TJSONValue; Root: TJSONObject; Arr: TJSONArray; I, Cnt: Integer;
  Inner, NewInner: TDictionary<string, Boolean>;
begin
  AResponseInfo.ResponseNo := 200;
  Body := ParseJsonBody(ARequestInfo);
  Token := GetJsonValue(Body, 'token');
  if (FAuthToken <> '') and (Token <> FAuthToken) then
  begin
    NotifyM2Log('[Security] client_whitelist token failed ip=' + ARequestInfo.RemoteIP);
    AResponseInfo.ContentText := '{"code":1,"msg":"token failed"}';
    Exit;
  end;
  Server := CapStr(GetJsonValue(Body, 'server'), MAX_LEN_SERVER);
  if Server = '' then
  begin
    AResponseInfo.ContentText := '{"code":1,"msg":"server missing"}';
    Exit;
  end;
  NewInner := TDictionary<string, Boolean>.Create;
  try
    V := TJSONObject.ParseJSONValue(Body);
    try
      if (V <> nil) and (V is TJSONObject) then
      begin
        Root := TJSONObject(V);
        Arr := Root.GetValue<TJSONArray>('chars', nil);
        if Arr <> nil then
          for I := 0 to Arr.Count - 1 do
          begin
            Chr := CapStr(Arr.Items[I].Value, MAX_LEN_CHARACTER);
            if Chr <> '' then NewInner.AddOrSetValue(LowerCase(Chr), True);
          end;
      end;
    finally
      V.Free;
    end;
    Cnt := NewInner.Count;
    FLock.BeginWrite;
    try
      if FClientWL.TryGetValue(LowerCase(Server), Inner) then Inner.Free;
      FClientWL.AddOrSetValue(LowerCase(Server), NewInner);
      NewInner := nil;   { ownership moved into FClientWL }
    finally
      FLock.EndWrite;
    end;
  finally
    if NewInner <> nil then NewInner.Free;
  end;
  AResponseInfo.ContentText := '{"code":0,"msg":"ok","chars":' + IntToStr(Cnt) + '}';
  NotifyM2Log('[WL] client whitelist updated: server=' + Server + ' chars=' + IntToStr(Cnt));
end;

{ v1.4.1 心跳挑战: 每轮随机16hex, 客户端须回 SHA256hex(challenge+':'+token)。
  v2.0: 改用BCryptGenRandom —— 旧Delphi Random是可预测LCG,
  攻击者可推算后续挑战值; 挑战的可预测性直接削弱防重放机制 }
function MakeChallenge: string;
var
  B: TBytes;
  I: Integer;
begin
  Result := '';
  B := RandomBytes(8);
  if Length(B) <> 8 then
  begin
    { CSPRNG不可用时退回LCG并加时间熵(仍弱于CSPRNG, 但保持服务可用) }
    Result := IntToHex(Random(MaxInt), 8) + IntToHex(Random(MaxInt), 8);
    Exit;
  end;
  for I := 0 to High(B) do
    Result := Result + IntToHex(B[I], 2);
end;

function ChallengeResp(const Challenge, AuthToken: string): string;
begin
  Result := THashSHA2.GetHashString(Challenge + ':' + AuthToken);
end;

function TAntiCheatServer.IsBanned(const IP, MachineCode: string): Boolean;
var
  Ban: TBanEntry;
begin
  Result := False;
  FLock.BeginRead;
  try
    for Ban in FBans do
    begin
      if Ban.IsWhitelist then Continue;
      if Ban.BanType = 'event' then
      begin
        { merged event record: a non-empty IP or Machine field matching alone is a hit }
        if (Ban.IP <> '') and (LowerCase(Ban.IP) = LowerCase(IP)) then
          Exit(True);
        if (Ban.Machine <> '') and (LowerCase(Ban.Machine) = LowerCase(MachineCode)) then
          Exit(True);
      end
      else
      begin
        if (Ban.BanType = 'ip') and (LowerCase(Ban.Value) = LowerCase(IP)) then
          Exit(True);
        if (Ban.BanType = 'machine') and (LowerCase(Ban.Value) = LowerCase(MachineCode)) then
          Exit(True);
      end;
    end;
  finally
    FLock.EndRead;
  end;
end;

procedure TAntiCheatServer.DoCommandGet(AContext: TIdContext;
  ARequestInfo: TIdHTTPRequestInfo; AResponseInfo: TIdHTTPResponseInfo);
var
  Path, Enc: string;
  RespKey: TBytes;   { v2.2: 本请求响应加密密钥(会话密钥或client_token派生) }
  SessKey: TBytes;
  VReason: string;
begin
  { ★B修复 v2.1.4: DoCommandGet 整体 try/except —— 任一手持抛异常(如 JSON 强转
    EInvalidCast/越界/nil访问)都会逃逸到 Indy 工作线程的异常路径, 而 Indy 默认
    TIdThreadMgrDefault 在异常时不调用 ThreadMgr.ReleaseThread → 连接线程不归还,
    每请求累积(旧版线程 16→321 假死根因之一)。捕获后置 500, 保证连接正常完成并归还线程。 }
  try
  AResponseInfo.CharSet := 'utf-8';
  AResponseInfo.ContentType := 'application/json';
  { v1.4.1: 移除 Access-Control-Allow-Origin:* —— 本服务全部端点是服务端到服务端
    (插件/网关直连), 浏览器不需要也不应该跨域访问; 放开*只会扩大CSRF式攻击面 }

  Path := LowerCase(ARequestInfo.Document);

  { v2.2 P0-1 客户端端点鉴权重构(替代旧 X-AC-Token==FAuthToken 单令牌比对):
    /v1/client/session -> X-AC-Token: client_token, 用部署令牌换取会话
    其余 /v1/client/*  -> 会话四头(X-AC-Session/Ts/Nonce/Sig) + HMAC 验签 + nonce 防重放
    FAuthToken 退役为 M2 通道专用; FClientToken 未配置 = fail-close(503) }
  RespKey := nil;
  if StartsText('/v1/client/', Path) then
  begin
    if FClientToken = '' then
    begin
      NotifyM2Log('[Security] /v1/client/* rejected: client token not configured' +
        ' ip=' + ARequestInfo.RemoteIP);
      AResponseInfo.ResponseNo := 503;
      AResponseInfo.ContentText := '{"code":1,"msg":"client token not configured"}';
      Exit;
    end;
    if Path = '/v1/client/session' then
    begin
      if Trim(ARequestInfo.RawHeaders.Values['X-AC-Token']) <> FClientToken then
      begin
        AResponseInfo.ResponseNo := 403;
        AResponseInfo.ContentText := '{"code":403,"msg":"invalid client token"}';
        Exit;
      end;
      RespKey := A2ChannelKey(FClientToken);
    end
    else
    begin
      if not VerifyClientSession(ARequestInfo, SessKey, VReason) then
      begin
        NotifyM2Log('[Security] session verify failed ip=' + ARequestInfo.RemoteIP +
          ' path=' + Path + ' reason=' + VReason);
        AResponseInfo.ResponseNo := 401;
        AResponseInfo.ContentText := '{"code":401,"msg":"session required"}';
        Exit;
      end;
      RespKey := SessKey;
    end;
  end;

  { Source-IP whitelist for the M2 reporting endpoints. These two endpoints can
    trigger kick/ban actions, so when m2_allow.txt is configured only the listed
    M2 server IPs may call them; everyone else gets 403 before any parsing. }
  if (Path = '/v1/m2/online') or (Path = '/v1/m2/speed_detect') or (Path = '/v1/m2/client_whitelist') then
  begin
    if not IsM2SourceAllowed(ARequestInfo.RemoteIP) then
    begin
      NotifyM2Log('[Security] M2 endpoint rejected source IP=' + ARequestInfo.RemoteIP +
        ' path=' + Path + ' (not in m2_allow.txt)');
      AResponseInfo.ResponseNo := 403;
      AResponseInfo.ContentText := '{"code":403,"msg":"source ip not allowed"}';
      Exit;
    end;
  end;

  if Path = '/v1/ping' then
  begin
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"code":0,"msg":"ok","clients":' + IntToStr(FClients.Count) + '}';
  end
  else if Path = '/v1/client/session' then
    HandleClientSession(ARequestInfo, AResponseInfo)
  else if Path = '/v1/client/register' then
    HandleRegister(ARequestInfo, AResponseInfo)
  else if Path = '/v1/client/heartbeat' then
    HandleHeartbeat(ARequestInfo, AResponseInfo)
  else if Path = '/v1/client/report' then
    HandleReport(ARequestInfo, AResponseInfo)
  else if Path = '/v1/client/screenshot' then
    HandleScreenshot(ARequestInfo, AResponseInfo)
  else if Path = '/v1/client/proclist' then
    HandleProcList(ARequestInfo, AResponseInfo)
  else if Path = '/v1/client/command' then
    HandleCommand(ARequestInfo, AResponseInfo)
  else if Path = '/v1/session/check' then
    HandleCheck(ARequestInfo, AResponseInfo)
  else if Path = '/v1/m2/online' then
    HandleM2Online(ARequestInfo, AResponseInfo)
  else if Path = '/v1/m2/speed_detect' then
    HandleM2SpeedDetect(ARequestInfo, AResponseInfo)
  else if Path = '/v1/m2/client_whitelist' then
    HandleM2ClientWhitelist(ARequestInfo, AResponseInfo)
  else if Path = '/v1/client/signatures' then
    HandleSignatures(ARequestInfo, AResponseInfo)
  else if Path = '/v1/gw/adverts' then
    HandleAdverts(ARequestInfo, AResponseInfo)
  else if Path = '/v1/gw/m2panel' then
    HandleM2Panel(ARequestInfo, AResponseInfo)
  else if (Path = '/') or (Path = '/health') then
  begin
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"status":"ok","service":"AntiCheatGateway"}';
  end
  else
  begin
    AResponseInfo.ResponseNo := 404;
    AResponseInfo.ContentText := '{"code":1,"msg":"Not Found"}';
  end;

  { v1.5: 客户端插件端点的响应统一A2加密(防公网中间人注入kick等伪造响应)。
    处理器写明文JSON到ContentText, 这里统一转成A2信封; 加密失败返回
    500明文错误。仅对200响应加密(400/403等错误码客户端按失败处理)。
    v2.2 P0-1: 密钥改为本请求 RespKey —— 会话请求用其 session_key,
    session 注册请求用 client_token 派生密钥; 无有效密钥 = 拒绝(fail-close) }
  if StartsText('/v1/client/', Path) and
     (AResponseInfo.ResponseNo = 200) and
     (AResponseInfo.ContentText <> '') then
  begin
    if Length(RespKey) <> 32 then
    begin
      AResponseInfo.ResponseNo := 500;
      AResponseInfo.ContentText := '{"code":1,"msg":"response encrypt key unavailable"}';
    end
    else
    begin
      Enc := EncA2Envelope(RespKey, AResponseInfo.ContentText);
      if Enc = '' then
      begin
        AResponseInfo.ResponseNo := 500;
        AResponseInfo.ContentText := '{"code":1,"msg":"response encrypt failed"}';
      end
      else
        AResponseInfo.ContentText := Enc;
    end;
  end;
  except
    { 捕获所有异常: 返回500而非让异常逃逸到Indy线程(防线程不归还累积) }
    on E: Exception do
    begin
      NotifyM2Log('[Security] DoCommandGet exception: ' + E.ClassName + ': ' + E.Message);
      try
        AResponseInfo.ResponseNo := 500;
        AResponseInfo.ContentText := '{"code":1,"msg":"server error"}';
      except
      end;
    end;
  end;
end;

procedure TAntiCheatServer.HandleRegister(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Body, Server, Character, IP, MachineCode, Key, NewChallenge: string;
  TmpPL: string;  { v2.2.10fix: 列表字段"存在才更新"用 }
  Client: TClientInfo;
  { v2.2.9: 该服封挂开关状态(由 M2 上报维护) }
  AcKnown, AcOn: Boolean;
begin
  Body := ParseJsonBody(ARequestInfo);
  Server := CapStr(GetJsonValue(Body, 'server'), MAX_LEN_SERVER);
  Character := CapStr(GetJsonValue(Body, 'character'), MAX_LEN_CHARACTER);
  IP := ARequestInfo.RemoteIP;  { always use real HTTP source IP, never trust client-reported IP }
  MachineCode := CapStr(GetJsonValue(Body, 'machine_code'), MAX_LEN_MACHINE);

  if (Server = '') or (Character = '') then
  begin
    AResponseInfo.ResponseNo := 400;
    AResponseInfo.ContentText := '{"code":1,"msg":"client not found"}';
    Exit;
  end;

  { v2.2.9: 本服封挂开关未开启(或网关尚未收到 M2 上报 = 未知) -> 不建立会话。
    用户 2026-09-28 拍板: 未知/未开启一律按【关闭】。
    客户端把 register 当"状态查询", 收到 ac_on=false 后不注册、不工作;
    网关这侧也不留"在线玩家"记录 —— 彻底解决
    "M2 没开封挂、登录器捆了插件却仍被注册" 的问题。
    ⚠ 该服 register 也不再走封禁检查(未开启的服不做任何拦截)。 }
  AcKnown := ServerAcKnown(Server, AcOn);
  if (not AcKnown) or (not AcOn) then
  begin
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := Format('{"code":0,"msg":"ac off","ac_known":%s,"ac_on":false}',
      [IfThen(AcKnown, 'true', 'false')]);
    Exit;
  end;

  if IsBanned(IP, MachineCode) then
  begin
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"code":2,"msg":"IP banned","action":"ban"}';
    Exit;
  end;

  Key := MakeKey(Server, Character);
  NewChallenge := MakeChallenge;
  FLock.BeginWrite;
  try
    if FClients.ContainsKey(Key) then
    begin
      Client := FClients[Key];
      Client.LastHeartbeat := Now;
      Client.IP := IP;
      Client.MachineCode := MachineCode;
      // v2.2.10fix: 客户端已改为"按需拉取"(注册/心跳不再携带 process_list /
      // window_list / dll_list), GetJsonValue 对缺失字段返回空串 —— 无条件赋值
      // 会把上一次 proclist 上报的列表清空, 导致候选收集(HandleM2SpeedDetect)
      // 拿不到进程。改为"字段存在才更新"(空串不覆盖), 新老客户端双向兼容。
      TmpPL := GetJsonValue(Body, 'process_list');
      if TmpPL <> '' then
      begin
        Client.ProcessList := CapStr(TmpPL, MAX_LEN_PROCLIST);
        Client.ProcessCount := SafeProcessCount(GetJsonInt(Body, 'process_count'), Client.ProcessList);
      end;
      TmpPL := GetJsonValue(Body, 'window_list');
      if TmpPL <> '' then Client.WindowList := CapStr(TmpPL, MAX_LEN_WINLIST);
      TmpPL := GetJsonValue(Body, 'dll_list');
      if TmpPL <> '' then Client.DllList := CapStr(TmpPL, MAX_LEN_DLLLIST);
      Client.Challenge := NewChallenge;
      Client.ChallengeOK := False;
    end
    else
    begin
      Client := TClientInfo.Create;
      Client.Server := Server;
      Client.Character := Character;
      Client.IP := IP;
      Client.MachineCode := MachineCode;
      // v2.2.10fix: 客户端已改为"按需拉取"(注册/心跳不再携带 process_list /
      // window_list / dll_list), GetJsonValue 对缺失字段返回空串 —— 无条件赋值
      // 会把上一次 proclist 上报的列表清空, 导致候选收集(HandleM2SpeedDetect)
      // 拿不到进程。改为"字段存在才更新"(空串不覆盖), 新老客户端双向兼容。
      TmpPL := GetJsonValue(Body, 'process_list');
      if TmpPL <> '' then
      begin
        Client.ProcessList := CapStr(TmpPL, MAX_LEN_PROCLIST);
        Client.ProcessCount := SafeProcessCount(GetJsonInt(Body, 'process_count'), Client.ProcessList);
      end;
      TmpPL := GetJsonValue(Body, 'window_list');
      if TmpPL <> '' then Client.WindowList := CapStr(TmpPL, MAX_LEN_WINLIST);
      TmpPL := GetJsonValue(Body, 'dll_list');
      if TmpPL <> '' then Client.DllList := CapStr(TmpPL, MAX_LEN_DLLLIST);
      Client.CreatedAt := Now;
      Client.LastHeartbeat := Now;
      Client.PendingCommand := '';
      Client.PendingCommandData := '';
      Client.Challenge := NewChallenge;
      Client.ChallengeOK := False;
      FClients.Add(Key, Client);
    end;
  finally
    FLock.EndWrite;
  end;

  AResponseInfo.ResponseNo := 200;
  { v2.2.9: 追加 ac_on/ac_known —— 客户端登录注册时即得知本服封挂是否开启 }
  AResponseInfo.ContentText := Format('{"code":0,"msg":"register ok","server":"%s","character":"%s","challenge":"%s"%s}',
    [Server, Character, NewChallenge, AcStateJsonFrag(Server)]);
  NotifyClientChange;
end;

procedure TAntiCheatServer.HandleHeartbeat(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Body, Server, Character, Key, Cmd, IP, MachineCode, WlFrag: string;
  Resp, NewCh: string;
  TmpPL: string;  { v2.2.10fix: 列表字段"存在才更新"用 }
  Found: Boolean;
  Client: TClientInfo;
  { v2.2.9: 开关字段片段(在锁外计算 —— AcStateJsonFrag 内部会取读锁,
    不能在上面的 FLock.BeginWrite 区间内调用, 否则自死锁) }
  ACF: string;
  { v2.2.9: 该服封挂开关状态 }
  AcKnown, AcOn: Boolean;
begin
  Body := ParseJsonBody(ARequestInfo);
  Server := CapStr(GetJsonValue(Body, 'server'), MAX_LEN_SERVER);
  Character := CapStr(GetJsonValue(Body, 'character'), MAX_LEN_CHARACTER);
  IP := ARequestInfo.RemoteIP;
  MachineCode := CapStr(GetJsonValue(Body, 'machine_code'), MAX_LEN_MACHINE);

  if (Server = '') or (Character = '') then
  begin
    AResponseInfo.ResponseNo := 400;
    AResponseInfo.ContentText := '{"code":1,"msg":"register failed"}';
    Exit;
  end;

  { v2.2.9: 与 HandleRegister 同规 —— 未开启/未知的服不建立/不续期会话。
    客户端收到 ac_on=false 后主循环下一轮即 Break 退回门禁等待。
    (管理员运行中关开关 -> 客户端最多 5 秒内停止心跳/扫描/上报) }
  AcKnown := ServerAcKnown(Server, AcOn);
  if (not AcKnown) or (not AcOn) then
  begin
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := Format('{"code":0,"msg":"ac off","ac_known":%s,"ac_on":false}',
      [IfThen(AcKnown, 'true', 'false')]);
    Exit;
  end;

  { heartbeat also checks bans, so a banned player gets kicked on next beat }
  if IsBanned(IP, MachineCode) then
  begin
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"code":2,"msg":"IP banned","action":"ban"}';
    Exit;
  end;

  Key := MakeKey(Server, Character);
  Found := False;
  Cmd := '';
  NewCh := MakeChallenge;
  FLock.BeginWrite;
  try
    if FClients.TryGetValue(Key, Client) then
    begin
      Client.LastHeartbeat := Now;
      { v1.4.1 挑战应答: 客户端须携带上一轮challenge的应答 SHA256hex(ch+':'+token)。
        离线重放的旧上报包答不出当前挑战。答错/缺失不立即惩罚(兼容升级窗口),
        只是不置 ChallengeOK —— enforce 开启后未验证的会话不进入M2在线名单
        v2.2 P0-1: 应答密钥改用 client_token(客户端实际持有并携带的部署令牌) }
      Resp := CapStr(GetJsonValue(Body, 'resp'), 64);
      if (Client.Challenge <> '') and (Resp <> '') and
         (Resp = ChallengeResp(Client.Challenge, FClientToken)) then
        Client.ChallengeOK := True;
      Client.Challenge := NewCh;
      // v2.2.10fix: 客户端已改为"按需拉取"(注册/心跳不再携带 process_list /
      // window_list / dll_list), GetJsonValue 对缺失字段返回空串 —— 无条件赋值
      // 会把上一次 proclist 上报的列表清空, 导致候选收集(HandleM2SpeedDetect)
      // 拿不到进程。改为"字段存在才更新"(空串不覆盖), 新老客户端双向兼容。
      TmpPL := GetJsonValue(Body, 'process_list');
      if TmpPL <> '' then
      begin
        Client.ProcessList := CapStr(TmpPL, MAX_LEN_PROCLIST);
        Client.ProcessCount := SafeProcessCount(GetJsonInt(Body, 'process_count'), Client.ProcessList);
      end;
      TmpPL := GetJsonValue(Body, 'window_list');
      if TmpPL <> '' then Client.WindowList := CapStr(TmpPL, MAX_LEN_WINLIST);
      TmpPL := GetJsonValue(Body, 'dll_list');
      if TmpPL <> '' then Client.DllList := CapStr(TmpPL, MAX_LEN_DLLLIST);
      Found := True;
      if Client.PendingCommand <> '' then
      begin
        Cmd := Format('{"command":"%s","data":"%s"}',
          [Client.PendingCommand, Client.PendingCommandData]);
        Client.PendingCommand := '';
        Client.PendingCommandData := '';
      end;
    end;
  finally
    FLock.EndWrite;
  end;

  WlFrag := '';
  if ClientWlContains(Server, Character) then WlFrag := ',"client_wl":true';
  { v2.2.9: 每轮心跳都下发最新开关状态 —— 管理员运行中切开关可实时生效
    (顺带修掉旧 @ZYAC 链路"收到过一次回复就永不重查"的缺陷) }
  ACF := AcStateJsonFrag(Server);
  if Found then
  begin
    AResponseInfo.ResponseNo := 200;
    if Cmd <> '' then
      // v2.2.10fix (2026-09-30): 原格式串末尾漏右花括号, 靠 Copy(Cmd,2,MaxInt) 里
      // Cmd 自带的右花括号闭合; 但 WlFrag/ACF 排在 Cmd 之后, 被拼到闭合括号外边,
      // 产出 data 空串后紧跟右花括号再接 ac_on 字段, 整段 JSON 非法。
      // 客户端 TJSONObject.ParseJSONValue 返回 nil, 整块 if 被跳过 ->
      // command 丢失: proclist_req(查看进程列表)/screenshot(截图)/kick(踢人) 全部下发失败。
      // 修法: 剥掉 Cmd 首尾花括号(Copy 2..Len-2), 由格式串自己补右花括号
      AResponseInfo.ContentText := Format('{"code":0,"msg":"ok","challenge":"%s",%s%s%s}',
        [NewCh, Copy(Cmd, 2, Length(Cmd) - 2), WlFrag, ACF])
    else
      AResponseInfo.ContentText := Format('{"code":0,"msg":"ok","challenge":"%s"%s%s}',
        [NewCh, WlFrag, ACF]);
  end
  else
  begin
    { character not in table (e.g. after restart): auto-register so kick can reach them }
    FLock.BeginWrite;
    try
      if not FClients.ContainsKey(Key) then
      begin
        Client := TClientInfo.Create;
        Client.Server := Server;
        Client.Character := Character;
        Client.IP := ARequestInfo.RemoteIP;
        Client.MachineCode := CapStr(GetJsonValue(Body, 'machine_code'), MAX_LEN_MACHINE);
        // v2.2.10fix: 同上 —— 列表字段"存在才更新", 避免心跳清空 proclist 数据
        TmpPL := GetJsonValue(Body, 'process_list');
        if TmpPL <> '' then
        begin
          Client.ProcessList := CapStr(TmpPL, MAX_LEN_PROCLIST);
          Client.ProcessCount := SafeProcessCount(GetJsonInt(Body, 'process_count'), Client.ProcessList);
        end;
        TmpPL := GetJsonValue(Body, 'window_list');
        if TmpPL <> '' then Client.WindowList := CapStr(TmpPL, MAX_LEN_WINLIST);
        TmpPL := GetJsonValue(Body, 'dll_list');
        if TmpPL <> '' then Client.DllList := CapStr(TmpPL, MAX_LEN_DLLLIST);
        Client.CreatedAt := Now;
        Client.LastHeartbeat := Now;
        Client.PendingCommand := '';
        Client.PendingCommandData := '';
        Client.Challenge := NewCh;
        Client.ChallengeOK := False;
        FClients.Add(Key, Client);
      end;
    finally
      FLock.EndWrite;
    end;
    WlFrag := '';
    if ClientWlContains(Server, Character) then WlFrag := ',"client_wl":true';
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := Format('{"code":0,"msg":"ok","challenge":"%s"%s%s}',
      [NewCh, WlFrag, ACF]);
    NotifyClientChange;
  end;
end;

procedure TAntiCheatServer.HandleReport(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Body, Server, Character, IP, MachineCode, Rule, Detail: string;
  Action, CType, CPattern, CTitle, WClass, WSize, WMd5U, WMd5G, Src, CPath, CDesc, CComp: string;
  Log, Snap: TDetectionLog;
  Key: string;
  Client: TClientInfo;
  CandQueued, Dup2: Boolean;
  I: Integer;
begin
  Body := ParseJsonBody(ARequestInfo);
  Server := CapStr(GetJsonValue(Body, 'server'), MAX_LEN_SERVER);
  Character := CapStr(GetJsonValue(Body, 'character'), MAX_LEN_CHARACTER);
  IP := ARequestInfo.RemoteIP;  { always use real HTTP source IP }
  MachineCode := CapStr(GetJsonValue(Body, 'machine_code'), MAX_LEN_MACHINE);
  Rule := CapStr(GetJsonValue(Body, 'rule'), 128);
  Detail := CapStr(GetJsonValue(Body, 'detail'), MAX_LEN_DETAIL);
  { v3: 客户端上报可携带处理动作(warn/kick/ban), 缺省 kick。
        warn = 只记录/上传, 不排队踢下线(供"仅标题命中→隐形上报"用) }
  Action := LowerCase(Trim(GetJsonValue(Body, 'action')));
  if (Action <> 'warn') and (Action <> 'ban') and (Action <> 'kick') then Action := 'kick';
  { v3: 命中的特征上下文(供候选上报 PHP) }
  CType    := LowerCase(CapStr(GetJsonValue(Body, 'type'), 30));
  CPattern := CapStr(GetJsonValue(Body, 'pattern'), 255);
  CTitle   := CapStr(GetJsonValue(Body, 'window_title'), 255);
  WClass   := CapStr(GetJsonValue(Body, 'window_class'), 128);
  WSize    := CapStr(GetJsonValue(Body, 'window_size'), 32);
  WMd5U    := LowerCase(CapStr(GetJsonValue(Body, 'window_md5_utf8'), 32));
  WMd5G    := LowerCase(CapStr(GetJsonValue(Body, 'window_md5_gbk'), 32));
  Src      := CapStr(GetJsonValue(Body, 'source'), 32);
  CPath    := CapStr(GetJsonValue(Body, 'file_path'), 255);
  CDesc    := CapStr(GetJsonValue(Body, 'file_desc'), 128);
  CComp    := CapStr(GetJsonValue(Body, 'file_company'), 128);

  Log := TDetectionLog.Create;
  Log.LogTime := Now;
  Log.Server := Server;
  Log.Character := Character;
  Log.IP := IP;
  Log.MachineCode := MachineCode;
  Log.Rule := Rule;
  Log.Detail := Detail;
  if Action = 'warn' then Log.Action := 'Warn'
  else if Action = 'ban' then Log.Action := 'Ban'
  else Log.Action := 'Kick';

  FLock.BeginWrite;
  try
    FDetections.Add(Log);
    // keep max 5000 log entries
    while FDetections.Count > 5000 do
      FDetections.Delete(0);
    // queue kick command for this client (仅 kick/ban; warn 不踢)
    if Action <> 'warn' then
    begin
      Key := MakeKey(Server, Character);
      if FClients.TryGetValue(Key, Client) then
      begin
        Client.PendingCommand := 'kick';
        Client.PendingCommandData := Rule;
      end;
    end;
    { Snapshot-copy INSIDE the write lock: Log is owned by FDetections and can
      be freed by a concurrent Add/Delete(0) trim the moment EndWrite releases
      the lock. 锁外再读 Log 字段=use-after-free, 会在工作线程直接崩掉进程 }
    Snap := TDetectionLog.Create;
    Snap.LogTime := Log.LogTime;
    Snap.Server := Log.Server;
    Snap.Account := Log.Account;
    Snap.Character := Log.Character;
    Snap.IP := Log.IP;
    Snap.MachineCode := Log.MachineCode;
    Snap.Rule := Log.Rule;
    Snap.Detail := Log.Detail;
    Snap.Action := Log.Action;
  finally
    FLock.EndWrite;
  end;

  if Assigned(FOnDetection) then
    try
      FOnDetection(Self, Snap);
    finally
      Snap.Free;
    end;

  { v3: 客户端命中(任意 type) → 暂存候选队列 → 触发上报 PHP 待审核 }
  CandQueued := False;
  if (CType <> '') and (CPattern <> '') then
  begin
    EnterCriticalSection(FCandLock);
    try
      Dup2 := False;
      for I := 0 to FCandPending.Count - 1 do
        if Pos(CType + '|' + CPattern, FCandPending[I]) > 0 then
        begin Dup2 := True; Break; end;
      if not Dup2 then
      begin
        { 15段: Md5|Name|Server|Character|Path|Desc|Company|Title|Type|Pattern|WClass|WSize|WMd5U8|WMd5GBK|Source }
        FCandPending.Add('' + '|' + Rule + '|' + Server + '|' + Character +
          '|' + CPath + '|' + CDesc + '|' + CComp + '|' + CTitle +
          '|' + CType + '|' + CPattern + '|' + WClass + '|' + WSize +
          '|' + WMd5U + '|' + WMd5G + '|' + Src);
        CandQueued := True;
      end;
    finally
      LeaveCriticalSection(FCandLock);
    end;
  end;

  AResponseInfo.ResponseNo := 200;
  if CandQueued then
  begin
    TriggerCandFlush;   { 必须在 FLock 之外 }
    AResponseInfo.ContentText := '{"code":0,"msg":"recorded, candidate queued"}';
  end
  else
    AResponseInfo.ContentText := '{"code":0,"msg":"recorded"}';
end;

(* Client screenshot upload: body (encrypted envelope) contains {server, character, image(base64 JPEG)}.
   Saved to exeDir\screenshots\char_yyyymmdd_hhnnss.jpg, UI notified via OnM2Log *)
procedure TAntiCheatServer.HandleScreenshot(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Body, Server, Character, ImageB64: string;
  ImgBytes: TBytes;
  Dir, FileName: string;
  fs: TFileStream;
begin
  Body := ParseJsonBody(ARequestInfo);
  Server := GetJsonValue(Body, 'server');
  Character := GetJsonValue(Body, 'character');
  ImageB64 := GetJsonValue(Body, 'image');

  if (Character = '') or (ImageB64 = '') then
  begin
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"code":1,"msg":"bad request"}';
    Exit;
  end;

  try
    ImgBytes := TNetEncoding.Base64.DecodeStringToBytes(ImageB64);
  except
    ImgBytes := nil;
  end;
  if Length(ImgBytes) = 0 then
  begin
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"code":1,"msg":"bad image"}';
    Exit;
  end;

  { v2.0.2: 截图留程序根目录 screenshots\ —— 人工翻看的证据材料, 不进data }
  Dir := ExtractFilePath(ParamStr(0)) + 'screenshots';
  if not DirectoryExists(Dir) then
    CreateDir(Dir);
  { Use character name as filename: filter invalid path chars }
  FileName := StringReplace(Character, '\', '_', [rfReplaceAll]);
  FileName := StringReplace(FileName, '/', '_', [rfReplaceAll]);
  FileName := StringReplace(FileName, ':', '_', [rfReplaceAll]);
  FileName := StringReplace(FileName, '*', '_', [rfReplaceAll]);
  FileName := StringReplace(FileName, '?', '_', [rfReplaceAll]);
  FileName := StringReplace(FileName, '"', '_', [rfReplaceAll]);
  FileName := StringReplace(FileName, '<', '_', [rfReplaceAll]);
  FileName := StringReplace(FileName, '>', '_', [rfReplaceAll]);
  FileName := StringReplace(FileName, '|', '_', [rfReplaceAll]);
  FileName := Dir + '\' + FileName + '_' +
    FormatDateTime('yyyymmdd_hhnnss', Now) + '.jpg';

  try
    fs := TFileStream.Create(FileName, fmCreate);
    try
      fs.WriteBuffer(ImgBytes[0], Length(ImgBytes));
    finally
      fs.Free;
    end;
  except
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"code":1,"msg":"save failed"}';
    Exit;
  end;

  NotifyM2Log('Screenshot received: char=' + Character + ' size=' +
    IntToStr(Length(ImgBytes)) + ' bytes saved ' + ExtractFileName(FileName));
  AResponseInfo.ResponseNo := 200;
  AResponseInfo.ContentText := '{"code":0,"msg":"ok"}';
end;

procedure TAntiCheatServer.HandleProcList(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Body, Server, Character, Key, ProcessList: string;
  ModuleList, DriverList, WindowList: string;
  WCls, WSize, WMd5U, WMd5G, WTitle: string;
  k: Integer;
  P, Entries: TStringList;
  ProcessCount: Integer;
  Client: TClientInfo;
  Evt: TProcListReceivedEvent;
begin
  AResponseInfo.ContentType := 'application/json';
  Body := ParseJsonBody(ARequestInfo);
  Server := GetJsonValue(Body, 'server');
  Character := GetJsonValue(Body, 'character');
  ProcessList := GetJsonValue(Body, 'process_list');
  { v1.4.1 二期: 游戏模块 + 非Windows目录内核驱动, 与进程合并存储。
    格式一致("name|md5;..."), 候选差集提取自动覆盖三类 }
  ModuleList := GetJsonValue(Body, 'module_list');
  DriverList := GetJsonValue(Body, 'driver_list');
  WindowList := GetJsonValue(Body, 'window_list');   { v3: 全量取证窗口 }
  ProcessCount := SafeProcessCount(GetJsonInt(Body, 'process_count'), ProcessList);
  if (Server = '') or (Character = '') then
  begin
    AResponseInfo.ResponseNo := 400;
    AResponseInfo.ContentText := '{"code":1,"msg":"bad request"}';
    Exit;
  end;
  Key := MakeKey(Server, Character);
  FLock.BeginWrite;
  try
    if FClients.TryGetValue(Key, Client) then
    begin
      { v1.4.1 二期: 模块+驱动条目并入 ProcessList 统一存储,
        候选差集提取自动覆盖三类(同格式 name|md5) }
      if ModuleList <> '' then
        ProcessList := ProcessList + ';' + ModuleList;
      if DriverList <> '' then
        ProcessList := ProcessList + ';' + DriverList;
      // v2.2.10fix: 客户端采集为空时【不带】process_list 字段(而非上报空列表),
      // 故此处空值应视为"无更新", 不覆盖已有数据 —— 否则候选收集拿不到进程
      if ProcessList <> '' then
      begin
        Client.ProcessList := ProcessList;
        Client.ProcessCount := ProcessCount;
      end;
      Client.LastHeartbeat := Now;
      { v1.4.1 候选取证: 新数据到达, 重置60秒冷却 }
      Client.CandTickMs := 0;
      { v2.1.3 方案B: 进程列表刚回传(真实数据), 立即做候选差集收集,
        使"封速→requestProcList→客户端上传→本处"能真正把候选送抵PHP; 
        否则进程只入库不触发候选, 待审列表永远为空。 }
      if (Client.ProclistReqTick <> 0) and (Int64(GetTickCount64) - Client.ProclistReqTick < PROC_LIST_COLLECT_WINDOW_MS) then
      CollectCandidatesLocked(Server, Character, Client);
    end;
  finally
    FLock.EndWrite;
  end;

  { v2.2.10: 手动/按需抓取进程后【也】触发候选上传 —— 管理员点「查看进程列表」
    即可即时把该玩家的未命中进程送到 PHP 网关待审(便于测试与即时取证)。
    ⚠ 必须放在 FLock 之外: FlushCandidates 会取 FCandLock 并做阻塞网络请求 }
  { v3: 全量取证窗口 → 候选(type=window, 供 window/window_md5 特征) }
  if WindowList <> '' then
  begin
    EnterCriticalSection(FCandLock);
    try
      P := TStringList.Create;
      try
        P.QuoteChar := #0;
        P.Delimiter := ';';
        P.StrictDelimiter := True;
        P.DelimitedText := WindowList;
        for k := 0 to P.Count - 1 do
        begin
          if P[k] = '' then Continue;
          Entries := TStringList.Create;
          try
            Entries.QuoteChar := #0;
            Entries.Delimiter := '|';
            Entries.StrictDelimiter := True;
            Entries.DelimitedText := P[k];
            if Entries.Count >= 5 then
            begin
              WCls := Entries[0]; WSize := Entries[1];
              WMd5U := LowerCase(Entries[2]); WMd5G := LowerCase(Entries[3]);
              WTitle := Entries[4];
              if (WTitle <> '') and (not IsWindowWhitelisted(WCls, WTitle, WMd5U, WMd5G)) then
                FCandPending.Add('' + '|' + ('窗口:' + WCls) + '|' + Server + '|' + Character +
                  '||||' + WTitle +
                  '|window|' + WTitle + '|' + WCls + '|' + WSize + '|' + WMd5U + '|' + WMd5G +
                  '|window_capture');
            end;
          finally
            Entries.Free;
          end;
        end;
      finally
        P.Free;
      end;
    finally
      LeaveCriticalSection(FCandLock);
    end;
  end;

  TriggerCandFlush;

  if Assigned(FOnProcListReceived) then
  begin
    Evt := FOnProcListReceived;
    { v1.4.2: 退出竞态修复 — 闭包捕获Self在FServer.Free后变野指针(毒药内存
      vtable=$FFFFFFFF, 实测崩Read of 0x13于TListenerList); Sender改传nil,
      ServerProcListReceived方法体未解引用Sender, 安全 }
    TThread.Queue(nil,
      procedure
      begin
        Evt(nil, Server, Character, ProcessList, ProcessCount);
      end);
  end;
  AResponseInfo.ResponseNo := 200;
  AResponseInfo.ContentText := '{"code":0,"msg":"ok"}';
end;

procedure TAntiCheatServer.HandleCommand(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Server, Character, Key, Cmd: string;
  Client: TClientInfo;
begin
  Server := ARequestInfo.Params.Values['server'];
  Character := ARequestInfo.Params.Values['character'];
  Key := MakeKey(Server, Character);
  Cmd := '';

  FLock.BeginWrite;
  try
    if FClients.TryGetValue(Key, Client) then
    begin
      if Client.PendingCommand <> '' then
      begin
        Cmd := Format('{"command":"%s","data":"%s"}',
          [Client.PendingCommand, Client.PendingCommandData]);
        Client.PendingCommand := '';
        Client.PendingCommandData := '';
      end;
    end;
  finally
    FLock.EndWrite;
  end;

  AResponseInfo.ResponseNo := 200;
  if Cmd <> '' then
    AResponseInfo.ContentText := '{"code":0,' + Copy(Cmd, 2, MaxInt)
  else
    AResponseInfo.ContentText := '{"code":0,"command":""}';
end;

procedure TAntiCheatServer.HandleCheck(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Body, Server, Character, Key: string;
  Valid: Boolean;
  Client: TClientInfo;
begin
  Body := ParseJsonBody(ARequestInfo);
  Server := GetJsonValue(Body, 'server');
  Character := GetJsonValue(Body, 'character');

  { QM session check: require token in body, must match gateway AuthToken }
  if (FAuthToken <> '') and (GetJsonValue(Body, 'token') <> FAuthToken) then
  begin
    NotifyM2Log('QM session check: invalid token rejected char=' + Character +
      ' (src IP=' + ARequestInfo.RemoteIP + ')');
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"valid":0}';
    Exit;
  end;

  Valid := False;
  if (Server <> '') and (Character <> '') then
  begin
    Key := MakeKey(Server, Character);
    FLock.BeginRead;
    try
      if FClients.TryGetValue(Key, Client) then
        Valid := SecondsBetween(Now, Client.LastHeartbeat) < HEARTBEAT_TIMEOUT_SEC;
    finally
      FLock.EndRead;
    end;
  end;

  AResponseInfo.ResponseNo := 200;
  if Valid then
  begin
    AResponseInfo.ContentText := '{"valid":1}';
    NotifyM2Log('QM session check: char=' + Character + ' heartbeat OK');
  end
  else
  begin
    AResponseInfo.ContentText := '{"valid":0}';
    NotifyM2Log('QM session check: char=' + Character + ' no heartbeat (expired)');
  end;
end;

(* M2 reverse batch verify: M2 plugin pulls per-server "fresh heartbeat" character list every 30s,
   computes diff against engine online list -> diff = players whose client DLL was unloaded,
   M2 kicks them offline.
   Request body: {"server":"ServerName","token":"..."}
   Response: {"code":0,"online":["Char1","Char2",...]}
   Auth same as session/check: body token MUST match gateway AuthToken
   (M2-side HttpPost cannot set custom request headers, so X-AC-Token is not used) *)
procedure TAntiCheatServer.HandleM2Online(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Body, Server: string;
  SB: TStringBuilder;
  Client: TClientInfo;
  Names: TArray<string>;
  Count: Integer;
  { v2.2.9: M2 上报的封挂开关 }
  AcRaw, AVer, S, SKey, LogVer: string;
  AcOn, LogChanged, PrevEnabled: Boolean;
  St: TServerAcState;
begin
  Body := ParseJsonBody(ARequestInfo);
  Server := GetJsonValue(Body, 'server');

  { Token auth: return code=1 with empty list on failure ->
    M2-side treats code!=0 as "gateway rejected (config error)" and will accumulate kick no-heartbeat players }
  if (FAuthToken <> '') and (GetJsonValue(Body, 'token') <> FAuthToken) then
  begin
    NotifyM2Log('M2 reverse verify: invalid token rejected (src IP=' + ARequestInfo.RemoteIP +
      ', please check M2 plugin activation page token matches gateway token)');
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"code":1,"msg":"invalid token","online":[]}';
    Exit;
  end;

  { v2.2.9: 解析 M2 上报的"封挂开关"(ac_enabled)并落库。
    ⚠ 必须放在 token 校验【之后】—— 否则未鉴权请求可篡改区服开关状态。
    仅 M2 插件 v2.2.6+ 才带此字段; 旧版不带 -> 不更新该服条目(保持"未知"=
    客户端按【关闭】处理)。字段缺失绝不写"关闭", 避免误判。 }
  AcRaw := Trim(GetJsonValue(Body, 'ac_enabled'));
  S := Trim(Server);
  SKey := LowerCase(S);   { 归一化 key, 与 ServerAcKnown/MakeKey 同规 }
  if (S <> '') and (AcRaw <> '') then
  begin
    AcOn := SameText(AcRaw, '1') or SameText(AcRaw, 'true');
    AVer := CapStr(GetJsonValue(Body, 'ac_ver'), 16);
    LogChanged := False;
    PrevEnabled := False;
    FLock.BeginWrite;
    try
      if not FServersAc.TryGetValue(SKey, St) then
      begin
        St := TServerAcState.Create;
        St.Enabled := AcOn;
        St.LastReportMs := GetTickCount64;
        St.Version := AVer;
        FServersAc.Add(SKey, St);
        LogChanged := True;              { 首次上报该服 }
      end
      else
      begin
        PrevEnabled := St.Enabled;
        LogChanged := (St.Enabled <> AcOn);
        St.Enabled := AcOn;
        St.LastReportMs := GetTickCount64;
        St.Version := AVer;
      end;
      { 锁内拷出日志用字段: St 由表持有, 锁外再读其字符串成员会与并发写
        发生引用计数竞态(潜在崩溃), 故此处先取到局部变量 }
      LogVer := AVer;
    finally
      FLock.EndWrite;
    end;
    { 只在首次/状态翻转时打日志(避免每 30 秒刷屏) }
    if LogChanged then
      NotifyM2Log('[AC] M2 上报封挂开关: server=' + S +
        ' ' + IfThen(AcOn, '已开启', '已关闭') +
        IfThen(LogVer <> '', ' (插件v' + LogVer + ')', '') +
        IfThen(PrevEnabled <> AcOn, Format(' [原=%s]',
          [IfThen(PrevEnabled, '开', '关')]), ''));
  end;

  Count := 0;
  FLock.BeginRead;
  try
    { size the array INSIDE the read lock: reading FClients.Count outside allowed
      a registration between sizing and iteration -> Names[Count] out of bounds }
    SetLength(Names, FClients.Count);
    for Client in FClients.Values do
    begin
      { Filter by server + heartbeat freshness (same standard as session/check).
        v1.4.1: EnforceChallenge 开启时, 未通过挑战应答的会话不进入在线名单
        (M2 反向校验据此踢人) —— 关闭时保持兼容旧版客户端插件 }
      if SameText(Client.Server, Server) and
         (SecondsBetween(Now, Client.LastHeartbeat) < HEARTBEAT_TIMEOUT_SEC) and
         ((not Config.EnforceChallenge) or Client.ChallengeOK) then
      begin
        Names[Count] := Client.Character;
        Inc(Count);
      end;
    end;
  finally
    FLock.EndRead;
  end;
  SetLength(Names, Count);

  SB := TStringBuilder.Create(64 * 1024);
  try
    SB.Append('{"code":0,"online":[');
    for Count := 0 to High(Names) do
    begin
      if Count > 0 then
        SB.Append(',');
      SB.Append('"').Append(Names[Count].Replace('"', '\"')).Append('"');
    end;
    SB.Append(']}');
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := SB.ToString;
    NotifyM2Log('M2 reverse verify: server=' + Server + ' returned online with heartbeat=' +
      IntToStr(Length(Names)) + ' players (src IP=' + ARequestInfo.RemoteIP + ')');
  finally
    SB.Free;
  end;
end;

{ M2 speed-detect report endpoint (EN comment to avoid ANSI codepage issues).
  Request JSON body fields:
    event      = 'speed_illegal_candidate' | 'settings_test'
    server     = M2 server display name
    character  = in-game character name
    account    = player account (optional, for ban-by-account)
    machine_code = hardware id (32 hex chars, for ban-by-machine)
    token      = shared auth token (matches FAuthToken)
    window     = 'movement' | 'attack' | 'spell' | 'magic_attack'
    action     = 'warn' | 'kick' | 'ban' | 'ban_machine' | 'none'
    detail     = free-form debug text (mean / fast-ratio / sample count ...)
    sequence   = unix-ms monotonic id (optional)
  Auth  : same as /v1/m2/online -> body token == FAuthToken.
  Action: log to FDetections, then queue PendingCommand / write bans per action. }
procedure TAntiCheatServer.HandleM2SpeedDetect(
  ARequestInfo: TIdHTTPRequestInfo; AResponseInfo: TIdHTTPResponseInfo);
var
  Body, EventName, Server, Character, Account, MachineCode, Window, Action, Detail: string;
  ClientIP, Key, RuleText, LogLine: string;
  Log, Snap: TDetectionLog;
  Client: TClientInfo;
  IsSettingsTest: Boolean;
  SeqStr: string;
  SeqMs, NowMs, DiffMs: Int64;
begin
  Body := ParseJsonBody(ARequestInfo);
  EventName   := LowerCase(CapStr(GetJsonValue(Body, 'event'), MAX_LEN_EVENT));
  Server      := CapStr(GetJsonValue(Body, 'server'), MAX_LEN_SERVER);
  Character   := CapStr(GetJsonValue(Body, 'character'), MAX_LEN_CHARACTER);
  Account     := CapStr(GetJsonValue(Body, 'account'), MAX_LEN_ACCOUNT);
  MachineCode := CapStr(GetJsonValue(Body, 'machine_code'), MAX_LEN_MACHINE);
  ClientIP    := CapStr(GetJsonValue(Body, 'ip'), 64);
  Window      := CapStr(GetJsonValue(Body, 'window'), MAX_LEN_WINDOW);
  Action      := LowerCase(CapStr(GetJsonValue(Body, 'action'), MAX_LEN_ACTION));
  Detail      := CapStr(GetJsonValue(Body, 'detail'), MAX_LEN_DETAIL);

  { IP: prefer the server public IP reported by the M2 plugin in JSON, fallback to the HTTP remote address }
  if ClientIP = '' then
    ClientIP := ARequestInfo.RemoteIP;

  // Token auth
  if (FAuthToken <> '') and (GetJsonValue(Body, 'token') <> FAuthToken) then
  begin
    NotifyM2Log('[拒绝] 速度检测鉴权失败 角色=' + Character + ' 来源=' + ClientIP);
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"code":1,"msg":"invalid token"}';
    Exit;
  end;

  if (Server = '') or (Character = '') then
  begin
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"code":1,"msg":"server/character required"}';
    Exit;
  end;

  // Replay guard: sequence is a unix-ms timestamp from the M2 plugin.
  // v2.0: sequence 改为必填 —— 旧版不传就跳过校验, 重放者删掉字段即可绕过;
  // 报文缺sequence/解析失败/超10分钟全部拒绝。
  SeqStr := Trim(GetJsonValue(Body, 'sequence'));
  SeqMs := StrToInt64Def(SeqStr, 0);
  if (SeqStr = '') or (SeqMs <= 0) then
  begin
    NotifyM2Log('[Security] speed_detect missing/invalid sequence rejected character=' +
      Character + ' IP=' + ClientIP);
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := '{"code":1,"msg":"sequence required"}';
    Exit;
  end;
  begin
    NowMs := Int64(DateTimeToUnix(Now, False)) * 1000;
    DiffMs := Abs(NowMs - SeqMs);
    if DiffMs > 10 * 60 * 1000 then
    begin
      NotifyM2Log('[Security] speed_detect stale sequence rejected character=' +
        Character + ' IP=' + ClientIP + ' diff_ms=' + IntToStr(DiffMs));
      AResponseInfo.ResponseNo := 200;
      AResponseInfo.ContentText := '{"code":1,"msg":"stale sequence"}';
      Exit;
    end;
  end;

  // Event field validation
  if (EventName <> 'settings_test') and (EventName <> 'speed_illegal_candidate') then
  begin
    if EventName = '' then
      NotifyM2Log('[告警] 缺少event字段(旧版本插件) 角色=' + Character + ' IP=' + ClientIP)
    else
      NotifyM2Log('[告警] 未知event=' + EventName + ' 角色=' + Character + ' IP=' + ClientIP);
  end;
  IsSettingsTest := (EventName = 'settings_test');

  if Window = '' then Window := 'unknown';
  if Action = '' then Action := 'kick';

  { friendly rule text per window type }
  if Window = 'movement' then
    RuleText := '移动加速'
  else if Window = 'attack' then
    RuleText := '攻击加速'
  else if Window = 'spell' then
    RuleText := '法术加速'
  else
    RuleText := '速度异常(' + Window + ')';

  // Append detection log entry
  Log := TDetectionLog.Create;
  Log.LogTime := Now;
  Log.Server := Server;
  Log.Account := Account;
  Log.Character := Character;
  Log.IP := ClientIP;
  Log.MachineCode := MachineCode;
  Log.Rule := RuleText;
  Log.Detail := Detail;

  Key := MakeKey(Server, Character);
  FLock.BeginWrite;
  try
    FDetections.Add(Log);
    while FDetections.Count > 5000 do
      FDetections.Delete(0);

    // settings_test NEVER executes a real kick/ban
    if IsSettingsTest then
    begin
      Log.Action := '仅记录(连通性测试)';
    end
    else
    begin
      // Dispatch action to the connected game client (applied on next heartbeat)
      if FClients.TryGetValue(Key, Client) then
      begin
        Client.MachineCode := MachineCode;
        { v1.4.1 加速违规触发候选取证: 该玩家进程列表 vs 特征库差集 → 待上报
          (同玩家60秒冷却在 CollectCandidatesLocked 内部控制) }
        CollectCandidatesLocked(Server, Character, Client);
        { v2.1.3 方案B: 违规时若进程列表可能为空/过期, 直接向客户端下发 proclist_req
          让它上传真实进程; 进程回传后在 HandleProcList 里补一次候选收集。
          ★修复死锁: 此处已持有 FLock 写锁, 不能再调 RequestProcList(它内部又会
            FLock.BeginWrite → MREW 非递归 → 同一线程二次取写锁 = 永久死锁=假死)。
          改为锁内直接写 Client.PendingCommand, 不再重复取锁。 }
        Client.PendingCommand := 'proclist_req';
        Client.ProclistReqTick := GetTickCount64;
        Client.PendingCommandData := '';
        if Action = 'ban_machine' then
        begin
          Log.Action := '封号+封机器';
          AddBanEventLocked(Account, Client.IP, MachineCode, RuleText + '(M2上报)');
          Client.PendingCommand := 'kick';
          Client.PendingCommandData := RuleText + ' - 账号+机器码已封禁';
        end
        else if Action = 'ban' then
        begin
          Log.Action := '封号';
          AddBanEventLocked(Account, Client.IP, '', RuleText + '(M2上报)');
          Client.PendingCommand := 'kick';
          Client.PendingCommandData := RuleText + ' - 账号已封禁';
        end
        else if Action = 'none' then
        begin
          Log.Action := '仅记录';
        end
        else if Action = 'warn' then
        begin
          { v2.1.3 修复: M2推送 action=warn 时仅告警, 不踢下线。
            此前 warn 无专门分支, 落进下方 else 兜底被误判为 "仅踢下线"→下发kick→玩家被踢。
            现在 warn 只进检测日志, 不下发 kick, 玩家继续在线。 }
          Log.Action := '警告(不踢)';
        end
        else
        begin
          Log.Action := '仅踢下线';
          Client.PendingCommand := 'kick';
          Client.PendingCommandData := RuleText + ' - 检测到使用加速';
        end;
      end
      else
      begin
        // Client hasn't heartbeated yet (just logged in?). Record bans so the
        // next heartbeat will reject them immediately.
        if Action = 'ban_machine' then
        begin
          Log.Action := '封号+封机器(离线)';
          AddBanEventLocked(Account, ClientIP, MachineCode, RuleText + '(M2上报)');
        end
        else if Action = 'ban' then
        begin
          Log.Action := '封号(离线)';
          AddBanEventLocked(Account, ClientIP, '', RuleText + '(M2上报)');
        end
        else
          Log.Action := '仅记录(未在线)';
      end;
    end;
  { Snapshot-copy INSIDE the write lock: Log is owned by FDetections and can
      be freed by a concurrent Add/Delete(0) trim the moment EndWrite releases
      the lock. 锁外再读 Log 字段=use-after-free, 会在工作线程直接崩掉进程 }
    Snap := TDetectionLog.Create;
    Snap.LogTime := Log.LogTime;
    Snap.Server := Log.Server;
    Snap.Account := Log.Account;
    Snap.Character := Log.Character;
    Snap.IP := Log.IP;
    Snap.MachineCode := Log.MachineCode;
    Snap.Rule := Log.Rule;
    Snap.Detail := Log.Detail;
    Snap.Action := Log.Action;
  finally
    FLock.EndWrite;
  end;

  if Assigned(FOnDetection) then
    try
      FOnDetection(Self, Snap);
    finally
      Snap.Free;
    end;

  LogLine := Format('[检测] 事件=%s 区服=%s 角色=%s 账号=%s 窗口=%s 动作=%s IP=%s',
    [EventName, Server, Character, Account, Window, Action, ClientIP]);
  NotifyM2Log(LogLine);

  AResponseInfo.ResponseNo := 200;
  AResponseInfo.ContentText := '{"code":0,"msg":"recorded, action queued"}';

  { v1.4.1 有候选待上报时后台刷PHP(不阻塞对M2的应答; 队列空则立即返回)
    v2.1.3 修复: 在飞互斥, 防止高频检测时线程无限叠加 → 假死。
    若已有候选上报线程未结束, 本次直接不再开新线程(队列+失败塞回保证下次重试)。 }
  if not IsSettingsTest then
    TriggerCandFlush;
end;

{ ② gzip 辅助: 把 UTF-8 字符串压成含 gzip 头的字节流(TBytes)。
  windowBits=15+16=31 => 输出 gzip 格式(非裸 zlib); 客户端用 31 解压对应。 }
function GzipUtf8(const S: string): TBytes;
var
  InStream: TBytesStream;
  OutStream: TMemoryStream;
  Z: TZCompressionStream;
begin
  Result := nil;
  if S = '' then Exit;
  InStream := TBytesStream.Create(TEncoding.UTF8.GetBytes(S));
  try
    OutStream := TMemoryStream.Create;
    try
      Z := TZCompressionStream.Create(OutStream, zcDefault, 31);
      try
        Z.CopyFrom(InStream, InStream.Size);
      finally
        Z.Free;
      end;
      SetLength(Result, OutStream.Size);
      if OutStream.Size > 0 then
        Move(OutStream.Memory^, Result[0], OutStream.Size);
    finally
      OutStream.Free;
    end;
  finally
    InStream.Free;
  end;
end;

procedure TAntiCheatServer.HandleSignatures(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Body: string;
  ReqVer: Integer;
  ReqGz: Integer;
  SnapVer: Integer;
  SnapJson: string;
  SnapGz: TBytes;
begin
  AResponseInfo.ContentType := 'application/json';

  { #4-C: 在 FCandLock 内一次性快照特征库三字段, 保证同一请求看到的是同一版本 }
  EnterCriticalSection(FCandLock);
  try
    SnapVer := FSigVersion;
    SnapJson := FSignaturesJson;
    SnapGz := FGzipSignatures;
  finally
    LeaveCriticalSection(FCandLock);
  end;

  { ① 条件响应: 读客户端上报的 version(请求体经A2信封, 用 ParseJsonBody 解密),
     若 == 本机 FSigVersion 且本机已有特征库, 则仅回版本号(不带 signatures 键)。
     客户端 FetchSignatures 对"无 signatures 键"会保留本地库 —— 轮询频率与库大小
     彻底解耦: 版本不变时每轮仅 ~30 字节, 不再每 60 秒重发整份特征库。
     注意: 绝不能回 "signatures":[] —— 否则客户端会把本地库清空(见客户端 FetchSignatures)。 }
  ReqVer := -1;
  Body := ParseJsonBody(ARequestInfo);
  if Body <> '' then
    ReqVer := GetJsonInt(Body, 'version');
  ReqGz := 0;
  if Body <> '' then
    ReqGz := GetJsonInt(Body, 'gz');

  if (ReqVer = SnapVer) and (SnapJson <> '') then
  begin
    AResponseInfo.ContentText := Format('{"code":0,"version":%d}', [SnapVer]);
    Exit;
  end;

  { 版本不一致(首拉 version=0 / 解析失败 / 库为空): 回完整特征库。
    若客户端带 gz=1 且本机已预压缩, 回 signatures_gz(=base64(gzip 明文)),
    线体仍经 A2 信封加密; 老客户端(无 gz 字段)自动走明文, 向后兼容。 }
  if SnapJson = '' then
    AResponseInfo.ContentText := Format('{"code":0,"version":%d,"signatures":[]}', [SnapVer])
  else if (ReqGz = 1) and (Length(SnapGz) > 0) then
    AResponseInfo.ContentText := Format('{"code":0,"version":%d,"signatures_gz":"%s"}',
      [SnapVer, TNetEncoding.Base64.EncodeBytesToString(SnapGz)])
  else
    AResponseInfo.ContentText := Format('{"code":0,"version":%d,"signatures":%s}', [SnapVer, SnapJson]);
end;

procedure TAntiCheatServer.SetWhitelist(const AList: TStringList);
begin
  EnterCriticalSection(FCandLock);
  try
    FWhitelist.Clear;
    if AList <> nil then FWhitelist.AddStrings(AList);
  finally
    LeaveCriticalSection(FCandLock);
  end;
end;

{ 拆白名单行(最多7段): name|md5|path|wclass|wtitle|wmu|wmg }
function SplitWlLine(const L: string; out F: TArray<string>): Integer;
var
  S: string; p: Integer;
begin
  SetLength(F, 7);
  S := L;
  Result := 0;
  while Result < 6 do
  begin
    p := Pos('|', S);
    if p = 0 then Break;
    F[Result] := Copy(S, 1, p - 1);
    S := Copy(S, p + 1, MaxInt);
    Inc(Result);
  end;
  F[Result] := S;
  Inc(Result);
end;

function TAntiCheatServer.IsWhitelisted(const AName, AMd5, APath: string): Boolean;
var
  i: Integer;
  F: TArray<string>;
  wname, wmd5, wpath, nm, md, pt: string;
begin
  Result := False;
  if FWhitelist.Count = 0 then Exit;
  nm := LowerCase(Trim(AName));
  md := LowerCase(Trim(AMd5));
  pt := LowerCase(Trim(APath));
  EnterCriticalSection(FCandLock);
  try
    for i := 0 to FWhitelist.Count - 1 do
    begin
      if SplitWlLine(FWhitelist[i], F) < 3 then Continue;
      wname := F[0]; wmd5 := F[1]; wpath := F[2];
      if (wmd5 <> '') and (md <> '') and (wmd5 = md) then begin Result := True; Break; end;
      if (wname <> '') and (nm <> '') and (wname = nm) then begin Result := True; Break; end;
      if (wpath <> '') and (pt <> '') and (Copy(pt, 1, Length(wpath)) = wpath) then begin Result := True; Break; end;
    end;
  finally
    LeaveCriticalSection(FCandLock);
  end;
end;

{ v3.x 窗口白名单: 匹配 窗口MD5(U8/GBK) / 类名+窗口名 / 单类名 / 单窗口名 }
function TAntiCheatServer.IsWindowWhitelisted(const AClass, ATitle, AMd5U, AMd5G: string): Boolean;
var
  i: Integer;
  F: TArray<string>;
  cl, ti, mu, mg: string;
begin
  Result := False;
  if FWhitelist.Count = 0 then Exit;
  cl := LowerCase(Trim(AClass));
  ti := LowerCase(Trim(ATitle));
  mu := LowerCase(Trim(AMd5U));
  mg := LowerCase(Trim(AMd5G));
  EnterCriticalSection(FCandLock);
  try
    for i := 0 to FWhitelist.Count - 1 do
    begin
      if SplitWlLine(FWhitelist[i], F) < 7 then Continue;
      if (F[5] <> '') and (mu <> '') and (F[5] = mu) then begin Result := True; Break; end;
      if (F[6] <> '') and (mg <> '') and (F[6] = mg) then begin Result := True; Break; end;
      if (F[3] <> '') and (F[4] <> '') then
      begin
        if (cl <> '') and (ti <> '') and (F[3] = cl) and (F[4] = ti) then begin Result := True; Break; end;
      end
      else if (F[3] <> '') and (cl <> '') and (F[3] = cl) then begin Result := True; Break; end
      else if (F[4] <> '') and (ti <> '') and (F[4] = ti) then begin Result := True; Break; end;
    end;
  finally
    LeaveCriticalSection(FCandLock);
  end;
end;

procedure TAntiCheatServer.SetSignatures(const SigJson: string; Version: Integer);
var
  V: TJSONValue;
  Arr: TJSONArray;
  Item: TJSONObject;
  SigType, Pat: string;
  I: Integer;
  Md5List, NameList: TStringList;
  NewGz: TBytes;
begin
  { #4-C: 特征库三字段在 FCandLock 内一次性更新(锁外先压好 gzip, 临界区保持极短);
    HandleSignatures 读取时也进同一把锁快照 —— 避免"新版本号 + 旧特征库"错配 }
  NewGz := GzipUtf8(SigJson);
  EnterCriticalSection(FCandLock);
  try
    FSignaturesJson := SigJson;
    FSigVersion := Version;
    FGzipSignatures := NewGz;
  finally
    LeaveCriticalSection(FCandLock);
  end;
  { ★死锁/阻塞修复 v2.1.4: 原实现把整段 JSON 解析 + 字典重建都放在 FCandLock
    临界区内, 特征库大/JSON复杂时会长期占住 FCandLock, 导致所有等待该锁的
    FlushCandidates 线程(每个检测事件开的匿名线程)全部排队阻塞 → 线程只增不减。

    改为: 先在锁外解析 SigJson 并把规则攒进两个局部列表, 再用很短的临界区
    清空 + 填充 FRuleMd5/FRuleNames。锁内只做 O(n) 简单 Add, 不再做 JSON 解析。 }
  Md5List := TStringList.Create;
  NameList := TStringList.Create;
  try
    V := TJSONObject.ParseJSONValue(SigJson);
    if V <> nil then
    try
      Arr := nil;
      if V is TJSONArray then
        Arr := TJSONArray(V)
      else if (V is TJSONObject) then
        Arr := (V as TJSONObject).GetValue<TJSONArray>('signatures', nil);
      if Arr <> nil then
        for I := 0 to Arr.Count - 1 do
        begin
          if not (Arr.Items[I] is TJSONObject) then Continue;
          Item := TJSONObject(Arr.Items[I]);
          SigType := Item.GetValue<string>('type', '');
          Pat := Trim(Item.GetValue<string>('pattern', ''));
          if Pat = '' then Continue;
          if SameText(SigType, 'fileMd5') or SameText(SigType, 'file_hash') then
            begin if Md5List.IndexOf(LowerCase(Pat)) < 0 then Md5List.Add(LowerCase(Pat)); end
          else if SameText(SigType, 'processName') or SameText(SigType, 'process') then
            begin if NameList.IndexOf(LowerCase(Pat)) < 0 then NameList.Add(LowerCase(Pat)); end;
        end;
    finally
      V.Free;
    end;

    { 短临界区: 只重建字典, 不解析 JSON }
    EnterCriticalSection(FCandLock);
    try
      FRuleMd5.Clear;
      for I := 0 to Md5List.Count - 1 do
        FRuleMd5.AddOrSetValue(Md5List[I], True);
      FRuleNames.Clear;
      for I := 0 to NameList.Count - 1 do
        FRuleNames.AddOrSetValue(NameList[I], True);
    finally
      LeaveCriticalSection(FCandLock);
    end;
  finally
    Md5List.Free;
    NameList.Free;
  end;
end;

{ v1.4.1 候选收集(调用方持有FLock写锁):
  解析玩家进程列表 "name|md5;name|md5;...", 与特征库快速查表比对,
  未命中的进 FCandPending 待上报队列。同玩家60秒冷却、同MD5去重。 }
{ v2.2.6: 取 '|' 分隔字段的第 Idx 段(1基); 段不足返回空 }
function ExtractProcField(const S: string; Idx: Integer): string;
var
  Start, I, N: Integer;
begin
  Result := '';
  if Idx < 1 then Exit;
  Start := 1;
  N := 1;
  for I := 1 to Length(S) do
  begin
    if S[I] = '|' then
    begin
      if N = Idx then
      begin
        Result := Copy(S, Start, I - Start);
        Exit;
      end;
      Start := I + 1;
      Inc(N);
    end;
  end;
  if N = Idx then
    Result := Copy(S, Start, MaxInt);
end;

procedure TAntiCheatServer.CollectCandidatesLocked(const Server, Character: string; Client: TClientInfo);
var
  NowMs: Int64;
  Entries, InBatch: TStringList;
  E, Name, Md5: string;
  PathS, DescS, CompS, TitleS, WMd5U, WMd5G: string;
  P, J: Integer;
  Dup: Boolean;
  LastRep: Int64;
begin
  NowMs := GetTickCount64;
  if (Client.CandTickMs <> 0) and (NowMs - Client.CandTickMs < 60000) then Exit;
  Client.CandTickMs := NowMs;
  if Trim(Client.ProcessList) = '' then Exit;

  Entries := TStringList.Create;
  InBatch := TStringList.Create;
  try
    Entries.Delimiter := ';';
    Entries.StrictDelimiter := True;
    Entries.DelimitedText := Client.ProcessList;
    EnterCriticalSection(FCandLock);
    try
      for E in Entries do
      begin
        { v2.2.6: 条目格式 Name|MD5|Path|Desc|Company|Title(6段)。
          兼容老客户端 Name(1段,无MD5跳过) / Name|MD5(2段)。
          按段拆分: 第1段=进程名, 第2段=MD5(32hex校验), 第3~6段=详情(可缺省)。
          注意不能再用 Pos('|')+Copy 取"MD5=首段之后全部"——新格式会混入详情 }
        P := Pos('|', E);
        if P < 2 then Continue;
        Name := Trim(Copy(E, 1, P - 1));
        Md5 := LowerCase(Trim(Copy(E, P + 1, MaxInt)));
        { 6段格式: 第2段是纯MD5, 截到详情边界 }
        J := Pos('|', Md5);
        if J > 0 then
          Md5 := Copy(Md5, 1, J - 1);
        if Length(Md5) <> 32 then Continue;
        { v2.2.6: 提取详情段(3~6), 供后台AI/人工识别; 2段老格式下详情为空 }
        PathS := ExtractProcField(E, 3);
        DescS := ExtractProcField(E, 4);
        CompS := ExtractProcField(E, 5);
        TitleS := ExtractProcField(E, 6);
        { v3.x: fields 7~8 = window-title MD5 (UTF8/GBK), only new 8-field clients send
          them; old 6-field entries yield '' -> candidate window-md5 stays empty }
        WMd5U := LowerCase(Trim(ExtractProcField(E, 7)));
        if Length(WMd5U) <> 32 then WMd5U := '';
        WMd5G := LowerCase(Trim(ExtractProcField(E, 8)));
        if Length(WMd5G) <> 32 then WMd5G := '';
        if InBatch.IndexOf(Md5) >= 0 then Continue;
        { 已命中特征库 = 已知外挂(由既有踢/封逻辑处理), 不作为候选 }
        if FRuleMd5.ContainsKey(Md5) then Continue;
        if FRuleNames.ContainsKey(LowerCase(Name)) then Continue;
        { v2.1.6: skip if this md5 was queued within the dedup window (stop duplicate re-report) }
        if FReportedMd5.TryGetValue(Md5, LastRep) then
          if (NowMs - LastRep < CAND_REPORT_DEDUP_MS) then Continue;
        { 同MD5已在待上报队列: 跳过 }
        Dup := False;
        for J := 0 to FCandPending.Count - 1 do
          if Pos(Md5 + '|', FCandPending[J]) = 1 then
          begin
            Dup := True;
            Break;
          end;
        if Dup then Continue;
        InBatch.Add(Md5);
        if IsWhitelisted(Name, Md5, PathS) then Continue;   { v3: 白名单过滤, 正常软件不入候选 }
        { v3: 追加 第9~15段 = 类型|特征值|窗口类名|窗口尺寸|标题MD5-U8|标题MD5-GBK|来源 }
        FCandPending.Add(Md5 + '|' + Name + '|' + Server + '|' + Character +
          '|' + PathS + '|' + DescS + '|' + CompS + '|' + TitleS +
          '|file_hash|' + Md5 + '|||' + WMd5U + '|' + WMd5G + '|proclist_diff');
        FReportedMd5.AddOrSetValue(Md5, NowMs);
      end;

    finally
      LeaveCriticalSection(FCandLock);
    end;
  finally
    Entries.Free;
    InBatch.Free;
  end;
end;

{ v1.4.1 把待上报候选刷到PHP网关: R1加密信封 POST candidate_submit。
  成功则清空本地队列; 失败塞回队列等下次(定时器/下次事件)重试 }
procedure TAntiCheatServer.FlushCandidates;
var
  URL, Resp, AuthTs, Nonce: string;
  Lines, Parts: TStringList;
  Candidates: TJSONArray;
  Envelope: TJSONObject;
  AuthObj: TJSONObject;
  Item: TJSONObject;
  NonceBytes: TBytes;
  I: Integer;
  Success: Boolean;
begin
  if FPhpGatewayURL = '' then Exit;

  { 快照 + 清空队列(失败在下方恢复) }
  EnterCriticalSection(FCandLock);
  try
    if FCandPending.Count = 0 then Exit;
    Lines := TStringList.Create;
    { v2.1.6: take only the first MAX candidates this round (chunked drain) }
    for I := 0 to FCandPending.Count - 1 do
      if I >= MAX_CAND_PER_SUBMIT_LIMIT then Break
      else Lines.Add(FCandPending[I]);
    for I := 0 to Lines.Count - 1 do
      FCandPending.Delete(0);
  finally
    LeaveCriticalSection(FCandLock);
  end;

  Candidates := TJSONArray.Create;
  Envelope := TJSONObject.Create;
  Success := False;
  try
    for I := 0 to Lines.Count - 1 do
    begin
      Parts := TStringList.Create;
      try
        Parts.Delimiter := '|';
        Parts.StrictDelimiter := True;
        Parts.DelimitedText := Lines[I];
        { v2.2.6: 队列条目 Md5|Name|Server|Character|Path|Desc|Company|Title(8段, 4~7段老格式兼容)
          详情段可缺省, PHP 端 ?? '' 兼容 }
        { v3: 允许"无文件MD5"的候选(窗口/其他类型): 15段且第10段(特征值)非空即可 }
        if (Parts.Count >= 4) and (Trim(Parts[1]) <> '') and
           ((Length(Parts[0]) = 32) or ((Parts.Count >= 15) and (Trim(Parts[9]) <> ''))) then
        begin
          Item := TJSONObject.Create;
          if Length(Parts[0]) = 32 then Item.AddPair('md5', Parts[0]) else Item.AddPair('md5', '');
          Item.AddPair('name', Parts[1]);
          Item.AddPair('server', Parts[2]);
          Item.AddPair('character', Parts[3]);
          if Parts.Count >= 8 then
          begin
            if Trim(Parts[4]) <> '' then Item.AddPair('path', Parts[4]);
            if Trim(Parts[5]) <> '' then Item.AddPair('desc', Parts[5]);
            if Trim(Parts[6]) <> '' then Item.AddPair('company', Parts[6]);
            if Trim(Parts[7]) <> '' then Item.AddPair('title', Parts[7]);
          end;
          { v3: 第9~15段 = 类型|特征值|窗口类名|尺寸|标题MD5U8|标题MD5GBK|来源 }
          if Parts.Count >= 15 then
          begin
            if Trim(Parts[8])  <> '' then Item.AddPair('type', Parts[8]);
            if Trim(Parts[9])  <> '' then Item.AddPair('pattern', Parts[9]);
            if Trim(Parts[10]) <> '' then Item.AddPair('window_class', Parts[10]);
            if Trim(Parts[11]) <> '' then Item.AddPair('window_size', Parts[11]);
            if Trim(Parts[12]) <> '' then Item.AddPair('window_md5_utf8', Parts[12]);
            if Trim(Parts[13]) <> '' then Item.AddPair('window_md5_gbk', Parts[13]);
            if Trim(Parts[14]) <> '' then Item.AddPair('source', Parts[14]);
          end;
          Candidates.Add(Item);
        end;
      finally
        Parts.Free;
      end;
    end;

    { AddPair(TJSONValue)移交所有权: Candidates由Envelope.Free统一释放,
      此处不再单独Free(修复v1.4.1的双重释放堆损坏) }
    Envelope.AddPair('cdk', FPhpCdk);
    Envelope.AddPair('machine', FPhpMachine);
    Envelope.AddPair('ts', TJSONNumber.Create(DateTimeToUnix(Now, False)));
    { v1.5: 带CDK的请求必须携带HMAC鉴权块(与uApiClient.PostApi一致) }
    if (FCustomerKey <> '') and (FPhpCdk <> '') then
    begin
      AuthTs := IntToStr(DateTimeToUnix(Now, False));
      NonceBytes := RandomBytes(16);
      Nonce := '';
      for I := 0 to High(NonceBytes) do
        Nonce := Nonce + IntToHex(NonceBytes[I], 2);
      AuthObj := TJSONObject.Create;
      AuthObj.AddPair('ts', TJSONNumber.Create(StrToInt64Def(AuthTs, 0)));
      AuthObj.AddPair('nonce', LowerCase(Nonce));
      AuthObj.AddPair('sig', HmacSha256Hex(FCustomerKey,
        AuthTs + #10 + LowerCase(Nonce) + #10 + FPhpCdk + #10 + FPhpMachine));
      Envelope.AddPair('auth', AuthObj);
    end;
    Envelope.AddPair('candidates', Candidates);

    URL := FPhpGatewayURL + 'api.php?action=candidate_submit';
    if PhpRoundTrip(URL, Envelope.ToJSON, Resp) then
    begin
      Success := Pos('"code":0', Resp) > 0;
      NotifyM2Log('[CAND] candidate_submit uploaded=' + IntToStr(Lines.Count) +
        ' php_ok=' + BoolToStr(Success, True) +
        ' auth=' + BoolToStr((FCustomerKey <> '') and (FPhpCdk <> ''), True) +
        ' ck=' + IntToStr(Length(FCustomerKey)) +
        ' cdk=' + IntToStr(Length(FPhpCdk)) +
        ' mch=' + IntToStr(Length(FPhpMachine)));
      if not Success then
        NotifyM2Log('[CAND] php_resp=' + Copy(Resp, 1, 200));
    end
    else
      NotifyM2Log('[CAND] candidate_submit FAILED php_roundtrip candidates=' + IntToStr(Lines.Count));
  finally
    { 失败: 队列塞回最前(下轮优先), 当前运行版本不受任何影响 }
    if not Success then
    begin
      EnterCriticalSection(FCandLock);
      try
        for I := 0 to Lines.Count - 1 do
          if FCandPending.IndexOf(Lines[I]) < 0 then
            FCandPending.Insert(0, Lines[I]);
      finally
        LeaveCriticalSection(FCandLock);
      end;
    end;
    Envelope.Free;
    Lines.Free;
  end;
end;

{ v2.2.10: 触发一次候选队列上传。
  原逻辑内联在 HandleM2SpeedDetect 尾部, 现抽出以便"手动/按需抓取进程"复用
  (管理员点「查看进程列表」后即时把候选送到 PHP, 便于测试与即时取证)。
  - 后台匿名线程执行, 不阻塞调用方(本函数立即返回)
  - 在飞互斥 FCandFlushing: 已有上传线程未结束则直接返回(失败塞回保证下次重试)
  - 调用方必须在 FLock 之外 —— FlushCandidates 会取 FCandLock 并做阻塞网络请求 }
procedure TAntiCheatServer.TriggerCandFlush;
begin
  TThread.CreateAnonymousThread(
    procedure
    begin
      EnterCriticalSection(FCandLock);
      if FCandFlushing or (FCandPending.Count = 0) then
      begin
        LeaveCriticalSection(FCandLock);
        Exit;
      end;
      FCandFlushing := True;
      LeaveCriticalSection(FCandLock);
      try
        FlushCandidates;
      finally
        EnterCriticalSection(FCandLock);
        FCandFlushing := False;
        LeaveCriticalSection(FCandLock);
      end;
    end).Start;
end;

procedure TAntiCheatServer.SetAuthToken(const Token: string);
begin
  FAuthToken := Token;
end;

{ v2.2 P0-1: 客户端部署令牌(与 M2 的 FAuthToken 分离)。
  令牌轮换时调用方应同时 RevokeClientSessions }
procedure TAntiCheatServer.SetClientToken(const Token: string);
begin
  FClientToken := Trim(Token);
end;

{ 吊销全部客户端会话: 部署令牌轮换/怀疑泄露时调用。
  存量会话立即失效, 客户端将收到 401 并重新注册(需新令牌) }procedure TAntiCheatServer.RevokeClientSessions;
begin
  if FSessions <> nil then
    NotifyM2Log('[Session] revoked all sessions: ' + IntToStr(FSessions.RevokeAll));
end;

{ v2.2 P0-1 会话鉴权+防重放。
  四头: X-AC-Session(会话id) / X-AC-Ts(unix秒) / X-AC-Nonce(随机串) / X-AC-Sig
  签名: sig = HMAC-SHA256hex(session_key, LowerCase(path) + ':' + ts + ':' + nonce)
  body 完整性由 A2 信封自带 HMAC(session_key 派生密钥)保证, 此签名专防:
    重放(nonce+ts)、跨端点挪用(path 参与签名)。
  校验顺序: 头完整性 -> 会话有效 -> 时间窗 -> HMAC -> nonce 消耗
  (nonce 最后消耗: 只有签名合法的请求才占名额, 防垃圾请求污染去重表) }
function TAntiCheatServer.VerifyClientSession(ARequestInfo: TIdHTTPRequestInfo;
  out SessKey: TBytes; out Reason: string): Boolean;
var
  Sid, Ts, Nonce, Sig, SigMsg: string;
  TsVal, NowU: Int64;
begin
  Result := False;
  SetLength(SessKey, 0);
  Reason := '';
  Sid := Trim(ARequestInfo.RawHeaders.Values['X-AC-Session']);
  Ts := Trim(ARequestInfo.RawHeaders.Values['X-AC-Ts']);
  Nonce := Trim(ARequestInfo.RawHeaders.Values['X-AC-Nonce']);
  Sig := LowerCase(Trim(ARequestInfo.RawHeaders.Values['X-AC-Sig']));
  if Sid = '' then begin Reason := 'no session header'; Exit; end;
  if (Ts = '') or (Nonce = '') or (Sig = '') then begin Reason := 'missing ts/nonce/sig'; Exit; end;
  { 头长度上限: 防超大头进 TDictionary }
  if (Length(Sid) > 64) or (Length(Ts) > 16) or
     (Length(Nonce) > 64) or (Length(Sig) > 64) then
  begin
    Reason := 'header oversize';
    Exit;
  end;
  if not FSessions.Lookup(Sid, SessKey) then
  begin
    Reason := 'unknown or expired session';
    Exit;
  end;
  if not TryStrToInt64(Ts, TsVal) then
  begin
    Reason := 'bad ts format';
    Exit;
  end;
  NowU := DateTimeToUnix(TTimeZone.Local.ToUniversalTime(Now));
  if Abs(NowU - TsVal) > 600 then
  begin
    Reason := 'ts out of window';
    Exit;
  end;
  SigMsg := LowerCase(ARequestInfo.Document) + ':' + Ts + ':' + Nonce;
  if HmacSha256HexBytes(SessKey, SigMsg) <> Sig then
  begin
    Reason := 'bad signature';
    Exit;
  end;
  if not FSessions.TryUseNonce(Sid + ':' + Nonce) then
  begin
    Reason := 'nonce replay';
    Exit;
  end;
  Result := True;
end;

{ v2.2 P0-1 会话注册端点: POST /v1/client/session。
  鉴权: X-AC-Token == FClientToken (DoCommandGet 已验)。
  body: data=A2信封(client_token派生密钥), 明文JSON含 machine_code/ts/nonce。
  响应(经统一 RespKey 加密): JSON含 code/session_id/session_key/ttl }
procedure TAntiCheatServer.HandleClientSession(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Body, Ts, Nonce, MachineCode, Sid, KeyHex, Err: string;
  TsVal, NowU: Int64;
begin
  AResponseInfo.ResponseNo := 200;
  Body := ParseJsonBody(ARequestInfo);
  if Body = '' then
  begin
    AResponseInfo.ResponseNo := 400;
    AResponseInfo.ContentText := '{"code":1,"msg":"bad envelope"}';
    Exit;
  end;
  Ts := GetJsonValue(Body, 'ts');
  Nonce := GetJsonValue(Body, 'nonce');
  MachineCode := CapStr(GetJsonValue(Body, 'machine_code'), MAX_LEN_MACHINE);
  if (not TryStrToInt64(Ts, TsVal)) or (Nonce = '') then
  begin
    AResponseInfo.ResponseNo := 400;
    AResponseInfo.ContentText := '{"code":1,"msg":"bad request"}';
    Exit;
  end;
  NowU := DateTimeToUnix(TTimeZone.Local.ToUniversalTime(Now));
  if Abs(NowU - TsVal) > 600 then
  begin
    AResponseInfo.ResponseNo := 400;
    AResponseInfo.ContentText := '{"code":1,"msg":"ts out of window"}';
    Exit;
  end;
  if not FSessions.TryUseNonce('reg:' + ARequestInfo.RemoteIP + ':' + Nonce) then
  begin
    AResponseInfo.ResponseNo := 400;
    AResponseInfo.ContentText := '{"code":1,"msg":"nonce replay"}';
    Exit;
  end;
  if not FSessions.TryRegister(FClientToken, ARequestInfo.RemoteIP,
    Sid, KeyHex, Err) then
  begin
    AResponseInfo.ResponseNo := 429;
    AResponseInfo.ContentText := '{"code":1,"msg":"' + Err + '"}';
    Exit;
  end;
  AResponseInfo.ContentText := Format('{"code":0,"msg":"session ok","session_id":"%s","session_key":"%s","ttl":%d}',
    [Sid, KeyHex, SESSION_TTL_SEC]);
  NotifyM2Log('[Session] registered ip=' + ARequestInfo.RemoteIP +
    ' machine=' + MachineCode + ' sessions=' + IntToStr(FSessions.Count));
end;

procedure TAntiCheatServer.SetCustomerKey(const Key: string);
begin
  FCustomerKey := Trim(Key);
end;

procedure TAntiCheatServer.CleanupExpired;
var
  Keys: TArray<string>;
  Key: string;
  Client: TClientInfo;
  Removed: Boolean;
  HasReadLock: Boolean;
begin
  Removed := False;
  FLock.BeginRead;
  try
    Keys := FClients.Keys.ToArray;
  finally
    FLock.EndRead;
  end;

  for Key in Keys do
  begin
    FLock.BeginRead;
    HasReadLock := True;
    try
      if FClients.TryGetValue(Key, Client) then
      begin
        if SecondsBetween(Now, Client.LastHeartbeat) >= HEARTBEAT_TIMEOUT_SEC then
        begin
          FLock.EndRead;
          HasReadLock := False;
          FLock.BeginWrite;
          try
            { Re-check under the write lock: the client may have re-registered
              and refreshed LastHeartbeat between releasing the read lock and
              acquiring the write lock (TOCTOU — do not delete fresh clients) }
            if FClients.TryGetValue(Key, Client) and
               (SecondsBetween(Now, Client.LastHeartbeat) >= HEARTBEAT_TIMEOUT_SEC) then
            begin
              FClients.Remove(Key);
              Removed := True;
            end;
          finally
            FLock.EndWrite;
          end;
        end;
      end;
    finally
      if HasReadLock then
        FLock.EndRead;
    end;
  end;

  if Removed then
    NotifyClientChange;
end;

function TAntiCheatServer.Start: Boolean;
begin
  Result := False;
  if FActive then Exit;
  try
    { v2.0.2: 启动即加载/初始化m2白名单 —— m2_allow.txt不存在时
      立刻落盘预置127.0.0.1(见RefreshM2AllowList), 不必等到首个M2请求 }
    RefreshM2AllowList;
    FHttpServer.DefaultPort := FPort;
    FHttpServer.Active := True;
    { v2.1.5: hard cap - the server synchronously creates the implicit TIdSchedulerOfThreadDefault
      on Active:=True (server owns/frees it). Cap its inherited MaxThreads: normally live threads
      = transient concurrent requests (very low); under a burst/regression they are bounded at 512,
      excess connections raise EIdSchedulerMaxThreadsExceeded which Indy's accept loop catches and
      drops gracefully (listener keeps running). }
    if (FHttpServer.Scheduler <> nil) and (FHttpServer.Scheduler is TIdSchedulerOfThread) then
      TIdSchedulerOfThread(FHttpServer.Scheduler).MaxThreads := 512;
    FActive := True;
    Result := True;
  except
    FActive := False;
  end;
end;

procedure TAntiCheatServer.Stop;
begin
  if not FActive then Exit;
  try
    FHttpServer.Active := False;
  except
  end;
  FActive := False;
  FLock.BeginWrite;
  try
    FClients.Clear;
  finally
    FLock.EndWrite;
  end;
  NotifyClientChange;
end;

function TAntiCheatServer.GetClientCount: Integer;
begin
  CleanupExpired;
  FLock.BeginRead;
  try
    Result := FClients.Count;
  finally
    FLock.EndRead;
  end;
end;

function TAntiCheatServer.GetClients: TArray<TClientInfo>;
var
  List: TList<TClientInfo>;
  Client, Snap: TClientInfo;
begin
  CleanupExpired;
  List := TList<TClientInfo>.Create;
  try
    FLock.BeginRead;
    try
      for Client in FClients.Values do
      begin
        { snapshot copy under the read lock: originals may be freed by an Indy
          thread (CleanupExpired / Stop) the moment the lock is released }
        Snap := TClientInfo.Create;
        Snap.Server := Client.Server;
        Snap.Character := Client.Character;
        Snap.IP := Client.IP;
        Snap.MachineCode := Client.MachineCode;
        Snap.ProcessCount := Client.ProcessCount;
        Snap.WindowList := Client.WindowList;
        Snap.DllList := Client.DllList;
        Snap.ProcessList := Client.ProcessList;
        Snap.LastHeartbeat := Client.LastHeartbeat;
        Snap.CreatedAt := Client.CreatedAt;
        Snap.PendingCommand := '';
        Snap.PendingCommandData := '';
        List.Add(Snap);
      end;
    finally
      FLock.EndRead;
    end;
    Result := List.ToArray;
  finally
    List.Free;
  end;
end;

function TAntiCheatServer.GetClient(const Server, Character: string): TClientInfo;
var
  Key: string;
  Client: TClientInfo;
begin
  Result := nil;
  Key := MakeKey(Server, Character);
  FLock.BeginRead;
  try
    if FClients.TryGetValue(Key, Client) then
    begin
      { same snapshot rule as GetClients: caller owns the copy }
      Result := TClientInfo.Create;
      Result.Server := Client.Server;
      Result.Character := Client.Character;
      Result.IP := Client.IP;
      Result.MachineCode := Client.MachineCode;
      Result.ProcessCount := Client.ProcessCount;
      Result.WindowList := Client.WindowList;
      Result.DllList := Client.DllList;
      Result.ProcessList := Client.ProcessList;
      Result.LastHeartbeat := Client.LastHeartbeat;
      Result.CreatedAt := Client.CreatedAt;
      Result.PendingCommand := '';
      Result.PendingCommandData := '';
    end;
  finally
    FLock.EndRead;
  end;
end;

function TAntiCheatServer.GetDetections: TArray<TDetectionLog>;
begin
  { 深拷贝快照: 服务器工作线程可能并发 Free 掉 FDetections 里的条目,
    返回原始指针会 use-after-free。返回独立副本, 调用方负责释放。 }
  SetLength(Result, 0);
  if (FLock = nil) or (FDetections = nil) then Exit;
  FLock.BeginRead;
  try
    { 压缩写入: FDetections 并发清理可能留下 nil 空洞, 若按 Count 定长保留 nil,
      调用方 for-in 读 nil 元素字段会触发 AV(Read of 0x13/0x22)。压缩后数组无空洞。 }
    var Count: Integer := 0;
    SetLength(Result, FDetections.Count);
    for var I := 0 to FDetections.Count - 1 do
    begin
      var Src := FDetections[I];
      if Src = nil then Continue;
      Result[Count] := TDetectionLog.Create;
      Result[Count].LogTime := Src.LogTime;
      Result[Count].Server := Src.Server;
      Result[Count].Account := Src.Account;
      Result[Count].IP := Src.IP;
      Result[Count].MachineCode := Src.MachineCode;
      Result[Count].Character := Src.Character;
      Result[Count].Rule := Src.Rule;
      Result[Count].Detail := Src.Detail;
      Result[Count].Action := Src.Action;
      Inc(Count);
    end;
    SetLength(Result, Count);
  finally
    FLock.EndRead;
  end;
end;

function TAntiCheatServer.GetBans: TArray<TBanEntry>;
begin
  { 防御: FLock/FBans 可能在窗口停用期间被释放, 避免读 nil (AV) }
  if (FLock = nil) or (FBans = nil) then
    Exit(nil);
  { 深拷贝快照: 服务器工作线程可能在遍历期间并发 Free 掉 FBans 里的条目,
    若返回原始指针会 use-after-free (AV@偏移 2/4)。返回独立副本, 调用方负责释放。 }
  SetLength(Result, 0);
  FLock.BeginRead;
  try
    { 压缩写入: 避免 FBans 里的 nil 空洞残留到返回数组, 防止调用方 for-in
      读 nil 元素字段触发 AV(Read of 0x13/0x22)。 }
    var Count: Integer := 0;
    SetLength(Result, FBans.Count);
    for var I := 0 to FBans.Count - 1 do
    begin
      var Src := FBans[I];
      if Src = nil then Continue;
      Result[Count] := TBanEntry.Create;
      Result[Count].BanType := Src.BanType;
      Result[Count].Value := Src.Value;
      Result[Count].Account := Src.Account;
      Result[Count].IP := Src.IP;
      Result[Count].Machine := Src.Machine;
      Result[Count].Reason := Src.Reason;
      Result[Count].CreatedAt := Src.CreatedAt;
      Result[Count].IsWhitelist := Src.IsWhitelist;
      Inc(Count);
    end;
    SetLength(Result, Count);
  finally
    FLock.EndRead;
  end;
end;

procedure TAntiCheatServer.KickClient(const Server, Character: string);
var
  Key: string;
  Client: TClientInfo;
begin
  Key := MakeKey(Server, Character);
  FLock.BeginWrite;
  try
    if FClients.TryGetValue(Key, Client) then
    begin
      Client.PendingCommand := 'kick';
      Client.PendingCommandData := 'Violation detected, kicked';
    end;
  finally
    FLock.EndWrite;
  end;
end;

procedure TAntiCheatServer.RequestScreenshot(const Server, Character: string);
var
  Key: string;
  Client: TClientInfo;
begin
  Key := MakeKey(Server, Character);
  FLock.BeginWrite;
  try
    if FClients.TryGetValue(Key, Client) then
    begin
      Client.PendingCommand := 'screenshot';
      Client.PendingCommandData := '';
    end;
  finally
    FLock.EndWrite;
  end;
end;

procedure TAntiCheatServer.RequestProcList(const Server, Character: string);
var
  Key: string;
  Client: TClientInfo;
begin
  Key := MakeKey(Server, Character);
  FLock.BeginWrite;
  try
    if FClients.TryGetValue(Key, Client) then
    begin
      Client.PendingCommand := 'proclist_req';
      Client.ProclistReqTick := GetTickCount64;
      Client.PendingCommandData := '';
    end;
  finally
    FLock.EndWrite;
  end;
end;

function TAntiCheatServer.ClientExists(const Server, Character: string): Boolean;
var
  Key: string;
begin
  Key := MakeKey(Server, Character);
  FLock.BeginRead;
  try
    Result := FClients.ContainsKey(Key);
  finally
    FLock.EndRead;
  end;
end;

procedure TAntiCheatServer.KickByIP(const IP: string);
var
  Pair: TPair<string, TClientInfo>;
begin
  FLock.BeginWrite;
  try
    for Pair in FClients do
    begin
      if SameText(Pair.Value.IP, IP) then
      begin
        Pair.Value.PendingCommand := 'kick';
        Pair.Value.PendingCommandData := 'Your IP has been banned, kicked';
      end;
    end;
  finally
    FLock.EndWrite;
  end;
  NotifyClientChange;
end;

procedure TAntiCheatServer.KickByMachine(const MachineCode: string);
var
  Pair: TPair<string, TClientInfo>;
begin
  FLock.BeginWrite;
  try
    for Pair in FClients do
    begin
      if SameText(Pair.Value.MachineCode, MachineCode) then
      begin
        Pair.Value.PendingCommand := 'kick';
        Pair.Value.PendingCommandData := 'Your machine code has been banned, kicked';
      end;
    end;
  finally
    FLock.EndWrite;
  end;
  NotifyClientChange;
end;

procedure TAntiCheatServer.BanClient(const Server, Character, Reason: string);
var
  Key: string;
  Client: TClientInfo;
  IP, Machine: string;
begin
  Key := MakeKey(Server, Character);
  IP := '';
  Machine := '';
  FLock.BeginRead;
  try
    if FClients.TryGetValue(Key, Client) then
    begin
      IP := Client.IP;
      Machine := Client.MachineCode;
    end;
  finally
    FLock.EndRead;
  end;

  if IP <> '' then
    AddBan('ip', IP, Reason, False);
  if Machine <> '' then
    AddBan('machine', Machine, Reason, False);
  KickClient(Server, Character);
end;

procedure TAntiCheatServer.AddBan(const BanType, Value, Reason: string; IsWhitelist: Boolean; CreatedAt: TDateTime);
const
  BANS_MAX = 100000;  { hard cap: bound memory/banlist.dat growth }
var
  Ban: TBanEntry;
  i: Integer;
begin
  FLock.BeginWrite;
  try
    { Dedup: same type+value+whitelist refreshes the existing record instead of
      appending (legacy ip/machine bans used to accumulate unbounded) }
    for i := 0 to FBans.Count - 1 do
    begin
      if (FBans[i].BanType = BanType) and (FBans[i].IsWhitelist = IsWhitelist) and
         (LowerCase(FBans[i].Value) = LowerCase(Value)) then
      begin
        FBans[i].Reason := Reason;
        if CreatedAt = 0 then
          FBans[i].CreatedAt := Now
        else
          FBans[i].CreatedAt := CreatedAt;
        Exit;
      end;
    end;

    Ban := TBanEntry.Create;
    Ban.BanType := BanType;
    Ban.Value := Value;
    Ban.Reason := Reason;
    Ban.IsWhitelist := IsWhitelist;
    if CreatedAt = 0 then
      Ban.CreatedAt := Now
    else
      Ban.CreatedAt := CreatedAt;
    FBans.Add(Ban);

    { Hard cap: evict oldest non-whitelist entries beyond the limit }
    while FBans.Count > BANS_MAX do
    begin
      i := 0;
      while (i < FBans.Count) and FBans[i].IsWhitelist do
        Inc(i);
      if i >= FBans.Count then
        Break;  { only whitelists left, never evict those }
      FBans.Delete(i);
    end;
  finally
    FLock.EndWrite;
  end;
end;

procedure TAntiCheatServer.AddBanEvent(const Account, IP, Machine, Reason: string; CreatedAt: TDateTime);
var
  Ban: TBanEntry;
  i: Integer;
begin
  { 取锁入口: 持有 FLock 写锁的调用方(HandleM2SpeedDetect 等)必须走 AddBanEventLocked }
  FLock.BeginWrite;
  try
    AddBanEventLocked(Account, IP, Machine, Reason, CreatedAt);
  finally
    FLock.EndWrite;
  end;
end;

procedure TAntiCheatServer.AddBanEventLocked(const Account, IP, Machine, Reason: string; CreatedAt: TDateTime);
var
  Ban: TBanEntry;
  i: Integer;
begin
  { 调用方已持有 FLock 写锁, 此处不再取锁 — ★死锁修复 }
  Ban := nil;
  for i := 0 to FBans.Count - 1 do
  begin
    Ban := FBans[i];
    if (not Ban.IsWhitelist) and (Ban.BanType = 'event') and
       (LowerCase(Ban.Account) = LowerCase(Account)) and
       (LowerCase(Ban.IP) = LowerCase(IP)) and
       (LowerCase(Ban.Machine) = LowerCase(Machine)) then
    begin
      Ban.Reason := Reason;
      Ban.CreatedAt := Now;
      Exit;
    end;
  end;
  Ban := TBanEntry.Create;
  Ban.BanType := 'event';
  Ban.Value := Account;
  Ban.Account := Account;
  Ban.IP := IP;
  Ban.Machine := Machine;
  Ban.Reason := Reason;
  Ban.IsWhitelist := False;
  if CreatedAt = 0 then
    Ban.CreatedAt := Now
  else
    Ban.CreatedAt := CreatedAt;
  FBans.Add(Ban);
end;

procedure TAntiCheatServer.RemoveBanAt(Index: Integer);
begin
  FLock.BeginWrite;
  try
    if (Index >= 0) and (Index < FBans.Count) then
      FBans.Delete(Index);
  finally
    FLock.EndWrite;
  end;
end;

procedure TAntiCheatServer.RemoveBan(const BanType, Value: string; IsWhitelist: Boolean);
var
  i: Integer;
begin
  FLock.BeginWrite;
  try
    for i := FBans.Count - 1 downto 0 do
    begin
      if (LowerCase(FBans[i].BanType) = LowerCase(BanType)) and
         (LowerCase(FBans[i].Value) = LowerCase(Value)) and
         (FBans[i].IsWhitelist = IsWhitelist) then
        FBans.Delete(i);
    end;
  finally
    FLock.EndWrite;
  end;
end;

procedure TAntiCheatServer.ClearDetections;
begin
  FLock.BeginWrite;
  try
    FDetections.Clear;
  finally
    FLock.EndWrite;
  end;
end;

procedure TAntiCheatServer.NotifyClientChange;
begin
  if Assigned(FOnClientChange) then
    FOnClientChange(Self, GetClientCount);
end;

{ M2 interaction log notification (fired in Indy thread; subscriber must switch to main thread) }
procedure TAntiCheatServer.NotifyM2Log(const Line: string);
begin
  if Assigned(FOnM2Log) then
    FOnM2Log(Self, Line);
end;

{ ========== Advert forwarding: set PHP gateway credentials ========== }
procedure TAntiCheatServer.SetGatewayForward(const GatewayUrl, Cdk, MachineCode: string);
begin
  FPhpGatewayURL := Trim(GatewayUrl);
  if (FPhpGatewayURL <> '') and (FPhpGatewayURL[Length(FPhpGatewayURL)] <> '/') then
    FPhpGatewayURL := FPhpGatewayURL + '/';
  FPhpCdk := Cdk;
  FPhpMachine := MachineCode;
end;

{ ========== v1.5 R1混合信封往返 (XOR/TRANSFER_KEY已淘汰) ========== }
{ 对PHP网关api.php发一次加密请求并解密响应:
  请求 = 'R1:'+Base64(IV+AES256CBC(K,Json)) + #10 + Base64(RSA-OAEP(K))
  响应 = 'R1:'+Base64(IV+AES256CBC(K,RespJson)) [\n hmac]
  每次调用随机生成会话密钥K, 两端无共享传输密钥。
  True=成功且RespPlain为解密后的明文JSON }
function TAntiCheatServer.PhpRoundTrip(const URL, Json: string;
  out RespPlain: string): Boolean;
var
  HttpClient: THTTPClient;
  Response: IHTTPResponse;
  PostData: TStringList;
  K, AesPart, RsaPart, RespBytes: TBytes;
  Enc, Raw, Envelope: string;
  P: Integer;
begin
  Result := False;
  RespPlain := '';
  K := RandomBytes(32);
  if Length(K) <> 32 then Exit;
  AesPart := Aes256CbcEncrypt(K, TEncoding.UTF8.GetBytes(Json));
  RsaPart := RsaEncryptOaep(K);
  if (Length(AesPart) = 0) or (Length(RsaPart) = 0) then Exit;
  Enc := 'R1:' + TNetEncoding.Base64.EncodeBytesToString(AesPart);
  Enc := StringReplace(Enc, #13, '', [rfReplaceAll]);
  Enc := StringReplace(Enc, #10, '', [rfReplaceAll]);
  Enc := Enc + #10 + TNetEncoding.Base64.EncodeBytesToString(RsaPart);

  HttpClient := THTTPClient.Create;
  try
    HttpClient.ConnectionTimeout := 5000;
    HttpClient.ResponseTimeout := 8000;
    PostData := TStringList.Create;
    try
      PostData.Add('data=' + Enc);
      try
        Response := HttpClient.Post(URL, PostData);
      except
        Exit;
      end;
      if (Response = nil) or (Response.StatusCode <> 200) then Exit;
      Raw := Trim(Response.ContentAsString);
      { 信封取第一行(hmac行如有则忽略——本网关心跳类请求不带auth块) }
      P := Pos(#10, Raw);
      if P > 0 then
        Envelope := Copy(Raw, 1, P - 1)
      else
        Envelope := Raw;
      if Pos('R1:', Envelope) <> 1 then Exit;
      try
        RespBytes := TNetEncoding.Base64.DecodeStringToBytes(Copy(Envelope, 4, MaxInt));
        RespPlain := TEncoding.UTF8.GetString(Aes256CbcDecrypt(K, RespBytes));
        Result := RespPlain <> '';
      except
        Result := False;
      end;
    finally
      PostData.Free;
    end;
  finally
    HttpClient.Free;
  end;
end;

{ ========== Forward request to PHP gateway api.php via POST and return decrypted JSON ========== }
{ Action: api.php action name (getadverts / getm2panel / getgwpanel) }
{ ExtraQuery: URL query string appended after & (e.g. position=banner_top) }
function TAntiCheatServer.ForwardPhpGet(const Action, ExtraQuery: string): string;
var
  URL, ServerInfo, Resp, AuthTs, Nonce: string;
  TsSec: Int64;
  Envelope: TJSONObject;
  AuthObj: TJSONObject;
  NonceBytes: TBytes;
  I: Integer;
begin
  Result := '';
  if FPhpGatewayURL = '' then Exit;

  { Build URL: api.php?action=<Action>[&ExtraQuery] }
  URL := FPhpGatewayURL + 'api.php?action=' + Action;
  if ExtraQuery <> '' then
    URL := URL + '&' + ExtraQuery;

  { Build heartbeat payload so PHP can record this gateway node as alive }
  TsSec := DateTimeToUnix(Now, False);
  Envelope := TJSONObject.Create;
  try
    Envelope.AddPair('machine_code', FPhpMachine);
    Envelope.AddPair('machine', FPhpMachine);
    Envelope.AddPair('cdk', FPhpCdk);
    Envelope.AddPair('node_type', 'gateway');
    Envelope.AddPair('ts', TJSONNumber.Create(TsSec));
    { v1.5: 带CDK的请求必须携带HMAC鉴权块(与uApiClient.PostApi一致) }
    if (FCustomerKey <> '') and (FPhpCdk <> '') then
    begin
      AuthTs := IntToStr(DateTimeToUnix(Now, False));
      NonceBytes := RandomBytes(16);
      Nonce := '';
      for I := 0 to High(NonceBytes) do
        Nonce := Nonce + IntToHex(NonceBytes[I], 2);
      AuthObj := TJSONObject.Create;
      AuthObj.AddPair('ts', TJSONNumber.Create(StrToInt64Def(AuthTs, 0)));
      AuthObj.AddPair('nonce', LowerCase(Nonce));
      AuthObj.AddPair('sig', HmacSha256Hex(FCustomerKey,
        AuthTs + #10 + LowerCase(Nonce) + #10 + FPhpCdk + #10 + FPhpMachine));
      Envelope.AddPair('auth', AuthObj);
    end;
    ServerInfo := Envelope.ToJSON;
  finally
    Envelope.Free;
  end;
  if PhpRoundTrip(URL, ServerInfo, Resp) then
    Result := Resp;
end;

{ ========== Advert cache: store JSON with 60s TTL ========== }
procedure TAntiCheatServer.AdCacheSet(const Key: string; const Json: string);
begin
  EnterCriticalSection(FAdLock);
  try
    if FAdCache.ContainsKey(Key) then
      FAdCache[Key] := Json
    else
      FAdCache.Add(Key, Json);
    { Expire 60 seconds from now }
    if FAdCacheExpire.ContainsKey(Key) then
      FAdCacheExpire[Key] := IncSecond(Now, 60)
    else
      FAdCacheExpire.Add(Key, IncSecond(Now, 60));
  finally
    LeaveCriticalSection(FAdLock);
  end;
end;

{ ========== Advert cache: retrieve non-expired JSON ========== }
function TAntiCheatServer.AdCacheGet(const Key: string; out Json: string): Boolean;
var
  Expire: TDateTime;
begin
  Result := False;
  Json := '';
  EnterCriticalSection(FAdLock);
  try
    if FAdCache.TryGetValue(Key, Json) then
    begin
      if FAdCacheExpire.TryGetValue(Key, Expire) then
      begin
        if Now < Expire then
          Result := True
        else
        begin
          { expired, evict }
          FAdCache.Remove(Key);
          FAdCacheExpire.Remove(Key);
          Json := '';
        end;
      end;
    end;
  finally
    LeaveCriticalSection(FAdLock);
  end;
end;

{ ========== GET/POST /v1/gw/adverts?position=xxx -> forward PHP getadverts ========== }
procedure TAntiCheatServer.HandleAdverts(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  Position, CacheKey, Json, ExtraQuery: string;
  Code: Integer;
begin
  AResponseInfo.ContentType := 'application/json';
  { Indy merges query-string params and urlencoded form body params into Params }
  Position := LowerCase(Trim(ARequestInfo.Params.Values['position']));

  { Cache key: adverts|<position> (empty position = all positions) }
  if Position = '' then
    CacheKey := 'adverts|all'
  else
    CacheKey := 'adverts|' + Position;

  { 1. Try cache }
  if AdCacheGet(CacheKey, Json) and (Json <> '') then
  begin
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := Json;
    Exit;
  end;

  { 2. Forward to PHP gateway }
  if Position = '' then
    ExtraQuery := ''
  else
    ExtraQuery := 'position=' + TNetEncoding.URL.Encode(Position);

  Json := ForwardPhpGet('getadverts', ExtraQuery);

  { 3. Validate response; fallback if PHP is unreachable }
  if (Json = '') or (Pos('{', Json) <> 1) then
  begin
    { Fallback: empty success response so client can degrade gracefully }
    if Position = '' then
      Json := '{"code":0,"count":0,"adverts":[]}'
    else
      Json := '{"code":0,"count":0,"adverts":[]}';
  end;

  { 4. Only cache success responses (code == 0) }
  Code := GetJsonInt(Json, 'code');
  if Code = 0 then
    AdCacheSet(CacheKey, Json);

  AResponseInfo.ResponseNo := 200;
  AResponseInfo.ContentText := Json;
end;

{ ========== GET/POST /v1/gw/m2panel -> forward PHP getm2panel (5 fields at once) ========== }
{ Also supports ?bulk=1 to call getgwpanel (includes banner_top / gw_sidebar + M2 panel) }
procedure TAntiCheatServer.HandleM2Panel(ARequestInfo: TIdHTTPRequestInfo;
  AResponseInfo: TIdHTTPResponseInfo);
var
  CacheKey, Json, Bulk, ActionName: string;
  Code: Integer;
begin
  AResponseInfo.ContentType := 'application/json';
  Bulk := LowerCase(Trim(ARequestInfo.Params.Values['bulk']));

  if Bulk = '1' then
  begin
    ActionName := 'getgwpanel';
    CacheKey   := 'm2panel|gw_bulk';
  end
  else
  begin
    ActionName := 'getm2panel';
    CacheKey   := 'm2panel|standard';
  end;

  { 1. Try cache }
  if AdCacheGet(CacheKey, Json) and (Json <> '') then
  begin
    AResponseInfo.ResponseNo := 200;
    AResponseInfo.ContentText := Json;
    Exit;
  end;

  { 2. Forward to PHP gateway }
  Json := ForwardPhpGet(ActionName, '');

  { 3. Validate; fallback }
  if (Json = '') or (Pos('{', Json) <> 1) then
  begin
    if ActionName = 'getgwpanel' then
      Json := '{"code":0,"popup":"","hl":"","p1":"","p2":"","p3":"",'
            + '"banner_top":"","gw_sidebar":""}'
    else
      Json := '{"code":0,"popup":"","hl":"","p1":"","p2":"","p3":""}';
  end;

  { 4. Cache success }
  Code := GetJsonInt(Json, 'code');
  if Code = 0 then
    AdCacheSet(CacheKey, Json);

  AResponseInfo.ResponseNo := 200;
  AResponseInfo.ContentText := Json;
end;

end.
