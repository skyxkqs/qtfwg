unit uUtils;

{-------------------------------------------------------------------------------}
{  通用工具单元                                                                  }
{  日志 / IP / 日期解析 / 参数解析 / JSON转义                                    }
{-------------------------------------------------------------------------------}

interface

uses
  Windows, Winapi.Winsock2, SysUtils, Classes, System.Net.HttpClient,
  PluginTypeDef, PluginInterface, PluginDelphiUtils;

var
  g_LogLock: TRTLCriticalSection;
  GbkEncoding: TEncoding;  { 类级GBK编码缓存(AnsiEncodeGbk用) }

procedure WriteDebugLog(const LogText: string);
procedure M2Log(const Msg: string; IsError: Boolean = False);
procedure M2LogDebug(const Msg: string; IsError: Boolean = False);
{ UnicodeString -> GBK 字节流的 AnsiString。
  M2 控制台(MainOutMessage)/游戏内消息(SysMsg)按 GBK 字节流解释 PAnsiChar;
  直接 AnsiString(S) 转换依赖系统默认代码页, 服务器进程在 UTF-8 代码页
  (ActiveCP=65001)下中文必乱码。所有发往引擎的中文 AnsiString 都应经此转换。 }
function AnsiEncodeGbk(const S: string): AnsiString;
{ GBK 字节流的 AnsiString -> UnicodeString(与 AnsiEncodeGbk 互逆)。
  引擎侧来的角色名/账号是 GBK 字节, 直接 string(AnsiString) 依赖系统默认
  代码页, UTF-8 代码页下中文会变成不可逆乱码(踢人按名查找随之失效)。 }
function GbkDecodeStr(const S: AnsiString): string;
function GetLocalIPAddress: string;
function GetPublicIPAddress: string;
function TryParseAuthDate(const S: string; out DT: TDateTime): Boolean;
function FormatAuthDate(DT: TDateTime): string;
function ParseSignedCount(sParam01: AnsiString; nParam01, nParam02: Integer): Integer;
function EscapeJSON(const S: string): string;

implementation

{ 两级日志:
  M2Log     — 常规运营信息(插件加载/授权状态/激活提示/安全警告),
              始终输出到M2控制台(MainOutMessage) + auth_debug.log
  M2LogDebug— 调试细节(逐条脚本命令处理: SENDMSG参数/MAPMOVE/扣除异常等),
              默认关闭; 排查脚本问题时取消下一行注释后重编译 }
// {$DEFINE M2_DEBUG_ENABLED} // v2.0.31: 巡航调试日志已关闭(排查完毕); 需要时去掉注释重编  -- v2.0.36: 真正关闭(之前只加了行尾说明, DEFINE仍生效, ZYAUTOPLAY日志一直输出)

uses
  uStrCrypt;

const
  AUTH_DATE_FMT = 'yyyy-mm-dd hh:nn:ss';

procedure WriteDebugLog(const LogText: string);
var
  LogFile: string;
  LogName: AnsiString;
  fs: TFileStream;
  Line: AnsiString;
  b, Head, Body: TBytes;
  i: Integer;
begin
  EnterCriticalSection(g_LogLock);
  try
    LogName := DecStr([$73, $41, $22, $10, $C5, $D8, $BB, $92, $67, $53, $78, $14, $F5, $DB]);
    LogFile := ExtractFilePath(GetModuleName(HInstance)) + string(LogName);
    { v1.0.2 日志编码修复 —— 三层根因全部消除:
      1) 编译期污染(主因): 源码UTF-8无BOM + 编译机ACP=936, Delphi按GBK解读
         UTF-8字节, 中文字面量在DLL内即为乱码; 源文件已补BOM修复。
      2) 写入编码不确定: 旧版TextFile/Writeln按M2进程ANSI代码页转换,
         ACP=936写GBK/ACP=65001写UTF-8, 同一DLL在不同服务器产出不同编码
         的日志; 现统一显式GBK(AnsiEncodeGbk), 与M2控制台/MainOutMessage
         的GBK字节流生态完全一致, 中文Windows任意默认工具直接可读。
      3) UTF-8 BOM残留: 旧版写BOM(EF BB BF)供查看器识别, GBK查看器反而
         把BOM显示为"锘?"; 本版GBK无BOM, 检测到旧BOM即摘除。
      旧日志文件中的乱码内容(编译期已污染的字面量)无法事后修复, 建议删除。 }
    Line := AnsiEncodeGbk(FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) +
      ' | ' + LogText) + #13#10;
    SetLength(b, Length(Line));
    for i := 1 to Length(Line) do
      b[i - 1] := Byte(Line[i]);
    try
      if FileExists(LogFile) then
      begin
        fs := TFileStream.Create(LogFile, fmOpenReadWrite or fmShareDenyWrite);
        try
          if fs.Size >= 3 then
          begin
            SetLength(Head, 3);
            fs.ReadBuffer(Head[0], 3);
            if (Head[0] = $EF) and (Head[1] = $BB) and (Head[2] = $BF) then
            begin
              { 摘除旧UTF-8 BOM: 余下字节整体前移3, 尾部截断 }
              SetLength(Body, fs.Size - 3);
              if Length(Body) > 0 then
                fs.ReadBuffer(Body[0], Length(Body));
              fs.Seek(0, soFromBeginning);
              if Length(Body) > 0 then
                fs.WriteBuffer(Body[0], Length(Body));
              fs.Size := Length(Body);
            end;
          end;
          fs.Seek(0, soFromEnd);
          { v2.0.5f: 日志轮转 -- 超过2MB时自动备份+新建, 防止无限膨胀 }
          if fs.Size > 2097152 then
          begin
            fs.Free;
            try
              if FileExists(ChangeFileExt(LogFile, '.bak.log')) then
                DeleteFile(ChangeFileExt(LogFile, '.bak.log'));
              RenameFile(LogFile, ChangeFileExt(LogFile, '.bak.log'));
            except end;
            fs := TFileStream.Create(LogFile, fmCreate);
          end;
          fs.WriteBuffer(b[0], Length(b));
        finally
          fs.Free;
        end;
      end
      else
      begin
        fs := TFileStream.Create(LogFile, fmCreate);
        try
          fs.WriteBuffer(b[0], Length(b));
        finally
          fs.Free;
        end;
      end;
    except
      { 日志写入失败不影响主流程 }
    end;
  finally
    LeaveCriticalSection(g_LogLock);
  end;
end;

{ 常规运营信息: 始终输出(加载/授权/激活/安全警告) }
procedure M2Log(const Msg: string; IsError: Boolean = False);
begin
  WriteDebugLog('[M2] ' + Msg + ' [ERR=' + BoolToStr(IsError, True) + ']');
  try
    g_AppFunc.M2Engine.MainOutMessage(
      PAnsiChar(AnsiEncodeGbk(Msg)), IsError);
  except
  end;
end;

function AnsiEncodeGbk(const S: string): AnsiString;
var
  b: TBytes;
  i: Integer;
begin
  { GetEncoding(936) 每次返回新实例且需 Free, 类级缓存避免高频路径泄漏 }
  if GbkEncoding = nil then
    GbkEncoding := TEncoding.GetEncoding(936);
  b := GbkEncoding.GetBytes(S);
  SetLength(Result, Length(b));
  for i := 0 to High(b) do
    Result[i + 1] := AnsiChar(b[i]);
end;

function GbkDecodeStr(const S: AnsiString): string;
var
  b: TBytes;
  i: Integer;
begin
  if S = '' then Exit('');
  if GbkEncoding = nil then
    GbkEncoding := TEncoding.GetEncoding(936);
  SetLength(b, Length(S));
  for i := 1 to Length(S) do
    b[i - 1] := Byte(S[i]);
  Result := GbkEncoding.GetString(b);
end;

{ 调试细节: 仅M2_DEBUG_ENABLED定义时输出(逐条命令处理日志) }
procedure M2LogDebug(const Msg: string; IsError: Boolean = False);
begin
  {$IFDEF M2_DEBUG_ENABLED}
  M2Log(Msg, IsError);
  {$ENDIF}
end;

function GetLocalIPAddress: string;
var
  WSAData: TWSAData;
  HostEnt: PHostEnt;
  Buf: array[0..255] of AnsiChar;
  InAddr: TInAddr;
  pAddr: PAnsiChar;
begin
  Result := '127.0.0.1';
  if WSAStartup(MAKEWORD(2, 2), WSAData) = 0 then
  begin
    try
      if gethostname(Buf, SizeOf(Buf)) = 0 then
      begin
        HostEnt := gethostbyname(Buf);
        if (HostEnt <> nil) and (HostEnt.h_addr_list <> nil) then
        begin
          pAddr := HostEnt.h_addr_list^;
          if pAddr <> nil then
          begin
            Move(pAddr^, InAddr.S_addr, 4);
            Result := string(inet_ntoa(InAddr));
          end;
        end;
      end;
    finally
      WSACleanup;
    end;
  end;
end;

function GetPublicIPAddress: string;
var
  HttpClient: THTTPClient;
  Response: IHTTPResponse;
  S: string;
begin
  Result := '';
  HttpClient := THTTPClient.Create;
  try
    HttpClient.ConnectionTimeout := 3000;
    HttpClient.ResponseTimeout := 3000;
    { 国内服务1: 3322.org }
    try
      Response := HttpClient.Get('http://members.3322.org/dyndns/getip');
      if Response.StatusCode = 200 then
      begin
        S := Trim(Response.ContentAsString);
        if (S <> '') and (Pos('.', S) > 0) then
        begin
          Result := S;
          Exit;
        end;
      end;
    except
    end;
    { 国内服务2: ipip.net }
    try
      Response := HttpClient.Get('https://myip.ipip.net/');
      if Response.StatusCode = 200 then
      begin
        S := Response.ContentAsString;
        if Pos('当前 IP：', S) > 0 then
        begin
          Delete(S, 1, Pos('当前 IP：', S) + Length('当前 IP：') - 1);
          if Pos(' ', S) > 0 then
            S := Copy(S, 1, Pos(' ', S) - 1);
          S := Trim(S);
          if (S <> '') and (Pos('.', S) > 0) then
          begin
            Result := S;
            Exit;
          end;
        end;
      end;
    except
    end;
  finally
    HttpClient.Free;
  end;
end;

function FormatAuthDate(DT: TDateTime): string;
begin
  Result := FormatDateTime(AUTH_DATE_FMT, DT);
end;

function TryParseAuthDate(const S: string; out DT: TDateTime): Boolean;
var
  fs: TFormatSettings;
  Normalized: string;
begin
  fs := TFormatSettings.Create('en-US');
  fs.DateSeparator := '-';
  fs.TimeSeparator := ':';
  fs.ShortDateFormat := 'yyyy-mm-dd';
  fs.LongTimeFormat := 'hh:nn:ss';
  Normalized := StringReplace(Trim(S), '/', '-', [rfReplaceAll]);
  Result := TryStrToDateTime(Normalized, DT, fs);
end;

function ParseSignedCount(sParam01: AnsiString; nParam01, nParam02: Integer): Integer;
var
  ParamStr: string;
begin
  ParamStr := Trim(string(sParam01));
  if (ParamStr = '-') or (ParamStr = '+') then
  begin
    if ParamStr = '-' then
      Result := -Abs(nParam02)
    else
      Result := Abs(nParam02);
  end
  else if ParamStr <> '' then
  begin
    Result := StrToIntDef(ParamStr, 0);
    if Result = 0 then
      Result := nParam02;
  end
  else
  begin
    Result := nParam01;
    if Result = 0 then Result := nParam02;
  end;
  { only default to +1 when NO parameter was given at all;
    an explicit "GAMEGOLD 0" must stay a no-op }
  if (Result = 0) and (ParamStr = '') and (nParam01 = 0) and (nParam02 = 0) then
    Result := 1;
end;

function EscapeJSON(const S: string): string;
begin
  Result := StringReplace(S, '\', '\\', [rfReplaceAll]);
  Result := StringReplace(Result, '"', '\"', [rfReplaceAll]);
end;

initialization
  InitializeCriticalSection(g_LogLock);

finalization
  FreeAndNil(GbkEncoding);
  DeleteCriticalSection(g_LogLock);

end.
