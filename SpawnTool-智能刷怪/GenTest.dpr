{$APPTYPE CONSOLE}
program GenTest;

{ 无界面回归/写回/取消 测试：
    GenTest <原始MonGen文件> <输出目录> [<要写回的Envir目录>] [cancel]
   · 前两个参数：生成三份产物到 <输出目录> 并打印统计
   · 第三个参数：额外走 SaveTo（备份+去重+写回4文件）
   · 第四个参数 = cancel：再走 CancelSmart（还原+移除桥/调度+删脚本），打印报告 }

uses
  System.SysUtils, System.Classes, Winapi.Windows,
  uSpawnCore in 'uSpawnCore.pas',
  uSpawnGen in 'uSpawnGen.pas';

var
  Opt: TGenOptions;
  R: TGenResult;
  Src, Dst, Wr, Rpt: string;
  SL: TStringList;
  i: Integer;
begin
  Src := ParamStr(1);
  Dst := ParamStr(2);
  Wr := ParamStr(3);
  if (Src = '') or (Dst = '') then
  begin
    WriteLn('usage: GenTest <OrigMonGenFile> <OutDir> [<EnvirDirToWrite>] [cancel]');
    Exit;
  end;
  if not FileExists(Src) then
  begin
    WriteLn('src not found: ' + Src);
    Exit;
  end;
  ForceDirectories(Dst);
  if Dst[Length(Dst)] <> '\' then Dst := Dst + '\';

  Opt := DefaultGenOptions;
  // 第 5 个参数：地图白名单（'|' 分隔，只处理这些地图）
  if ParamStr(5) <> '' then
  begin
    Opt.UseMapFilter := True;
    Opt.MapFilter := ParamStr(5);
  end;
  R := ProcessSpawn(Src, Opt);
  try
    R.MonGenLines.SaveToFile(Dst + 'MonGen.txt', GbkEncoding);
    R.SpawnScript.SaveToFile(Dst + '刷怪脚本.txt', GbkEncoding);
    R.ClearScript.SaveToFile(Dst + '清怪脚本.txt', GbkEncoding);
    R.BatchDetail.SaveToFile(Dst + '刷怪批次明细.txt', GbkEncoding);
    WriteLn('OK -> ' + Dst);
    WriteLn(R.Stat);
    if Wr <> '' then
    begin
      if not DirectoryExists(Wr) then
      begin
        WriteLn('write dir not found: ' + Wr);
        Exit;
      end;
      R.SaveTo(Wr, Opt);
      WriteLn('WRITE OK -> ' + Wr);
    end;
  finally
    R.Free;
  end;

  if (Wr <> '') and SameText(ParamStr(4), 'cancel') then
  begin
    Rpt := CancelSmart(Wr, Opt);
    WriteLn('CANCEL -> ' + Wr);
    SL := TStringList.Create;
    try
      SL.Text := Rpt;
      for i := 0 to SL.Count - 1 do
        if Trim(SL[i]) <> '' then WriteLn('   ' + SL[i]);
    finally
      SL.Free;
    end;
  end;
end.
