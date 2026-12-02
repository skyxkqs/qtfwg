unit uSelfLock;
{-------------------------------------------------------------------------------}
{  自锁定单元 - 防止DLL被游戏加载后被用户删除                                  }
{  原理: DLL加载时用CreateFile打开自己, 不指定FILE_SHARE_DELETE, 锁住文件     }
{-------------------------------------------------------------------------------}
interface

procedure LockSelfFile;   { 锁定自身文件, 防止被删除 }
procedure UnlockSelfFile; { 解锁, DLL卸载时调用 }

implementation

uses
  Windows, SysUtils, uVmpMark;

var
  g_SelfHandle: THandle = INVALID_HANDLE_VALUE;
  g_Locked: Boolean = False;

procedure LockSelfFile;
var
  Path: array[0..MAX_PATH] of Char;
  n: DWORD;
begin
  VMProtectBeginMutation('proj5bot.uSelfLock.LockSelfFile');
  try
  if g_Locked then Exit;

  { 获取自己DLL的完整路径(内存加载时没有真实文件, 直接跳过) }
  n := GetModuleFileName(HInstance, Path, MAX_PATH);
  if (n = 0) or (Path[0] = #0) then Exit;

  { 打开自己的文件, 只允许读共享, 不允许删除 }
  g_SelfHandle := CreateFile(
    Path,
    GENERIC_READ,
    FILE_SHARE_READ,       { 关键: 不指定FILE_SHARE_DELETE, 别人就删不掉 }
    nil,
    OPEN_EXISTING,
    FILE_ATTRIBUTE_NORMAL,
    0
  );

  if g_SelfHandle <> INVALID_HANDLE_VALUE then
  begin
    g_Locked := True;
  end;
  finally
    VMProtectEnd;
  end;
end;

procedure UnlockSelfFile;
begin
  VMProtectBeginMutation('proj5bot.uSelfLock.UnlockSelfFile');
  try
  if g_SelfHandle <> INVALID_HANDLE_VALUE then
  begin
    CloseHandle(g_SelfHandle);
    g_SelfHandle := INVALID_HANDLE_VALUE;
  end;
  g_Locked := False;
  finally
    VMProtectEnd;
  end;
end;

end.
