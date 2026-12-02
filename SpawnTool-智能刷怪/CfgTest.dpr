program CfgTest;

{ 验证 MonGen-地图勾选.dat 的增量维护：
   1) 首次生成：全部进【已加入】
   2) 用户手写的注释行再保存时不被改写
   3) 状态变更：整行连同注释从一个小节挪到另一个小节
   4) 新出现的地图追加到小节末尾（不是覆写）
   用法：CfgTest <沙箱目录> }

{$APPTYPE CONSOLE}

uses
  System.SysUtils, System.Classes, System.Generics.Collections,
  uSpawnCore, uMapCfg;

var
  Dir: string;
  Maps: TStringList;
  Qty: TDictionary<string, Integer>;
  Chk: TDictionary<string, Boolean>;
  Cfg: TMapCfg;

function FileText(const C: TMapCfg): string;
var
  SL: TStringList;
begin
  SL := TStringList.Create;
  try
    SL.LoadFromFile(C.FileName, GbkEncoding);
    Result := SL.Text;
  finally
    SL.Free;
  end;
end;

procedure Dump(const Title: string);
var
  SL: TStringList;
  i: Integer;
  s: string;
begin
  WriteLn('---- ' + Title + ' ----');
  SL := TStringList.Create;
  try
    SL.LoadFromFile(Cfg.FileName, GbkEncoding);
    for i := 0 to SL.Count - 1 do
    begin
      s := Trim(SL[i]);
      WriteLn(Format('  %2d [%s] len=%d equalIN=%s first=%s',
        [i, s, Length(s), BoolToStr(SameText(s, MAPCFG_SEC_IN), True),
         BoolToStr((s <> '') and (s[1] = '['), True)]));
    end;
  finally
    SL.Free;
  end;
  WriteLn;
end;

procedure SetMap(const Nm: string; AQty: Integer; AOn: Boolean);
begin
  if Maps.IndexOf(Nm) < 0 then Maps.Add(Nm);
  Qty.AddOrSetValue(Nm, AQty);
  Chk.AddOrSetValue(Nm, AOn);
end;

procedure PatchLine(const C: TMapCfg; const Nm, NewLine: string);
var
  SL: TStringList;
  i: Integer;
begin
  SL := TStringList.Create;
  try
    SL.LoadFromFile(C.FileName, GbkEncoding);
    for i := 0 to SL.Count - 1 do
      if Pos(Nm + ' ', SL[i]) = 1 then
      begin
        SL[i] := NewLine;
        Break;
      end;
    SL.SaveToFile(C.FileName, GbkEncoding);
  finally
    SL.Free;
  end;
end;

var
  St: TMapCfgStat;
  InM, OutM: TStringList;
  i: Integer;
begin
  Dir := ExcludeTrailingPathDelimiter(ParamStr(1));
  if Dir = '' then
  begin
    WriteLn('usage: CfgTest <dir>');
    Exit;
  end;
  ForceDirectories(Dir);
  Maps := TStringList.Create;
  Qty := TDictionary<string, Integer>.Create;
  Chk := TDictionary<string, Boolean>.Create;
  InM := TStringList.Create;
  OutM := TStringList.Create;
  Cfg := TMapCfg.Create(Dir + '\' + MAPCFG_FILENAME);
  try
    SetMap('BQ01', 100, True);
    SetMap('BQ02', 200, True);
    SetMap('BQ03', 300, False);

    St := Cfg.Save(Maps, Qty, Chk);
    WriteLn(Format('1) 首次生成：新增已加入=%d 新增未加入=%d 移动=%d 文件条目=%d',
      [St.AddedIn, St.AddedOut, St.Moved, St.FileTotal]));
    Dump('1) 文件内容');

    // 用户手工改注释
    PatchLine(Cfg, 'BQ02', 'BQ02    ; 这是我手写的备注');
    Cfg.Save(Maps, Qty, Chk);
    if Pos('这是我手写的备注', FileText(Cfg)) > 0 then
      WriteLn('2) ✔ 手写注释保留住了')
    else
      WriteLn('2) ✘ 手写注释被改写');

    // 状态变更：BQ02 取消
    SetMap('BQ02', 200, False);
    St := Cfg.Save(Maps, Qty, Chk);
    WriteLn(Format('3) 取消 BQ02：移动=%d', [St.Moved]));
    if Pos('这是我手写的备注', FileText(Cfg)) > 0 then
      WriteLn('3) ✔ 移动时注释没丢')
    else
      WriteLn('3) ✘ 移动时注释丢了');
    Dump('3) 文件内容');

    // 新地图出现 + 计数变化
    SetMap('BQ09', 50, True);
    Qty.AddOrSetValue('BQ01', 150);
    St := Cfg.Save(Maps, Qty, Chk);
    WriteLn(Format('4) 新地图 BQ09 + BQ01 计数变化：新增已加入=%d', [St.AddedIn]));
    Dump('4) 文件内容');

    Cfg.Load(InM, OutM);
    WriteLn('5) 读回：');
    Write('   已加入: ');
    for i := 0 to InM.Count - 1 do Write(InM[i] + ' ');
    WriteLn;
    Write('   未加入: ');
    for i := 0 to OutM.Count - 1 do Write(OutM[i] + ' ');
    WriteLn;

    // 6) 全部不勾选（新的默认打开状态）
    for i := 0 to Maps.Count - 1 do Chk.AddOrSetValue(Maps[i], False);
    St := Cfg.Save(Maps, Qty, Chk);
    WriteLn(Format('6) 全部不勾选：新增未加入=%d 移动=%d', [St.AddedOut, St.Moved]));
    Cfg.Load(InM, OutM);
    WriteLn(Format('   读回：已加入=%d 未加入=%d 总图=%d', [InM.Count, OutM.Count, Maps.Count]));
    if (InM.Count = 0) and (OutM.Count = Maps.Count) then
      WriteLn('   ✔ 全部落在【未加入】，重新打开全部不勾选')
    else
      WriteLn('   ✘ 状态不一致');
  finally
    Cfg.Free;
    Chk.Free;
    Qty.Free;
    Maps.Free;
    InM.Free;
    OutM.Free;
  end;
end.
