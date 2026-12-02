program _loadperf;
{ 实测: 对真实混淆脚本跑一次还原钩子, 统计总耗时(定位 M2 启动"卡几秒") }
{$APPTYPE CONSOLE}
uses
  Winapi.Windows,
  System.SysUtils, System.Classes, System.Diagnostics, System.IOUtils,
  uCrypto in 'uCrypto.pas',
  uObfs2 in 'uObfs2.pas';
const
  MARK = ';-------****-------';
var
  Dir: string;
  Files: TArray<string>;
  I: Integer;
  B: TBytes;
  cnt, totBytes: Integer;
  SW: TStopwatch;
  ok: Boolean;
  tAll: Double;
  src, dst: AnsiString;
  dl: DWORD;
  s: string;

  function FirstLineIsMark: Boolean;
  var k, off: Integer;
  begin
    off := 0;
    if (Length(B) >= 3) and (B[0] = $EF) and (B[1] = $BB) and (B[2] = $BF) then off := 3;
    k := off;
    while (k < Length(B)) and (B[k] <> 13) and (B[k] <> 10) do Inc(k);
    s := Trim(TEncoding.ASCII.GetString(B, off, k - off));
    Result := (s = MARK);
  end;

begin
  Dir := 'D:\MirServer风雪刀寒2\Mir200\Envir';
  if not TDirectory.Exists(Dir) then begin Writeln('NO DIR: ', Dir); Exit; end;
  Files := TDirectory.GetFiles(Dir, '*.txt', TSearchOption.soAllDirectories);
  cnt := 0; totBytes := 0; tAll := 0;
  for I := 0 to High(Files) do
  begin
    B := TFile.ReadAllBytes(Files[I]);
    if not FirstLineIsMark then Continue;
    Inc(cnt); Inc(totBytes, Length(B));
    SetLength(src, Length(B));
    if Length(B) > 0 then Move(B[0], src[1], Length(B));
    dl := DWORD(Length(src) * 2 + 64);
    SetLength(dst, dl);
    SW := TStopwatch.StartNew;
    ok := HookDecryptScriptFile(PAnsiChar(src), DWORD(Length(src)), PAnsiChar(dst), dl);
    SW.Stop;
    tAll := tAll + SW.Elapsed.TotalMilliseconds;
  end;
  Writeln(Format('obfuscated=%d bytes=%d restore_total=%.1f ms', [cnt, totBytes, tAll]));
end.
