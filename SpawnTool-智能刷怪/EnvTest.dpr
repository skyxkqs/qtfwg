program EnvTest;

{ 端到端验证（沙箱 Envir 目录）：
    1) 旧名备份 MonGen-自动备份.txt 的处理（删除 / 上位成新底稿）
    2) 底稿优先：第二次处理仍基于底稿，结果可重复
    3) 取消勾选某图 → 该图刷怪行自动还原回 MonGen.txt、脚本里消失
    4) 行尾带 @BOSS刷新 的刷怪行全程原样保留
   用法：EnvTest <Envir目录> }

{$APPTYPE CONSOLE}

uses
  System.SysUtils, System.Classes, System.Generics.Collections,
  uSpawnCore, uSpawnGen;

function CountIn(const FileName, Key: string): Integer;
var
  SL: TStringList;
  i: Integer;
begin
  Result := 0;
  if not FileExists(FileName) then Exit;
  SL := TStringList.Create;
  try
    SL.LoadFromFile(FileName, GbkEncoding);
    for i := 0 to SL.Count - 1 do
      if Pos(Key, SL[i]) > 0 then Inc(Result);
  finally
    SL.Free;
  end;
end;

procedure RunOnce(const Env, Title, Maps: string);
var
  Opt: TGenOptions;
  R: TGenResult;
begin
  WriteLn;
  WriteLn('===== ' + Title + ' =====');
  Opt := DefaultGenOptions;
  Opt.UseMapFilter := Maps <> '';
  Opt.MapFilter := Maps;
  Opt.MergeFile := IncludeTrailingPathDelimiter(Env) + 'MonGen.txt';
  R := ProcessSpawn(SourceMonGenOf(Env), Opt);
  try
    WriteLn('来源：' + SourceMonGenOf(Env));
    WriteLn(R.Stat);
    R.SaveTo(Env, Opt);
  finally
    R.Free;
  end;
  WriteLn(Format('  MonGen.txt：假人图1=%d 行，回音山洞=%d 行，@BOSS刷新=%d 行',
    [CountIn(Env + '\MonGen.txt', '假人图1 '),
     CountIn(Env + '\MonGen.txt', '回音山洞 '),
     CountIn(Env + '\MonGen.txt', '@BOSS刷新')]));
  WriteLn(Format('  刷怪脚本：假人图1=%d 行，回音山洞=%d 行',
    [CountIn(Env + '\QuestDiary\' + Opt.SpawnScriptName, '假人图1 '),
     CountIn(Env + '\QuestDiary\' + Opt.SpawnScriptName, '回音山洞 ')]));
  WriteLn(Format('  清怪脚本：假人图1=%d 行，回音山洞=%d 行',
    [CountIn(Env + '\QuestDiary\' + Opt.ClearScriptName, '假人图1 '),
     CountIn(Env + '\QuestDiary\' + Opt.ClearScriptName, '回音山洞 ')]));
end;

var
  Env, Mig: string;
  CN: TDictionary<string, string>;
  Doc: TMonGenDoc;
  i, nLock: Integer;
  kV: TPair<string, string>;
begin
  Env := ExcludeTrailingPathDelimiter(ParamStr(1));
  if Env = '' then
  begin
    WriteLn('usage: EnvTest <EnvirDir>');
    Exit;
  end;

  WriteLn('== MapInfo 中文名 ==');
  CN := TDictionary<string, string>.Create;
  try
    LoadMapCnNames(Env + '\MapInfo.txt', CN);
    WriteLn('  解析到中文名 ' + IntToStr(CN.Count) + ' 条，前 5 条：');
    i := 0;
    for kV in CN do
    begin
      WriteLn('    ' + kV.Key + '  ->  ' + kV.Value);
      Inc(i);
      if i >= 5 then Break;
    end;
  finally
    CN.Free;
  end;

  Mig := MigrateBakFile(Env);
  if Mig <> '' then WriteLn('== 旧名备份处理：' + Mig + ' ==');
  WriteLn('  目录里是否还有旧名文件：' +
    BoolToStr(FileExists(Env + '\' + MONGEN_BAK_OLD), True));
  WriteLn('  新底稿是否存在：' + BoolToStr(FileExists(Env + '\' + MONGEN_BAK), True));

  WriteLn;
  WriteLn('== 源表里的 @参数行 ==');
  Doc := TMonGenDoc.Create;
  try
    Doc.LoadFromFile(SourceMonGenOf(Env));
    nLock := 0;
    for i := 0 to Doc.Rows.Count - 1 do
      if Doc.Rows[i].Locked then Inc(nLock);
    WriteLn('  来源 ' + ExtractFileName(SourceMonGenOf(Env)) + '：数据行 ' + IntToStr(Doc.CountData) +
            '，其中 @参数锁定行 ' + IntToStr(nLock));
  finally
    Doc.Free;
  end;

  RunOnce(Env, '第 1 次：只处理 假人图1 + 回音山洞', '假人图1|回音山洞');
  RunOnce(Env, '第 2 次：同样两张（验证可重复）', '假人图1|回音山洞');
  RunOnce(Env, '第 3 次：取消勾选 回音山洞（应自动还原）', '假人图1');
  RunOnce(Env, '第 4 次：全部地图（看 @参数行是否原样保留）', '');
end.
