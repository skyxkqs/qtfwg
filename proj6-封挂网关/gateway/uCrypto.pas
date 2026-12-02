unit uCrypto;

{-------------------------------------------------------------------------------
  v1.4 授权协议密码学原语 (Windows CNG, Win Vista+/Win2012 原生自带, 无外部依赖)
  - HMAC-SHA256             : 传输层请求/响应校验 (对应 PHP hash_hmac('sha256',...))
  - RSA-2048 PKCS#1 v1.5 验签: 激活结果验签 (对应 PHP openssl_sign(...,SHA256))
  - 公钥来源: PHP后台「签名密钥管理」页生成, Blob = base64( 2字节n长度(BE)+n+e )
    编译时粘贴进 EMBED_PUBKEY_B64; 或运行时放 license_pub.key 于 DLL 同目录
    (文件优先, 便于换钥不重编译)。
  设计前提: 私钥只在PHP服务器上, 公钥下发无密可签 —— 插件能确认"激活成功"
  来自真网关; 伪造响应/篡改过期时间/时钟回拨全部失效。
-------------------------------------------------------------------------------}

interface

uses
  System.SysUtils;

{ HMAC-SHA256 }
function HmacSha256(const Key, Data: TBytes): TBytes;
function HmacSha256Hex(const KeyStr, MsgStr: string): string;
function HmacSha256HexBytes(const Key: TBytes; const Msg: string): string;

{ v1.4.1 Hex → TBytes(customer_key 解码用) }
function HexToBytes(const HexStr: string): TBytes;

{ v1.5 SHA-256摘要(A2通道密钥派生用) }
function Sha256Digest(const Data: TBytes): TBytes;

{ v1.4.1 AES-256-CBC 传输加密(替代XOR混淆):
  Encrypt: 明文 -> [IV(16B)] + [密文](PKCS7填充), IV随机, 输出含IV前缀
  Decrypt: 输入前16字节为IV, 解密并去填充
  Key长度 = 32字节(AES-256); 任意长度报错 }
function Aes256CbcEncrypt(const Key, PlainText: TBytes): TBytes;
function Aes256CbcDecrypt(const Key, CipherText: TBytes): TBytes;

{ v1.5 R1混合信封原语:
  RandomBytes   - BCryptGenRandom 系统级随机字节(会话密钥/nonce生成)
  RsaEncryptOaep- 用最新信任公钥做 RSA-OAEP-SHA1 加密(只加密短会话密钥,
                  与 PHP openssl_private_decrypt OPENSSL_PKCS1_OAEP_PADDING 对应;
                  SHA1仅为openssl兼容性选择, OAEP填充下安全性充分)。
                  无可用公钥时返回空数组(调用方按失败处理) }
function RandomBytes(Count: Integer): TBytes;
function RsaEncryptOaep(const Plain: TBytes): TBytes;

{ v1.5 A2客户端通道原语(proj5插件↔封挂网关, 替代XOR/TRANSFER_KEY):
  通道密钥 K = SHA256('QS-AC-CHNL' + auth_token) —— 每部署唯一,
  与全局静态TRANSFER_KEY无关(后者已泄露作废)。
  信封 = 'A2:' + Base64(IV + AES256CBC(K, JSON)) + #10 + HMAC-SHA256hex(K, 信封Base64部分)
  EncA2Envelope : 明文JSON → 完整A2信封(随机IV)
  DecA2Envelope : A2信封 → 明文JSON(同时校验HMAC, 失败返回'')
  A2ChannelKey  : auth_token → 32字节通道密钥 }
function A2ChannelKey(const AuthToken: string): TBytes;
function EncA2Envelope(const Key: TBytes; const PlainJson: string): string;
function DecA2Envelope(const Key: TBytes; const Envelope: string): string;

{ RSA-SHA256 验签: Canonical 为被签原文, SigB64 为 base64 签名。
  返回 False = 验签失败或公钥不可用(调用方一律按拒绝处理) }
function RsaVerifySha256B64(const Canonical: string; const SigB64: string): Boolean;

{ 公钥是否已配置(常量已粘贴 或 存在license_pub.key 或 已动态注册) }
function CryptoPubKeyAvailable: Boolean;

{ 当前生效公钥来源(诊断日志用): 'file' / 'embed' / 'dynamic' / '(none)' }
function CryptoPubKeySource: string;

{ v1.4.1 多信任钥集:
  验签时按 Id 从大到小逐把尝试(新钥优先)。来源:
    id=0    license_pub.key 手动覆盖文件(最低优先, 调试/应急)
    id=1    EMBED_PUBKEY_B64 编译嵌入(信任根, 对应PHP manifest id=1)
    id>=2   pubkey_sync 下发的轮换公钥(每把由上一把私钥交叉签名, 调用方验链后注册) }
procedure RegisterPublicKey(Id: Integer; const BlobB64: string);
procedure RegisterPublicKeyRaw(Id: Integer; const Raw: TBytes);
function TrustedKeyCount: Integer;

implementation

uses
  Winapi.Windows, System.Classes, System.NetEncoding;

{ Delphi 10.4 未自带 Winapi.BCrypt 单元, 本地声明 bcrypt.dll 外部函数
  (Vista+ 系统自带, Win2012 完全支持) }
const
  BCRYPT_ALG_HANDLE_HMAC_FLAG = $00000008;
  BCRYPT_RSAPUBLIC_MAGIC      = $31415352;
  BCRYPT_RSAPUBLIC_BLOB       = 'RSAPUBLICBLOB';

type
  NTSTATUS = LongInt;

  BCRYPT_ALG_HANDLE  = THandle;
  BCRYPT_HASH_HANDLE = THandle;
  BCRYPT_KEY_HANDLE  = THandle;

  BCRYPT_PKCS1_PADDING_INFO = record
    pszAlgId: PWideChar;
  end;
  PBCRYPT_PKCS1_PADDING_INFO = ^BCRYPT_PKCS1_PADDING_INFO;

  { v2.0.2: OAEP填充信息实际是三字段结构(pszAlgId+pbLabel+cbLabel)。
    旧代码误用PKCS1单字段record, 后两个成员是未初始化栈垃圾,
    CNG读到非零pbLabel野指针时在bcryptPrimitives.dll里随机AV }
  BCRYPT_OAEP_PADDING_INFO = record
    pszAlgId: PWideChar;
    pbLabel: PByte;
    cbLabel: ULONG;
  end;

function BCryptOpenAlgorithmProvider(out phAlgorithm: BCRYPT_ALG_HANDLE;
  pszAlgId, pszImplementation: PWideChar; dwFlags: ULONG): NTSTATUS; stdcall;
  external 'bcrypt.dll';
function BCryptCloseAlgorithmProvider(hAlgorithm: BCRYPT_ALG_HANDLE;
  dwFlags: ULONG): NTSTATUS; stdcall; external 'bcrypt.dll';
function BCryptCreateHash(hAlgorithm: BCRYPT_ALG_HANDLE;
  out phHash: BCRYPT_HASH_HANDLE; pbHashObject: PByte; cbHashObject: ULONG;
  pbSecret: PByte; cbSecret: ULONG; dwFlags: ULONG): NTSTATUS; stdcall;
  external 'bcrypt.dll';
function BCryptDestroyHash(hHash: BCRYPT_HASH_HANDLE): NTSTATUS; stdcall;
  external 'bcrypt.dll';
function BCryptHashData(hHash: BCRYPT_HASH_HANDLE; pbInput: PByte;
  cbInput: ULONG; dwFlags: ULONG): NTSTATUS; stdcall; external 'bcrypt.dll';
function BCryptFinishHash(hHash: BCRYPT_HASH_HANDLE; pbOutput: PByte;
  cbOutput: ULONG; dwFlags: ULONG): NTSTATUS; stdcall; external 'bcrypt.dll';
function BCryptGetProperty(hObject: THandle; pszProperty: PWideChar;
  pbOutput: PByte; cbOutput: ULONG; pcbResult: PULONG; dwFlags: ULONG): NTSTATUS; stdcall;
  external 'bcrypt.dll';
function BCryptImportKeyPair(hAlgorithm: BCRYPT_ALG_HANDLE;
  hImportKey: BCRYPT_KEY_HANDLE; pszBlobType: PWideChar;
  out phKey: BCRYPT_KEY_HANDLE; pbInput: PByte; cbInput: ULONG;
  dwFlags: ULONG): NTSTATUS; stdcall; external 'bcrypt.dll';
function BCryptDestroyKey(hKey: BCRYPT_KEY_HANDLE): NTSTATUS; stdcall;
  external 'bcrypt.dll';
function BCryptVerifySignature(hKey: BCRYPT_KEY_HANDLE; pPaddingInfo: Pointer;
  pbHash: PByte; cbHash: ULONG; pbSignature: PByte; cbSignature: ULONG;
  dwFlags: ULONG): NTSTATUS; stdcall; external 'bcrypt.dll';
function BCryptGenerateSymmetricKey(hAlgorithm: BCRYPT_ALG_HANDLE;
  out phKey: BCRYPT_KEY_HANDLE; pbKeyObject: PByte; cbKeyObject: ULONG;
  pbSecret: PByte; cbSecret: ULONG; dwFlags: ULONG): NTSTATUS; stdcall;
  external 'bcrypt.dll';
function BCryptEncrypt(hKey: BCRYPT_KEY_HANDLE; pbInput: PByte; cbInput: ULONG;
  pPaddingInfo: Pointer; pbIV: PByte; cbIV: ULONG; pbOutput: PByte;
  cbOutput: ULONG; var pcbResult: ULONG; dwFlags: ULONG): NTSTATUS; stdcall;
  external 'bcrypt.dll';
function BCryptDecrypt(hKey: BCRYPT_KEY_HANDLE; pbInput: PByte; cbInput: ULONG;
  pPaddingInfo: Pointer; pbIV: PByte; cbIV: ULONG; pbOutput: PByte;
  cbOutput: ULONG; var pcbResult: ULONG; dwFlags: ULONG): NTSTATUS; stdcall;
  external 'bcrypt.dll';
function BCryptGenRandom(hAlgorithm: BCRYPT_ALG_HANDLE; pbBuffer: PByte;
  cbBuffer: ULONG; dwFlags: ULONG): NTSTATUS; stdcall; external 'bcrypt.dll';

const
  { 部署时从 PHP后台→签名密钥管理 页面复制的「公钥 Blob」(信任根 id=1) }
  {=============================================================================}
  { 【公钥已清空 —— 部署前必须重新填入】                                        }
  {=============================================================================}
  { 这里原本内嵌的是"授权签名验签公钥"(RSA-2048 公钥, CNG blob 的 Base64)。     }
  { 为源码交付安全, 原公钥内容已被清空, 当前为空字符串。                        }
  {                                                                             }
  { 公钥的来源(三选一, 按优先级):                                              }
  {   1) 运行时文件: 把公钥 Base64 写入 license_pub.key, 与 DLL 放同一目录。    }
  {      这条路径不需要重新编译, 换钥最方便, 优先级最高(id=0)。                 }
  {   2) 编译内嵌: 把 PHP 后台 后台 -> 签名密钥管理 页面复制的「公钥 Blob」      }
  {      粘贴到下面的 EMBED_PUBKEY_B64 字符串里再编译(id=1, 信任根)。          }
  {   3) pubkey_sync 运行时下发(id>=2): 由网关用上一把私钥交叉签名后下发,       }
  {      依赖 id=1 信任根存在才能验链, 所以 1)/2) 至少要配一个。                }
  {                                                                             }
  { 公钥为空时的行为(重要):                                                     }
  {   CryptoPubKeyAvailable 返回 False -> 插件退回"兼容模式", 即接受未签名     }
  {   的激活响应, 只写 WARNING 日志, 不中断授权流程。                          }
  {   => 也就是说: 不填公钥能跑, 但激活结果"无法验签", 任何人伪造一个激活      }
  {      响应都能通过。正式部署务必填入公钥。                                  }
  {                                                                             }
  { 私钥说明: 私钥( private.pem )绝不进客户端源码, 只保存在 PHP 网关服务器     }
  {   的 keys/ 目录(权限 0600), 由后台自动生成或手工放置。客户端只需要公钥。    }
  {   私钥泄露 = 授权体系失守, 必须立即在后台轮换密钥并重新分发插件。          }
  {=============================================================================}
  EMBED_PUBKEY_B64 = '';  { TODO: 部署时填入公钥 Base64(见上方说明), 留空=不验签 }

  BCRYPT_PAD_PKCS1 = $00000002;
  BCRYPT_PAD_OAEP  = $00000004;
  STATUS_SUCCESS   = NTSTATUS($00000000);
  BCRYPT_USE_SYSTEM_PREFERRED_RNG = $00000002;

type
  TTrustedKey = record
    Id: Integer;
    Blob: TBytes;
  end;

var
  g_Keys: TArray<TTrustedKey>;
  g_KeysLoaded: Boolean = False;
  g_LastKeySource: string = '(none)';

{ 读文本文件内容(去空白) }
function TrimFileB64(const FileName: string): string;
var
  SL: TStringList;
begin
  Result := '';
  SL := TStringList.Create;
  try
    SL.LoadFromFile(FileName);
    Result := Trim(SL.Text);
  finally
    SL.Free;
  end;
end;

{ PHP导出的原始Blob(base64解码后) = 2字节n长度(BE) + n + e,
  转成 CNG BCRYPT_RSAKEY_BLOB:
  magic(4) bitlen(4) cbPublicExp(4) cbModulus(4) cbPrime1(4) cbPrime2(4) + exp + modulus }
function BuildCngPublicBlob(const Raw: TBytes): TBytes;
var
  NLen, I, Bits: Integer;
  TopByte: Byte;
  Magic, BitLen, CBPublicExp, CBModulus, CBPrime1, CBPrime2: DWORD;
  P: Integer;
begin
  SetLength(Result, 0);
  if Length(Raw) < 2 + 32 + 3 then Exit;  { 至少: 2字节长度 + n(>=256bit) + e(3) }
  NLen := (Raw[0] shl 8) or Raw[1];
  if (NLen < 32) or (Length(Raw) < 2 + NLen + 3) then Exit;

  { modulus 顶部字节的前导零位数, 保证 bitlen 精确 }
  TopByte := Raw[2];
  Bits := 0;
  for I := 0 to 7 do
  begin
    if (TopByte and (Byte($80) shr I)) <> 0 then Break;
    Inc(Bits);
  end;

  CBPublicExp := Length(Raw) - 2 - NLen;
  CBModulus := DWORD(NLen);
  CBPrime1 := 0;
  CBPrime2 := 0;
  BitLen := DWORD(NLen * 8 - Bits);
  Magic := $31415352;  { BCRYPT_RSAPUBLIC_MAGIC }

  SetLength(Result, 24 + Integer(CBPublicExp) + Integer(CBModulus));
  Move(Magic, Result[0], 4);
  Move(BitLen, Result[4], 4);
  Move(CBPublicExp, Result[8], 4);
  Move(CBModulus, Result[12], 4);
  Move(CBPrime1, Result[16], 4);
  Move(CBPrime2, Result[20], 4);
  P := 24;
  Move(Raw[2 + NLen], Result[P], CBPublicExp);  { exp 在前 }
  Inc(P, Integer(CBPublicExp));
  Move(Raw[2], Result[P], CBModulus);           { modulus 在后 }
end;

procedure LoadPubKeyBlob;
var
  Dir, S: string;
  Raw: TBytes;
begin
  if g_KeysLoaded then Exit;
  g_KeysLoaded := True;

  { 1) 文件优先注册为 id=0(手动覆盖, 验签时最低优先 —— 新钥链注册后先试新钥) }
  try
    Dir := ExtractFilePath(GetModuleName(HInstance)) + 'license_pub.key';
    if FileExists(Dir) then
    begin
      S := TrimFileB64(Dir);
      if S <> '' then
      begin
        Raw := TNetEncoding.Base64.DecodeStringToBytes(S);
        if Length(BuildCngPublicBlob(Raw)) > 0 then
        begin
          RegisterPublicKeyRaw(0, Raw);
          g_LastKeySource := 'file';
        end;
      end;
    end;
  except
  end;

  { 2) 内嵌常量 = 信任根 id=1 }
  S := Trim(EMBED_PUBKEY_B64);
  if S <> '' then
  begin
    try
      Raw := TNetEncoding.Base64.DecodeStringToBytes(S);
      if Length(BuildCngPublicBlob(Raw)) > 0 then
      begin
        RegisterPublicKeyRaw(1, Raw);
        if g_LastKeySource = '(none)' then
          g_LastKeySource := 'embed';
      end;
    except
    end;
  end;

  if Length(g_Keys) = 0 then
    g_LastKeySource := '(none)';
end;

function TrustedKeyCount: Integer;
begin
  LoadPubKeyBlob;
  Result := Length(g_Keys);
end;

{ 按 Id 升序插入, 相同 Blob 去重 }
procedure RegisterPublicKeyRaw(Id: Integer; const Raw: TBytes);
var
  NewBlob: TBytes;
  I, P, Cmp: Integer;
begin
  NewBlob := BuildCngPublicBlob(Raw);
  if Length(NewBlob) = 0 then Exit;
  for I := 0 to High(g_Keys) do
    if (Length(g_Keys[I].Blob) = Length(NewBlob)) and
       CompareMem(g_Keys[I].Blob, NewBlob, Length(NewBlob)) then
      Exit;  { 已存在 }
  P := Length(g_Keys);
  SetLength(g_Keys, P + 1);
  for I := 0 to P - 1 do
  begin
    if g_Keys[I].Id > Id then
    begin
      { 腾位插入 }
      Cmp := P;
      while Cmp > I do
      begin
        g_Keys[Cmp] := g_Keys[Cmp - 1];
        Dec(Cmp);
      end;
      P := I;
      Break;
    end;
  end;
  g_Keys[P].Id := Id;
  g_Keys[P].Blob := NewBlob;
end;

procedure RegisterPublicKey(Id: Integer; const BlobB64: string);
var
  Raw: TBytes;
begin
  try
    Raw := TNetEncoding.Base64.DecodeStringToBytes(Trim(BlobB64));
  except
    Exit;
  end;
  RegisterPublicKeyRaw(Id, Raw);
  if Length(g_Keys) > 0 then
    g_LastKeySource := 'dynamic';
end;

{ ==================== SHA-256 / HMAC-SHA256 ==================== }

function Sha256Digest(const Data: TBytes): TBytes;
var
  hAlg: BCRYPT_ALG_HANDLE;
  hHash: BCRYPT_HASH_HANDLE;
  cbResult: ULONG;
  DigestLen: DWORD;
  r: NTSTATUS;
begin
  SetLength(Result, 0);
  r := BCryptOpenAlgorithmProvider(hAlg, 'SHA256', 'Microsoft Primitive Provider', 0);
  if r <> STATUS_SUCCESS then Exit;
  try
    hHash := 0;
    r := BCryptCreateHash(hAlg, hHash, nil, 0, nil, 0, 0);
    if r <> STATUS_SUCCESS then Exit;
    try
      if Length(Data) > 0 then
      begin
        r := BCryptHashData(hHash, PBYTE(Data), ULONG(Length(Data)), 0);
        if r <> STATUS_SUCCESS then Exit;
      end;
      cbResult := 0;
      DigestLen := 0;
      r := BCryptGetProperty(hAlg, 'HashDigestLength', @DigestLen, SizeOf(DigestLen), @cbResult, 0);
      if r <> STATUS_SUCCESS then Exit;
      SetLength(Result, Integer(DigestLen));
      FillChar(Result[0], Length(Result), 0);
      r := BCryptFinishHash(hHash, PBYTE(Result), DigestLen, 0);
      if r <> STATUS_SUCCESS then
        SetLength(Result, 0);
    finally
      if hHash <> 0 then
        BCryptDestroyHash(hHash);
    end;
  finally
    BCryptCloseAlgorithmProvider(hAlg, 0);
  end;
end;

function HmacSha256(const Key, Data: TBytes): TBytes;
var
  hAlg: BCRYPT_ALG_HANDLE;
  hHash: BCRYPT_HASH_HANDLE;
  cbResult: ULONG;
  DigestLen: DWORD;
  r: NTSTATUS;
begin
  SetLength(Result, 0);
  if Length(Key) = 0 then Exit;

  hAlg := 0;
  r := BCryptOpenAlgorithmProvider(hAlg, 'SHA256', 'Microsoft Primitive Provider',
         BCRYPT_ALG_HANDLE_HMAC_FLAG);
  if r <> STATUS_SUCCESS then Exit;
  try
    hHash := 0;
    r := BCryptCreateHash(hAlg, hHash, nil, 0, PBYTE(Key), ULONG(Length(Key)), 0);
    if r <> STATUS_SUCCESS then Exit;
    try
      if Length(Data) > 0 then
      begin
        r := BCryptHashData(hHash, PBYTE(Data), ULONG(Length(Data)), 0);
        if r <> STATUS_SUCCESS then Exit;
      end;
      cbResult := 0;
      DigestLen := 0;
      r := BCryptGetProperty(hAlg, 'HashDigestLength', @DigestLen, SizeOf(DigestLen), @cbResult, 0);
      if r <> STATUS_SUCCESS then Exit;
      SetLength(Result, Integer(DigestLen));
      FillChar(Result[0], Length(Result), 0);
      r := BCryptFinishHash(hHash, PBYTE(Result), DigestLen, 0);
      if r <> STATUS_SUCCESS then
        SetLength(Result, 0);
    finally
      if hHash <> 0 then
        BCryptDestroyHash(hHash);
    end;
  finally
    BCryptCloseAlgorithmProvider(hAlg, 0);
  end;
end;

function HmacSha256Hex(const KeyStr, MsgStr: string): string;
var
  Key, Data, Mac: TBytes;
  I: Integer;
begin
  Result := '';
  Key := TEncoding.UTF8.GetBytes(KeyStr);
  Data := TEncoding.UTF8.GetBytes(MsgStr);
  Mac := HmacSha256(Key, Data);
  for I := 0 to Length(Mac) - 1 do
    Result := Result + IntToHex(Mac[I], 2);
  Result := LowerCase(Result);
end;

{ v1.5: TBytes密钥版HMAC-hex(A2通道信封校验用) }
function HmacSha256HexBytes(const Key: TBytes; const Msg: string): string;
var
  Mac: TBytes;
  I: Integer;
begin
  Result := '';
  Mac := HmacSha256(Key, TEncoding.UTF8.GetBytes(Msg));
  for I := 0 to Length(Mac) - 1 do
    Result := Result + IntToHex(Mac[I], 2);
  Result := LowerCase(Result);
end;

function HexToBytes(const HexStr: string): TBytes;
var
  I: Integer;
begin
  SetLength(Result, Length(HexStr) div 2);
  for I := 0 to High(Result) do
    Result[I] := StrToIntDef('$' + Copy(HexStr, I * 2 + 1, 2), 0);
end;

{ ==================== RSA-SHA256 验签 ==================== }

function RsaVerifySha256B64(const Canonical: string; const SigB64: string): Boolean;
var
  hAlg: BCRYPT_ALG_HANDLE;
  hKey: BCRYPT_KEY_HANDLE;
  Data, Digest, Sig: TBytes;
  Info: BCRYPT_PKCS1_PADDING_INFO;
  r: NTSTATUS;
  I: Integer;

  function TryVerifyWith(const Blob: TBytes): Boolean;
  begin
    Result := False;
    if BCryptImportKeyPair(hAlg, 0, BCRYPT_RSAPUBLIC_BLOB, hKey,
         PBYTE(Blob), ULONG(Length(Blob)), 0) <> STATUS_SUCCESS then Exit;
    try
      r := BCryptVerifySignature(hKey, @Info, PBYTE(Digest), ULONG(Length(Digest)),
                                 PBYTE(Sig), ULONG(Length(Sig)), BCRYPT_PAD_PKCS1);
      Result := (r = STATUS_SUCCESS);
    finally
      if hKey <> 0 then
        BCryptDestroyKey(hKey);
    end;
  end;

begin
  Result := False;
  LoadPubKeyBlob;
  if Length(g_Keys) = 0 then Exit;            { 无任何信任公钥: 一律失败 }
  if Trim(SigB64) = '' then Exit;             { 网关未签名: 一律失败(关闭式) }

  try
    Data := TEncoding.UTF8.GetBytes(Canonical);
    Sig := TNetEncoding.Base64.DecodeStringToBytes(Trim(SigB64));
  except
    Exit;
  end;
  if Length(Sig) = 0 then Exit;

  { PKCS#1 v1.5 验签传的是消息的 SHA-256 摘要 (与 PHP openssl_sign 一致) }
  Digest := Sha256Digest(Data);
  if Length(Digest) = 0 then Exit;

  hAlg := 0;
  r := BCryptOpenAlgorithmProvider(hAlg, 'RSA', 'Microsoft Primitive Provider', 0);
  if r <> STATUS_SUCCESS then Exit;
  try
    Info.pszAlgId := 'SHA256';
    { Id 从大到小逐把尝试: 新钥(轮换链)优先, 兼容尚未轮换的旧响应 }
    for I := High(g_Keys) downto 0 do
      if TryVerifyWith(g_Keys[I].Blob) then
      begin
        Result := True;
        Exit;
      end;
  finally
    BCryptCloseAlgorithmProvider(hAlg, 0);
  end;
end;

function CryptoPubKeyAvailable: Boolean;
begin
  LoadPubKeyBlob;
  Result := Length(g_Keys) > 0;
end;

{ ==================== AES-256-CBC ==================== }

const
  BCRYPT_BLOCK_PADDING = $00000001;
  AES_BLOCK_SIZE = 16;

function Aes256CbcCrypt(const Key, Iv, Data: TBytes; Encrypt: Boolean): TBytes;
var
  hAlg: BCRYPT_ALG_HANDLE;
  hKey: BCRYPT_KEY_HANDLE;
  IvCopy: TBytes;   { CBC模式IV会被CNG原地修改, 拷贝一份 }
  cbResult: ULONG;
  r: NTSTATUS;
begin
  SetLength(Result, 0);
  if (Length(Key) <> 32) or (Length(Iv) <> AES_BLOCK_SIZE) then Exit;
  hAlg := 0;
  r := BCryptOpenAlgorithmProvider(hAlg, 'AES', 'Microsoft Primitive Provider', 0);
  if r <> STATUS_SUCCESS then Exit;
  try
    hKey := 0;
    r := BCryptGenerateSymmetricKey(hAlg, hKey, nil, 0,
           PByte(Key), ULONG(Length(Key)), 0);
    if r <> STATUS_SUCCESS then Exit;
    try
      IvCopy := Copy(Iv, 0, Length(Iv));
      if Encrypt then
      begin
        { 先查输出大小(含PKCS7填充) }
        cbResult := 0;
        r := BCryptEncrypt(hKey, PByte(Data), ULONG(Length(Data)), nil,
               PByte(IvCopy), ULONG(Length(IvCopy)), nil, 0, cbResult, BCRYPT_BLOCK_PADDING);
        if r <> STATUS_SUCCESS then Exit;
        SetLength(Result, Integer(cbResult));
        FillChar(Result[0], Length(Result), 0);
        r := BCryptEncrypt(hKey, PByte(Data), ULONG(Length(Data)), nil,
               PByte(IvCopy), ULONG(Length(IvCopy)), PByte(Result), cbResult, cbResult, BCRYPT_BLOCK_PADDING);
        if r <> STATUS_SUCCESS then
          SetLength(Result, 0);
      end
      else
      begin
        { 解密: 输出大小 <= 输入大小 }
        SetLength(Result, Length(Data));
        FillChar(Result[0], Length(Result), 0);
        r := BCryptDecrypt(hKey, PByte(Data), ULONG(Length(Data)), nil,
               PByte(IvCopy), ULONG(Length(IvCopy)), PByte(Result), ULONG(Length(Result)), cbResult, BCRYPT_BLOCK_PADDING);
        if r <> STATUS_SUCCESS then
          SetLength(Result, 0)
        else
          SetLength(Result, Integer(cbResult));
      end;
    finally
      if hKey <> 0 then
        BCryptDestroyKey(hKey);
    end;
  finally
    BCryptCloseAlgorithmProvider(hAlg, 0);
  end;
end;

{ 加密: 输出 = IV(16字节) + 密文(PKCS7填充), IV每次随机 }
function Aes256CbcEncrypt(const Key, PlainText: TBytes): TBytes;
var
  Iv: TBytes;
  CipherText: TBytes;
begin
  SetLength(Result, 0);
  if (Length(Key) <> 32) or (Length(PlainText) = 0) then Exit;
  { v2.0修复: IV改用BCryptGenRandom纯随机 —— 旧实现IV后8字节=密钥前8字节,
    且Seed(GetTickCount xor PID xor 长度)可预测, 直接泄露密钥一半材料 }
  Iv := RandomBytes(AES_BLOCK_SIZE);
  if Length(Iv) <> AES_BLOCK_SIZE then Exit;

  CipherText := Aes256CbcCrypt(Key, Iv, PlainText, True);
  if Length(CipherText) = 0 then Exit;

  { 输出 = IV + 密文 }
  SetLength(Result, AES_BLOCK_SIZE + Length(CipherText));
  Move(Iv[0], Result[0], AES_BLOCK_SIZE);
  Move(CipherText[0], Result[AES_BLOCK_SIZE], Length(CipherText));
end;

{ 解密: 输入前16字节为IV, 其余为密文 }
function Aes256CbcDecrypt(const Key, CipherText: TBytes): TBytes;
var
  Iv: TBytes;
  Data: TBytes;
begin
  SetLength(Result, 0);
  if Length(CipherText) <= AES_BLOCK_SIZE then Exit;
  Iv := Copy(CipherText, 0, AES_BLOCK_SIZE);
  Data := Copy(CipherText, AES_BLOCK_SIZE, Length(CipherText) - AES_BLOCK_SIZE);
  Result := Aes256CbcCrypt(Key, Iv, Data, False);
end;

function CryptoPubKeySource: string;
begin
  LoadPubKeyBlob;
  Result := g_LastKeySource + '/' + IntToStr(Length(g_Keys)) + 'keys';
end;

{ ==================== v1.5 R1混合信封原语 ==================== }

{ 系统级随机字节(BCryptGenRandom, 系统首选RNG, 无需算法句柄) }
function RandomBytes(Count: Integer): TBytes;
begin
  SetLength(Result, 0);
  if Count <= 0 then Exit;
  SetLength(Result, Count);
  if BCryptGenRandom(0, PByte(Result), ULONG(Count),
       BCRYPT_USE_SYSTEM_PREFERRED_RNG) <> STATUS_SUCCESS then
    SetLength(Result, 0);
end;

{ RSA-OAEP-SHA1公钥加密: 仅用于加密32字节会话密钥。
  用最高Id(最新)信任公钥; 无公钥/失败返回空数组 }
function RsaEncryptOaep(const Plain: TBytes): TBytes;
var
  hAlg: BCRYPT_ALG_HANDLE;
  hKey: BCRYPT_KEY_HANDLE;
  Info: BCRYPT_OAEP_PADDING_INFO;
  cbResult: ULONG;
  r: NTSTATUS;
begin
  SetLength(Result, 0);
  if (Length(Plain) = 0) or (Length(Plain) > 190) then Exit;
  LoadPubKeyBlob;
  if Length(g_Keys) = 0 then Exit;

  hAlg := 0;
  r := BCryptOpenAlgorithmProvider(hAlg, 'RSA', 'Microsoft Primitive Provider', 0);
  if r <> STATUS_SUCCESS then Exit;
  try
    hKey := 0;
    { 新钥优先: 轮换后旧响应验签仍兼容, 加密始终用最新钥 }
    if BCryptImportKeyPair(hAlg, 0, BCRYPT_RSAPUBLIC_BLOB, hKey,
         PByte(g_Keys[High(g_Keys)].Blob), ULONG(Length(g_Keys[High(g_Keys)].Blob)),
         0) <> STATUS_SUCCESS then
      Exit;
    try
      { v2.0.2: FillChar零初始化整个结构, pbLabel=nil/cbLabel=0 才是合法空Label }
      FillChar(Info, SizeOf(Info), 0);
      Info.pszAlgId := 'SHA1';
      cbResult := 0;
      r := BCryptEncrypt(hKey, PByte(Plain), ULONG(Length(Plain)), @Info,
             nil, 0, nil, 0, cbResult, BCRYPT_PAD_OAEP);
      if (r <> STATUS_SUCCESS) or (cbResult = 0) then Exit;
      SetLength(Result, cbResult);
      FillChar(Result[0], Length(Result), 0);
      r := BCryptEncrypt(hKey, PByte(Plain), ULONG(Length(Plain)), @Info,
             nil, 0, PByte(Result), ULONG(Length(Result)), cbResult,
             BCRYPT_PAD_OAEP);
      if r <> STATUS_SUCCESS then
        SetLength(Result, 0);
    finally
      if hKey <> 0 then
        BCryptDestroyKey(hKey);
    end;
  finally
    BCryptCloseAlgorithmProvider(hAlg, 0);
  end;
end;

{ ==================== v1.5 A2客户端通道 ==================== }

{ 通道密钥: SHA256('QS-AC-CHNL' + auth_token)。
  auth_token为打包时嵌入插件的每部署随机令牌, 泄漏的静态TRANSFER_KEY
  与本通道无关。token为空返回空数组(调用方按拒绝处理)。 }
function A2ChannelKey(const AuthToken: string): TBytes;
begin
  Result := Sha256Digest(TEncoding.UTF8.GetBytes('QS-AC-CHNL' + AuthToken));
  if Length(Result) <> 32 then
    SetLength(Result, 0);
end;

{ 明文JSON → A2信封: 'A2:' + Base64(IV+AES密文) + #10 + HMAChex }
function EncA2Envelope(const Key: TBytes; const PlainJson: string): string;
var
  Iv, Cipher, All: TBytes;
  Envelope: string;
begin
  Result := '';
  if Length(Key) <> 32 then Exit;
  Iv := RandomBytes(AES_BLOCK_SIZE);
  if Length(Iv) <> AES_BLOCK_SIZE then Exit;
  Cipher := Aes256CbcCrypt(Key, Iv, TEncoding.UTF8.GetBytes(PlainJson), True);
  if Length(Cipher) = 0 then Exit;
  { v2.0.5: IV+密文拼接为单一字节流后整体Base64编码(与客户端同款修复):
    分开编码再拼接会产生填充错位, 解码侧无法正确还原 }
  SetLength(All, AES_BLOCK_SIZE + Length(Cipher));
  Move(Iv[0], All[0], AES_BLOCK_SIZE);
  Move(Cipher[0], All[AES_BLOCK_SIZE], Length(Cipher));
  Envelope := 'A2:' + StringReplace(TNetEncoding.Base64.EncodeBytesToString(All), #13#10, '', [rfReplaceAll]);

  Result := Envelope + #10 + HmacSha256HexBytes(Key, Envelope);
end;

{ A2信封 → 明文JSON(HMAC校验失败返回'') }
function DecA2Envelope(const Key: TBytes; const Envelope: string): string;
var
  P: Integer;
  Body, Hmac, Expect: string;
  All: TBytes;
  Iv, Cipher, Plain: TBytes;
begin
  Result := '';
  if Length(Key) <> 32 then Exit;
  if Pos('A2:', Envelope) <> 1 then Exit;
  P := Pos(#10, Envelope);
  if P <= 4 then Exit;
  Body := Copy(Envelope, 1, P - 1);
  Hmac := LowerCase(Trim(Copy(Envelope, P + 1, MaxInt)));
  if Hmac = '' then Exit;
  if HmacSha256HexBytes(Key, Body) <> Hmac then Exit;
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

end.
