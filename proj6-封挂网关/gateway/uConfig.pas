unit uConfig;

interface

uses
  Winapi.Windows, System.SysUtils, System.Classes, System.IOUtils, System.Hash;

type
  TAppConfig = class
  private
    FConfigPath: string;
    FGatewayURL: string;
    FGatewayRelayURL: string;
    FGatewayRelay2URL: string;   { v2.0.5 第三线路 国内中转兜底 }
    FRelayCacheURL: string;      { v2.0.6 粘滞中转线路持久化(重启直接命中) }
    FRelayCacheUntil: TDateTime; { 粘滞截止时刻(ini存毫秒整数, 无区域格式歧义) }
    FServerIP: string;
    FCDK: string;
    FListenPort: Integer;
    FMachineCode: string;
    FExpireTime: string;
    FSigVersion: Integer;
    FActivated: Boolean;
    FAutoStart: Boolean;
    FAuthToken: string;
    { v2.2 P0-1: 客户端部署令牌(打包进插件, 与AuthToken/M2通道分离);
      ClientTokenGen 为轮换计数, 参与派生 —— 计数+1即吊销全部旧令牌 }
    FClientToken: string;
    FClientTokenGen: Integer;
    FCustomerKey: string;
    FPubKeyVersion: Integer;
    FPubKeys: string;
    FEnforceChallenge: Boolean;
    { v2.2.8: 界面字号缩放百分比(100=原始)。用户反映字太小看不清, 支持整体放大。 }
    FUiFontScale: Integer;
    function EncryptText(const Text: string): TBytes;
    function DecryptBytes(const Data: TBytes): string;
    function GenerateAuthToken: string;
    function GenerateClientToken: string;
    procedure SaveTokenBackup;
    function LoadTokenBackup: Boolean;
    { v2.2 P0-1: 客户端令牌备份(与主令牌同模式, 换机/ini损坏时恢复旧值保旧插件) }
    procedure SaveClientTokenBackup;
    function LoadClientTokenBackup: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    { v2.1: 激活成功后按当前 CDK 重新派生网关令牌(强制 token 与 CDK 绑定,
      未激活则清空 token -> 无法打包/鉴权) }
    procedure RegenerateTokenFromCDK;
    procedure Load;
    procedure Save;
    property GatewayURL: string read FGatewayURL write FGatewayURL;
    { v1.5 备用中转线路: 直连失败自动切换, 中转成功后10分钟粘住 }
    property GatewayRelayURL: string read FGatewayRelayURL write FGatewayRelayURL;
    property GatewayRelay2URL: string read FGatewayRelay2URL write FGatewayRelay2URL;
    { v2.0.6: 粘滞中转线路缓存(uApiClient命中中转时写, Create时恢复) }
    property RelayCacheURL: string read FRelayCacheURL write FRelayCacheURL;
    property RelayCacheUntil: TDateTime read FRelayCacheUntil write FRelayCacheUntil;
    property ServerIP: string read FServerIP write FServerIP;
    property CDK: string read FCDK write FCDK;
    property ListenPort: Integer read FListenPort write FListenPort;
    property MachineCode: string read FMachineCode write FMachineCode;
    property ExpireTime: string read FExpireTime write FExpireTime;
    property SigVersion: Integer read FSigVersion write FSigVersion;
    property Activated: Boolean read FActivated write FActivated;
    property AutoStart: Boolean read FAutoStart write FAutoStart;
    property AuthToken: string read FAuthToken write FAuthToken;
    { v2.2 P0-1: 客户端部署令牌(打包进插件AC_CONFIG的client_token字段) }
    property ClientToken: string read FClientToken write FClientToken;
    property ClientTokenGen: Integer read FClientTokenGen write FClientTokenGen;
    { v2.2 P0-1: 轮换客户端部署令牌(计数+1重派生+落盘; public 供主界面调用) }
    procedure RegenerateClientToken;
    { v1.4: 每客户HMAC密钥(64位hex, 激活时PHP签名响应下发, 本地加密ini持久化) }
    property CustomerKey: string read FCustomerKey write FCustomerKey;
    { v1.4.1: 已信任的动态公钥集 'id:blob;id:blob' 与其最大版本号(根=嵌入id1) }
    property PubKeyVersion: Integer read FPubKeyVersion write FPubKeyVersion;
    property PubKeys: string read FPubKeys write FPubKeys;
    { v1.4.1: 挑战应答强制开关。开启后, 未通过心跳挑战应答的客户端会话
      不进入M2反向校验在线名单(会被视为无心跳踢下线)。
      要求: 网关与客户端插件都已升级到v1.4.1再开启, 否则旧插件会被踢 }
    property EnforceChallenge: Boolean read FEnforceChallenge write FEnforceChallenge;
    { v2.2.8: 界面字号缩放百分比(80~200, 100=原始)。读取后须在窗体创建前
      调用 uTheme.SetUiFontScale 生效; 修改后需重启网关。 }
    property UiFontScale: Integer read FUiFontScale write FUiFontScale;
  end;

function Config: TAppConfig;

{ v2.0.2: 统一数据目录 = 程序目录\data\
  网关所有运行期文件(ini/令牌备份/封禁表/m2白名单/日志/检测导出/截图/特征缓存)
  全部收敛到 data\ 下, 程序目录只留 exe 和打包模板DLL。
  首次调用时自动创建目录, 并把旧版散落在程序目录/LOCALAPPDATA的文件
  一次性迁入(目标已存在则不动, 绝不覆盖)。 }
function GetDataDir: string;

{ v2.2.1: 整数版本号 → 显示文本号(221 → '2.2.1'), 与 M2 插件端
  uAuthCore.M2VerIntToText 规则一致(同一后台约定):
    < 1000  : abc  → a.b.c   (101=1.0.1, 221=2.2.1)
    >= 1000 : abcd → ab.c.d  (1221=12.2.1)
  仅用于状态栏/日志/弹窗展示; 协议比较始终用整数 GATEWAY_APP_VERSION。 }
function GateVerIntToText(Ver: Integer): string;

{ v2.0: 旧静态传输密钥(TRANSFER_KEY/XOR通道)已彻底删除 —— 该密钥已通过
  README与测试脚本泄露作废; 客户端通道改用A2信封(密钥从auth_token派生),
  PHP网关通道改用R1混合信封(RSA-OAEP), 均不再依赖任何全局静态密钥。 }
{ 封挂网关程序自身版本号。
  GATEWAY_APP_VERSION      = 协议比较用的整数(PHP后台"在线更新管理"发布对应整数):
                             101 对应显示版本 1.0.1, 102 对应 1.0.2, 221 对应 2.2.1 ...
                             【维护规则】每次升 TEXT 必须同步升 INT, 否则后台取最新
                             记录与上报整数比较, INT 偏小 → 永远提示"有更新"。
  GATEWAY_APP_VERSION_TEXT = 界面显示用的文本版本号 }
const
  GATEWAY_APP_VERSION      = 2301;  { v2.3.1: 版本号统一到 2.3.1 }
  GATEWAY_APP_VERSION_TEXT = '2.3.1';

{ 读取 dll 的 VERSIONINFO FileVersion(如 '2.2.1'); 读不到返回空串。
  网关主界面状态栏与"打包插件"窗口共用, 统一在此实现, 避免逻辑散落。 }
function QueryLocalTemplateVersion(const AFile: string): string;

{ 版本文本比较("2.2.2" vs "2.2.1"): 摘出数字串按整数比(221/222 规范,
  与 PHP api.php 整数比较同语义), 无数字/解析失败按 0。
  返回 -1 = A<B, 0 = A=B, 1 = A>B。供模板热更守卫使用:
  本地模板版本比后台记录新时, 绝不允许"热更"把新模板覆盖降级。 }
function CompareVersionText(const A, B: string): Integer;

implementation

const
  { encrypted config file magic header 'ACFG' }
  CONFIG_MAGIC: array[0..3] of Byte = ($41, $43, $46, $47);
  { config file XOR key }
  CONFIG_KEY: array[0..7] of Byte = ($B7, $3E, $8A, $51, $C9, $6D, $2F, $E4);

var
  GConfig: TAppConfig;
  GDataDirInitialized: Boolean = False;

function Config: TAppConfig;
begin
  if GConfig = nil then
    GConfig := TAppConfig.Create;
  Result := GConfig;
end;

{ v2.0.2: 旧版散落文件一次性迁入 data\ (目标已存在则不动)。
  覆盖来源: 程序目录根 / LOCALAPPDATA\AntiCheatGateway(旧特征缓存,
  含旧拼接bug生成的 LOCALAPPDATA\AntiCheatGatewaysignatures.dat)。 }
procedure MigrateLegacyToData(const DataDir: string);
const
  LEGACY: array[0..4] of string = (
    'AntiCheatService.ini', 'gateway_token.key', 'banlist.dat',
    'm2_allow.txt', 'gateway.log');
var
  ExeDir, Src, Dst, OldUserDir: string;
  i: Integer;
begin
  try
    ExeDir := ExtractFilePath(ParamStr(0));
    for i := Low(LEGACY) to High(LEGACY) do
    begin
      Src := ExeDir + LEGACY[i];
      Dst := DataDir + LEGACY[i];
      if FileExists(Src) and (not FileExists(Dst)) then
        MoveFile(PChar(Src), PChar(Dst));
    end;
    { 检测导出CSV与截图目录保留在程序根目录(人工查看的交付物), 不迁移 }
    { 旧特征缓存: LOCALAPPDATA\AntiCheatGateway\ 与拼接bug产物 }
    OldUserDir := IncludeTrailingPathDelimiter(GetEnvironmentVariable('LOCALAPPDATA'));
    if OldUserDir <> '\' then
    begin
      Src := OldUserDir + 'AntiCheatGateway\signatures.dat';
      if FileExists(Src) and (not FileExists(DataDir + 'signatures.dat')) then
        MoveFile(PChar(Src), PChar(DataDir + 'signatures.dat'));
      Src := OldUserDir + 'AntiCheatGateway\signatures.json';
      if FileExists(Src) and (not FileExists(DataDir + 'signatures.json')) then
        MoveFile(PChar(Src), PChar(DataDir + 'signatures.json'));
      Src := OldUserDir + 'AntiCheatGatewaysignatures.dat';
      if FileExists(Src) and (not FileExists(DataDir + 'signatures.dat')) then
        MoveFile(PChar(Src), PChar(DataDir + 'signatures.dat'));
    end;
  except
    { 迁移失败不影响启动, 对应功能按首次运行处理 }
  end;
end;

function GetDataDir: string;
var
  ExeDir: string;
begin
  ExeDir := ExtractFilePath(ParamStr(0));
  Result := ExeDir + 'data\';
  if not GDataDirInitialized then
  begin
    GDataDirInitialized := True;
    try
      if not DirectoryExists(Result) then
        ForceDirectories(Result);
      MigrateLegacyToData(Result);
    except
      { 目录创建失败: 路径仍返回 data\, 后续文件读写各自兜底 }
    end;
  end;
end;

{ v2.2.1: 见 interface 注释 }
function GateVerIntToText(Ver: Integer): string;
var
  V, A, B, C: Integer;
begin
  V := Ver;
  if V <= 0 then
  begin
    Result := IntToStr(V);
    Exit;
  end;
  if V >= 1000 then
  begin
    { major*1000 + minor*100 + patch → 例: 2210=2.2.10, 2301=2.3.1 }
    C := V mod 100;
    B := (V div 100) mod 10;
    A := V div 1000;
    Result := IntToStr(A) + '.' + IntToStr(B) + '.' + IntToStr(C);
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

{ TAppConfig }

constructor TAppConfig.Create;
begin
  FConfigPath := TPath.Combine(GetDataDir, 'AntiCheatService.ini');
  { v1.5 双线路: 常规HTTPS直连PHP网关, 网络失败自动切:81中转。
    中转线路域名曾做过一次调整(主域名 -> 专用子域名), 详见部署文档
    (老系统/特定链路对www域名的请求异常, m2cj为M2专用子域名) }
  FGatewayURL := 'http://127.0.0.1/';
  FGatewayRelayURL := 'http://127.0.0.1:81/';
  { v2.0.5: 国内中转兜底(百度云RelayGateway), 封海外用户前两级全挂时走; 与RelayURL同策略不从ini读 }
  FGatewayRelay2URL := 'http://127.0.0.1:81/';
  { v2.0.6: 粘滞缓存默认空(Load后由ini覆盖) }
  FRelayCacheURL := '';
  FRelayCacheUntil := 0;
  FServerIP := '127.0.0.1';
  FCDK := '';
  FListenPort := 25701;
  FMachineCode := '';
  FExpireTime := '';
  FSigVersion := 0;
  FActivated := False;
    FAutoStart := False;
    FAuthToken := '';
    { v2.2 P0-1: 客户端令牌随 RegenerateTokenFromCDK 派生(激活后) }
    FClientToken := '';
    FClientTokenGen := 0;
    FCustomerKey := '';
    FPubKeyVersion := 1;
    FPubKeys := '';
    FEnforceChallenge := False;
    FUiFontScale := 100;
    Load;
  { 网关令牌必须永久固定: 所有已分发的插件DLL和已注入的QM脚本都内嵌它,
    令牌一变旧版本全部掉线。仅当ini中无令牌时才决定令牌:
    优先从备份文件恢复旧令牌, 备份也没有(真正的首次运行)才生成新令牌 }
  if FAuthToken = '' then
  begin
    if not LoadTokenBackup then
      FAuthToken := GenerateAuthToken;
    Save;
  end;
  SaveTokenBackup;  { 始终保持备份文件与当前令牌同步 }
  { v2.2 P0-1: 旧配置升级兜底 —— 已激活但无客户端令牌时自动补生成,
    避免升级后 /v1/client/* 因 FClientToken 为空而全部 503。
    与主令牌同模式: 优先从备份恢复旧值(换机/ini损坏时保旧插件不断线),
    备份也没有(真正的首次运行)才按 CDK 生成 }
  if (FClientToken = '') and (FCDK <> '') then
  begin
    if not LoadClientTokenBackup then
      FClientToken := GenerateClientToken;
    Save;
  end;
  SaveClientTokenBackup;  { 始终保持备份文件与当前令牌同步 }
end;

destructor TAppConfig.Destroy;
begin
  Save;
  inherited;
end;

function TAppConfig.EncryptText(const Text: string): TBytes;
var
  utf8: TBytes;
  i: Integer;
begin
  utf8 := TEncoding.UTF8.GetBytes(Text);
  SetLength(Result, Length(utf8));
  for i := 0 to Length(utf8) - 1 do
    Result[i] := utf8[i] xor CONFIG_KEY[i mod Length(CONFIG_KEY)];
end;

function TAppConfig.DecryptBytes(const Data: TBytes): string;
var
  decrypted: TBytes;
  i: Integer;
begin
  SetLength(decrypted, Length(Data));
  for i := 0 to Length(Data) - 1 do
    decrypted[i] := Data[i] xor CONFIG_KEY[i mod Length(CONFIG_KEY)];
  Result := TEncoding.UTF8.GetString(decrypted);
end;

{ CryptGenRandom 等老式 CryptoAPI 不在 Winapi.Windows 里声明, 本地补声明
  (advapi32, XP 起自带, Win2012 完全支持) }
const
  PROV_RSA_FULL       = 1;
  CRYPT_VERIFYCONTEXT = $F0000000;

function CryptAcquireContextW(out phProv: ULONG_PTR; pszContainer: PWideChar;
  pszProvider: PWideChar; dwProvType: DWORD; dwFlags: DWORD): BOOL; stdcall;
  external 'advapi32.dll' name 'CryptAcquireContextW';
function CryptGenRandom(hProv: ULONG_PTR; dwLen: DWORD; pbBuffer: PByte): BOOL; stdcall;
  external 'advapi32.dll' name 'CryptGenRandom';
function CryptReleaseContext(hProv: ULONG_PTR; dwFlags: DWORD): BOOL; stdcall;
  external 'advapi32.dll' name 'CryptReleaseContext';

function TAppConfig.GenerateAuthToken: string;
var
  mac: TBytes;
  i: Integer;
begin
  // v2.1: 网关令牌由 CDK 参与派生 —— AuthToken = HMAC-SHA256(msg='QS-GW-TOK'+机器码, key=CDK)
  // 未激活(FCDK 空)推不出合法 token -> 返回空 -> 网关无法打包/鉴权(没 CDK 用不了)
  Result := '';
  if FCDK = '' then Exit;
  mac := THashSHA2.GetHMACAsBytes(
           TEncoding.UTF8.GetBytes('QS-GW-TOK' + FMachineCode),
           TEncoding.UTF8.GetBytes(FCDK));  for i := 0 to Length(mac) - 1 do
    Result := Result + IntToHex(mac[i], 2);
  Result := LowerCase(Result);
end;

{ v2.2 P0-1: 客户端部署令牌 = HMAC-SHA256(msg='QS-AC-CLI'+机器码+':'+轮换计数, key=CDK)。
  与 AuthToken 同源派生但不同消息前缀; 轮换计数 ClientTokenGen 参与,
  RegenerateClientToken 使计数+1 -> 全部旧插件令牌立即失效(吊销语义) }
function TAppConfig.GenerateClientToken: string;
var
  mac: TBytes;
begin
  Result := '';
  if FCDK = '' then Exit;
  mac := THashSHA2.GetHMACAsBytes(
           TEncoding.UTF8.GetBytes('QS-AC-CLI' + FMachineCode + ':' + IntToStr(FClientTokenGen)),
           TEncoding.UTF8.GetBytes(FCDK));
  for var i := 0 to Length(mac) - 1 do
    Result := Result + IntToHex(mac[i], 2);
  Result := LowerCase(Result);
end;

{ 轮换客户端部署令牌: 计数+1重派生并落盘。需同时吊销网关侧存量会话
  (调用方负责 Server.RevokeClientSessions)并重新打包插件 }
procedure TAppConfig.RegenerateClientToken;
begin
  if FCDK = '' then
    FClientToken := ''
  else
  begin
    Inc(FClientTokenGen);
    FClientToken := GenerateClientToken;
  end;
  Save;
  SaveClientTokenBackup;  { 备份与新令牌同步 }
end;

procedure TAppConfig.RegenerateTokenFromCDK;
begin
  { 重新按当前 CDK 派生 token; 未激活(CDK空)则清空 -> 无合法 token 无法打包/鉴权 }
  if FCDK = '' then
    FAuthToken := ''
  else
    FAuthToken := GenerateAuthToken;
  { v2.2: 客户端令牌同步派生(机器码/CDK 就绪后才有值) }
  if FCDK = '' then
    FClientToken := ''
  else if FClientToken = '' then
    FClientToken := GenerateClientToken;
  Save;
  SaveTokenBackup;
  SaveClientTokenBackup;  { v2.2 P0-1: 备份与当前令牌同步 }
end;

{ 将当前令牌写入备份文件 gateway_token.key (XOR混淆)。
  防止ini丢失/损坏时令牌被悄悄重新生成, 导致已分发的
  插件DLL和QM脚本全部失效掉线 }
procedure TAppConfig.SaveTokenBackup;
var
  fs: TFileStream;
  b: TBytes;
  i: Integer;
begin
  if FAuthToken = '' then Exit;
  try
    b := TEncoding.UTF8.GetBytes(FAuthToken);
    for i := 0 to Length(b) - 1 do
      b[i] := b[i] xor CONFIG_KEY[i mod Length(CONFIG_KEY)];
    fs := TFileStream.Create(GetDataDir + 'gateway_token.key', fmCreate);
    try
      if Length(b) > 0 then
        fs.WriteBuffer(b[0], Length(b));
    finally
      fs.Free;
    end;
  except
    { 备份失败不影响主流程 }
  end;
end;

{ 从备份文件恢复旧令牌。返回True表示恢复成功。
  使用场景: ini损坏或换服务器重新部署网关时找回旧令牌,
  保证已分发的插件DLL和QM脚本继续可用 }
function TAppConfig.LoadTokenBackup: Boolean;
var
  fs: TFileStream;
  b: TBytes;
  i: Integer;
begin
  Result := False;
  try
    if not FileExists(GetDataDir + 'gateway_token.key') then Exit;
    fs := TFileStream.Create(GetDataDir + 'gateway_token.key', fmOpenRead or fmShareDenyWrite);
    try
      SetLength(b, fs.Size);
      if fs.Size > 0 then
        fs.ReadBuffer(b[0], fs.Size);
    finally
      fs.Free;
    end;
    if Length(b) = 0 then Exit;
    for i := 0 to Length(b) - 1 do
      b[i] := b[i] xor CONFIG_KEY[i mod Length(CONFIG_KEY)];
    FAuthToken := Trim(TEncoding.UTF8.GetString(b));
    Result := (FAuthToken <> '');
  except
    Result := False;
  end;
end;

{ v2.2 P0-1: 客户端部署令牌备份 —— 与 SaveTokenBackup 完全同模式。
  场景: 换机部署/ini损坏时恢复旧 client_token, 使已分发的插件继续可用,
  避免被迫重新打包下发。文件: data\client_token.key (XOR混淆) }
procedure TAppConfig.SaveClientTokenBackup;
var
  fs: TFileStream;
  b: TBytes;
  i: Integer;
begin
  if FClientToken = '' then Exit;
  try
    b := TEncoding.UTF8.GetBytes(FClientToken);
    for i := 0 to Length(b) - 1 do
      b[i] := b[i] xor CONFIG_KEY[i mod Length(CONFIG_KEY)];
    fs := TFileStream.Create(GetDataDir + 'client_token.key', fmCreate);
    try
      if Length(b) > 0 then
        fs.WriteBuffer(b[0], Length(b));
    finally
      fs.Free;
    end;
  except
    { 备份失败不影响主流程 }
  end;
end;

function TAppConfig.LoadClientTokenBackup: Boolean;
var
  fs: TFileStream;
  b: TBytes;
  i: Integer;
begin
  Result := False;
  try
    if not FileExists(GetDataDir + 'client_token.key') then Exit;
    fs := TFileStream.Create(GetDataDir + 'client_token.key', fmOpenRead or fmShareDenyWrite);
    try
      SetLength(b, fs.Size);
      if fs.Size > 0 then
        fs.ReadBuffer(b[0], fs.Size);
    finally
      fs.Free;
    end;
    if Length(b) = 0 then Exit;
    for i := 0 to Length(b) - 1 do
      b[i] := b[i] xor CONFIG_KEY[i mod Length(CONFIG_KEY)];
    FClientToken := Trim(TEncoding.UTF8.GetString(b));
    Result := (FClientToken <> '');
  except
    Result := False;
  end;
end;

procedure TAppConfig.Load;
var
  fs: TFileStream;
  data: TBytes;
  magic: array[0..3] of Byte;
  isEncrypted: Boolean;
  encryptedData: TBytes;
  text: string;
  sl: TStringList;
  i: Integer;
  line, currentSection, key, value: string;
  eqPos: Integer;
begin
  if not FileExists(FConfigPath) then Exit;

  try
    fs := TFileStream.Create(FConfigPath, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(data, fs.Size);
      if fs.Size > 0 then
        fs.ReadBuffer(data[0], fs.Size);
    finally
      fs.Free;
    end;

    { check for encrypted file (first 4 bytes 'ACFG') }
    isEncrypted := False;
    if Length(data) >= 4 then
    begin
      Move(data[0], magic[0], 4);
      if (magic[0] = CONFIG_MAGIC[0]) and (magic[1] = CONFIG_MAGIC[1]) and
         (magic[2] = CONFIG_MAGIC[2]) and (magic[3] = CONFIG_MAGIC[3]) then
        isEncrypted := True;
    end;

    if isEncrypted then
    begin
      { decrypt (skip 4-byte header) }
      SetLength(encryptedData, Length(data) - 4);
      if Length(encryptedData) > 0 then
        Move(data[4], encryptedData[0], Length(encryptedData));
      text := DecryptBytes(encryptedData);
    end
    else
    begin
      // security hardening: plain-text INI is no longer accepted,
      // prevents hand-written "Activated=1" bypass
      Exit;
    end;

    sl := TStringList.Create;
    try
      sl.Text := text;
      currentSection := '';
      for i := 0 to sl.Count - 1 do
      begin
        line := Trim(sl[i]);
        if line = '' then Continue;
        { [section] }
        if (line[1] = '[') and (line[Length(line)] = ']') then
        begin
          currentSection := Copy(line, 2, Length(line) - 2);
          Continue;
        end;
        { comments }
        if (line[1] = ';') or (line[1] = '#') then Continue;
        { key=value }
        eqPos := Pos('=', line);
        if eqPos > 0 then
        begin
          key := Trim(Copy(line, 1, eqPos - 1));
          value := Copy(line, eqPos + 1, MaxInt);

          if currentSection = 'Gateway' then
          begin
            if key = 'URL' then FGatewayURL := value;
            { v2.0.6: 恢复粘滞中转线路缓存 }
            if key = 'RelayCacheURL' then FRelayCacheURL := value
            else if key = 'RelayCacheUntil' then FRelayCacheUntil := StrToInt64Def(value, 0) / 86400000;
            { RelayURL 不再从ini读取: 中转线路已切 m2cj 域名,
              存量ini中的旧 RelayURL(www:81) 会覆盖新默认值, 故强制用内置值。
              Load 后 Save 会把新值写回 ini }
          end
          else if currentSection = 'Server' then
          begin
            if key = 'ServerIP' then FServerIP := value
            else if key = 'Port' then FListenPort := StrToIntDef(value, 25701)
            else if key = 'AutoStart' then FAutoStart := SameText(value, '1') or SameText(value, 'True')
            else if key = 'EnforceChallenge' then FEnforceChallenge := SameText(value, '1') or SameText(value, 'True')
            { v2.2.8: 界面字号缩放(百分比) }
            else if key = 'UiFontScale' then FUiFontScale := StrToIntDef(value, 100);
          end
          else if currentSection = 'Auth' then
          begin
            if key = 'CDK' then FCDK := value
            else if key = 'MachineCode' then FMachineCode := value
            else if key = 'ExpireTime' then FExpireTime := value
            else if key = 'SigVersion' then FSigVersion := StrToIntDef(value, 0)
            else if key = 'Activated' then FActivated := SameText(value, '1') or SameText(value, 'True')
            else if key = 'AuthToken' then FAuthToken := value
            else if key = 'ClientToken' then FClientToken := value
            else if key = 'ClientTokenGen' then FClientTokenGen := StrToIntDef(value, 0)
            else if key = 'CustomerKey' then FCustomerKey := value
            else if key = 'PubKeyVersion' then FPubKeyVersion := StrToIntDef(value, 1)
            else if key = 'PubKeys' then FPubKeys := value;
          end;
        end;
      end;
    finally
      sl.Free;
    end;
  except
    { on load failure keep defaults }
  end;
end;

procedure TAppConfig.Save;
var
  sl: TStringList;
  encrypted: TBytes;
  fs: TFileStream;
begin
  sl := TStringList.Create;
  try
    sl.Add('; AntiCheat Gateway config file (encrypted, do not edit manually)');
    sl.Add('[Gateway]');
    sl.Add('URL=' + FGatewayURL);
    sl.Add('RelayURL=' + FGatewayRelayURL);
    sl.Add('RelayURL2=' + FGatewayRelay2URL);
    { v2.0.6: 粘滞中转线路(毫秒整数) }
    sl.Add('RelayCacheURL=' + FRelayCacheURL);
    sl.Add('RelayCacheUntil=' + IntToStr(Round(FRelayCacheUntil * 86400000)));
    sl.Add('[Server]');
    sl.Add('ServerIP=' + FServerIP);
    sl.Add('Port=' + IntToStr(FListenPort));
    sl.Add('AutoStart=' + IntToStr(Ord(FAutoStart)));
    { v1.4.1 挑战应答强制开关(需网关+客户端插件都为v1.4.1以上再开启) }
    sl.Add('EnforceChallenge=' + IntToStr(Ord(FEnforceChallenge)));
    { v2.2.8: 界面字号缩放百分比 }
    sl.Add('UiFontScale=' + IntToStr(FUiFontScale));
    sl.Add('[Auth]');
    sl.Add('CDK=' + FCDK);
    sl.Add('MachineCode=' + FMachineCode);
    sl.Add('ExpireTime=' + FExpireTime);
    sl.Add('SigVersion=' + IntToStr(FSigVersion));
    sl.Add('Activated=' + IntToStr(Ord(FActivated)));
    sl.Add('AuthToken=' + FAuthToken);
    { v2.2 P0-1: 客户端部署令牌与轮换计数 }
    sl.Add('ClientToken=' + FClientToken);
    sl.Add('ClientTokenGen=' + IntToStr(FClientTokenGen));
    { v1.4 每客户HMAC密钥(激活时PHP签名响应下发, 用于请求/响应HMAC) }
    sl.Add('CustomerKey=' + FCustomerKey);
    { v1.4.1 动态信任公钥链(由pubkey_sync链式验签后收集) }
    sl.Add('PubKeyVersion=' + IntToStr(FPubKeyVersion));
    sl.Add('PubKeys=' + FPubKeys);

    { XOR encrypt }
    encrypted := EncryptText(sl.Text);

    fs := TFileStream.Create(FConfigPath, fmCreate);
    try
      { write magic header 'ACFG' }
      fs.WriteBuffer(CONFIG_MAGIC[0], Length(CONFIG_MAGIC));
      { write encrypted body }
      if Length(encrypted) > 0 then
        fs.WriteBuffer(encrypted[0], Length(encrypted));
    finally
      fs.Free;
    end;
  finally
    sl.Free;
  end;
end;

function QueryLocalTemplateVersion(const AFile: string): string;
var
  VerSize, Dummy: DWORD;
  Buf, TransPtr, VerStr: Pointer;
  TransLen, StrLen: UINT;
  Lang, Code: Word;
  SubBlock: string;
begin
  Result := '';
  if not FileExists(AFile) then Exit;
  VerSize := GetFileVersionInfoSize(PChar(AFile), Dummy);
  if VerSize = 0 then Exit;
  GetMem(Buf, VerSize);
  try
    if not GetFileVersionInfo(PChar(AFile), 0, VerSize, Buf) then Exit;
    if not VerQueryValue(Buf, '\VarFileInfo\Translation', TransPtr, TransLen) then Exit;
    if TransLen < 4 then Exit;
    Lang := PWord(TransPtr)^;
    Code := PWord(PByte(TransPtr) + 2)^;
    SubBlock := '\StringFileInfo\' + IntToHex(Lang, 4) + IntToHex(Code, 4) + '\FileVersion';
    if not VerQueryValue(Buf, PChar(SubBlock), VerStr, StrLen) then Exit;
    Result := Trim(string(PChar(VerStr)));
  finally
    FreeMem(Buf);
  end;
end;

function CompareVersionText(const A, B: string): Integer;
var
  I: Integer;
  SA, SB: string;
  IA, IB: Int64;
begin
  { 只摘数字: '2.2.2'->'222', '2.2.1'->'221'; 与 PHP 整数比较同规范 }
  SA := '';
  SB := '';
  for I := 1 to Length(A) do
    if CharInSet(A[I], ['0'..'9']) then SA := SA + A[I];
  for I := 1 to Length(B) do
    if CharInSet(B[I], ['0'..'9']) then SB := SB + B[I];
  IA := StrToInt64Def(SA, 0);
  IB := StrToInt64Def(SB, 0);
  if IA > IB then
    Result := 1
  else if IA < IB then
    Result := -1
  else
    Result := 0;
end;

initialization
  GConfig := nil;

finalization
  if GConfig <> nil then
    GConfig.Free;

end.


