program StyleTest;

{ VCL Styles 兼容性测试：验证 TStyleManager 与手工建控件的兼容性 }

{$R 'styles.res'}

uses
  Vcl.Forms, Vcl.Controls, Vcl.Themes, Vcl.Styles, Vcl.ExtCtrls,
  System.Classes, System.SysUtils, Winapi.Windows, Winapi.Messages,
  StyleTestForm in 'StyleTestForm.pas';

var
  StyleName: string;
  i, H: Integer;
  LogF: TextFile;

procedure Log(const S: string);
begin
  try
    WriteLn(LogF, S);
    Flush(LogF);
  except
  end;
end;

procedure CrashLog(const S: string);
var
  F: TextFile;
begin
  try
    AssignFile(F, ExtractFilePath(ParamStr(0)) + 'crash.log');
    if FileExists(ExtractFilePath(ParamStr(0)) + 'crash.log') then
      Append(F)
    else
      Rewrite(F);
    WriteLn(F, DateTimeToStr(Now) + '  ' + S);
    Flush(F);
    CloseFile(F);
  except
  end;
end;

procedure Main;
var
  SR: TSearchRec;
begin
  AssignFile(LogF, ExtractFilePath(ParamStr(0)) + 'StyleTest.log');
  Rewrite(LogF);
  Log('start, exe=' + ParamStr(0));
  Log('styles dir exists=' + BoolToStr(DirectoryExists(ExtractFilePath(ParamStr(0)) + 'styles'), True));

  Application.Initialize;
  Log('initialized');

  H := FindFirst(ExtractFilePath(ParamStr(0)) + 'styles\*.vsf', faAnyFile, SR);
  if H = 0 then
  begin
    repeat
      try
        TStyleManager.LoadFromFile(ExtractFilePath(ParamStr(0)) + 'styles\' + SR.Name);
        Log('  loaded: ' + SR.Name);
      except
        on E: Exception do Log('  skip ' + SR.Name + ': ' + E.ClassName + ' ' + E.Message);
      end;
    until FindNext(SR) <> 0;
    System.SysUtils.FindClose(SR);
  end
  else
    Log('WARN: styles dir not found or no vsf');

  Log('--- registered styles ---');
  for i := 0 to High(TStyleManager.StyleNames) do
    Log('  [' + IntToStr(i) + '] ' + TStyleManager.StyleNames[i]);

  StyleName := 'Emerald Light Slate';
  try
    TStyleManager.SetStyle(StyleName);
    Log('setstyle ok, active=' + TStyleManager.ActiveStyle.Name);
  except
    on E: Exception do
    begin
      Log('setstyle ex: ' + E.ClassName + ' ' + E.Message);
      if Length(TStyleManager.StyleNames) > 0 then
        try
          TStyleManager.SetStyle(TStyleManager.StyleNames[High(TStyleManager.StyleNames)]);
        except
        end;
    end;
  end;

  try
    Application.CreateForm(TStyleTestForm, FrmStyleTest);
    Log('form created, handle=' + IntToStr(FrmStyleTest.Handle));
    FrmStyleTest.Show;
    Log('form shown, waiting for user (no auto exit)');
  except
    on E: Exception do
    begin
      CrashLog('CreateForm/Show failed: ' + E.ClassName + ' ' + E.Message);
      Log('form ex: ' + E.ClassName + ' ' + E.Message);
      raise;
    end;
  end;

  Application.Run;

  Log('message loop ended, normal exit');
  CloseFile(LogF);
end;

begin
  try
    Main;
  except
    on E: Exception do
      CrashLog('FATAL: ' + E.ClassName + ' : ' + E.Message);
  end;
end.
