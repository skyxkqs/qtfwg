unit uSessions;

{ ==================== v2.2 P0-1 客户端会话管理 ====================
  背景: 打包插件明文携带 deploy_token(AC_CONFIG资源), 任何人可用资源编辑器
  提取。旧版该 token 同时是 M2 与客户端通道凭据 + A2 加密密钥源, 提取即全面
  沦陷。v2.2 起:
    - M2 通道继续用 FAuthToken(服务器侧, 不落客户端)
    - 客户端插件改用 deploy_token(client_token), 且仅能做一件事: 注册会话
    - 注册成功后网关随机下发 session_id + session_key(32字节, 仅存内存),
      后续所有 /v1/client/* 请求须携带会话头 + HMAC 签名 + nonce 防重放
    - deploy_token 可在网关侧一键轮换(轮换即吊销: 旧插件无法注册新会话,
      存量会话随 TTL 自然过期)
  本单元: 会话表(TTL 滑动过期) + nonce 幂等去重 + 注册限速, 线程安全。
  所有密钥只按值拷贝输出, 不外泄内部记录指针(防悬空引用竞态)。 }

interface

uses
  Winapi.Windows, System.SysUtils, System.Classes,
  System.Generics.Collections, uCrypto;

const
  { 会话滑动过期: 客户端心跳间隔 5 秒, 30 分钟无活动视为离线 }
  SESSION_TTL_SEC = 1800;
  { nonce 记忆窗口(秒): 必须 >= 请求时间戳容差窗口, 否则窗口外重放无法拦截 }
  NONCE_TTL_SEC = 1200;
  { 会话表硬上限: 超限时先清扫过期, 仍超限拒绝新注册(fail-close) }
  MAX_SESSIONS = 4096;
  { nonce 表硬上限 }
  MAX_NONCES = 262144;
  { 注册限速: 同一 IP 每窗口最多 REGISTER_RATE_MAX 次, 正常一个玩家只注册一次 }
  REGISTER_RATE_WINDOW_MS = 60000;
  REGISTER_RATE_MAX = 6;

type
  { 会话记录(值存储, 无对象生命周期问题) }
  TACSessionRec = record
    SessionKey: TBytes;    { 32 字节随机, A2 信封与请求签名密钥 }
    DeployToken: string;   { 注册所用客户端令牌(吊销/审计) }
    IP: string;
    LastSeen: TDateTime;
  end;

  TACSessionManager = class
  private
    FLock: TRTLCriticalSection;
    FSessions: TDictionary<string, TACSessionRec>;
    FNonces: TDictionary<string, TDateTime>;   { key -> first seen }
    FRegLog: TList<TPair<string, Int64>>;      { 注册限速流水: (IP, tick) }
    FLastSweep: TDateTime;
    function RandomHex(const Bytes: Integer): string;
    procedure SweepLocked;   { 调用方须持锁 }
  public
    constructor Create;
    destructor Destroy; override;
    { 注册新会话。IP 限速/容量超限返回 False 并给出 ErrMsg。
      SessionId=32hex, SessionKeyHex=64hex(32字节密钥的hex传输格式) }
    function TryRegister(const DeployToken, IP: string;
      out SessionId, SessionKeyHex: string; out ErrMsg: string): Boolean;
    { 查会话并刷新 LastSeen(滑动续期)。命中输出密钥拷贝 }
    function Lookup(const SessionId: string; out SessionKey: TBytes): Boolean;
    { 吊销全部会话(部署令牌轮换时调用)。返回吊销数量 }
    function RevokeAll: Integer;
    { nonce 幂等去重: True=首次使用(已记录), False=重复(应拒绝)。
      Key 建议形如 'sid:nonce' 或 'reg:ip:nonce' }
    function TryUseNonce(const Key: string): Boolean;
    function Count: Integer;
  end;

implementation

function TACSessionManager.RandomHex(const Bytes: Integer): string;
var
  B: TBytes;
  I: Integer;
begin
  Result := '';
  B := RandomBytes(Bytes);   { uCrypto: BCryptGenRandom, 网关侧可信随机源 }
  for I := 0 to Length(B) - 1 do
    Result := Result + IntToHex(B[I], 2);
  Result := LowerCase(Result);
end;

constructor TACSessionManager.Create;
begin
  inherited;
  InitializeCriticalSection(FLock);
  FSessions := TDictionary<string, TACSessionRec>.Create;
  FNonces := TDictionary<string, TDateTime>.Create;
  FRegLog := TList<TPair<string, Int64>>.Create;
  FLastSweep := Now;
end;

destructor TACSessionManager.Destroy;
begin
  EnterCriticalSection(FLock);
  try
    FSessions.Free;
    FNonces.Free;
    FRegLog.Free;
  finally
    LeaveCriticalSection(FLock);
  end;
  DeleteCriticalSection(FLock);
  inherited;
end;

procedure TACSessionManager.SweepLocked;
var
  Dead: TList<string>;
  DeadNonce: TList<string>;
  S: TPair<string, TACSessionRec>;
  N: TPair<string, TDateTime>;
  I: Integer;
begin
  if (Now - FLastSweep) * 86400 < 10 then Exit;  { 10 秒内不重复清扫 }
  FLastSweep := Now;
  Dead := TList<string>.Create;
  DeadNonce := TList<string>.Create;
  try
    for S in FSessions do
      if (Now - S.Value.LastSeen) * 86400 > SESSION_TTL_SEC then
        Dead.Add(S.Key);
    for I := 0 to Dead.Count - 1 do
      FSessions.Remove(Dead[I]);
    for N in FNonces do
      if (Now - N.Value) * 86400 > NONCE_TTL_SEC then
        DeadNonce.Add(N.Key);
    for I := 0 to DeadNonce.Count - 1 do
      FNonces.Remove(DeadNonce[I]);
  finally
    Dead.Free;
    DeadNonce.Free;
  end;
end;

function TACSessionManager.TryRegister(const DeployToken, IP: string;
  out SessionId, SessionKeyHex: string; out ErrMsg: string): Boolean;
var
  Rec: TACSessionRec;
  I, Hit: Integer;
  Tick: Int64;
begin
  Result := False;
  SessionId := '';
  SessionKeyHex := '';
  ErrMsg := '';
  Tick := GetTickCount64;
  EnterCriticalSection(FLock);
  try
    SweepLocked;

    { 注册限速: 清 60 秒外流水后统计本 IP 命中数 }
    for I := FRegLog.Count - 1 downto 0 do
      if (Tick - FRegLog[I].Value > REGISTER_RATE_WINDOW_MS) or
         (Tick < FRegLog[I].Value) then  { 回绕保护 }
        FRegLog.Delete(I);
    Hit := 0;
    for I := 0 to FRegLog.Count - 1 do
      if FRegLog[I].Key = IP then Inc(Hit);
    if Hit >= REGISTER_RATE_MAX then
    begin
      ErrMsg := 'register rate limited';
      Exit;
    end;
    FRegLog.Add(TPair<string, Int64>.Create(IP, Tick));
    if FRegLog.Count > 8192 then FRegLog.Clear;  { 极端洪泛时降级 }

    { 容量 fail-close }
    if FSessions.Count >= MAX_SESSIONS then
    begin
      ErrMsg := 'session table full';
      Exit;
    end;

    { 生成会话: id 16字节 + key 32字节, 全部 BCrypt 随机 }
    repeat
      SessionId := RandomHex(16);
    until not FSessions.ContainsKey(SessionId);
    Rec.SessionKey := RandomBytes(32);
    Rec.DeployToken := DeployToken;
    Rec.IP := IP;
    Rec.LastSeen := Now;
    FSessions.Add(SessionId, Rec);
    SessionKeyHex := '';
    for I := 0 to Length(Rec.SessionKey) - 1 do
      SessionKeyHex := SessionKeyHex + IntToHex(Rec.SessionKey[I], 2);
    SessionKeyHex := LowerCase(SessionKeyHex);
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TACSessionManager.Lookup(const SessionId: string;
  out SessionKey: TBytes): Boolean;
var
  Rec: TACSessionRec;
begin
  Result := False;
  SetLength(SessionKey, 0);
  if SessionId = '' then Exit;
  EnterCriticalSection(FLock);
  try
    SweepLocked;
    if not FSessions.TryGetValue(LowerCase(SessionId), Rec) then Exit;
    if (Now - Rec.LastSeen) * 86400 > SESSION_TTL_SEC then
    begin
      FSessions.Remove(LowerCase(SessionId));  { 已过期: 顺带清除 }
      Exit;
    end;
    Rec.LastSeen := Now;  { 滑动续期 }
    FSessions.AddOrSetValue(LowerCase(SessionId), Rec);
    SessionKey := Copy(Rec.SessionKey, 0, Length(Rec.SessionKey));
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TACSessionManager.RevokeAll: Integer;
begin
  EnterCriticalSection(FLock);
  try
    Result := FSessions.Count;
    FSessions.Clear;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TACSessionManager.TryUseNonce(const Key: string): Boolean;
begin
  Result := False;
  if Key = '' then Exit;
  EnterCriticalSection(FLock);
  try
    SweepLocked;
    if FNonces.ContainsKey(Key) then Exit;   { 重复 = 重放, 拒绝 }
    if FNonces.Count >= MAX_NONCES then
      FNonces.Clear;  { 极端洪泛降级: 清空后继续(窗口内重复风险换取可用性) }
    FNonces.Add(Key, Now);
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TACSessionManager.Count: Integer;
begin
  EnterCriticalSection(FLock);
  try
    Result := FSessions.Count;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

end.
