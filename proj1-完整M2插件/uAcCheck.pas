unit uAcCheck;

{-------------------------------------------------------------------------------}
{  M2 插件反向校验线程:                                                          }
{  每 15 秒拉取封挂网关 /v1/m2/online 返回的"心跳新鲜"角色名单,                  }
{  与 M2 引擎 UserEngine.GetPlayerList 在线玩家做差集,                          }
{  连续 2 轮(30秒)都不在网关名单里的真实玩家, 调用 UserEngine.KickPlayer 踢下线  }
{  (登录30秒豁免 + 2轮累计 → 无插件玩家约60秒被踢)                             }
{                                                                               }
{  豁免(不踢):                                                                  }
{    - g_AcEnabled=False (用户在激活页关闭了封挂功能)                           }
{    - 未授权(g_IsAuthOK=False) / 区服名提取失败(g_ServerName='')               }
{    - Token未配置(g_AcToken='') → 视为未完成部署, 跳过                        }
{    - BaseObject.IsDummyObject=True 的假人                                     }
{    - BaseObject.GetPermission>0 的 GM/管理员                                  }
{    - PlayObject.IsOffLine=True 的离线挂机对象                                 }
{    - 登录不足 30 秒的新玩家(PlayObject.GetLogonTime)                          }
{                                                                               }
{  网关失败处理(按失败原因区分):                                                }
{    - 网关明确应答但拒绝(code!=0, 如Token错误) → 只告警, 本轮跳过, 永不踢人  }
{      (旧逻辑按空名单处理会累计踢全服 —— 中间人伪造一个拒绝响应就能           }
{       让全服掉线; 配置错误靠告警逼管理员修复, 不靠全服掉线来发现)            }
{    - 网关 HTTP 请求失败/超时/解析失败(网络故障):                             }
{        掉线未满 GATEWAY_DOWN_KICK_THRESHOLD(10) 轮 → 仅记日志, 本轮跳过不踢   }
{          (防止网关瞬时抖动/重启期间误杀全服)                                 }
{        掉线累计满 10 轮 → 进入"踢人模式": 以空名单跑校验,                   }
{          清理全服未受网关监管的在线玩家(GM/假人/离线挂机/新玩家仍豁免);       }
{          网关掉线期间裸连=可自由开挂, 玩家已因掉线断过一次, 须主动清场;       }
{          网关恢复(可达)后自动复位, 停止清场                                  }
{-------------------------------------------------------------------------------}

interface

procedure AcCheckStart;
procedure AcCheckStop;

implementation

uses
  Windows, SysUtils, Classes, System.DateUtils, System.StrUtils,
  System.Net.HttpClient, System.JSON, System.Generics.Collections,
  System.Net.URLClient,
  PluginTypeDef, PluginInterface, PluginDelphiUtils,
  uUtils, uAuthCore;

const
  { 周期常量(v1.4.1: 15s→30s, 降低后台线程触碰引擎对象的时间占比——
    SDK无主线程回调机制, 这是崩溃风险的当前缓解上限; 代价是无插件玩家
    踢出时间从约60秒延长到约90秒) }
  CHECK_INTERVAL_MS  = 30 * 1000;   { 每 30 秒一轮 }
  NEW_PLAYER_GRACE   = 30;          { 新玩家登录豁免秒数(客户端插件10~20秒内即可有心跳) }
  REQUIRED_STRIKES   = 2;           { 需连续 2 轮无心跳才踢(防网络抖动误杀) }
  HTTP_TIMEOUT_MS    = 5000;        { HTTP 超时 5 秒, 避免阻塞主线程 }
  GATEWAY_DOWN_KICK_THRESHOLD = 10; { 网关连续"不可达"轮数达此值 → 进入踢人模式(用户要求: 第10次轮询即开始踢) }

type
  TAcCheckThread = class(TThread)
  private
    { 每个角色名 → 连续无心跳轮数 }
    FStrikes: TDictionary<string, Integer>;
    FOnlineSet: TDictionary<string, Boolean>;
    FRejectCount: Integer;  { 网关连续拒绝次数(仅用于告警计数, 不影响踢人) }
    FGatewayDownCount: Integer;  { 网关连续"不可达"轮数; 满 GATEWAY_DOWN_KICK_THRESHOLD 后进入踢人模式 }
    procedure SendKickWarning(const PlayerName: string; PlayObj: _TPlayObject);
    function GetPlayerLogonAgeSec(const PlayerName: string;
      PlayObj: _TPlayObject): Integer;
    function FetchGatewayOnline(out Msg: string;
      out Responded: Boolean): Boolean;
    function NameInOnlineSet(const Name: string): Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create;
    destructor Destroy; override;
  end;

var
  g_CheckThread: TAcCheckThread;
  g_CheckLock: TRTLCriticalSection;

{ ===================== public 入口 ===================== }

procedure AcCheckStart;
begin
  EnterCriticalSection(g_CheckLock);
  try
    if g_CheckThread <> nil then Exit;
    g_CheckThread := TAcCheckThread.Create;
    g_CheckThread.FreeOnTerminate := False;
    g_CheckThread.Start;
  finally
    LeaveCriticalSection(g_CheckLock);
  end;
end;

procedure AcCheckStop;
var
  T: TAcCheckThread;
begin
  EnterCriticalSection(g_CheckLock);
  try
    T := g_CheckThread;
    g_CheckThread := nil;
  finally
    LeaveCriticalSection(g_CheckLock);
  end;
  if T <> nil then
  begin
    T.Terminate;
    { TThread.WaitFor 无超时重载, 改用内核对象等待最多 5 秒;
      超时说明线程仍卡在 HTTP/长 Sleep —— 放弃 Free
      (调用点在 UnInit/进程卸载, 避免释放运行中的线程导致崩溃) }
    if WaitForSingleObject(T.Handle, 5000) = WAIT_OBJECT_0 then
      T.Free;
  end;
end;

{ ===================== TAcCheckThread ===================== }

{ 引擎GBK AnsiString -> UnicodeString(与 AcGbk 互逆)。
  旧代码 string(AnsiString(Buf)) 依赖系统默认代码页, UTF-8 代码页下
  中文角色名会乱码(继而 KickPlayer 按乱码名找不到人, 踢人失效)。 }
function GbkToUS(const S: AnsiString): string;
var
  b: TBytes;
  i: Integer;
  Enc: TEncoding;
begin
  SetLength(b, Length(S));
  for i := 1 to Length(S) do
    b[i - 1] := Byte(S[i]);
  Enc := TEncoding.GetEncoding(936);
  try
    Result := Enc.GetString(b);
  finally
    Enc.Free;
  end;
end;

{ 从引擎 TStringList 取第 Index 行内容(角色名, GBK字节), 失败返回空。
  SDK GetItem 签名: (Strings, Index, Dest: PAnsiChar, var DestLen: DWORD) }
function AcStrListItem(List: _TStringList; Index: Integer): string;
var
  Buf: array[0..511] of AnsiChar;
  Len: DWORD;
begin
  Result := '';
  if (List = nil) or (not Assigned(g_AppFunc.StringList.GetItem)) then Exit;
  FillChar(Buf, SizeOf(Buf), 0);
  Len := SizeOf(Buf) - 1;
  try
    if g_AppFunc.StringList.GetItem(List, Index, Buf, Len) then
      Result := Trim(GbkToUS(AnsiString(Buf)));
  except
  end;
end;

constructor TAcCheckThread.Create;
begin
  inherited Create(True);
  FStrikes  := TDictionary<string, Integer>.Create;
  FOnlineSet := TDictionary<string, Boolean>.Create;
  FGatewayDownCount := 0;
end;

destructor TAcCheckThread.Destroy;
begin
  try
    FStrikes.Free;
    FOnlineSet.Free;
  except
  end;
  inherited;
end;

{ UnicodeString → GBK AnsiString(SysMsg是PAnsiChar接口, 中文须按GBK编码传输) }
function AcGbk(const S: string): AnsiString;
var
  b: TBytes;
  Enc: TEncoding;
begin
  Enc := TEncoding.GetEncoding(936);
  try
    b := Enc.GetBytes(S);
  finally
    Enc.Free;
  end;
  SetLength(Result, Length(b));
  if Length(b) > 0 then
    Move(b[0], Result[1], Length(b));
end;

{ 6 行系统检测警告(踢前提示, 中文, GBK编码) }
procedure TAcCheckThread.SendKickWarning(const PlayerName: string;
  PlayObj: _TPlayObject);
const
  LINES: array[0..5] of string = (
    '【系统检测】系统安全模块正在检测...',
    '【系统检测】请关闭所有第三方辅助工具。',
    '【系统检测】检测到异常！未收到反挂心跳。',
    '【系统检测】客户端反挂模块未运行。',
    '【系统检测】请加载反挂插件后重新登录游戏。',
    '【系统检测】您将被服务器断开连接。'
  );
var
  i: Integer;
begin
  if (PlayObj = nil) or (not Assigned(g_AppFunc.BaseObject.SysMsg)) then Exit;
  try
    for i := 0 to High(LINES) do
    begin
      { SysMsg(PlayObj, sMsg, FColor, BColor, MsgType)
        红 249 字, 黑 0 底, type=2 系统消息 }
      g_AppFunc.BaseObject.SysMsg(PlayObj, PAnsiChar(AcGbk(LINES[i])), 249, 0, 2);
    end;
  except
  end;
end;

{ 返回玩家已登录秒数, 失败(无 API/离线)返回 MAXINT 以豁免不明情况 }
function TAcCheckThread.GetPlayerLogonAgeSec(const PlayerName: string;
  PlayObj: _TPlayObject): Integer;
var
  ST: TSystemTime;
  LogonDT, NowDT: TDateTime;
begin
  Result := MAXINT;
  if PlayObj = nil then Exit;
  if not Assigned(g_AppFunc.Player.GetLogonTime) then Exit;
  FillChar(ST, SizeOf(ST), 0);
  try
    if not g_AppFunc.Player.GetLogonTime(PlayObj, @ST) then Exit;
  except
    Exit;
  end;
  try
    LogonDT := SystemTimeToDateTime(ST);
  except
    Exit;
  end;
  NowDT := Now;
  try
    Result := SecondsBetween(NowDT, LogonDT);
    if Result < 0 then Result := 0;
  except
    Result := MAXINT;
  end;
end;

{ 拉取网关在线名单并填入 FOnlineSet。
  返回: True=名单可用; False=失败(看 Responded):
    Responded=True  → 网关明确应答但拒绝(code!=0, 如Token错误),
                      属确定性配置错误, 调用方只告警并跳过本轮(永不踢人)
    Responded=False → 网络层失败(超时/无响应/解析失败),
                      调用方跳过本轮不踢, 防止网关宕机误杀全服 }
function TAcCheckThread.FetchGatewayOnline(out Msg: string;
  out Responded: Boolean): Boolean;
var
  HttpClient: THTTPClient;
  Response: IHTTPResponse;
  URL, Body, RespText, Token, SvrName: string;
  PostStream: TStringStream;
  JSONObj: TJSONObject;
  JSONArr: TJSONArray;
  Code, i: Integer;
  Name: string;
begin
  Result := False;
  Responded := False;
  Msg := '';
  FOnlineSet.Clear;

  SvrName := Trim(g_ServerName);
  if SvrName = '' then
  begin
    Msg := '跳过: 区服名为空(!Setup.txt提取失败)';
    Exit;
  end;

  { Token 直接使用 uAuthCore 全局变量 g_AcToken
    (MenuDemo.ini 已整体加密存储, 由 LoadAcConfig/激活页面维护, 不再读ini) }
  Token := Trim(g_AcToken);
  if Token = '' then
  begin
    Msg := '跳过: Token未配置(请在激活页面填写)';
    Exit;
  end;

  URL := 'http://' + Trim(g_AcGateway) + '/v1/m2/online';
  { v2.2.6: 随反查请求上报本服"封挂开关"状态 —— 网关据此回答客户端
    "本服封挂是否开启"(客户端不再走 @ZYAC 问 M2, 统一以网关为准)。
      ac_enabled : 1=开启 / 0=关闭 (= 激活页的 g_AcEnabled)
      ac_ver     : M2 插件版本, 网关日志/排查用
    ⚠ 必须随【每次】上报发送(不能只在变化时发): 网关侧状态有 90 秒有效期,
      超时即视为"未知", 客户端按【关闭】处理 —— 漏报会导致全服客户端停止工作。
      旧版 M2(2.2.5-) 不带此字段, 网关保持"未知", 天然向后兼容。 }
  Body := Format('{"server":"%s","token":"%s","ac_enabled":%s,"ac_ver":"%s"}',
    [EscapeJSON(SvrName), EscapeJSON(Token),
     IfThen(g_AcEnabled, '1', '0'), EscapeJSON(M2PLUGIN_VERSION_TEXT)]);

  HttpClient := THTTPClient.Create;
  PostStream := TStringStream.Create(Body, TEncoding.UTF8);
  JSONObj  := nil;
  try
    HttpClient.ConnectionTimeout := HTTP_TIMEOUT_MS;
    HttpClient.ResponseTimeout   := HTTP_TIMEOUT_MS;
    { 关键: 以UTF-8流 + application/json POST原始JSON。
      不能用TStringList——那会按表单方式URL编码(引号变%22),
      网关解析不出token字段, 永远返回invalid token(已实测验证)。
      注: D10.3的Post流式重载无ContentType参数, 需先设属性 }
    HttpClient.ContentType := 'application/json';
    try
      Response := HttpClient.Post(URL, PostStream);
    except
      on E: Exception do
      begin
        Msg := 'HTTP异常: ' + E.Message;
        Exit;
      end;
    end;
    if Response = nil then
    begin
      Msg := 'HTTP无响应';
      Exit;
    end;
    if Response.StatusCode <> 200 then
    begin
      Msg := Format('HTTP %d', [Response.StatusCode]);
      Exit;
    end;
    RespText := Trim(Response.ContentAsString(TEncoding.UTF8));
    if RespText = '' then
    begin
      Msg := 'HTTP响应空';
      Exit;
    end;

    JSONObj := TJSONObject.ParseJSONValue(RespText) as TJSONObject;
    if JSONObj = nil then
    begin
      Msg := 'JSON解析失败';
      Exit;
    end;
    Code := JSONObj.GetValue<Integer>('code', -1);
    { 解析出code = 网关已明确应答(哪怕拒绝), 网络层是通的 }
    Responded := True;
    if Code <> 0 then
    begin
      Msg := 'code=' + IntToStr(Code) + ' ' +
        JSONObj.GetValue<string>('msg', '');
      Exit;
    end;

    JSONArr := JSONObj.GetValue('online') as TJSONArray;
    if JSONArr = nil then
    begin
      Msg := 'online字段缺失';
      Exit;
    end;
    for i := 0 to JSONArr.Count - 1 do
    begin
      Name := JSONArr.Items[i].GetValue<string>('');
      if Trim(Name) <> '' then
        FOnlineSet.AddOrSetValue(Trim(Name), True);
    end;
    Result := True;
    Msg := Format('ok 心跳名单=%d人', [FOnlineSet.Count]);
  finally
    JSONObj.Free;
    PostStream.Free;
    HttpClient.Free;
  end;
end;

function TAcCheckThread.NameInOnlineSet(const Name: string): Boolean;
begin
  Result := FOnlineSet.ContainsKey(Trim(Name));
end;

procedure TAcCheckThread.Execute;
var
  PlayerList: _TStringList;
  i, Count, Perm, LogonAge, Strikes: Integer;
  NameUS: string;
  PlayObj: _TPlayObject;
  Hit: Boolean;
  GatewayMsg, LogLine: string;
  GatewayOK, GatewayResponded: Boolean;
  Keys: TArray<string>;
  K: string;
  Pip: string;
begin
  NameThreadForDebugging('AcCheckThread');
  { 启动前先休眠 10 秒, 避开 M2 启动高峰期 }
  Sleep(10000);

  while not Terminated do
  begin
    { 前置条件检查: 授权通过 + 功能开启 + 区服名已提取 }
    if (not g_IsAuthOK) or (not g_AcEnabled) or
       (Trim(g_ServerName) = '') then
    begin
      Sleep(CHECK_INTERVAL_MS);
      Continue;
    end;

    { v1.4.1 已检测到插件更新时, 每60秒在控制台重复提醒(防消息被顶替)
      v2.2.1: 版本号改用显示号(221 → 2.2.1) }
    if g_UpdateAvailable and
       (GetTickCount - g_LastRemindTick >= 60 * 1000) then
    begin
      g_LastRemindTick := GetTickCount;
      M2Log(Format('【更新】插件新版本 v%s 已自动下载, 重启M2服务后生效%s',
        [M2VerIntToText(g_UpdateVersion), IfThen(g_UpdateForce, '(强制更新)', '')]), True);
    end;

    try
      { 1) 拉取网关心跳名单
          - 成功 → 正常校验
          - 网关明确拒绝(Token错等配置错误) → 只告警, 本轮跳过, 永不踢人
          - 网络层失败(不可达) → 累计掉线轮数; 未满10轮跳过本轮不踢,
            满10轮进入"踢人模式", 以空名单清理全服未受监管玩家 }
      GatewayMsg := '';
      GatewayResponded := False;
      GatewayOK  := FetchGatewayOnline(GatewayMsg, GatewayResponded);
      WriteDebugLog('[AC] 网关查询: ' + GatewayMsg);
      if (not GatewayOK) and (not GatewayResponded) then
      begin
        { 网关网络层不可达(超时/无响应/解析失败): 累加掉线轮数 }
        Inc(FGatewayDownCount);
        if FGatewayDownCount < GATEWAY_DOWN_KICK_THRESHOLD then
        begin
          { 掉线未满阈值: 仅告警, 本轮跳过, 不踢人
            (防止网关瞬时抖动/重启期间误杀全服) }
          M2Log('[封挂] 网关不可达 (' + GatewayMsg +
                '), 本轮跳过校验, 不会踢人 (已掉线' +
                IntToStr(FGatewayDownCount) + '/' +
                IntToStr(GATEWAY_DOWN_KICK_THRESHOLD) + '轮)', True);
          Sleep(CHECK_INTERVAL_MS);
          Continue;
        end;
        { 掉线已满阈值: 进入"踢人模式"
          网关一直没恢复, 说明玩家只要没被网关监管就是裸连 ——
          不能让挂自由开。FOnlineSet 在 FetchGatewayOnline 里已被清空
          (=空名单), 直接落入下面步骤3, 所有未豁免的在线玩家会被当作
          "无心跳"累计 strike, 满 REQUIRED_STRIKES 轮后踢下线。
          (保留: 新玩家30s豁免 / GM / 假人 / 离线挂机豁免) }
        M2Log('[封挂] 网关已掉线满 ' + IntToStr(FGatewayDownCount) +
              ' 轮, 开始清理全服未受监管玩家(网关恢复后自动停止)', True);
        FRejectCount := 0;
        { 不 Continue: 往下走步骤2/3, 以空名单执行踢人 }
      end;
      if (not GatewayOK) and GatewayResponded then
      begin
        { 网关明确拒绝: 永远只告警不踢。旧逻辑按空名单继续累计踢全服,
          等于给中间人一个"伪造一个响应=踢掉全服"的攻击面 }
        FGatewayDownCount := 0;  { 网关网络可达(只是拒绝), 复位掉线计数 }
        Inc(FRejectCount);
        M2Log('[封挂][告警] 网关拒绝: ' + GatewayMsg +
              ' (连续' + IntToStr(FRejectCount) + '次) — 请检查Token! 本轮跳过校验, 不踢人', True);
        if FRejectCount mod 8 = 0 then
          M2Log('[封挂][告警] 网关持续被拒, 踢人校验已暂停; 修复配置后将自动恢复', True);
        Sleep(CHECK_INTERVAL_MS);
        Continue;
      end;
      FRejectCount := 0;
      FGatewayDownCount := 0;  { 网关恢复正常可达, 复位掉线计数, 停止踢人模式 }

      { 2) 取 M2 在线玩家列表
         v2.1.5: 与 uCruiseCmd 保持一致 —— GetPlayerList / StringList.Count 都可能
         对异常对象(假人/半断开玩家)抛AV。原来这两处没有兜底, 一旦抛异常就会直接
         打断整轮校验, 表现为 auth_debug.log 每30秒刷一条 "[AC] 校验轮异常",
         踢人逻辑完全失效。此处各自兜底, 并打印究竟是哪一处抛的, 保证单点失败
         不再拖垮整轮。 }
      PlayerList := nil;
      if Assigned(g_AppFunc.UserEngine.GetPlayerList) then
      try
        PlayerList := g_AppFunc.UserEngine.GetPlayerList();
      except
        on E: Exception do
        begin
          WriteDebugLog('[AC] UserEngine.GetPlayerList 异常: ' + E.Message);
          PlayerList := nil;
        end;
      end;
      if PlayerList = nil then
      begin
        WriteDebugLog('[AC] UserEngine.GetPlayerList 返回空');
        Sleep(CHECK_INTERVAL_MS);
        Continue;
      end;

      Count := 0;
      if Assigned(g_AppFunc.StringList.Count) then
      try
        Count := g_AppFunc.StringList.Count(PlayerList);
      except
        on E: Exception do
        begin
          WriteDebugLog('[AC] StringList.Count 异常: ' + E.Message);
          Count := 0;
        end;
      end;
      WriteDebugLog(Format('[AC] M2在线玩家=%d人, 网关心跳在线=%d人',
        [Count, FOnlineSet.Count]));

      { v3.0.6 整服零心跳保护: 网关明确应答但名单为空, 说明注册通道整体失效
        (网关刚重启/M2刚重启/玩家插件未跟上), 不是某个人作弊。此时若照常踢人,
        会把全服清空, 且被踢玩家重登后又去竞争注册, 形成踢人死循环。 }
      if (Count > 0) and (FOnlineSet.Count = 0) then
      begin
        M2Log('[封挂][告警] 网关心跳名单为空(M2在线' + IntToStr(Count) +
              '人), 判定为注册通道异常, 本轮不踢人', True);
        Sleep(CHECK_INTERVAL_MS);
        Continue;
      end;

      { 3) 逐个玩家校验 }
      for i := 0 to Count - 1 do
      begin
        if Terminated then Break;

        NameUS := AcStrListItem(PlayerList, i);
        if NameUS = '' then Continue;

        { 3a. 获取 Player 对象, 做豁免判定 }
        PlayObj := nil;
        if Assigned(g_AppFunc.UserEngine.GetPlayerByName) then
        begin
          try
            PlayObj := g_AppFunc.UserEngine.GetPlayerByName(
              PAnsiChar(AcGbk(NameUS)));
          except
            PlayObj := nil;
          end;
        end;

        { 假人(商城机器人) 不踢 }
        if (PlayObj <> nil) and Assigned(g_AppFunc.BaseObject.IsDummyObject) then
        begin
          try
            if g_AppFunc.BaseObject.IsDummyObject(PlayObj) then Continue;
          except
          end;
        end;

        { v3.0.6 假人补充豁免: 引擎 IsDummyObject 对"机器人/挂机假人"可能返回
          False, 这类对象没有真实 RunGate 连接, IP 为空或本机; 真实玩家一定有
          远端 IP。假人被当成无心跳踢掉会让假人系统反复重建, 刷屏且伤在线数 }
        if PlayObj <> nil then
        begin
          try
            Pip := Trim(string(PlayObject_GetIPAddr(PlayObj)));
            if (Pip = '') or (Pip = '0.0.0.0') or (Pip = '127.0.0.1') or
               (Pip = '::1') or (Pip = '0:0:0:0:0:0:0:1') then Continue;
          except
          end;
        end;

        { GM / 权限>0 不踢 }
        if (PlayObj <> nil) and Assigned(g_AppFunc.BaseObject.GetPermission) then
        begin
          try
            Perm := g_AppFunc.BaseObject.GetPermission(PlayObj);
            if Perm > 0 then Continue;
          except
          end;
        end;

        { 离线挂机对象 不踢 }
        if (PlayObj <> nil) and Assigned(g_AppFunc.Player.IsOffLine) then
        begin
          try
            if g_AppFunc.Player.IsOffLine(PlayObj) then Continue;
          except
          end;
        end;

        { 登录不足 30 秒的新玩家 不踢 }
        LogonAge := GetPlayerLogonAgeSec(NameUS, PlayObj);
        if LogonAge < NEW_PLAYER_GRACE then Continue;

        { 3b. 心跳比对 }
        Hit := NameInOnlineSet(NameUS);
        if Hit then
        begin
          { 心跳存在 → 清除其 strike(若之前有) }
          if FStrikes.ContainsKey(NameUS) then
            FStrikes.Remove(NameUS);
        end
        else
        begin
          { 心跳缺失 → 累计 strike }
          if not FStrikes.TryGetValue(NameUS, Strikes) then
            Strikes := 0;
          Inc(Strikes);
          FStrikes.AddOrSetValue(NameUS, Strikes);
          WriteDebugLog(Format('[AC] 无心跳 角色=%s 累计=%d/2',
            [NameUS, Strikes]));

          if Strikes >= REQUIRED_STRIKES then
          begin
            { 连续 2 轮缺失 → 踢人 }
            SendKickWarning(NameUS, PlayObj);
            { 警告后给客户端 1 秒显示时间再断开 }
            Sleep(1000);
            if Assigned(g_AppFunc.UserEngine.KickPlayer) then
            try
              g_AppFunc.UserEngine.KickPlayer(PAnsiChar(AcGbk(NameUS)));
              LogLine := Format('[封挂] 已踢 %s (连续%d轮无心跳)',
                [NameUS, Strikes]);
              M2Log(LogLine, True);
              WriteDebugLog('[AC] ' + LogLine);
            except
              on E: Exception do
                WriteDebugLog('[AC] KickPlayer 异常: ' + NameUS + ' ' + E.Message);
            end;
            { 踢后从 strike 表移除, 避免下轮重复判 }
            FStrikes.Remove(NameUS);
          end;
        end;
      end;

      { 4) 清理 strike 里 M2 已经下线的玩家残留:
           FStrikes 里记录的是"上轮缺心跳的人", 这轮 M2 的 PlayerList 里
           已经不存在 = 该玩家正常下线(退出游戏), 该把它的 strike 清掉,
           否则下次同名角色再登录时会带着历史 strike 导致误踢。 }
      Keys := FStrikes.Keys.ToArray;
      for K in Keys do
      begin
        if Terminated then Break;
        PlayObj := nil;
        if Assigned(g_AppFunc.UserEngine.GetPlayerByName) then
        try
          PlayObj := g_AppFunc.UserEngine.GetPlayerByName(
            PAnsiChar(AcGbk(K)));
        except
          PlayObj := nil;
        end;
        if PlayObj = nil then
          FStrikes.Remove(K);
      end;
    except
      on E: Exception do
        WriteDebugLog('[AC] 校验轮异常: ' + E.Message);
    end;

    if not Terminated then
      Sleep(CHECK_INTERVAL_MS);
  end;
end;

initialization
  InitializeCriticalSection(g_CheckLock);
  g_CheckThread := nil;

finalization
  AcCheckStop;
  DeleteCriticalSection(g_CheckLock);

end.
