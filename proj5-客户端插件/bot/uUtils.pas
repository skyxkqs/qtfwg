unit uUtils;
{ 日志 + 通用工具 }
interface
uses
  Windows, SysUtils;

procedure WriteLog(const Fmt: string; const Args: array of const); overload;
procedure WriteLog(const Msg: string); overload;

var
  { 调试日志总开关(BotConfig.ini [General] DebugLog), 默认关闭 }
  DebugLogEnabled: Boolean = False;

procedure DebugLog(const Fmt: string; const Args: array of const); overload;
procedure DebugLog(const Msg: string); overload;

implementation

var
  g_LogLock: TRTLCriticalSection;

const
  { 单个日志文件上限: 超过后直接清空, 避免 200MB 大文件拖慢游戏 }
  MAX_LOG_SIZE = 8 * 1024 * 1024;

procedure WriteLog(const Msg: string); overload;
begin
  WriteLog(Msg, []);
end;

procedure DebugLog(const Msg: string); overload;
begin
  if DebugLogEnabled then WriteLog(Msg);
end;

procedure DebugLog(const Fmt: string; const Args: array of const); overload;
begin
  if DebugLogEnabled then WriteLog(Fmt, Args);
end;

procedure WriteLog(const Fmt: string; const Args: array of const); overload;
var
  path: string;
  hf: THandle;
  line: AnsiString;
  written: DWORD;
  buf: array[0..MAX_PATH-1] of Char;
  sz: Integer;
  fsz: TLargeInteger;
begin
  try
    sz := GetModuleFileName(HInstance, buf, MAX_PATH);
    if sz = 0 then Exit;
    path := ChangeFileExt(string(buf), '.log');
    EnterCriticalSection(g_LogLock);
    try
      hf := CreateFileA(PAnsiChar(AnsiString(path)),
        GENERIC_WRITE, FILE_SHARE_READ or FILE_SHARE_WRITE, nil,
        OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
      if hf = INVALID_HANDLE_VALUE then Exit;

      { 超过上限直接清空: 不保留 .old, 避免留下同样大的旧文件 }
      if GetFileSizeEx(hf, fsz) and (fsz >= MAX_LOG_SIZE) then
      begin
        SetFilePointer(hf, 0, nil, FILE_BEGIN);
        SetEndOfFile(hf);
      end;

      try
        SetFilePointer(hf, 0, nil, FILE_END);
        line := AnsiString(FormatDateTime('hh:nn:ss.zzz', Now) + ' <' + IntToStr(GetCurrentProcessId) + '> ' +
          Format(Fmt, Args) + #13#10);
        WriteFile(hf, line[1], Length(line), written, nil);
      finally
        CloseHandle(hf);
      end;
    finally
      LeaveCriticalSection(g_LogLock);
    end;
  except
    // 日志崩不影响主流程
  end;
end;

initialization
  InitializeCriticalSection(g_LogLock);
finalization
  DeleteCriticalSection(g_LogLock);
end.
