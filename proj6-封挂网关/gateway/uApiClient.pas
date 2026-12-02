unit uApiClient;

interface

uses
  Winapi.Windows, System.SysUtils, System.Classes, System.Net.HttpClient,
  System.JSON, System.NetEncoding, System.Generics.Collections,
  System.DateUtils, System.Hash, System.IOUtils, uConfig, uCrypto;

type
  TSignatureItem = class
  public
    ID: Integer;
    Name: string;
    SigType: string;
    Pattern: string;
    Action: string;
    Version: Integer;
  end;

  TApiResult = record
    Success: Boolean;
    Code: Integer;
    Msg: string;
    ExpireTime: string;
    SigVersion: Integer;
    CustomerKey: string;   { v1.4: 激活响应下发的每客户HMAC密钥(64hex) }
    Signatures: TList<TSignatureItem>;
  end;

  TLoaderVersion = record
    Found: Boolean;
    Version: string;
    FileURL: string;
    MD5: string;
    FileSize: Integer;
    ReleaseNote: string;
  end;

  { v1.4.1 在线更新检查结果(签名已在内部验证, HasUpdate=True 才可信) }
  TUpdateInfo = record
    HasUpdate: Boolean;
    Force: Boolean;        { PHP后台标记的强制更新 }
    Version: Integer;
    FileURL: string;
    MD5: string;
    FileSize: Int64;
    ReleaseNote: string;
    ServerReached: Boolean; { v2.0.2: True=服务器已明确应答(含"无更新");
                             False=网络失败/响应不可解析。区分"无需升级"与"网络不可达" }
  end;

  TDownloadProgressEvent = reference to procedure(Sender: TObject; BytesRead, TotalBytes: Int64);
  TApiClient = class
  private
    FGatewayURL: string;
    FGatewayRelayURL: string;   { v1.5 备用中转线路(空=禁用双线路) }
    FGatewayRelay2URL: string;  { v2.0.5 第三线路 国内中转兜底(封海外用户) }
    { v2.0.6: 粘滞记忆移至单元级全局 G_LastRelayURL/G_RelayUntil —— 网关大量
      调用点每次操作临时new实例, 实例字段粘滞随对象销毁而丢失, 形同虚设 }
    FCDK: string;
    FMachineCode: string;
    FCustomerKey: string;       { v1.4: 每客户HMAC密钥(64hex), 空=未持有走兼容模式 }
    FLastHttpStatus: Integer;   { 上次请求HTTP状态: 200=成功, -1=异常, -2=协议校验失败, 其他=HTTP错误码 }
    FLastHttpBody: string;      { 上次非200响应体(诊断用) }
    function MakeNonce: string;
  public
    { v1.5: R1混合信封统一POST(自动加ts/cdk/machine/auth块), 供窗体等调用方复用 }
    function PostApi(const Action: string; const JsonData: string): string;
    constructor Create(const AGatewayURL: string; const ARelayURL: string = ''; const ARelay2URL: string = '');
    destructor Destroy; override;
    function VerifyCDK(const CDK, MachineCode, ClientIP: string): TApiResult;
    function SyncSignatures(const CurrentVersion: Integer): TApiResult;
    function SyncWhitelist: TStringList;   { v3: 拉进程白名单(每行 name|md5|path, 小写), 调用方负责 Free }
    function CheckLoaderVersion: TLoaderVersion;
    function DownloadFile(const URL, SavePath: string): Boolean;
    function DownloadFileWithProgress(const URL, SavePath: string; OnProgress: TDownloadProgressEvent; ExpectedSize: Int64 = 0) : Boolean;
    procedure SetCredentials(const CDK, MachineCode: string);
    procedure LoadTrustedKeysFromConfig;
    function SyncPubKeys: Integer;
    function CheckUpdate(const Product: string; const CurrentVersion: Integer): TUpdateInfo;
    class function FileMD5(const Path: string): string;
    property GatewayURL: string read FGatewayURL write FGatewayURL;
    property GatewayRelayURL: string read FGatewayRelayURL write FGatewayRelayURL;
    property GatewayRelay2URL: string read FGatewayRelay2URL write FGatewayRelay2URL;
    { v1.4: 激活成功后由调用方从 Config.CustomerKey 设置, 后续请求携带HMAC鉴权块 }
    property CustomerKey: string read FCustomerKey write FCustomerKey;
    { v2.0.5: 上次请求失败诊断(升级检查失败时展示给UI与日志) }
    property LastHttpStatus: Integer read FLastHttpStatus;
    property LastHttpBody: string read FLastHttpBody;
  end;

implementation

var
  { v2.0.6: 三线路粘滞改单元级全局(跨实例共享, 与M2插件g_LastRelayURL行为一致);
    首次命中中转后10分钟内, 所有临时实例直达该中转, 不再每次从主线路重新试错 }
  G_LastRelayURL: string = '';
  G_RelayUntil: TDateTime = 0;

{ TApiClient }

constructor TApiClient.Create(const AGatewayURL: string; const ARelayURL: string; const ARelay2URL: string);
begin
  FGatewayURL := AGatewayURL;
  FGatewayRelayURL := ARelayURL;
  FGatewayRelay2URL := ARelay2URL;
  { v2.0.6: 从ini恢复粘滞线路(网关重启直接命中可用中转, 免启动三线路试错假死) }
  if (Config.RelayCacheURL <> '') and (Config.RelayCacheUntil > Now) then
  begin
    G_LastRelayURL := Config.RelayCacheURL;
    G_RelayUntil := Config.RelayCacheUntil;
  end;
  FCDK := '';
  FMachineCode := '';
end;

destructor TApiClient.Destroy;
begin
  inherited;
end;

procedure TApiClient.SetCredentials(const CDK, MachineCode: string);
begin
  FCDK := CDK;
  FMachineCode := MachineCode;
end;

{ 从ini恢复动态信任公钥链('id:blob;id:blob', 不含嵌入根钥id=1) }
procedure TApiClient.LoadTrustedKeysFromConfig;
var
  Pairs: TStringList;
  i, P: Integer;
  S: string;
begin
  if Trim(Config.PubKeys) = '' then Exit;
  Pairs := TStringList.Create;
  try
    Pairs.Delimiter := ';';
    Pairs.StrictDelimiter := True;
    Pairs.DelimitedText := Config.PubKeys;
    for i := 0 to Pairs.Count - 1 do
    begin
      S := Trim(Pairs[i]);
      P := Pos(':', S);
      if P <= 1 then Continue;
      RegisterPublicKey(StrToIntDef(Copy(S, 1, P - 1), 0), Copy(S, P + 1, MaxInt));
    end;
  finally
    Pairs.Free;
  end;
end;

{ 密钥链同步: 取回比本地新的公钥(每把由上一把私钥交叉签名), 沿链验签后
  注册并持久化 —— 轮换私钥后客户无需手工替换任何公钥文件。
  返回: 当前已信任的最大公钥版本; -1=通信失败 }
function TApiClient.SyncPubKeys: Integer;
var
  Json, Resp: string;
  JSONObj: TJSONObject;
  KeysArr: TJSONArray;
  Entry: TJSONValue;
  Id, MaxId: Integer;
  Blob, Sig, Canonical, Pair: string;
  Accepted: Boolean;
begin
  Result := Config.PubKeyVersion;
  Json := Format('{"version":%d}', [Config.PubKeyVersion]);
  Resp := PostApi('pubkey_sync', Json);
  if Resp = '' then
  begin
    Result := -1;
    Exit;
  end;
  JSONObj := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
  if JSONObj = nil then Exit;
  try
    if JSONObj.GetValue<Integer>('code', -1) <> 0 then Exit;
    KeysArr := JSONObj.GetValue<TJSONArray>('keys');
    if KeysArr = nil then Exit;
    MaxId := Config.PubKeyVersion;
    Accepted := False;
    for Entry in KeysArr do
    begin
      Id := Entry.GetValue<Integer>('id', 0);
      Blob := Entry.GetValue<string>('blob', '');
      Sig := Entry.GetValue<string>('sig', '');
      if (Id <= Config.PubKeyVersion) or (Blob = '') then Continue;
      { 链式验签: 用当前已信任钥集验证 —— 上一把签下一把, 根钥嵌在二进制里 }
      Canonical := 'PK1' + #10 + IntToStr(Id) + #10 + Blob;
      if not RsaVerifySha256B64(Canonical, Sig) then
      begin
        Result := -1;  { 链条断裂 = 伪造的钥, 不再继续 }
        Exit;
      end;
      RegisterPublicKey(Id, Blob);
      Pair := IntToStr(Id) + ':' + Blob;
      if Trim(Config.PubKeys) <> '' then
        Config.PubKeys := Config.PubKeys + ';' + Pair
      else
        Config.PubKeys := Pair;
      if Id > MaxId then MaxId := Id;
      Accepted := True;
    end;
    if Accepted then
    begin
      Config.PubKeyVersion := MaxId;
      Config.Save;
    end;
    Result := Config.PubKeyVersion;
  finally
    JSONObj.Free;
  end;
end;

function TApiClient.MakeNonce: string;
var
  B: TBytes;
  I: Integer;
begin
  { v2.0.1: BCryptGenRandom —— nonce用于防重放, 唯一性即安全;
    旧Random(LCG)可预测, 攻击者可预算下一nonce伪造新请求 }
  B := RandomBytes(16);
  if Length(B) = 16 then
  begin
    Result := '';
    for I := 0 to High(B) do
      Result := Result + IntToHex(B[I], 2);
  end
  else
  begin
    { CSPRNG不可用兜底(同MakeChallenge策略) }
    Result := IntToHex(GetTickCount, 8) + IntToHex(Random(MaxInt), 8) +
              IntToHex(Random(MaxInt), 8) + IntToHex(Random(MaxInt), 8);
  end;
  { v2.0.2: IntToHex输出大写, 而PHP端nonce正则只认小写([0-9a-f]) ——
    大写nonce 100%被拒, 这是auth failed的真正根因。统一转小写 }
  Result := LowerCase(Result);
end;

function TApiClient.PostApi(const Action: string; const JsonData: string): string;
var
  HttpClient: THTTPClient;
  Response: IHTTPResponse;
  PostData: TStringList;
  URL: string;
  Envelope: TJSONObject;
  AuthObj: TJSONObject;
  Parsed: TJSONValue;
  RawResp, RespEnvelope, RespHmac, ExpectHmac, AuthTs, Nonce, Enc: string;
  P: Integer;
  SentAuth: Boolean;
  K, AesPart, RsaPart, RespBytes: TBytes;
  URLs: array[0..2] of string;
  Idx: Integer;

  { 对单条线路POST, 成功(HTTP200且有响应体)返回True }
  function PostTo(const BaseURL: string): Boolean;
  begin
    Result := False;
    HttpClient := THTTPClient.Create;
    try
      { v2.0.6: 8000/8000 -> 3000/5000, UI线程同步请求下压低单线假死窗口;
        海外被墙线路3秒放弃, 三线最坏 8+8+8=24s(原48s) }
      HttpClient.ConnectionTimeout := 3000;
      HttpClient.ResponseTimeout := 5000;
      HttpClient.UserAgent := 'AntiCheatGateway/1.0';
      URL := BaseURL;
      if not URL.EndsWith('/') then URL := URL + '/';
      URL := URL + 'api.php?action=' + Action;
      PostData := TStringList.Create;
      try
        PostData.Add('data=' + Enc);
        try
          Response := HttpClient.Post(URL, PostData);
        except
          on E: Exception do
          begin
            FLastHttpStatus := -1;
            FLastHttpBody := E.ClassName + ': ' + E.Message;
            Exit;
          end;
        end;
        if Response.StatusCode = 200 then
        begin
          RawResp := Trim(Response.ContentAsString);
          Result := RawResp <> '';
        end
        else
        begin
          FLastHttpStatus := Response.StatusCode;
          FLastHttpBody := Trim(Response.ContentAsString);
        end;
      finally
        PostData.Free;
      end;
    finally
      HttpClient.Free;
    end;
  end;

begin
  Result := '';
  FLastHttpStatus := 0;
  FLastHttpBody := '';
  { Unified envelope: merge ts (+cdk/machine when set) into caller JSON.
    PHP gateway enforces ts on all actions, cdk on signatures/loader_version }
  Parsed := TJSONObject.ParseJSONValue(JsonData);
  if (Parsed <> nil) and (Parsed is TJSONObject) then
    Envelope := TJSONObject(Parsed)
  else
  begin
    Parsed.Free;
    Envelope := TJSONObject.Create;
  end;
  try
    if Envelope.GetValue('ts') = nil then
      Envelope.AddPair('ts', TJSONNumber.Create(Integer(DateTimeToUnix(Now, False))));
    if (FCDK <> '') and (Envelope.GetValue('cdk') = nil) then
      Envelope.AddPair('cdk', FCDK);
    if (FMachineCode <> '') and (Envelope.GetValue('machine') = nil) then
      Envelope.AddPair('machine', FMachineCode);

    { v1.4: 持有客户密钥时附带HMAC鉴权块。
      sig = HMAC(ts#10nonce#10cdk#10machine), 与PHP auth_verify_request_hmac 一致。
      服务端验过后响应追加一行HMAC(base64信封的校验值), 下方强制校验 }
    SentAuth := False;
    if (FCustomerKey <> '') and (FCDK <> '') then
    begin
      AuthTs := IntToStr(DateTimeToUnix(Now, False));
      Nonce := MakeNonce;
      AuthObj := TJSONObject.Create;
      AuthObj.AddPair('ts', TJSONNumber.Create(StrToInt64Def(AuthTs, 0)));
      AuthObj.AddPair('nonce', Nonce);
      AuthObj.AddPair('sig', HmacSha256Hex(FCustomerKey,
        AuthTs + #10 + Nonce + #10 + FCDK + #10 + FMachineCode));
      Envelope.AddPair('auth', AuthObj);
      SentAuth := True;
    end;

    { v1.5 R1混合信封: 随机会话密钥K + AES报文加密 + RSA-OAEP(K)。
      彻底淘汰XOR/TRANSFER_KEY共享密钥 }
    K := RandomBytes(32);
    if Length(K) <> 32 then
    begin
      FLastHttpStatus := -2;
      FLastHttpBody := 'session key generation failed';
      Exit;
    end;
    AesPart := Aes256CbcEncrypt(K, TEncoding.UTF8.GetBytes(Envelope.ToString));
    RsaPart := RsaEncryptOaep(K);
    if (Length(AesPart) = 0) or (Length(RsaPart) = 0) then
    begin
      FLastHttpStatus := -2;
      FLastHttpBody := 'R1 envelope build failed (no trusted pubkey?)';
      Exit;
    end;
    Enc := 'R1:' + TNetEncoding.Base64.EncodeBytesToString(AesPart);
    Enc := StringReplace(Enc, #13, '', [rfReplaceAll]);
    Enc := StringReplace(Enc, #10, '', [rfReplaceAll]);
    Enc := Enc + #10 + TNetEncoding.Base64.EncodeBytesToString(RsaPart);

    { v2.0.5 三线路: 主(HTTPS直连) -> 中转1(m2cj:81) -> 中转2(106国内IP兜底);
      任一中转成功后10分钟内粘住该中转 }
    if (G_RelayUntil > Now) and (G_LastRelayURL <> '') then
    begin
      URLs[0] := G_LastRelayURL;
      if SameText(G_LastRelayURL, FGatewayRelayURL) then
      begin
        URLs[1] := FGatewayURL;
        URLs[2] := FGatewayRelay2URL;
      end
      else
      begin
        URLs[1] := FGatewayURL;
        URLs[2] := FGatewayRelayURL;
      end;
    end
    else
    begin
      URLs[0] := FGatewayURL;
      URLs[1] := FGatewayRelayURL;
      URLs[2] := FGatewayRelay2URL;
    end;

    for Idx := 0 to 2 do
    begin
      if Trim(URLs[Idx]) = '' then Continue;
      if not PostTo(URLs[Idx]) then Continue;
      if not SameText(Trim(URLs[Idx]), Trim(FGatewayURL)) then
      begin
        G_LastRelayURL := Trim(URLs[Idx]);
        G_RelayUntil := Now + 10 / 1440;
        { v2.0.6: 粘滞线路落盘, 网关重启后免试错直接命中 }
        try
          Config.RelayCacheURL := G_LastRelayURL;
          Config.RelayCacheUntil := G_RelayUntil;
          Config.Save;
        except end;
      end
      else if G_LastRelayURL <> '' then
      begin
        { v2.0.6: 主线路已恢复, 清除粘滞避免主线恢复后仍绕行中转 }
        G_LastRelayURL := '';
        G_RelayUntil := 0;
        try
          Config.RelayCacheURL := '';
          Config.RelayCacheUntil := 0;
          Config.Save;
        except end;
      end;

      { 200: v1.5 响应 = 'R1:'+Base64(IV+AES密文) [\n hmac(64hex)]。
        带auth的请求强制校验hmac, 缺失=被降级/篡改, 拒绝 }
      P := Pos(#10, RawResp);
      if P > 0 then
      begin
        RespEnvelope := Copy(RawResp, 1, P - 1);
        RespHmac := Trim(Copy(RawResp, P + 1, MaxInt));
      end
      else
      begin
        RespEnvelope := RawResp;
        RespHmac := '';
        if SentAuth then
        begin
          FLastHttpStatus := -2;
          FLastHttpBody := 'auth downgrade rejected: response has no hmac';
          Exit;
        end;
      end;
      if SentAuth then
      begin
        ExpectHmac := HmacSha256Hex(FCustomerKey, RespEnvelope);
        if ExpectHmac <> LowerCase(RespHmac) then
        begin
          FLastHttpStatus := -2;
          FLastHttpBody := 'response hmac mismatch';
          Exit;
        end;
      end;
      if Pos('R1:', RespEnvelope) <> 1 then
      begin
        FLastHttpStatus := -2;
        FLastHttpBody := 'unsupported envelope (XOR removed)';
        Exit;
      end;
      try
        RespBytes := TNetEncoding.Base64.DecodeStringToBytes(Copy(RespEnvelope, 4, MaxInt));
        Result := TEncoding.UTF8.GetString(Aes256CbcDecrypt(K, RespBytes));
      except
        on E: Exception do
        begin
          FLastHttpStatus := -2;
          FLastHttpBody := 'response decrypt: ' + E.Message;
          Result := '';
        end;
      end;
      Exit;
    end;
  finally
    Envelope.Free;
  end;
end;

function TApiClient.VerifyCDK(const CDK, MachineCode, ClientIP: string): TApiResult;
var
  Json: string;
  Resp: string;
  JSONObj: TJSONObject;
  Code: Integer;
  SigB64, IssuedAt, Ts, CK, Canonical: string;
begin
  Result.Success := False;
  Result.Code := -1;
  Result.Msg := '';
  Result.ExpireTime := '';
  Result.SigVersion := 0;
  Result.CustomerKey := '';
  Result.Signatures := nil;

  JSONObj := TJSONObject.Create;
  try
    JSONObj.AddPair('cdk', CDK);
    JSONObj.AddPair('machine', MachineCode);
    JSONObj.AddPair('ip', ClientIP);
    Json := JSONObj.ToString;
  finally
    JSONObj.Free;
  end;

  Resp := PostApi('gateway_verify', Json);
  if Resp = '' then
  begin
    if FLastHttpStatus = -2 then
    begin
      { HTTP 200 但缺/错HMAC = 伪造或降级响应, 归入"验签失败"类(-3),
        调用方按关闭式处理 —— 与纯网络失败(-1)严格区分 }
      Result.Code := -3;
      Result.Msg := '响应校验失败(' + FLastHttpBody + ')';
    end
    else
      Result.Msg := '无法连接网关服务器';
    Exit;
  end;

  JSONObj := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
  if JSONObj = nil then
  begin
    Result.Msg := '网关响应解析失败';
    Exit;
  end;
  try
    Code := JSONObj.GetValue<Integer>('code', -1);
    Result.Code := Code;
    if Code = 0 then
    begin
      { v1.4 核心信任根: 激活结果必须带网关私钥签名。
        关闭式策略: 公钥已配置(编译嵌入或license_pub.key)时,
        无签名 = 假网关装旧版PHP, 一律拒绝; 验签失败同样拒绝。
        公钥未配置(未完成部署的测试构建)才走legacy放行并告警 }
      SigB64 := JSONObj.GetValue<string>('sig', '');
      IssuedAt := JSONObj.GetValue<string>('issued_at', '');
      Ts := JSONObj.GetValue<string>('ts', '');
      Result.ExpireTime := JSONObj.GetValue<string>('expire_time', '');
      if CryptoPubKeyAvailable then
      begin
        if SigB64 = '' then
        begin
          Result.Code := -3;
          Result.Msg := '激活响应未签名(假网关或PHP未升级), 已拒绝';
          Exit;
        end;
        Canonical := 'QS1' + #10 + CDK + #10 + MachineCode + #10 +
                     Result.ExpireTime + #10 + IssuedAt + #10 + Ts;
        if not RsaVerifySha256B64(Canonical, SigB64) then
        begin
          Result.Code := -3;
          Result.Msg := '激活签名验证失败(响应被篡改或假网关)';
          Exit;
        end;
      end
      else
        Result.Msg := '成功(警告: 公钥未配置, 跳过验签)';

      { 每客户HMAC密钥下发: 持久化由调用方写入Config }
      CK := JSONObj.GetValue<string>('ck', '');
      if Length(CK) = 64 then
        Result.CustomerKey := CK;

      Result.Success := True;
      Result.SigVersion := JSONObj.GetValue<Integer>('sig_version', 0);
      if Result.Msg = '' then
        Result.Msg := '成功';
    end
    else if Code = 2 then
    begin
      Result.Msg := '未授权: CDK无效或已过期';
    end
    else
    begin
      Result.Msg := JSONObj.GetValue<string>('msg', '验证失败');
    end;
  finally
    JSONObj.Free;
  end;
end;

function TApiClient.SyncSignatures(const CurrentVersion: Integer): TApiResult;
var
  Json: string;
  Resp: string;
  JSONObj: TJSONObject;
  JSONArr: TJSONArray;
  i: Integer;
  Item: TSignatureItem;
  Code: Integer;
  SdKey: TBytes;
  PlainSig: string;
  SigData: TJSONObject;
  SigFromEnc: Boolean;
begin
  Result.Success := False;
  Result.Code := -1;
  Result.Msg := '';
  Result.ExpireTime := '';
  Result.SigVersion := 0;
  Result.Signatures := TList<TSignatureItem>.Create;

  JSONObj := TJSONObject.Create;
  try
    JSONObj.AddPair('version', TJSONNumber.Create(CurrentVersion));
    JSONObj.AddPair('enc', TJSONNumber.Create(1));   { v2.1: 请求按CDK加密下发特征库 }
    Json := JSONObj.ToString;
  finally
    JSONObj.Free;
  end;
  Resp := PostApi('signatures', Json);
  if Resp = '' then
  begin
    Result.Msg := '无法连接网关服务器';
    Exit;
  end;

  JSONObj := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
  if JSONObj = nil then
  begin
    Result.Msg := '网关响应解析失败';
    Exit;
  end;
  try
    Code := JSONObj.GetValue<Integer>('code', -1);
    Result.Code := Code;
    if Code = 2 then
    begin
      Result.Msg := '未授权: CDK无效或已过期';
    end
    else if Code = 0 then
    begin
      Result.Success := True;
      Result.SigVersion := JSONObj.GetValue<Integer>('version', 0);
      { v2.1 按CDK加密下发: 响应含 enc -> 用 K=SHA256('QS-FEAT'+机器码+CDK) 解密
        得明文JSON(含signatures); 解不出 -> 特征库不可用(非本CDK) }
      SigFromEnc := False;
      if JSONObj.GetValue<string>('enc', '') <> '' then
      begin
        try
          SdKey := THashSHA2.GetHashBytes(
                    'QS-FEAT' + FMachineCode + FCDK);
          PlainSig := TEncoding.UTF8.GetString(
                        Aes256CbcDecrypt(SdKey,
                          TNetEncoding.Base64.DecodeStringToBytes(
                            JSONObj.GetValue<string>('enc', ''))));
          SigData := TJSONObject.ParseJSONValue(PlainSig) as TJSONObject;
          if SigData <> nil then
          begin
            SigFromEnc := True;
            SigData.Free; { 仅用于校验可解析; 实际取数仍从enc解密串再解析数组 }
          end;
        except
          SigFromEnc := False;
        end;
      end;
      if JSONObj.GetValue<Boolean>('updated', False) then
      begin
        if SigFromEnc then
        begin
          { 从解密明文中解析签名数组 }
          try
            SigData := TJSONObject.ParseJSONValue(PlainSig) as TJSONObject;
            if SigData <> nil then
            try
              JSONArr := SigData.GetValue<TJSONArray>('signatures');
              if JSONArr <> nil then
                for i := 0 to JSONArr.Count - 1 do
                begin
                  Item := TSignatureItem.Create;
                  Item.ID := JSONArr.Items[i].GetValue<Integer>('id', 0);
                  Item.Name := JSONArr.Items[i].GetValue<string>('name', '');
                  Item.SigType := JSONArr.Items[i].GetValue<string>('type', '');
                  Item.Pattern := JSONArr.Items[i].GetValue<string>('pattern', '');
                  Item.Action := JSONArr.Items[i].GetValue<string>('action', 'kick');
                  Item.Version := JSONArr.Items[i].GetValue<Integer>('version', 0);
                  Result.Signatures.Add(Item);
                end;
            finally
              SigData.Free;
            end;
          except
          end;
        end
        else
        begin
          JSONArr := JSONObj.GetValue<TJSONArray>('signatures');
          if JSONArr <> nil then
            for i := 0 to JSONArr.Count - 1 do
            begin
              Item := TSignatureItem.Create;
              Item.ID := JSONArr.Items[i].GetValue<Integer>('id', 0);
              Item.Name := JSONArr.Items[i].GetValue<string>('name', '');
              Item.SigType := JSONArr.Items[i].GetValue<string>('type', '');
              Item.Pattern := JSONArr.Items[i].GetValue<string>('pattern', '');
              Item.Action := JSONArr.Items[i].GetValue<string>('action', 'kick');
              Item.Version := JSONArr.Items[i].GetValue<Integer>('version', 0);
              Result.Signatures.Add(Item);
            end;
        end;
      end;
      Result.Msg := '同步成功';
    end
    else
    begin
      Result.Msg := JSONObj.GetValue<string>('msg', '同步失败');
    end;
  finally
    JSONObj.Free;
  end;
end;

class function TApiClient.FileMD5(const Path: string): string;
var
  Bytes: TBytes;
  Hash: THashMD5;
begin
  Result := '';
  try
    Bytes := TFile.ReadAllBytes(Path);
    Hash := THashMD5.Create;
    Hash.Update(Bytes);
    Result := LowerCase(Hash.HashAsString);
  except
  end;
end;

{ 在线更新检查: 服务端对 产品/版本/MD5/大小 出 RSA 签名 —— 更新包会被替换成
  可执行文件, 是最高信任交付; file_url 可以是HTTPS网盘直链, 但"装哪个文件"
  的指令必须由签名钉死, 否则中间人改指令+配MD5即可植入恶意程序。
  验签失败(或公钥未配置)一律 HasUpdate=False, 宁可不更新也不装未验证的二进制 }
function TApiClient.SyncWhitelist: TStringList;
var
  Resp: string;
  Root, Obj: TJSONObject;
  Arr: TJSONArray;
  i: Integer;
  S: string;
begin
  Result := TStringList.Create;
  try
    Resp := PostApi('process_whitelist', '{}');
    if Resp = '' then Exit;
    Root := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
    if Root = nil then Exit;
    try
      if Root.GetValue<Integer>('code', -1) <> 0 then Exit;
      Arr := Root.GetValue<TJSONArray>('whitelist');
      if Arr = nil then Exit;
      for i := 0 to Arr.Count - 1 do
      begin
        if not (Arr.Items[i] is TJSONObject) then Continue;
        Obj := Arr.Items[i] as TJSONObject;
        S := LowerCase(Trim(Obj.GetValue<string>('name', ''))) + '|' +
             LowerCase(Trim(Obj.GetValue<string>('md5', ''))) + '|' +
             LowerCase(Trim(Obj.GetValue<string>('path', ''))) + '|' +
             LowerCase(StringReplace(Trim(Obj.GetValue<string>('window_class', '')), '|', ' ', [rfReplaceAll])) + '|' +
             LowerCase(StringReplace(Trim(Obj.GetValue<string>('window_title', '')), '|', ' ', [rfReplaceAll])) + '|' +
             LowerCase(Trim(Obj.GetValue<string>('window_md5_utf8', ''))) + '|' +
             LowerCase(Trim(Obj.GetValue<string>('window_md5_gbk', '')));
        if S <> '||||||' then Result.Add(S);
      end;
    finally
      Root.Free;
    end;
  except
    { 网络异常: 返回空列表(网关侧不拦) }
  end;
end;

function TApiClient.CheckUpdate(const Product: string;
  const CurrentVersion: Integer): TUpdateInfo;
var
  Json, Resp: string;
  JSONObj: TJSONObject;
  Code: Integer;
  Sig, Canonical: string;
begin
    Result.HasUpdate := False;
    Result.Force := False;
    Result.Version := 0;
    Result.FileURL := '';
    Result.MD5 := '';
    Result.FileSize := 0;
    Result.ReleaseNote := '';
    Result.ServerReached := False;

    Json := Format('{"product":"%s","version":%d}',
      [Product, CurrentVersion]);
    Resp := PostApi('update_check', Json);
    if Resp = '' then
    begin
      { v2.0.5: 失败原因透传 —— status=-1网络异常/-2协议校验失败/其他=HTTP错误码 }
      Result.ReleaseNote := Format('请求失败(status=%d): %s',
        [FLastHttpStatus, Copy(FLastHttpBody, 1, 200)]);
      Exit;
    end;

    JSONObj := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
    if JSONObj = nil then
    begin
      Result.ReleaseNote := '响应非JSON: ' + Copy(Resp, 1, 120);
      Exit;
    end;
  try
      Code := JSONObj.GetValue<Integer>('code', -1);
      if Code <> 0 then
      begin
        { v2.0.5: PHP拒绝原因透传(如code=2未授权, msg里有详情) }
        Result.ReleaseNote := Format('服务器拒绝(code=%d): %s',
          [Code, JSONObj.GetValue<string>('msg', '')]);
        Exit;
      end;
      { v2.0.2: 到这里说明服务器已明确应答(哪怕答"无更新") }
      Result.ServerReached := True;
      if not JSONObj.GetValue<Boolean>('has_update', False) then Exit;

      Result.Force := JSONObj.GetValue<Boolean>('force', False);
      Result.Version := JSONObj.GetValue<Integer>('version', 0);
    Result.FileURL := JSONObj.GetValue<string>('file_url', '');
    Result.MD5 := LowerCase(JSONObj.GetValue<string>('md5', ''));
    Result.FileSize := JSONObj.GetValue<Integer>('file_size', 0);
    Result.ReleaseNote := JSONObj.GetValue<string>('release_note', '');
    Sig := JSONObj.GetValue<string>('sig', '');

    if (Result.Version <= CurrentVersion) or (Result.FileURL = '') or
       (Length(Result.MD5) <> 32) then
    begin
      Result.HasUpdate := False;
      Exit;
    end;

    if not CryptoPubKeyAvailable then
    begin
      Result.HasUpdate := False;   { 无法验证 = 不安装 }
      Result.ReleaseNote := '(公钥未配置, 更新被拒绝)';
      Exit;
    end;

    Canonical := 'UP1' + #10 + Product + #10 + IntToStr(Result.Version) +
                 #10 + Result.MD5 + #10 + IntToStr(Result.FileSize);
    if not RsaVerifySha256B64(Canonical, Sig) then
    begin
      Result.HasUpdate := False;   { 伪造/被篡改的更新指令 }
      Result.ReleaseNote := '(更新签名验证失败, 已拒绝)';
    end
    else
      Result.HasUpdate := True;
  finally
    JSONObj.Free;
  end;
end;

{-------------------------------------------------------------------------------}
{  Query GameLoader template version (called before packing plugin)             }
{-------------------------------------------------------------------------------}
function TApiClient.CheckLoaderVersion: TLoaderVersion;
var
  Resp: string;
  JSONObj: TJSONObject;
  Code: Integer;
  Sig, Canonical: string;
begin
  Result.Found := False;
  Result.Version := '';
  Result.FileURL := '';
  Result.MD5 := '';
  Result.FileSize := 0;
  Result.ReleaseNote := '';
  Resp := PostApi('loader_version', '{}');
  if Resp = '' then
  begin
    { v2.x: 失败原因透传(与CheckUpdate v2.0.5同款), 打包窗体日志可见,
      否则网络问题与鉴权问题都表现为"PHP未配置版本"误报 }
    Result.ReleaseNote := Format('请求失败(status=%d): %s',
      [FLastHttpStatus, Copy(FLastHttpBody, 1, 200)]);
    Exit;
  end;
  JSONObj := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
  if JSONObj = nil then
  begin
    Result.ReleaseNote := '响应非JSON: ' + Copy(Resp, 1, 120);
    Exit;
  end;
  try
    Code := JSONObj.GetValue<Integer>('code', -1);
    if Code = 2 then
    begin
      { v2.x: CDK未授权原因透传, 不再静默吞掉 }
      Result.ReleaseNote := '未授权(code=2): ' + JSONObj.GetValue<string>('msg', '');
    end
    else if Code = 0 then
    begin
      Result.Version := JSONObj.GetValue<string>('version', '');
      Result.MD5 := LowerCase(JSONObj.GetValue<string>('md5', ''));
      Result.FileURL := JSONObj.GetValue<string>('file_url', '');
      Result.FileSize := JSONObj.GetValue<Integer>('file_size', 0);
      Result.ReleaseNote := JSONObj.GetValue<string>('release_note', '');
      if (Result.MD5 = '') or (Result.FileURL = '') then
      begin
        Result.ReleaseNote := '服务器返回字段缺失(md5/file_url为空)';
        Exit;
      end;
      { v2.0: RSA验签(与CheckUpdate同款UP1规范) —— 模板DLL会原样打进
        所有分发的客户端插件, 只比对MD5不够: 中间人同时换掉下载文件和
        MD5即可种马; 验签通过才Found=True }
      Sig := JSONObj.GetValue<string>('sig', '');
      Canonical := 'UP1' + #10 + 'loader' + #10 + Result.Version +
                   #10 + Result.MD5 + #10 + IntToStr(Result.FileSize);
      if (Sig = '') or (not CryptoPubKeyAvailable) or
         (not RsaVerifySha256B64(Canonical, Sig)) then
      begin
        Result.Found := False;   { 无签名/公钥缺失/验签失败 = 拒绝使用 }
        Result.ReleaseNote := '(loader模板签名验证失败, 已拒绝)';
      end
      else
        Result.Found := True;
    end
    else
    begin
      { v2.x: 其他拒绝码(code=1 auth failed/服务异常等)原因透传 }
      Result.ReleaseNote := Format('服务器拒绝(code=%d): %s',
        [Code, JSONObj.GetValue<string>('msg', '')]);
    end;
  finally
    JSONObj.Free;
  end;
end;

{-------------------------------------------------------------------------------}
{  Simple file download                                                          }
{-------------------------------------------------------------------------------}
function TApiClient.DownloadFile(const URL, SavePath: string): Boolean;
var
  HttpClient: THTTPClient;
  Response: IHTTPResponse;
  fs: TFileStream;
begin
  Result := False;
  HttpClient := THTTPClient.Create;
  try
    { v1.0.2: 蓝奏云代理直链(lanzou.php)302到CDN, 必须跟随重定向+浏览器UA,
      否则CDN返回验证页导致MD5必然不符 }
    HttpClient.HandleRedirects := True;
    HttpClient.ConnectionTimeout := 30000;
    HttpClient.ResponseTimeout := 300000;
    HttpClient.UserAgent := 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)';
    try
      Response := HttpClient.Get(URL);
      if Response.StatusCode = 200 then
      begin
        fs := TFileStream.Create(SavePath, fmCreate);
        try
          fs.CopyFrom(Response.ContentStream, Response.ContentStream.Size);
          Result := True;
        finally
          fs.Free;
        end;
      end;
    except
    end;
  finally
    HttpClient.Free;
  end;
end;

type
  TProgressFileStream = class(TFileStream)
  private
    FOnProgress: TDownloadProgressEvent;
    FTotalBytes: Int64;
    FWrittenBytes: Int64;
  public
    constructor Create(const FileName: string; Mode: Word);
    function Write(const Buffer; Count: Longint): Longint; override;
    property OnProgress: TDownloadProgressEvent read FOnProgress write FOnProgress;
    property TotalBytes: Int64 read FTotalBytes write FTotalBytes;
  end;

constructor TProgressFileStream.Create(const FileName: string; Mode: Word);
begin
  inherited Create(FileName, Mode);
  FWrittenBytes := 0;
  FTotalBytes := 0;
end;

function TProgressFileStream.Write(const Buffer; Count: Longint): Longint;
begin
  Result := inherited Write(Buffer, Count);
  Inc(FWrittenBytes, Result);
  if Assigned(FOnProgress) and (FTotalBytes > 0) then
    FOnProgress(nil, FWrittenBytes, FTotalBytes);
end;

function TApiClient.DownloadFileWithProgress(const URL, SavePath: string; OnProgress: TDownloadProgressEvent; ExpectedSize: Int64 = 0): Boolean;
var
  HttpClient: THTTPClient;
  Response: IHTTPResponse;
  fs: TProgressFileStream;
begin
  Result := False;
  HttpClient := THTTPClient.Create;
  try
    { v1.0.2: 同DownloadFile——重定向+UA+超时(蓝奏云代理直链必需) }
    HttpClient.HandleRedirects := True;
    HttpClient.ConnectionTimeout := 30000;
    HttpClient.ResponseTimeout := 300000;
    HttpClient.UserAgent := 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)';
    try
      fs := TProgressFileStream.Create(SavePath, fmCreate);
      try
        fs.TotalBytes := ExpectedSize;  { 直接用后台预估值, 省掉HEAD请求避免蓝奏云代理等待 }
        { real GET, save to file }
        Response := HttpClient.Get(URL, fs);
        if Response.StatusCode = 200 then
        begin
          if fs.TotalBytes = 0 then
            fs.TotalBytes := fs.Size;
          if Assigned(OnProgress) then
            OnProgress(nil, fs.Size, fs.Size);
          Result := fs.Size > 0;
        end;
      finally
        fs.Free;
      end;
    except
    end;
  finally
    HttpClient.Free;
  end;
end;

end.
