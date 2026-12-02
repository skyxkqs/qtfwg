unit uAuthCore;

{-------------------------------------------------------------------------------}
{  Authorization Core Unit                                                      }
{  Encryption / Machine Code / Gateway Verify / Local License File / Config Load}
{-------------------------------------------------------------------------------}

interface

uses
  Windows, SysUtils, Classes,
  System.Net.HttpClient, System.JSON, System.IniFiles,
  System.NetEncoding, System.Hash, System.DateUtils, System.StrUtils,
  System.Generics.Collections, System.IOUtils,
  PluginTypeDef, PluginInterface, PluginDelphiUtils,
  uUtils, uStrCrypt, uCrypto;

{ M2插件程序自身版本号。
  M2PLUGIN_VERSION      = 协议比较用的整数版本(PHP后台"在线更新管理"发布对应整数):
                          101 对应显示版本 1.0.1, 102 对应 1.0.2 ...
  M2PLUGIN_VERSION_TEXT = 界面显示用的文本版本号 }
const
  M2PLUGIN_VERSION      = 306;    { v3.0.5: M2 插件整数版本规则 305 = 3.0.5(与网关/客户端插件的 3005 体系不同) }
  M2PLUGIN_VERSION_TEXT = '3.0.6';

var
  g_IsAuthOK:      Boolean;
  g_MachineCode:   string;
  g_AuthFilePath:  string;
  g_GatewayURL:    string;
  { v1.5 双线路: 备用中转网关地址(常规HTTPS失败时自动切换),
    中转成功后10分钟内保持走中转, 避免每次请求都双跑 }
  g_GatewayRelayURL: string;
  { v2.0.5: 第三线路 国内中转兜底(http://127.0.0.1:81/, 封海外用户前两级全挂时走) }
  g_GatewayRelay2URL: string;
  { v2.0.5: 最近一次成功的中转URL(三线路粘滞记忆) }
  g_LastRelayURL: string;
  g_RelayUntil:      TDateTime;
  g_CDKExpireTime: string;
  g_VersionFileOK: Boolean;
  g_ActiveCDK:     string;   { 本地授权文件里的CDK, 启动在线复核用 }
  g_GatewayResponded: Boolean; { 网关明确应答(区分"拒绝"与"网络失败") }
  g_DebuggerDetected: string; { 反调试检测结果(空=未检测到, 非空=描述串) }
  { v1.4: 每客户HMAC密钥(激活时由网关下发, 64位hex字符串)。
    用于请求/响应的 HMAC-SHA256 校验, 防篡改防重放 }
  g_CustomerKey:   string;
  { v1.4.1 在线更新状态(供激活页面显示) }
  g_UpdateAvailable: Boolean;
  g_UpdateVersion:   Integer;
  g_UpdateNote:      string;
  g_UpdateForce:     Boolean;   { 强制更新标记(提醒文案用) }
  g_LastRemindTick:  DWORD;     { 上次重复提醒的tick(60秒提醒一次, 防消息被顶替) }
  { 封挂网关配置(反向校验用), 激活页面可改, 存qsqtfg.ini(加密) }
  g_AcGateway:     string;   { 封挂网关地址 host:port, 默认127.0.0.1:25701 }
  g_AcEnabled:     Boolean;  { 封挂校验开关: False=不启用封挂功能(仅混淆) }
  g_ServerName:    string;   { 本服区服名(须与客户端上报的登录器名称一致) }
  g_AcToken:       string;   { 网关鉴权Token(须与封挂网关的令牌保持一致) }
  g_AcLastCheck:   string;   { 上次联网复核成功的unix时间戳(时钟回拨防护) }
  g_TrustedPubKeys: string;  { v1.4.1 动态信任公钥集 'id:blob;id:blob'(pubkey_sync收集) }
  g_PubKeyVersion: Integer;  { 已信任的最大公钥版本(根=嵌入id1) }

// 配置
procedure LoadConfig;
{ 封挂网关配置: qsqtfg.ini [AntiCheat] 节(Gateway/Enabled/Token/LastCheck),
  文件整体加密存储('ACMC'头+XOR), 旧明文格式自动迁移 }
procedure LoadAcConfig;
procedure SaveAcConfig(const AGateway: string; AEnabled: Boolean;
  const AToken: string; const ALastCheck: string = '');
{ v2.0.39: 中心化重写 qsqtfg.ini —— 一次性把网关/封速/挂机三节写成干净结构, 根治节错乱/重复踩踏 }
procedure RewriteAllConfig(
  const AGateway: string; AAcEnabled: Boolean; const AToken: string; const ALastCheck: string;
  ASpeedEnabled: Boolean; ASpeedTol, ASpeedThr, ASpeedAct, ASpeedNotify: Integer;
  const ASpeedWhitelist: string; ASpeedWgc: Boolean;
  ACruiseEnabled: Boolean; const ACruiseItem: string; ACruiseCount, ACruiseKind: Integer;
  ACruiseMin: Int64; ACruiseLogic: Integer;
  const ACruiseBlocked, ACruiseRb: string);
{ 把"上次联网复核时间"刷成当前时间(时钟回拨防护锚点) }
procedure SaveLastCheckNow;
{ 从引擎 !Setup.txt 提取区服名(与<$SERVERNAME>同源), 失败返回空 }
function GetEngineServerName: string;

// 加解密
procedure XorBuffer(Data: PByte; Len: Integer);
function StrToEncryptBuf(const S: string): TBytes;
function DecryptBufToStr(const Buf: TBytes): string;
function CalcMD5Bytes(const buf: TBytes): string;
function CalcMD5String(const S: string): string;

// 传输加密(v1.5: XOR已淘汰, 统一走 uCrypto 的 R1混合信封, 见 GatewayPost)

// 版本文件 / 机器码
function GetVersionFilePath: string;
function GetVersionFileHash: string;
function GetFinalMachineCode: string;

// 网关
function GetNoticeFromGateway: string;
function GetAdvertsFromGateway(const Position: string): string;
procedure GetM2PanelFromGateway(out PopupText, HLText, P1Text, P2Text, P3Text: string);
{ v1.4: SigB64/IssuedAt/Ts/CK 返回激活签名的四要素(uAuthForm保存本地授权文件用)。
  SigB64='' 表示网关未签名(旧版PHP), 插件按兼容模式放行并告警 }
function VerifyCDKWithGateway(const MachineCode, CDK: string;
  out ExpireTime: string; out ErrMsg: string;
  out SigB64, IssuedAt, Ts, CK: string): Boolean; overload;
function VerifyCDKWithGateway(const MachineCode, CDK: string;
  out ExpireTime: string; out ErrMsg: string): Boolean; overload;

// 本地授权
function CheckLocalAuthFile: Boolean;

// v1.4.1 在线更新(供激活页面手动触发, 启动时在线复核线程也会静默执行)
procedure SyncPubKeysFromGateway;

type
  { v1.0.7 M2插件两步式更新: 将原"检查+下载一体"拆成两阶段。
    PluginUpdate_Check 仅返回元信息(HasUpdate/Version/MD5/URL/Size/ReleaseNote/Force);
    PluginUpdate_Apply 按元信息执行下载+校验+换入。
    这样UI可以先展示版本对比再让用户点"确认升级"(与网关一致), 后台自动更新线程
    仍直接走旧入口CheckM2PluginUpdate=Check+Apply连贯执行 }
  TPluginUpdateInfo = record
    HasUpdate: Boolean;
    Version: Integer;          { 后台最新版本的整数号(PHP client_updates.version) }
    VersionText: string;       { v2.2.1: 同版本的显示号, 如 221 → '2.2.1';
                                 弹窗展示用, 避免把 221 直接丢给用户看 }
    MD5: string;
    FileURL: string;
    FileSize: Integer;
    ReleaseNote: string;
    Force: Boolean;
    FailReason: string;   { HasUpdate=False时给出可展示的原因 }
  end;

function PluginUpdate_Check: TPluginUpdateInfo;
function PluginUpdate_Apply(const Info: TPluginUpdateInfo): Boolean;
procedure CheckM2PluginUpdate;

{ v2.2.1: 整数版本号 → 显示文本号(221 → '2.2.1')。
  两段规则(与 PHP 后台"在线更新管理"的约定一致):
    < 1000  : 三位 abc → a.b.c   (101=1.0.1, 221=2.2.1)
    >= 1000 : 四位 abcd → ab.c.d (1221=12.2.1)
  只用于弹窗/日志展示, 协议比较始终用整数 Version。 }
function M2VerIntToText(Ver: Integer): string;

{ v1.0.5 下载进度UI回调: 手动"检测升级"时由激活窗体注册(弹窗进度条),
  下载过程中实时刷新; 后台复核线程触发时不注册(只走M2控制台, 线程安全)。 }
var
  g_DlUIUpdate: procedure(const AText: string; APct: Integer) = nil;

// 启动在线复核(异步线程): 本地授权通过后静默联网验证CDK,
// PHP明确拒绝(暂停/禁用/过期)则锁定功能; 网络不可达时保持本地结论
procedure StartupOnlineCheck;
// v2.0: DLL卸载前终止并等待复核线程结束(UnInit须最先调用;
// 旧版FreeOnTerminate无引用不Join, 卸载窗口内线程跑已卸载代码必崩)
procedure StopOnlineCheck;

{ v2.1: 授权核心导出包装(供VMP按名保护)—— 直接导出内部授权函数,
  使 VMP 打开 qsqtfg.dll 时能列出并虚拟化这些授权判定函数。
  TOnlineCheckThread.Execute 为类方法不能直接导出, 用本函数包装启动复核。 }
procedure AuthOnlineReviewEntry; stdcall;
{ v2.1: VerifyCDKWithGateway 有重载, 导出需单签名包装(避免E2273) }
function AuthVerifyCDK(const MachineCode, CDK: string): Boolean; stdcall;

implementation

const
  AUTH_XOR_KEY: array[0..7] of Byte = ($12, $34, $56, $78, $9A, $BC, $DE, $F0);

{ 网关通信公共骨架(实现在"传输加密"节之后), 此处前置声明供上方各函数使用 }
function GatewayPost(const Action, JsonBody: string; out Decrypted: string): Boolean; forward;

{ ==================== v1.4.1 公钥链同步 / 在线自更新 ==================== }

var
  g_LastNotifiedVer: Integer = 0;  { 已在M2窗口提示过的版本号(同版本只提示一次, 防刷屏) }

{ v1.0.3 下载进度: TReceiveDataEvent是方法指针(需对象实例), 用轻量包装类。
  每5%向M2控制台报一次进度, 让"检测升级"有可见反馈(下载5.3MB在慢网下
  需十几秒, 无反馈会以为卡死)。M2Log内部有锁, 后台线程触发也安全。 }
type
  TDownloadProgress = class
  public
    LastPct: Integer;
    constructor Create;
    procedure OnData(const Sender: TObject; AContentLength, AReadCount: Int64;
      var AAbort: Boolean);
  end;

constructor TDownloadProgress.Create;
begin
  inherited Create;
  LastPct := -1;
end;

procedure TDownloadProgress.OnData(const Sender: TObject; AContentLength, AReadCount: Int64;
  var AAbort: Boolean);
var
  Pct: Integer;
begin
  if AContentLength <= 0 then Exit;
  Pct := Integer((AReadCount * 100) div AContentLength);
  if Pct > LastPct then
  begin
    LastPct := Pct;
    { UI弹窗进度条: 每次都刷(手动触发时才有); M2控制台每5%报一次防刷屏 }
    if Assigned(g_DlUIUpdate) then
      g_DlUIUpdate(Format('下载中... %d%% (%.1fM/%.1fM)',
        [Pct, AReadCount / 1048576, AContentLength / 1048576]), Pct);
    if (Pct mod 5 = 0) or (Pct = 100) then
      M2Log(Format('【更新】下载中... %d%% (%.1fM/%.1fM)',
        [Pct, AReadCount / 1048576, AContentLength / 1048576]), False);
  end;
end;

{ 向PHP同步信任公钥链: 每把新公钥由上一把私钥交叉签名
  (canonical: 'PK1'#10 id #10 blob), 客户端从嵌入的根钥(id=1)逐级验签,
  自动接受并持久化到qsqtfg.ini —— 轮换私钥无需分发公钥文件 }
procedure SyncPubKeysFromGateway;
var
  Resp: string;
  JSONObj: TJSONObject;
  KeysArr: TJSONArray;
  Entry: TJSONValue;
  Id, MaxId: Integer;
  Blob, Sig, Canonical, Pair: string;
  Accepted: Boolean;
begin
  { 没有任何信任根(公钥未配置的测试构建)时无法验链, 跳过 }
  if not CryptoPubKeyAvailable then
  begin
    WriteDebugLog('PubKey sync skipped: no trusted root pubkey');
    Exit;
  end;
  if not GatewayPost('pubkey_sync', '{"version":' + IntToStr(g_PubKeyVersion) +
       ',"ts":' + IntToStr(DateTimeToUnix(Now, False)) + '}', Resp) then Exit;

  JSONObj := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
  if JSONObj = nil then Exit;
  try
    if JSONObj.GetValue<Integer>('code', -1) <> 0 then Exit;
    KeysArr := JSONObj.GetValue<TJSONArray>('keys');
    if KeysArr = nil then Exit;
    MaxId := g_PubKeyVersion;
    Accepted := False;
    for Entry in KeysArr do
    begin
      Id := Entry.GetValue<Integer>('id', 0);
      Blob := Entry.GetValue<string>('blob', '');
      Sig := Entry.GetValue<string>('sig', '');
      if (Id <= g_PubKeyVersion) or (Blob = '') then Continue;
      Canonical := 'PK1' + #10 + IntToStr(Id) + #10 + Blob;
      if not RsaVerifySha256B64(Canonical, Sig) then
      begin
        WriteDebugLog('PubKey chain verify FAILED for id=' + IntToStr(Id) + ' (rejected)');
        Continue;
      end;
      RegisterPublicKey(Id, Blob);
      Pair := IntToStr(Id) + ':' + Blob;
      if g_TrustedPubKeys <> '' then
        g_TrustedPubKeys := g_TrustedPubKeys + ';' + Pair
      else
        g_TrustedPubKeys := Pair;
      if Id > MaxId then MaxId := Id;
      Accepted := True;
      WriteDebugLog('PubKey #' + IntToStr(Id) + ' accepted via chain verify');
    end;
    if Accepted then
    begin
      g_PubKeyVersion := MaxId;
      SaveAcConfig(g_AcGateway, g_AcEnabled, g_AcToken);
      WriteDebugLog('PubKey set updated, version=' + IntToStr(g_PubKeyVersion));
    end;
  finally
    JSONObj.Free;
  end;
end;

{ v2.2.1: 整数版本号 → 显示文本号(221 → '2.2.1')。见 interface 注释 }
function M2VerIntToText(Ver: Integer): string;
var
  V, A, B, C: Integer;
  S: string;
begin
  V := Ver;
  if V <= 0 then
  begin
    Result := IntToStr(V);
    Exit;
  end;
  if V >= 1000 then
  begin
    { abcd → ab.c.d }
    C := V mod 10;
    V := V div 10;
    B := V mod 10;
    A := V div 10;
    S := IntToStr(A);          { A 已是两位数, 直接作为第一段 }
    Result := S + '.' + IntToStr(B) + '.' + IntToStr(C);
  end
  else
  begin
    { abc → a.b.c }
    C := V mod 10;
    V := V div 10;
    B := V mod 10;
    A := V div 10;
    Result := IntToStr(A) + '.' + IntToStr(B) + '.' + IntToStr(C);
  end;
end;

{ M2插件自更新: 检查→验签→下载→MD5→换入(.old/.new改名法, DLL被M2加载时
  改名是允许的)。新DLL在下次M2重启时生效, 全程不断服 }
{ v1.0.7: 仅检查更新(不下载不替换)。返回HasUpdate=False时FailReason给出可展示原因 }
function PluginUpdate_Check: TPluginUpdateInfo;
var
  Resp: string;
  JSONObj: TJSONObject;
  ReqObj, AuthObj: TJSONObject;
  Sig, Canonical, MD5S, FileUrl, RelNote: string;
  AuthTs, Nonce: string;
  NewVer, FileSize, Code: Integer;
  ForceFlag: Boolean;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.HasUpdate := False;
  Result.FailReason := '检查失败或网络不可达';
  if g_ActiveCDK = '' then
  begin
    Result.FailReason := '未激活CDK, 无法检查更新';
    Exit;
  end;
  ReqObj := TJSONObject.Create;
  try
    ReqObj.AddPair('product', 'm2plugin');
    ReqObj.AddPair('version', TJSONNumber.Create(M2PLUGIN_VERSION));
    ReqObj.AddPair('cdk', g_ActiveCDK);
    ReqObj.AddPair('machine', g_MachineCode);
    ReqObj.AddPair('ts', TJSONNumber.Create(DateTimeToUnix(Now, False)));
    { v2.0.6 fix: CDK-bearing requests must carry an HMAC auth block,
      otherwise gateway rejects with code=1 (auth failed) }
    if g_CustomerKey <> '' then
    begin
      AuthTs := IntToStr(DateTimeToUnix(Now, False));
      Nonce := LowerCase(IntToHex(GetTickCount, 8) + IntToHex(Random(MaxInt), 8) +
        IntToHex(Random(MaxInt), 8) + IntToHex(Random(MaxInt), 8));
      AuthObj := TJSONObject.Create;
      AuthObj.AddPair('ts', TJSONNumber.Create(StrToInt64Def(AuthTs, 0)));
      AuthObj.AddPair('nonce', Nonce);
      AuthObj.AddPair('sig', HmacSha256Hex(g_CustomerKey,
        AuthTs + #10 + Nonce + #10 + g_ActiveCDK + #10 + g_MachineCode));
      ReqObj.AddPair('auth', AuthObj);
    end;
    if not GatewayPost('update_check', ReqObj.ToJSON, Resp) then Exit;
  finally
    ReqObj.Free;
  end;
  JSONObj := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
  if JSONObj = nil then Exit;
  try
    Code := JSONObj.GetValue<Integer>('code', -1);
    if Code = 2 then begin Result.FailReason := 'CDK鉴权失败'; Exit; end;
    if Code <> 0 then begin Result.FailReason := '网关返回错误 code='+IntToStr(Code); Exit; end;
    if not JSONObj.GetValue<Boolean>('has_update', False) then
    begin
      Result.FailReason := '当前已是最新版本';
      Exit;
    end;
    NewVer   := JSONObj.GetValue<Integer>('version', 0);
    FileUrl  := JSONObj.GetValue<string>('file_url', '');
    MD5S     := LowerCase(JSONObj.GetValue<string>('md5', ''));
    FileSize := JSONObj.GetValue<Integer>('file_size', 0);
    ForceFlag:= JSONObj.GetValue<Boolean>('force', False);
    RelNote  := JSONObj.GetValue<string>('release_note', '');
    Sig      := JSONObj.GetValue<string>('sig', '');
    if (FileUrl = '') or (Length(MD5S) <> 32) then
    begin Result.FailReason := '后台返回字段缺失(file_url/md5非法)'; Exit; end;
    { 关闭式: 公钥验签(同旧逻辑) }
    Canonical := 'UP1' + #10 + 'm2plugin' + #10 + IntToStr(NewVer) +
                 #10 + MD5S + #10 + IntToStr(FileSize);
    if not RsaVerifySha256B64(Canonical, Sig) then
    begin
      Result.FailReason := '更新包签名验证失败, 已拒绝';
      WriteDebugLog('M2 plugin update rejected: signature verify failed');
      Exit;
    end;
    { 检查通过 }
    Result.HasUpdate   := True;
    Result.Version     := NewVer;
    Result.VersionText := M2VerIntToText(NewVer);
    Result.MD5         := MD5S;
    Result.FileURL     := FileUrl;
    Result.FileSize    := FileSize;
    Result.Force       := ForceFlag;
    Result.ReleaseNote := RelNote;
    Result.FailReason  := '';
    { M2窗口提示(兼容旧逻辑, 提示一次)
      v2.2.1: 提示里的版本号改用显示号, 不再把整数 221 直接丢到控制台 }
    g_UpdateForce := ForceFlag;
    g_LastRemindTick := 0;
    if g_LastNotifiedVer <> NewVer then
    begin
      g_LastNotifiedVer := NewVer;
      if ForceFlag then
        M2Log('【更新】检测到强制更新 v' + Result.VersionText + ', 请点击"确认升级"开始下载', False)
      else
        M2Log('【更新】检测到M2插件新版本 v' + Result.VersionText + ', 请点击"确认升级"开始下载', False);
    end;
  finally
    JSONObj.Free;
  end;
end;

{ v1.0.7: 按PluginUpdate_Check结果执行 下载→校验→换入。复用旧核心路径不重写 }
function PluginUpdate_Apply(const Info: TPluginUpdateInfo): Boolean;
var
  HttpClient: THTTPClient;
  Prog: TDownloadProgress;
  fs: TFileStream;
  Response: IHTTPResponse;
  DllPath, NewPath, OldPath: string;
  Bytes: TBytes;
  ActualMD5, ExpectMD5Up: string;
begin
  Result := False;
  g_UpdateAvailable := False;
  g_UpdateNote := '更新下载未启动';
  if not Info.HasUpdate then Exit;
  DllPath := GetModuleName(HInstance);
  NewPath := DllPath + '.new';
  OldPath := DllPath + '.old';
  DeleteFile(OldPath);
  DeleteFile(NewPath);
  Prog := TDownloadProgress.Create;
  fs := TFileStream.Create(NewPath, fmCreate);
  HttpClient := THTTPClient.Create;
  try
    HttpClient.HandleRedirects := True;
    HttpClient.ConnectionTimeout := 15000;
    HttpClient.ResponseTimeout := 300000;
    HttpClient.UserAgent := 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)';
    try
      HttpClient.OnReceiveData := Prog.OnData;
      Response := HttpClient.Get(Info.FileURL, fs);
      if (Response = nil) or (Response.StatusCode <> 200) then
      begin
        WriteDebugLog('M2 apply download failed: HTTP ' +
          IntToStr(Ord(Response <> nil) * Response.StatusCode));
        g_UpdateNote := '更新包下载失败(HTTP ' + IntToStr(Ord(Response <> nil) * Response.StatusCode) + ')';
        Exit;
      end;
    except
      on E: Exception do
      begin
        WriteDebugLog('M2 apply download exception: ' + E.Message);
        g_UpdateNote := '更新包下载异常(' + E.Message + ')';
        Exit;
      end;
    end;
  finally
    HttpClient.Free;
    fs.Free;
  end;
  Prog.Free;
  Bytes := TFile.ReadAllBytes(NewPath);
  { 前置大小校验 }
  if (Info.FileSize > 0) and (Length(Bytes) <> Info.FileSize) then
  begin
    WriteDebugLog(Format('M2 apply size mismatch: actual=%d expect=%d',
      [Length(Bytes), Info.FileSize]));
    g_UpdateNote := Format('大小不符(实际%d 期望%d, 疑似下载到错误页)',
      [Length(Bytes), Info.FileSize]);
    DeleteFile(NewPath);
    Exit;
  end;
  ActualMD5 := CalcMD5Bytes(Bytes);
  ExpectMD5Up := UpperCase(Info.MD5);
  if ActualMD5 <> ExpectMD5Up then
  begin
    WriteDebugLog(Format('M2 apply MD5 mismatch: actual=%s expect=%s size=%d',
      [ActualMD5, ExpectMD5Up, Length(Bytes)]));
    g_UpdateNote := Format('MD5校验失败(实际%s 期望%s 大小%d)',
      [ActualMD5, ExpectMD5Up, Length(Bytes)]);
    DeleteFile(NewPath);
    Exit;
  end;
  { 换入 }
  DeleteFile(OldPath);
  if (not RenameFile(DllPath, OldPath)) or (not RenameFile(NewPath, DllPath)) then
  begin
    WriteDebugLog('M2 apply swap failed');
    g_UpdateNote := '替换失败(文件被占用?)';
    Exit;
  end;
  g_UpdateAvailable := True;
  g_UpdateVersion := Info.Version;
  { v2.2.1: 显示号优先(Info.VersionText 为空时兜底整数, 兼容旧调用点) }
  if Info.VersionText <> '' then
    g_UpdateNote := 'M2插件已更新到 v' + Info.VersionText + ', 重启M2服务后生效'
  else
    g_UpdateNote := 'M2插件已更新到 v' + IntToStr(Info.Version) + ', 重启M2服务后生效';
  WriteDebugLog('M2 plugin updated to v' + IntToStr(Info.Version));
  M2Log('M2插件已在线更新, 重启M2服务后生效', False);
  Result := True;
end;

{ 旧入口(兼容后台线程自动更新): Check+Apply连贯执行 }
procedure CheckM2PluginUpdate;
var
  Info: TPluginUpdateInfo;
begin
  Info := PluginUpdate_Check;
  if Info.HasUpdate then
    PluginUpdate_Apply(Info)
  else
    g_UpdateNote := Info.FailReason;
end;

// ==================== 配置加载 ====================

procedure LoadConfig;
var
  DefURL, DefRelay: AnsiString;
begin
  { 网关地址直接写死到插件中，取消qsqtfg.ini配置文件。
    v1.5 双线路: 常规走HTTPS直连, 网络失败自动切:81中转(HTTP)。
    中转线路域名曾做过一次调整(主域名 -> 专用子域名), 详见部署文档
    (老系统/特定链路对www域名的请求异常, m2cj为M2专用子域名) }
  DefURL   := DecStr([$7A, $40, $22, $08, $A0, $93, $F1, $C1, $20, $03, $78, $48,
                      $B4, $8C, $F0, $C1, $3D]);
  DefRelay := DecStr([$7A, $40, $22, $08, $A0, $93, $F1, $C1, $20, $03, $78, $48,
                      $B4, $8C, $F0, $C1, $28, $0C, $67, $57]);
  g_GatewayURL     := string(DefURL);
  g_GatewayRelayURL := string(DefRelay);
  { v2.0.5: 国内中转兜底线路(百度云RelayGateway), 封海外用户主/中转1全挂时走 }
  g_GatewayRelay2URL := string(DecStr([$7A, $40, $22, $08, $A0, $93, $F1, $C1, $20, $03, $78, $48,
                      $B4, $8C, $F0, $C1, $28, $0C, $67, $57]));
  g_LastRelayURL   := '';
  g_RelayUntil     := 0;
  WriteDebugLog('Gateway config loaded');  { Do not output URL, prevent gateway leak via logs }
end;

{ ==================== 封挂网关配置 ==================== }
{ qsqtfg.ini [AntiCheat] 节:
    Gateway=host:port   封挂网关地址, 默认127.0.0.1:25701(本机部署)
  区服名不进ini, 由插件从引擎 !Setup.txt 自动提取(见 GetEngineServerName),
  保证与 <$SERVERNAME> 引擎变量同源, 避免手填错导致反向校验误踢 }
function AcIniPath: string;
begin
  Result := ExtractFilePath(GetModuleName(HInstance)) + 'qsqtfg.ini';
end;

{ GBK字节串转UnicodeString(!Setup.txt里的中文区服名是GBK编码) }
function GbkToUnicode(const S: AnsiString): string;
var
  b: TBytes;
  Enc: TEncoding;
begin
  if S = '' then Exit('');
  SetLength(b, Length(S));
  Move(S[1], b[0], Length(S));
  Enc := TEncoding.GetEncoding(936);
  try
    Result := Enc.GetString(b);
  finally
    Enc.Free;
  end;
end;

{ 读引擎ini字符串并按GBK解码(中文区服名), 失败返回空。
  底层用SDK的IniFile_ReadString封装 }
function ReadEngineIniString(const Ini: _TIniFile;
  const Section, Ident: AnsiString): string;
begin
  if Ini = nil then Exit('');
  Result := GbkToUnicode(IniFile_ReadString(Ini, Section, Ident, ''));
end;

{ 从引擎 !Setup.txt 提取区服名(与<$SERVERNAME>同源)。
  GEE系引擎区服名一般存于 [Setup]/[Server] 节的 ServerName/GameName 键,
  此处按常见组合逐一尝试, 第一个命中即用; 提取结果写入auth_debug.log,
  若全未命中(返回空), 反向校验线程自动禁用, 可据日志补充键名 }
function GetEngineServerName: string;
const
  SECTS: array[0..2] of AnsiString = ('Setup', 'Server', 'GameName');
  KEYS:  array[0..2] of AnsiString = ('ServerName', 'GameName', 'Server');
var
  Ini: _TIniFile;
  s: string;
  i, j: Integer;
begin
  Result := '';
  if not Assigned(g_AppFunc.M2Engine.GetGlobalIniFile) then Exit;
  try
    Ini := g_AppFunc.M2Engine.GetGlobalIniFile(0);  { 0 = !Setup.txt }
  except
    Exit;
  end;
  if Ini = nil then Exit;
  for i := 0 to High(SECTS) do
  begin
    for j := 0 to High(KEYS) do
    begin
      s := ReadEngineIniString(Ini, SECTS[i], KEYS[j]);
      if Trim(s) <> '' then
      begin
        Result := Trim(s);
        WriteDebugLog(Format('Server name extracted: !Setup.txt [%s] %s = %s',
          [SECTS[i], KEYS[j], Result]));
        Exit;
      end;
    end;
  end;
  WriteDebugLog('Server name extract failed: !Setup.txt missing ServerName/GameName keys; reverse verify disabled');
end;

procedure LoadAcConfig;
var
  fs: TFileStream;
  data, body: TBytes;
  IsEncrypted, IsLegacyPlain: Boolean;
  text: string;
  sl: TStringList;
  i: Integer;
  line, key, value: string;
  eqPos: Integer;
  Sec: string;
begin
  g_AcGateway  := '127.0.0.1:25701';
  g_AcEnabled  := True;
  g_AcToken    := '';
  g_AcLastCheck := '';
  g_TrustedPubKeys := '';
  g_PubKeyVersion := 1;
  IsLegacyPlain := False;

  if FileExists(AcIniPath) then
  begin
    try
      fs := TFileStream.Create(AcIniPath, fmOpenRead or fmShareDenyWrite);
      try
        SetLength(data, fs.Size);
        if fs.Size > 0 then
          fs.ReadBuffer(data[0], fs.Size);
      finally
        fs.Free;
      end;

      { 判别格式: 前4字节'ACMC' = 新加密格式; 否则视为旧明文ini(自动迁移) }
      IsEncrypted := (Length(data) >= 4) and
        (data[0] = $41) and (data[1] = $43) and (data[2] = $4D) and (data[3] = $43);
      if IsEncrypted then
      begin
        SetLength(body, Length(data) - 4);
        if Length(body) > 0 then
          Move(data[4], body[0], Length(body));
        text := DecryptBufToStr(body);
      end
      else
      begin
        text := TEncoding.UTF8.GetString(data);
        IsLegacyPlain := True;
      end;

      sl := TStringList.Create;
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
          if (line[1] = ';') or (line[1] = '#') then Continue;
          eqPos := Pos('=', line);
          if (eqPos > 0) and SameText(Sec, 'AntiCheat') then
          begin
            key   := Trim(Copy(line, 1, eqPos - 1));
            value := Copy(line, eqPos + 1, MaxInt);
            if SameText(key, 'Gateway') then
            begin
              g_AcGateway := Trim(value);
              { 端口以 qsqtfg.ini 配置为准, 不再强制改写(擎天网关固定 25701) }
            end
            else if SameText(key, 'Enabled') then
              g_AcEnabled := (Trim(value) = '1') or SameText(Trim(value), 'True')
            else if SameText(key, 'Token') then
            begin
              if Trim(value) <> '' then g_AcToken := Trim(value);  { v2.0.38: 容忍历史空Token堆叠, 取最后非空值 }
            end
            else if SameText(key, 'LastCheck') then
              g_AcLastCheck := Trim(value)
            else if SameText(key, 'PubKeys') then
              g_TrustedPubKeys := Trim(value)
            else if SameText(key, 'PubKeyVersion') then
              g_PubKeyVersion := StrToIntDef(Trim(value), 1);
          end;
        end;
      finally
        sl.Free;
      end;
    except
      { 读取/解密失败: 保持默认值 }
    end;

    { 旧明文ini → 读取成功后立即改写为加密格式, 防止配置继续明文暴露 }
    if IsLegacyPlain then
    try
      SaveAcConfig(g_AcGateway, g_AcEnabled, g_AcToken);
      WriteDebugLog('qsqtfg.ini auto-migrated to encrypted format');
    except
    end;
  end;

  g_ServerName := GetEngineServerName;
  WriteDebugLog('Anti-cheat config loaded: gateway=' + g_AcGateway +
    IfThen(g_AcEnabled, ' [ENABLED]', ' [DISABLED]') +
    ' server=' + IfThen(g_ServerName <> '', g_ServerName, '(extract failed)') +
    ' token=' + IfThen(g_AcToken <> '', 'configured', '(unconfigured)'));
end;

{ ============================================================================ 
  RewriteAllConfig - 中心化重写 qsqtfg.ini (v2.0.39)
  一次性把网关/封速/挂机三节写成干净、顺序固定的单一结构并加密落盘。
  所有模块的保存都收敛到这里, 根治三处独立改同一文件造成的节错乱/重复踩踏。
  ============================================================================ }
procedure RewriteAllConfig(
  const AGateway: string; AAcEnabled: Boolean; const AToken: string; const ALastCheck: string;
  ASpeedEnabled: Boolean; ASpeedTol, ASpeedThr, ASpeedAct, ASpeedNotify: Integer;
  const ASpeedWhitelist: string; ASpeedWgc: Boolean;
  ACruiseEnabled: Boolean; const ACruiseItem: string; ACruiseCount, ACruiseKind: Integer;
  ACruiseMin: Int64; ACruiseLogic: Integer;
  const ACruiseBlocked, ACruiseRb: string);
var
  sl: TStringList;
  encBuf: TBytes;
  magic: array[0..3] of Byte;
  fs: TFileStream;
  k: TStringList;
begin
  sl := TStringList.Create;
  try
    sl.Add('[AntiCheat]');
    sl.Add('Gateway=' + AGateway);
    sl.Add('Enabled=' + IntToStr(Ord(AAcEnabled)));
    sl.Add('Token=' + Trim(AToken));
    if ALastCheck <> '' then sl.Add('LastCheck=' + ALastCheck)
    else if g_AcLastCheck <> '' then sl.Add('LastCheck=' + g_AcLastCheck);
    if g_PubKeyVersion > 1 then sl.Add('PubKeyVersion=' + IntToStr(g_PubKeyVersion));
    if g_TrustedPubKeys <> '' then sl.Add('PubKeys=' + g_TrustedPubKeys);
    sl.Add('');
    sl.Add('[Speed]');
    sl.Add('SpeedEnabled=' + IntToStr(Ord(ASpeedEnabled)));
    sl.Add('SpeedTolerance=' + IntToStr(ASpeedTol));
    sl.Add('SpeedThreshold=' + IntToStr(ASpeedThr));
    sl.Add('SpeedAction=' + IntToStr(ASpeedAct));
    sl.Add('SpeedNotifyMode=' + IntToStr(ASpeedNotify));
    sl.Add('SpeedBatchMove=6');
    sl.Add('SpeedBatchAttack=10');
    sl.Add('SpeedBatchSpell=8');
    sl.Add('SpeedReqFastRatio=40');  { v2.0.39: 固定默认40(Load兜底), 避免uAuthCore反向依赖uAntiCheatSpeed }
    sl.Add('SpeedWhitelist=' + ASpeedWhitelist);
    sl.Add('SpeedWgcKnife=' + IntToStr(Ord(ASpeedWgc)));
    sl.Add('');
    sl.Add('[Cruise]');
    sl.Add('Enabled=' + IntToStr(Ord(ACruiseEnabled)));
    sl.Add('ItemName=' + ACruiseItem);
    sl.Add('ItemCount=' + IntToStr(ACruiseCount));
    sl.Add('CurrencyKind=' + IntToStr(ACruiseKind));
    sl.Add('CurrencyMin=' + IntToStr(ACruiseMin));
    sl.Add('Logic=' + IntToStr(ACruiseLogic));
    sl.Add('BlockedMaps=' + ACruiseBlocked);
    sl.Add('RecordBlacklist=' + ACruiseRb);
    encBuf := StrToEncryptBuf(sl.Text);
    magic[0] := 65; magic[1] := 67; magic[2] := 77; magic[3] := 67;  { 'A','C','M','C' }
    fs := TFileStream.Create(AcIniPath, fmCreate);
    try
      fs.WriteBuffer(magic, 4);
      if Length(encBuf) > 0 then fs.WriteBuffer(encBuf[0], Length(encBuf));
    finally
      fs.Free;
    end;
  finally
    sl.Free;
  end;
  k := nil;
  WriteDebugLog('Config rewritten (centralized): gateway=' + AGateway +
    ' token=' + IfThen(Trim(AToken)<>'', 'configured', '(unconfigured)') +
    ' wgc=' + IntToStr(Ord(ASpeedWgc)));
end;

procedure SaveAcConfig(const AGateway: string; AEnabled: Boolean;
  const AToken: string; const ALastCheck: string);
var
  sl: TStringList;
  encBuf: TBytes;
  magic: array[0..3] of Byte;
  fs: TFileStream;
  data, body: TBytes;
  I, eq: Integer;
  AntiCheatIdx: Integer;
  line, key, Sec: string;
  IsEnc: Boolean;
begin
  { 整个ini文本加密后落盘: 'ACMC'头 + XOR(UTF8), 明文编辑器打开为乱码,
    防止有人手改 Enabled/Token 绕过或伪造反向校验配置。
    v1.4: LastCheck 记录上次联网复核成功时间(时钟回拨防护锚点)。
    区服名不进ini, 始终以引擎提取为准(g_ServerName)
    v1.4.7: 合并式重写 —— 旧版从零重建整个ini, 把封速模块(SaveSpeedConfig)
    写入的 Speed* 键全部抹掉, 且本过程在每次本地授权校验成功时都会被
    SaveLastCheckNow 调用, 表现为"界面保存的封速设置重启后丢失"。
    现改为: 先读回现有ini, 仅替换本过程拥有的键(Gateway/Enabled/Token/
    LastCheck/PubKeyVersion/PubKeys), 其余键(Speed*及未知键)原样保留。 }
  sl := TStringList.Create;
  try
    if FileExists(AcIniPath) then
    begin
      try
        fs := TFileStream.Create(AcIniPath, fmOpenRead or fmShareDenyWrite);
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
          sl.Text := DecryptBufToStr(body);
        end
        else
          sl.Text := TEncoding.UTF8.GetString(data);
      except
        sl.Clear;  { 读/解密失败: 按空配置重建, 不中断保存 }
      end;
    end;
    { 删除 [AntiCheat] 节内本过程拥有的键(其余键/其他节原样保留) }
    Sec := '';
    for I := sl.Count - 1 downto 0 do
    begin
      line := Trim(sl[I]);
      if line = '' then Continue;
      if (line[1] = '[') and (line[Length(line)] = ']') then
      begin Sec := Copy(line, 2, Length(line) - 2); Continue; end;
      if SameText(Sec, 'AntiCheat') then
      begin
        eq := Pos('=', line);
        if eq > 0 then
        begin
          key := Trim(Copy(line, 1, eq - 1));
          if SameText(key, 'Gateway') or SameText(key, 'Enabled') or
             SameText(key, 'Token') or SameText(key, 'LastCheck') or
             SameText(key, 'PubKeyVersion') or SameText(key, 'PubKeys') then
            sl.Delete(I);
        end
        else
          sl.Delete(I);  { 节内游离行(旧版注释残留)一并清掉 }
      end;
    end;
    { 确保 [AntiCheat] 节存在, 记录节头索引; 键统一插到节头之后(v2.0.37修正: 原sl.Add追加到文件末尾, 路易读不到) }
    AntiCheatIdx := -1;
    Sec := '';
    for I := 0 to sl.Count - 1 do
    begin
      line := Trim(sl[I]);
      if (line <> '') and (line[1] = '[') and (line[Length(line)] = ']') then
      begin
        Sec := Copy(line, 2, Length(line) - 2);
        if SameText(Sec, 'AntiCheat') then
        begin
          AntiCheatIdx := I;
          Break;
        end;
      end;
    end;
    if AntiCheatIdx < 0 then
    begin
      sl.Add('[AntiCheat]');
      AntiCheatIdx := sl.Count - 1;
    end;
    { 在 [AntiCheat] 节头之后插入本过程拥有的键 }
    Inc(AntiCheatIdx);
    sl.Insert(AntiCheatIdx, 'Gateway=' + AGateway); Inc(AntiCheatIdx);
    sl.Insert(AntiCheatIdx, 'Enabled=' + IntToStr(Ord(AEnabled))); Inc(AntiCheatIdx);
    sl.Insert(AntiCheatIdx, 'Token=' + AToken); Inc(AntiCheatIdx);
    if ALastCheck <> '' then begin sl.Insert(AntiCheatIdx, 'LastCheck=' + ALastCheck); Inc(AntiCheatIdx); end
    else if g_AcLastCheck <> '' then begin sl.Insert(AntiCheatIdx, 'LastCheck=' + g_AcLastCheck); Inc(AntiCheatIdx); end;
    { v1.4.1 动态信任公钥链(pubkey_sync链式验签后收集) }
    if g_PubKeyVersion > 1 then begin sl.Insert(AntiCheatIdx, 'PubKeyVersion=' + IntToStr(g_PubKeyVersion)); Inc(AntiCheatIdx); end;
    if g_TrustedPubKeys <> '' then begin sl.Insert(AntiCheatIdx, 'PubKeys=' + g_TrustedPubKeys); Inc(AntiCheatIdx); end;
    encBuf := StrToEncryptBuf(sl.Text);
    magic[0] := $41;  { 'A' }
    magic[1] := $43;  { 'C' }
    magic[2] := $4D;  { 'M' }
    magic[3] := $43;  { 'C' }
    fs := TFileStream.Create(AcIniPath, fmCreate);
    try
      fs.WriteBuffer(magic, 4);
      if Length(encBuf) > 0 then
        fs.WriteBuffer(encBuf[0], Length(encBuf));
    finally
      fs.Free;
    end;
  finally
    sl.Free;
  end;
  g_AcGateway := AGateway;
  g_AcEnabled := AEnabled;
  g_AcToken   := Trim(AToken);
  if ALastCheck <> '' then
    g_AcLastCheck := ALastCheck;
  WriteDebugLog('Anti-cheat config saved: gateway=' + AGateway +
    IfThen(AEnabled, ' [ENABLED]', ' [DISABLED]') +
    ' token=' + IfThen(g_AcToken <> '', 'configured', '(unconfigured)'));
end;

{ ============================================================================ 
  RewriteAllConfig - 中心化重写 qsqtfg.ini (v2.0.39)
  一次性把网关/封速/挂机三节写成干净、顺序固定的单一结构并加密落盘。
  所有模块的保存都收敛到这里, 根治三处独立改同一文件造成的节错乱/重复踩踏。
  ============================================================================ }

{ 联网复核/本地验证成功后刷新 LastCheck 锚点。
  时钟回拨防护: CheckLocalAuthFile 发现 LastCheck 比"现在"晚1小时以上即拒绝 }
procedure SaveLastCheckNow;
begin
  try
    SaveAcConfig(g_AcGateway, g_AcEnabled, g_AcToken,
      IntToStr(DateTimeToUnix(Now, False)));
  except
  end;
end;

// ==================== 基础加解密 ====================

procedure XorBuffer(Data: PByte; Len: Integer);
var
  i: Integer;
begin
  for i := 0 to Len - 1 do
    Data[i] := Data[i] xor AUTH_XOR_KEY[i mod Length(AUTH_XOR_KEY)];
end;

function StrToEncryptBuf(const S: string): TBytes;
var
  tmpBytes: TBytes;
begin
  tmpBytes := TEncoding.UTF8.GetBytes(S);
  SetLength(Result, Length(tmpBytes));
  if Length(tmpBytes) > 0 then
    Move(tmpBytes[0], Result[0], Length(tmpBytes));
  XorBuffer(@Result[0], Length(Result));
end;

function DecryptBufToStr(const Buf: TBytes): string;
var
  tmp: TBytes;
begin
  Result := '';
  if Length(Buf) = 0 then Exit;
  tmp := Copy(Buf, 0, Length(Buf));
  XorBuffer(@tmp[0], Length(tmp));
  Result := TEncoding.UTF8.GetString(tmp);
end;

function CalcMD5Bytes(const buf: TBytes): string;
var
  hash: THashMD5;
begin
  hash := THashMD5.Create;
  hash.Update(buf);
  Result := UpperCase(hash.HashAsString);
end;

function CalcMD5String(const S: string): string;
var
  hash: THashMD5;
begin
  hash := THashMD5.Create;
  hash.Update(TEncoding.UTF8.GetBytes(S));
  Result := UpperCase(hash.HashAsString);
end;

// ==================== 传输加密 ====================
// (v1.5: XOR/TRANSFER_KEY 已淘汰, 统一走 uCrypto R1混合信封, 见下方 GatewayPost)

{ ==================== 网关通信公共骨架 ==================== }

{ v1.5 统一网关POST: R1混合信封 → HTTP(双线路) → 拆分响应(信封+可选HMAC行) →
  持有客户密钥时强制校验HMAC → 用本次请求的会话密钥解密。
  R1信封 = 'R1:' + Base64(IV+AES256CBC(K,JSON)) + #10 + Base64(RSA-OAEP(K)):
  每次请求随机生成32字节会话密钥K, 报文用K做AES-256-CBC加密,
  K本身用网关RSA公钥OAEP加密 —— 两端无任何共享传输密钥,
  彻底淘汰XOR/TRANSFER_KEY(密钥泄露=全量报文裸奔的时代结束)。
  @param  JsonBody   明文JSON(调用方自带ts字段)
  @param  Decrypted  解密后的明文JSON
  @return True=拿到PHP明文应答 }

{ v2.0.5: 日志脱敏 - 验证响应里的cdk/ck是付费凭证与HMAC鉴权密钥, 明文进auth_debug.log
  会被随手粘贴排查问题而泄漏; 掩码保留前4后4与字段名, 足够定位问题。 }
function MaskSensitive(const S: string): string;
var
  I, P, K: Integer;
  Key, Val: string;
  Fields: TArray<string>;
begin
  Result := S;
  Fields := TArray<string>.Create('cdk', 'ck', 'machine', 'sig');
  for I := 0 to High(Fields) do
  begin
    Key := #34 + Fields[I] + #34 + ':' + #34;
    P := Pos(Key, Result);
    if P > 0 then
    begin
      Val := Copy(Result, P + Length(Key), MaxInt);
      K := Pos(#34, Val);
      if K > 8 then
        Result := Copy(Result, 1, P + Length(Key) + 3) + '****' +
          Copy(Val, K - 4, 4) + Copy(Val, K, MaxInt)
      else if K > 0 then
        Result := Copy(Result, 1, P + Length(Key) - 1) + '****' + Copy(Val, K, MaxInt);
    end;
  end;
end;

function GatewayPost(const Action, JsonBody: string; out Decrypted: string): Boolean;
var
  HttpClient: THTTPClient;
  Response: IHTTPResponse;
  URL, Enc, Raw, Envelope, Hmac, Expect: string;
  P: Integer;
  PostData: TStringList;
  K, AesPart, RsaPart, RespBytes: TBytes;
  URLs: array[0..2] of string;
  Idx: Integer;

  { 对单个URL发起POST, 返回True=HTTP200且拿到响应体。
    网络异常/非200返回False(调用方切换线路) }
  function PostTo(const BaseURL: string): Boolean;
  begin
    Result := False;
    HttpClient := THTTPClient.Create;
    try
      HttpClient.ConnectionTimeout := 5000;
      HttpClient.ResponseTimeout := 8000;
      URL := BaseURL + 'api.php?action=' + Action;
      PostData := TStringList.Create;
      try
        PostData.Add('data=' + Enc);
        try
          Response := HttpClient.Post(URL, PostData);
        except
          on E: Exception do
          begin
            WriteDebugLog('Gateway ' + Action + ' HTTP exception (' + BaseURL + '): ' + E.Message);
            Exit;
          end;
        end;
        if (Response = nil) or (Response.StatusCode <> 200) then
        begin
          WriteDebugLog('Gateway ' + Action + ' HTTP ' +
            IntToStr(Ord(Response <> nil) * Response.StatusCode) + ' (' + BaseURL + ')');
          Exit;
        end;
        Raw := Trim(Response.ContentAsString);
        Result := Raw <> '';
      finally
        PostData.Free;
      end;
    finally
      HttpClient.Free;
    end;
  end;

begin
  Result := False;
  Decrypted := '';

  { 构造R1混合信封 }
  K := RandomBytes(32);
  if Length(K) <> 32 then
  begin
    WriteDebugLog('Gateway ' + Action + ': session key generation failed');
    Exit;
  end;
  AesPart := Aes256CbcEncrypt(K, TEncoding.UTF8.GetBytes(JsonBody));
  if Length(AesPart) = 0 then Exit;
  RsaPart := RsaEncryptOaep(K);
  if Length(RsaPart) = 0 then
  begin
    WriteDebugLog('Gateway ' + Action + ': RSA-OAEP encrypt failed (no trusted pubkey?)');
    Exit;
  end;
  Enc := 'R1:' + TNetEncoding.Base64.EncodeBytesToString(AesPart);
  Enc := StringReplace(Enc, #13, '', [rfReplaceAll]);
  Enc := StringReplace(Enc, #10, '', [rfReplaceAll]);
  Enc := Enc + #10 + TNetEncoding.Base64.EncodeBytesToString(RsaPart);

  { v2.0.5 三线路: 主(HTTPS直连) -> 中转1(m2cj:81) -> 中转2(106国内IP兜底);
    任一中转成功后10分钟内粘住该中转(不反复双跑超时) }
  if (g_RelayUntil > Now) and (g_LastRelayURL <> '') then
  begin
    URLs[0] := g_LastRelayURL;
    if SameText(g_LastRelayURL, g_GatewayRelayURL) then
    begin
      URLs[1] := g_GatewayURL;
      URLs[2] := g_GatewayRelay2URL;
    end
    else
    begin
      URLs[1] := g_GatewayURL;
      URLs[2] := g_GatewayRelayURL;
    end;
  end
  else
  begin
    URLs[0] := g_GatewayURL;
    URLs[1] := g_GatewayRelayURL;
    URLs[2] := g_GatewayRelay2URL;
  end;

  for Idx := 0 to 2 do
  begin
    if Trim(URLs[Idx]) = '' then Continue;
    if not PostTo(URLs[Idx]) then Continue;
    { 该线路成功: 若是中转则记录并续期粘住 }
    if not SameText(Trim(URLs[Idx]), Trim(g_GatewayURL)) then
    begin
      g_LastRelayURL := Trim(URLs[Idx]);
      g_RelayUntil := Now + 10 / 1440;
    end;
    try
      { v1.5 响应: 'R1:'+Base64(IV+AES密文) [\n hmac(64hex)]
        解密用本次请求的会话密钥K; hmac行在持有客户密钥时强制校验 }
      P := Pos(#10, Raw);
      Envelope := Raw;
      Hmac := '';
      if P > 0 then
      begin
        Envelope := Copy(Raw, 1, P - 1);
        Hmac := Trim(Copy(Raw, P + 1, MaxInt));
      end;
      if (Hmac <> '') and (g_CustomerKey <> '') then
      begin
        Expect := HmacSha256Hex(g_CustomerKey, Envelope);
        if Expect <> LowerCase(Hmac) then
        begin
          WriteDebugLog('Gateway ' + Action + ' response HMAC mismatch (rejected)');
          Exit;
        end;
      end;
      if Pos('R1:', Envelope) <> 1 then
      begin
        WriteDebugLog('Gateway ' + Action + ' unsupported envelope (XOR removed)');
        Exit;
      end;
      RespBytes := TNetEncoding.Base64.DecodeStringToBytes(Copy(Envelope, 4, MaxInt));
      Decrypted := TEncoding.UTF8.GetString(Aes256CbcDecrypt(K, RespBytes));
      Result := Trim(Decrypted) <> '';

      Exit;
    except
      on E: Exception do
      begin
        WriteDebugLog('Gateway ' + Action + ' response decrypt exception: ' + E.Message);
        Exit;
      end;
    end;
  end;
end;

{ 用 TJSONObject 构造 M2 节点上报 JSON(机器码/节点类型/时间戳)。
  AddPair 自动转义特殊字符, 替代原 Format 字符串拼接,
  避免 machine_code 含 " 或 \ 等字符时破坏 JSON 结构 }
function BuildM2NodeJSON: string;
var
  JO: TJSONObject;
begin
  JO := TJSONObject.Create;
  try
    JO.AddPair('machine_code', g_MachineCode);
    JO.AddPair('node_type', 'm2_plugin');
    JO.AddPair('ts', TJSONNumber.Create(DateTimeToUnix(Now, False)));
    Result := JO.ToJSON;
  finally
    JO.Free;
  end;
end;

// ==================== 版本文件 / 机器码 ====================

function GetVersionFilePath: string;
var
  // 三个片段各自独立 16 字节 XOR 密钥 (不与全局 STR_KEY 共享)
  VDirKey:  array[0..15] of Byte;
  VNameKey: array[0..15] of Byte;
  VExtKey:  array[0..15] of Byte;
  // 加密后的三个片段 (分别对应 VDir='map' / VName='JH0000' / VExt='.map')
  VDirEnc:  array[0..2] of Byte;
  VNameEnc: array[0..5] of Byte;
  VExtEnc:  array[0..3] of Byte;
  VDirA:  array[0..2] of AnsiChar;
  VNameA: array[0..5] of AnsiChar;
  VExtA:  array[0..3] of AnsiChar;
  VDir, VName, VExt: AnsiString;
  k: Integer;
begin
  VDirKey[0]:=$FB; VDirKey[1]:=$1C; VDirKey[2]:=$6D; VDirKey[3]:=$F6;
  VDirKey[4]:=$A6; VDirKey[5]:=$44; VDirKey[6]:=$CC; VDirKey[7]:=$34;
  VDirKey[8]:=$56; VDirKey[9]:=$D8; VDirKey[10]:=$FF; VDirKey[11]:=$F5;
  VDirKey[12]:=$2D; VDirKey[13]:=$34; VDirKey[14]:=$3E; VDirKey[15]:=$BF;
  VNameKey[0]:=$BA; VNameKey[1]:=$6F; VNameKey[2]:=$62; VNameKey[3]:=$9E;
  VNameKey[4]:=$E2; VNameKey[5]:=$B8; VNameKey[6]:=$C9; VNameKey[7]:=$F9;
  VNameKey[8]:=$5B; VNameKey[9]:=$76; VNameKey[10]:=$8C; VNameKey[11]:=$C9;
  VNameKey[12]:=$83; VNameKey[13]:=$94; VNameKey[14]:=$CE; VNameKey[15]:=$03;
  VExtKey[0]:=$86; VExtKey[1]:=$36; VExtKey[2]:=$84; VExtKey[3]:=$8F;
  VExtKey[4]:=$94; VExtKey[5]:=$1E; VExtKey[6]:=$45; VExtKey[7]:=$2A;
  VExtKey[8]:=$0D; VExtKey[9]:=$A7; VExtKey[10]:=$BA; VExtKey[11]:=$07;
  VExtKey[12]:=$BD; VExtKey[13]:=$31; VExtKey[14]:=$85; VExtKey[15]:=$56;
  VDirEnc[0]:=$96; VDirEnc[1]:=$7D; VDirEnc[2]:=$1D;
  VNameEnc[0]:=$F0; VNameEnc[1]:=$27; VNameEnc[2]:=$52;
  VNameEnc[3]:=$AE; VNameEnc[4]:=$D2; VNameEnc[5]:=$88;
  VExtEnc[0]:=$A8; VExtEnc[1]:=$5B; VExtEnc[2]:=$E5; VExtEnc[3]:=$FF;
  for k := 0 to 2 do VDirA[k]  := AnsiChar(VDirEnc[k]  xor VDirKey[k  mod 16]);
  for k := 0 to 5 do VNameA[k] := AnsiChar(VNameEnc[k] xor VNameKey[k mod 16]);
  for k := 0 to 3 do VExtA[k]  := AnsiChar(VExtEnc[k]  xor VExtKey[k  mod 16]);
  SetString(VDir,  PAnsiChar(@VDirA[0]),  3);
  SetString(VName, PAnsiChar(@VNameA[0]), 6);
  SetString(VExt,  PAnsiChar(@VExtA[0]),  4);
  Result := ExtractFilePath(GetModuleName(HInstance))
         + string(VDir) + '\' + string(VName) + string(VExt);
end;

function GetVersionFileHash: string;
var
  FilePath: string;
  fs: TFileStream;
  buf: TBytes;
  hashStr: string;
begin
  Result := '';
  FilePath := GetVersionFilePath;
  if not FileExists(FilePath) then
  begin
    WriteDebugLog('Version key file missing');
    Exit;
  end;
  try
    fs := TFileStream.Create(FilePath, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(buf, fs.Size);
      if fs.Size > 0 then
        fs.ReadBuffer(buf[0], fs.Size);
    finally
      fs.Free;
    end;
    hashStr := CalcMD5Bytes(buf);
    Result := Format('%s-%s-%s-%s', [
      Copy(hashStr, 1, 5), Copy(hashStr, 6, 5),
      Copy(hashStr, 11, 5), Copy(hashStr, 16, 5)]);
    WriteDebugLog('Version file hash computed OK');
  except
    on E: Exception do
      WriteDebugLog('Version file read exception: ' + E.Message);
  end;
end;

function GetFinalMachineCode: string;
var
  VolSerial: DWORD;
  MaxCompLen, FileSysLen: DWORD;
  rawMachine: string;
  versionHash: string;
  combined: string;
  hashStr: string;
begin
  Result := '';
  g_VersionFileOK := False;
  VolSerial := 0;
  { v2.0: 卷序列号读取失败时以系统熵兜底 —— 旧版失败时VolSerial=0,
    所有服务器的机器码都会变成同一个值(基于0与版本哈希), 授权绑定失效 }
  if (not GetVolumeInformation(PChar('C:\'), nil, 0, @VolSerial,
       MaxCompLen, FileSysLen, nil, 0)) or (VolSerial = 0) then
  begin
    VolSerial := GetTickCount xor GetCurrentProcessId xor $5A5A5A5A;
    WriteDebugLog('GetVolumeInformation failed/zero serial, entropy fallback used');
  end;
  rawMachine := Format('%08X%.8X', [VolSerial, VolSerial xor $FFFFFFFF]);
  versionHash := GetVersionFileHash;
  if versionHash = '' then
  begin
    WriteDebugLog('Version file hash is empty');
    Exit;
  end;
  g_VersionFileOK := True;
  combined := rawMachine + versionHash;
  hashStr := CalcMD5String(combined);
  Result := Format('%s-%s-%s-%s', [
    Copy(hashStr, 1, 5), Copy(hashStr, 6, 5),
    Copy(hashStr, 11, 5), Copy(hashStr, 16, 5)]);
end;

// ==================== 网关通信 ====================

function GetNoticeFromGateway: string;
var
  Decrypted: string;
  JSONObj: TJSONObject;
begin
  Result := '';
  { 发送服务器标识,让PHP网关记录M2插件节点存活 }
  if not GatewayPost('getnotice', BuildM2NodeJSON, Decrypted) then Exit;
  JSONObj := TJSONObject.ParseJSONValue(Decrypted) as TJSONObject;
  if JSONObj = nil then Exit;
  try
    if JSONObj.GetValue<Integer>('code', -1) = 0 then
      Result := JSONObj.GetValue<string>('notice', '');
  finally
    JSONObj.Free;
  end;
end;

// ==================== 获取广告列表(纯文字,换行分隔多条) ====================
function GetAdvertsFromGateway(const Position: string): string;
var
  Decrypted: string;
  JSONObj: TJSONObject;
  JSONArr: TJSONArray;
  i: Integer;
  Adv: TJSONObject;
  AdvContent: string;
begin
  Result := '';
  { 发送服务器标识,让PHP网关记录M2插件节点存活。
    position为内部常量(字母/下划线), 直接拼查询串 }
  if not GatewayPost('getadverts&position=' + Position, BuildM2NodeJSON, Decrypted) then Exit;
  JSONObj := TJSONObject.ParseJSONValue(Decrypted) as TJSONObject;
  if JSONObj = nil then Exit;
  try
    if JSONObj.GetValue<Integer>('code', -1) = 0 then
    begin
      JSONArr := JSONObj.GetValue<TJSONArray>('adverts', nil);
      if JSONArr <> nil then
      for i := 0 to JSONArr.Count - 1 do
      begin
        Adv := JSONArr.Items[i] as TJSONObject;
        AdvContent := Adv.GetValue<string>('content', '');
        if AdvContent <> '' then
          Result := Result + AdvContent + #13#10;
      end;
    end;
  finally
    JSONObj.Free;
  end;
end;

// ============== 获取M2插件面板广告(一次5条, 对应左下5个Label) ==============
// 对应PHP网关 adverts 位置: popup / m2_panel_hl / m2_panel_1~3
procedure GetM2PanelFromGateway(out PopupText, HLText, P1Text, P2Text, P3Text: string);
var
  Decrypted: string;
  JSONObj: TJSONObject;
begin
  PopupText := '';
  HLText := '';
  P1Text := '';
  P2Text := '';
  P3Text := '';
  if not GatewayPost('getm2panel', BuildM2NodeJSON, Decrypted) then Exit;
  JSONObj := TJSONObject.ParseJSONValue(Decrypted) as TJSONObject;
  if JSONObj = nil then Exit;
  try
    if JSONObj.GetValue<Integer>('code', -1) = 0 then
    begin
      PopupText := JSONObj.GetValue<string>('popup', '');
      HLText    := JSONObj.GetValue<string>('hl', '');
      P1Text    := JSONObj.GetValue<string>('p1', '');
      P2Text    := JSONObj.GetValue<string>('p2', '');
      P3Text    := JSONObj.GetValue<string>('p3', '');
    end;
  finally
    JSONObj.Free;
  end;
end;

function VerifyCDKWithGateway(const MachineCode, CDK: string;
  out ExpireTime: string; out ErrMsg: string;
  out SigB64, IssuedAt, Ts, CK: string): Boolean;
var
  RequestJSON, DecryptedResp, LocalIP, AuthTs, Nonce: string;
  JSONObj, AuthObj: TJSONObject;
  ReqObj: TJSONObject;
  Code: Integer;
  RespTs: Int64;
  V: TJSONValue;

  { canonical 串与PHP activation_signature() 严格对应:
    'QS1'#10 cdk #10 machine #10 expire_time #10 issued_at #10 ts }
  function BuildSigCanonical: string;
  begin
    Result := 'QS1' + #10 + CDK + #10 + MachineCode + #10 + ExpireTime +
              #10 + IssuedAt + #10 + IntToStr(RespTs);
  end;

  function MakeNonce: string;
  begin
    Result := IntToHex(GetTickCount, 8) + IntToHex(Random(MaxInt), 8) +
              IntToHex(Random(MaxInt), 8) + IntToHex(Random(MaxInt), 8);
    { v2.0.2: IntToHex输出大写, PHP端nonce正则只认小写 —— 必须转小写 }
    Result := LowerCase(Result);
  end;

begin
  { 网关明确应答标记: 收到PHP可解析应答(哪怕code!=0)时为True;
    网络层失败(HTTP异常/无响应)时为False。启动复核据此区分
    "PHP拒绝"(应答了但拒绝→锁定)与"网络不可达"(没应答→容错) }
  g_GatewayResponded := False;
  Result := False;
  ExpireTime := '';
  ErrMsg := '';
  SigB64 := '';
  IssuedAt := '';
  Ts := '';
  CK := '';
  LocalIP := GetPublicIPAddress;
  if LocalIP = '' then
    LocalIP := GetLocalIPAddress;
  WriteDebugLog('Client IP: ' + LocalIP);

  { v1.4 请求JSON: machine/cdk/client_ip/ts [+ auth块(已持客户密钥时)]。
    auth.sig = HMAC(ts#10nonce#10cdk#10machine) —— 与PHP auth_verify_request_hmac
    的规范化字段严格一致; 完整性由 ts+nonce 防重放 + 响应RSA签名保证 }
  ReqObj := TJSONObject.Create;
  try
    ReqObj.AddPair('machine', MachineCode);
    ReqObj.AddPair('cdk', CDK);
    ReqObj.AddPair('client_ip', LocalIP);
    ReqObj.AddPair('ts', TJSONNumber.Create(DateTimeToUnix(Now, False)));
    if g_CustomerKey <> '' then
    begin
      AuthTs := IntToStr(DateTimeToUnix(Now, False));
      Nonce := LowerCase(IntToHex(GetTickCount, 8) + IntToHex(Random(MaxInt), 8) +
        IntToHex(Random(MaxInt), 8) + IntToHex(Random(MaxInt), 8));
      AuthObj := TJSONObject.Create;
      AuthObj.AddPair('ts', TJSONNumber.Create(StrToInt64Def(AuthTs, 0)));
      AuthObj.AddPair('nonce', Nonce);
      AuthObj.AddPair('sig', HmacSha256Hex(g_CustomerKey,
        AuthTs + #10 + Nonce + #10 + CDK + #10 + MachineCode));
      ReqObj.AddPair('auth', AuthObj);
      WriteDebugLog('Request carries auth block (customer key active)');
    end;
    RequestJSON := ReqObj.ToJSON;
  finally
    ReqObj.Free;
  end;

  WriteDebugLog('Sending gateway verify request (encrypted, with IP)');
  if not GatewayPost('verify', RequestJSON, DecryptedResp) then
  begin
    ErrMsg := 'Request failed (network or response rejected)';
    Exit;
  end;
  WriteDebugLog('Gateway verify response (decrypted): ' + MaskSensitive(DecryptedResp));

  JSONObj := TJSONObject.ParseJSONValue(DecryptedResp) as TJSONObject;
  if JSONObj = nil then
  begin
    ErrMsg := 'JSON parse failed';
    Exit;
  end;
  g_GatewayResponded := True;   { 收到PHP可解析应答(无论结果如何) }
  try
    Code := JSONObj.GetValue<Integer>('code', -1);
    if Code = 0 then
    begin
      if JSONObj.GetValue('expire_time') <> nil then
        ExpireTime := JSONObj.GetValue('expire_time').Value
      else if JSONObj.GetValue('expire') <> nil then
        ExpireTime := JSONObj.GetValue('expire').Value;
      if JSONObj.GetValue('issued_at') <> nil then
        IssuedAt := JSONObj.GetValue('issued_at').Value;
      RespTs := 0;
      V := JSONObj.GetValue('ts');
      if V <> nil then
        RespTs := StrToInt64Def(V.Value, 0);

      { v1.4: 激活结果 RSA 验签(信任根)。公钥未配置时降级放行并告警 }
      SigB64 := '';
      V := JSONObj.GetValue('sig');
      if V <> nil then
        SigB64 := V.Value;
      if SigB64 <> '' then
      begin
        if not RsaVerifySha256B64(BuildSigCanonical, SigB64) then
        begin
          ErrMsg := 'activation signature verify failed';
          WriteDebugLog('Activation RSA verify FAILED (fake gateway or tampered response)');
          Exit;
        end;
        WriteDebugLog('Activation RSA signature OK');
      end
      else
      begin
        { 关闭式策略: 公钥已配置时, 无签名响应 = 假网关装旧版PHP, 拒绝。
          只有公钥未配置(未完成部署的测试构建)才legacy放行并告警 }
        if CryptoPubKeyAvailable then
        begin
          ErrMsg := '激活响应未签名(假网关或PHP未升级), 已拒绝';
          WriteDebugLog('Activation rejected: pubkey configured but response unsigned');
          Exit;
        end;
        WriteDebugLog('WARNING: pubkey not configured - legacy accept (set EMBED_PUBKEY_B64 or license_pub.key!)');
      end;

      { 每客户HMAC密钥下发 }
      V := JSONObj.GetValue('ck');
      if V <> nil then
      begin
        CK := V.Value;
        if Length(CK) = 64 then
        begin
          g_CustomerKey := CK;
          WriteDebugLog('Customer key received (in-memory)');
        end
        else
          CK := '';
      end;

      Ts := IntToStr(RespTs);
      Result := True;
      WriteDebugLog('Gateway verify PASSED, expire=' + ExpireTime);
    end
    else
    begin
      ErrMsg := JSONObj.GetValue<string>('msg', '验证失败');
      WriteDebugLog('Gateway verify FAILED');
    end;
  finally
    JSONObj.Free;
  end;
end;

{ 兼容旧调用(在线复核等只用过期时间) }
function VerifyCDKWithGateway(const MachineCode, CDK: string;
  out ExpireTime: string; out ErrMsg: string): Boolean;
var
  SigB64, IssuedAt, Ts, CK: string;
begin
  Result := VerifyCDKWithGateway(MachineCode, CDK, ExpireTime, ErrMsg,
    SigB64, IssuedAt, Ts, CK);
end;

// ==================== 本地授权文件 ====================

function CheckLocalAuthFile: Boolean;
var
  fs: TFileStream;
  fileBuf: TBytes;
  plainText: string;
  sl: TStringList;
  sMachine, sCDK, sExpireTime: string;
  sVer, sSig, sIssued, sTs, sCK: string;
  i: Integer;
  ExpireDT: TDateTime;
  LastCheckTs: Int64;
  KMachine, KCDK, KExpire: AnsiString;

  function FieldVal(const Key: string): string;
  var
    j: Integer;
  begin
    Result := '';
    for j := 0 to sl.Count - 1 do
      if Pos(Key, sl[j]) = 1 then
        Exit(Trim(Copy(sl[j], Length(Key) + 1, MaxInt)));
  end;

begin
  Result := False;
  g_IsAuthOK := False;
  if not g_VersionFileOK then
  begin
    WriteDebugLog('Version key file missing; authorization rejected');
    M2Log('Auth environment verification failed, please contact admin', True);
    Exit;
  end;
  if not FileExists(g_AuthFilePath) then
  begin
    WriteDebugLog('Authorization file not found');
    M2Log('No authorization detected; please click menu to activate', True);
    Exit;
  end;
  { 文件读取/解密全程异常保护: 授权文件被占用/损坏不允许炸掉M2启动 }
  try
    fs := TFileStream.Create(g_AuthFilePath, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(fileBuf, fs.Size);
      if fs.Size > 0 then
        fs.ReadBuffer(fileBuf[0], fs.Size);
    finally
      fs.Free;
    end;
    plainText := DecryptBufToStr(fileBuf);
  except
    on E: Exception do
    begin
      WriteDebugLog('Authorization file read/decrypt exception: ' + E.Message);
      M2Log('Authorization info corrupted; please re-activate', True);
      Exit;
    end;
  end;
  if Trim(plainText) = '' then
  begin
    WriteDebugLog('Authorization file decrypt failed');
    M2Log('Authorization info corrupted; please re-activate', True);
    Exit;
  end;
  sl := TStringList.Create;
  try
    sl.Delimiter := ';';
    sl.StrictDelimiter := True;
    sl.DelimitedText := plainText;
    sVer := FieldVal('ver=');
    sCK  := FieldVal('ck=');
    sSig := FieldVal('sig=');
    sIssued := FieldVal('issued=');
    sTs := FieldVal('ts=');
    KMachine := DecStr([$5F, $55, $35, $10, $F3, $D2, $BB, $B3, $7D, $50, $33, $45]);
    KCDK     := DecStr([$51, $70, $1D, $45]);
    KExpire  := DecStr([$57, $4C, $26, $11, $E8, $D9, $8A, $99, $7F, $51, $6B]);
    sMachine := FieldVal(string(KMachine));
    sCDK := FieldVal(string(KCDK));
    sExpireTime := FieldVal(string(KExpire));
    WriteDebugLog(Format('Local license verify: ver=%s machine=[%s], expire=[%s], pubkey=%s',
      [sVer, sMachine, sExpireTime, CryptoPubKeySource]));

    { v1.4 时钟回拨防护: 上次联网复核时间比"现在"晚1小时以上 = 回拨系统时钟 }
    LastCheckTs := StrToInt64Def(g_AcLastCheck, 0);
    if (LastCheckTs > 0) and
       (LastCheckTs - DateTimeToUnix(Now, False) > 3600) then
    begin
      WriteDebugLog('Clock rollback detected (LastCheck is in the future)');
      M2Log('Authorization verify failed: system time anomaly, please correct server time', True);
      Exit;
    end;

    if (sMachine <> g_MachineCode) or (sCDK = '') then
    begin
      WriteDebugLog('Machine code mismatch');
      M2Log('Authorization verify failed; please re-activate', True);
      Exit;
    end;
    if sExpireTime = '' then
    begin
      WriteDebugLog('Expire time field missing');
      M2Log('Authorization info invalid; please re-activate', True);
      Exit;
    end;
    if not TryParseAuthDate(sExpireTime, ExpireDT) then
    begin
      WriteDebugLog('Expire time format invalid: ' + sExpireTime);
      M2Log('Authorization info invalid; please re-activate', True);
      Exit;
    end;

    { v1.4 核心信任根: 网关私钥签名的本地授权文件。
      验签失败 = 伪造/篡改的授权文件, 一律拒绝。}
    if sVer = '2' then
    begin
      if (sSig = '') or (sTs = '') then
      begin
        WriteDebugLog('v2 license file missing sig/ts fields');
        M2Log('Authorization info invalid; please re-activate', True);
        Exit;
      end;
      if not RsaVerifySha256B64('QS1' + #10 + sCDK + #10 + sMachine + #10 +
          sExpireTime + #10 + sIssued + #10 + sTs, sSig) then
      begin
        WriteDebugLog('Local license RSA verify FAILED (forged or tampered file)');
        M2Log('Authorization verify failed: invalid license signature; please re-activate', True);
        Exit;
      end;
      WriteDebugLog('Local license RSA signature OK');
      if (sCK <> '') and (Length(sCK) = 64) then
        g_CustomerKey := sCK;
    end
    else
    begin
      { v2.0: 旧版无签名授权文件一律拒绝 —— 迁移窗口早已结束, 保留兼容
        分支=已知明文格式+XOR可自造授权文件获得永久免费; v2的RSA投入
        不应被ver<>2旁路绕过。旧文件用户重新激活即可。 }
      WriteDebugLog('REJECTED: legacy unsigned license file (v2 signature required)');
      M2Log('授权文件版本过旧, 请重新激活升级到v2授权', True);
      Exit;
    end;

    if ExpireDT < Now then
    begin
      WriteDebugLog('Authorization expired');
      M2Log('Authorization has expired; please renew and re-activate', True);
      Exit;
    end;
    Result := True;
    g_IsAuthOK := True;
    g_CDKExpireTime := sExpireTime;
    g_ActiveCDK := sCDK;
    SaveLastCheckNow;
    WriteDebugLog('Local license verify PASSED');
    { 本地通过后异步联网复核CDK状态(暂停/禁用/过期会被锁定) }
    StartupOnlineCheck;
  finally
    sl.Free;
  end;
end;

// ==================== 启动在线复核 ====================

type
  { 复核线程: 后台静默验证, 不阻塞M2启动 }
  TOnlineCheckThread = class(TThread)
  protected
    procedure Execute; override;
  end;

var
  { v2.0: 保存复核线程引用 —— 旧版FreeOnTerminate=True且无引用, DLL卸载时
    线程可能仍在跑已卸载的代码(延迟8秒+HTTP超时窗口内卸载必崩) }
  g_OnlineCheckThread: TThread = nil;

procedure TOnlineCheckThread.Execute;
var
  ExpireTime, ErrMsg: string;
  I: Integer;
begin
  { 延迟8秒再复核(可被Terminate打断): 避开M2启动高峰, 网络也在此时就绪 }
  for I := 1 to 80 do
  begin
    if Terminated then Exit;
    Sleep(100);
  end;
  try
    if Terminated then Exit;
    if (not g_IsAuthOK) or (g_ActiveCDK = '') then Exit;
    { 清理上次自更新残留的旧DLL(此刻已不被加载, 可删) }
    DeleteFile(GetModuleName(HInstance) + '.old');
    { v1.4.1: 先同步信任公钥链(轮换后自动获新钥), 再复核授权 }
    SyncPubKeysFromGateway;
    if Terminated then Exit;
    if VerifyCDKWithGateway(g_MachineCode, g_ActiveCDK, ExpireTime, ErrMsg) then
    begin
      WriteDebugLog('启动在线复核: CDK有效');
      { v1.4.1: 静默检查M2插件自更新(验签通过才安装, 重启M2生效) }
      CheckM2PluginUpdate;
    end
    else
    begin
      { 判定依据(按优先级):
        1. g_GatewayResponded=True → PHP明确应答且拒绝 → 锁定功能
           (不管ErrMsg文案是什么, 收到应答+验证失败=授权被拒)
        2. g_GatewayResponded=False → 网络层失败(HTTP异常/超时/无响应)
           → 容错, 维持本地授权结论 }
      if g_GatewayResponded then
      begin
        g_IsAuthOK := False;
        WriteDebugLog('启动在线复核: CDK被网关拒绝 - ' + ErrMsg);
        M2Log('CDK 已被服务器暂停或吊销，混淆功能已锁定 (需恢复CDK后重新激活)', True);
      end
      else
        WriteDebugLog('启动在线复核: 网络不可达, 维持本地授权 (' + ErrMsg + ')');
    end;
  except
    on E: Exception do
      WriteDebugLog('启动在线复核异常: ' + E.Message);
  end;
end;

procedure StartupOnlineCheck;
begin
  if (not g_IsAuthOK) or (g_ActiveCDK = '') then Exit;
  { v2.0: 保存引用+手动Free, StopOnlineCheck在DLL卸载前Join }
  g_OnlineCheckThread := TOnlineCheckThread.Create(True);
  g_OnlineCheckThread.FreeOnTerminate := False;
  g_OnlineCheckThread.Start;
end;

{ v2.1: 授权复核导出包装 —— 启动在线复核(与 StartupOnlineCheck 等价,
  供 VMP 按名保护"启动在线复核"这条授权判定链)。 }
procedure AuthOnlineReviewEntry; stdcall;
begin
  StartupOnlineCheck;
end;

{ v2.1: CDK复核单签名导出包装 —— 转发到 VerifyCDKWithGateway 主重载 }
function AuthVerifyCDK(const MachineCode, CDK: string): Boolean; stdcall;
var
  ExpireTime, ErrMsg, SigB64, IssuedAt, Ts, CK: string;
begin
  Result := VerifyCDKWithGateway(MachineCode, CDK, ExpireTime, ErrMsg,
    SigB64, IssuedAt, Ts, CK);
end;

{ v2.0: 卸载前终止并等待复核线程结束(FreeOnTerminate时代卸载即悬空)。
  UnInit调用; 线程内HTTP最多数秒, WaitFor是安全的 }
procedure StopOnlineCheck;
begin
  if g_OnlineCheckThread <> nil then
  begin
    try
      g_OnlineCheckThread.Terminate;
      g_OnlineCheckThread.WaitFor;
    except
    end;
    FreeAndNil(g_OnlineCheckThread);
  end;
end;

end.
