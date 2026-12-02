unit uAntiDebug;

{
  基础反调试检测单元 (方案①+②)
  ① API标记检测: IsDebuggerPresent / CheckRemoteDebuggerPresent /
     NtQueryInformationProcess(ProcessDebugPort)
     硬件断点检测: DR0-DR3寄存器
     调试器进程检测: x64dbg/IDA/CE/OllyDbg/WinDbg/网络抓包工具等
  ② 时间差检测: 循环执行异常缓慢(单步调试特征), 双重确认防误报

  使用: DetectDebugger 返回非空 = 检测到调试环境(返回值是描述串)
  注意: 本单元只做"检测", 不做处置。处置策略由调用方决定
        (插件: 静默上报→网关踢人; 服务端程序: 记日志)
}

interface

function DetectDebugger: string;

implementation

uses
  Windows, SysUtils, Classes, TlHelp32;

{ 防止编译器把计时循环优化掉 }
var
  g_Sink: Integer = 0;

const
  { 常见调试器与内存修改工具进程名。
    v2.0.1: 移除 fiddler/wireshark —— 网络抓包工具是玩家排查网络的正常
    软件, 检测到即杀进程=误杀真实玩家; 而真正的攻击者改名即可绕过,
    双重失败。抓包防护由传输层加密(A2信封)承担, 不靠进程黑名单。 }
  DEBUGGER_PROCS: array[0..13] of string = (
    'x64dbg.exe', 'x32dbg.exe', 'ollydbg.exe',
    'ida.exe', 'ida64.exe', 'idaq.exe', 'idaq64.exe',
    'windbg.exe', 'cheatengine.exe', 'cheatengine-x86_64.exe',
    'cheatengine-i386.exe', 'cheatengine-x86_64-SSE4-AVX2.exe',
    'dnspy.exe', 'httpdebugger.exe'
  );

  { 进程查看类工具(用于定位注入DLL, 单独一组降低误报权重) }
  SYSINTERNAL_PROCS: array[0..1] of string = (
    'procexp.exe', 'procexp64.exe'
  );

type
  TNtQueryInformationProcess = function(ProcessHandle: THandle;
    ProcessInformationClass: Integer; ProcessInformation: Pointer;
    ProcessInformationLength: DWORD; ReturnLength: PDWORD): LongInt; stdcall;

{ ①a API 调试标记 }

function CheckApiFlags: string;
var
  hNtdll: THandle;
  NtQIP: TNtQueryInformationProcess;
  DebugPort: NativeUInt;
  RetLen: DWORD;
  RemoteDbg: BOOL;
begin
  Result := '';
  { PEB.BeingDebugged }
  if IsDebuggerPresent then
  begin
    Result := 'IsDebuggerPresent';
    Exit;
  end;
  { 远程调试器附加 (x64dbg附加即命中) }
  RemoteDbg := False;
  if CheckRemoteDebuggerPresent(GetCurrentProcess, RemoteDbg) and RemoteDbg then
  begin
    Result := 'RemoteDebugger';
    Exit;
  end;
  { NtQueryInformationProcess(ProcessDebugPort): ScyllaHide等可能绕过前两项, 此为第三道 }
  hNtdll := GetModuleHandle('ntdll.dll');
  if hNtdll <> 0 then
  begin
    @NtQIP := GetProcAddress(hNtdll, 'NtQueryInformationProcess');
    if @NtQIP <> nil then
    begin
      DebugPort := 0;
      RetLen := 0;
      if (NtQIP(GetCurrentProcess, 7 {ProcessDebugPort}, @DebugPort,
        SizeOf(DebugPort), @RetLen) = 0) and (DebugPort <> 0) then
        Result := 'DebugPort';
    end;
  end;
end;

{ ①b 硬件断点 (DR0-DR3) — 软件断点检测不到, 但硬件断点会留痕 }

function CheckHardwareBreakpoints: string;
var
  Ctx: TContext;
begin
  Result := '';
  ZeroMemory(@Ctx, SizeOf(Ctx));
  Ctx.ContextFlags := CONTEXT_DEBUG_REGISTERS;
  if GetThreadContext(GetCurrentThread, Ctx) then
  begin
    if (Ctx.Dr0 <> 0) or (Ctx.Dr1 <> 0) or (Ctx.Dr2 <> 0) or (Ctx.Dr3 <> 0) then
      Result := 'HardwareBreakpoint';
  end;
end;

{ ①c 调试器/分析工具进程 }

function CheckDebuggerProcesses: string;
var
  Snap: THandle;
  Entry: TProcessEntry32;
  ProcName: string;
  i: Integer;
begin
  Result := '';
  Snap := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if Snap = INVALID_HANDLE_VALUE then Exit;
  try
    Entry.dwSize := SizeOf(Entry);
    if Process32First(Snap, Entry) then
    begin
      repeat
        ProcName := LowerCase(string(Entry.szExeFile));
        { 调试器/抓包工具: 直接判定 }
        for i := Low(DEBUGGER_PROCS) to High(DEBUGGER_PROCS) do
          if ProcName = DEBUGGER_PROCS[i] then
          begin
            Result := 'Process:' + ProcName;
            Exit;
          end;
        { 进程查看器: 也直接判(误报可接受, GM服务器上不应跑procexp) }
        for i := Low(SYSINTERNAL_PROCS) to High(SYSINTERNAL_PROCS) do
          if ProcName = SYSINTERNAL_PROCS[i] then
          begin
            Result := 'Process:' + ProcName;
            Exit;
          end;
      until not Process32Next(Snap, Entry);
    end;
  finally
    CloseHandle(Snap);
  end;
end;

{ ② 时间差检测: 单步调试会让本循环慢3个数量级以上 }

function CheckTimingAnomaly: string;
var
  Freq, T1, T2: Int64;

  function OnePass: Boolean;  { True=时间异常 }
  var
    i, x: Integer;
  begin
    QueryPerformanceCounter(T1);
    x := 0;
    for i := 0 to 4999 do
      Inc(x, i mod 7);
    g_Sink := x;  { 使用结果, 防优化 }
    QueryPerformanceCounter(T2);
    Result := (Freq > 0) and ((T2 - T1) > Freq);  { >1000ms, 单步下5000次迭代需5秒+, 满载抢占也不会连续两次超1秒 }
  end;

begin
  Result := '';
  QueryPerformanceFrequency(Freq);
  { 连续两次都超时才判定(防线程调度抖动误报) }
  if OnePass then
  begin
    Sleep(50);
    if OnePass then
      Result := 'TimingAnomaly';
  end;
end;

{ 主检测入口 }

function DetectDebugger: string;
begin
  Result := CheckApiFlags;
  if Result = '' then
    Result := CheckHardwareBreakpoints;
  if Result = '' then
    Result := CheckDebuggerProcesses;
  if Result = '' then
    Result := CheckTimingAnomaly;
end;

end.
