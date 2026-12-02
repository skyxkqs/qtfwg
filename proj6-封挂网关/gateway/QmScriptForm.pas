unit QmScriptForm;

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Variants,
  System.Classes, Vcl.Graphics, Vcl.Controls, Vcl.Forms, Vcl.Dialogs,
  Vcl.StdCtrls, Vcl.ComCtrls, Vcl.Clipbrd, System.Math, System.UITypes, Vcl.FileCtrl,
  uConfig, uTheme;

type
  TQmScriptForm = class(TForm)
    procedure FormCreate(Sender: TObject);
  private
    FServerIP: string;
    lblDir: TLabel;
    edtDir: TEdit;
    btnBrowse: TButton;
    lblDelay: TLabel;
    edtDelay: TEdit;
    chkBackup: TCheckBox;
    btnStart: TButton;
    btnCopy: TButton;
    memLog: TMemo;
    StatusBar: TStatusBar;
    procedure BuildUI;
    procedure btnBrowseClick(Sender: TObject);
    procedure btnStartClick(Sender: TObject);
    procedure btnCopyClick(Sender: TObject);
    function GenerateScript: string;
    procedure Log(const Msg: string);
  public
    constructor Create(AOwner: TComponent; const ServerIP: string); reintroduce;
  end;

implementation

{ TQmScriptForm }

constructor TQmScriptForm.Create(AOwner: TComponent; const ServerIP: string);
begin
  inherited CreateNew(AOwner);
  FServerIP := ServerIP;
  Caption := 'QM脚本注入工具';
  Width := 620;
  Height := 520;
  Position := poScreenCenter;
  BorderStyle := bsDialog;
  BuildUI;
  Log('就绪');
  Log('服务器IP: ' + FServerIP + '  Port: ' + IntToStr(Config.ListenPort));
  Log('请选择M2版本目录, 然后点击"开始注入"');
end;

procedure TQmScriptForm.BuildUI;
begin
  { script directory selection }
  lblDir := TLabel.Create(Self);
  lblDir.Parent := Self;
  lblDir.SetBounds(16, 16, 90, 18);
  lblDir.Caption := '版本目录:';
  lblDir.Font.Style := [fsBold];

  edtDir := TEdit.Create(Self);
  edtDir.Parent := Self;
  edtDir.SetBounds(110, 13, 390, 22);
  edtDir.Text := '';

  btnBrowse := TButton.Create(Self);
  btnBrowse.Parent := Self;
  btnBrowse.SetBounds(510, 11, 80, 26);
  btnBrowse.Caption := 'Browse...';
  btnBrowse.OnClick := btnBrowseClick;

  { delay option }
  lblDelay := TLabel.Create(Self);
  lblDelay.Parent := Self;
  lblDelay.SetBounds(16, 50, 100, 18);
  lblDelay.Caption := '延迟(毫秒):';
  lblDelay.Font.Style := [fsBold];

  edtDelay := TEdit.Create(Self);
  edtDelay.Parent := Self;
  edtDelay.SetBounds(120, 47, 80, 22);
  edtDelay.Text := '10000';

  chkBackup := TCheckBox.Create(Self);
  chkBackup.Parent := Self;
  chkBackup.SetBounds(220, 49, 120, 18);
  chkBackup.Caption := '备份.bak文件';
  chkBackup.Checked := True;

  btnStart := TButton.Create(Self);
  btnStart.Parent := Self;
  btnStart.SetBounds(360, 44, 100, 28);
  btnStart.Caption := '开始注入';
  btnStart.Font.Style := [fsBold];
  btnStart.OnClick := btnStartClick;

  btnCopy := TButton.Create(Self);
  btnCopy.Parent := Self;
  btnCopy.SetBounds(470, 44, 100, 28);
  btnCopy.Caption := '复制脚本';
  btnCopy.OnClick := btnCopyClick;

  { log area }
  memLog := TMemo.Create(Self);
  memLog.Parent := Self;
  memLog.SetBounds(16, 82, 574, 380);
  memLog.ScrollBars := ssBoth;
  memLog.Font.Name := 'Consolas';
  memLog.Font.Size := FONT_SIZE_SM;
  memLog.ReadOnly := True;

  { status bar }
  StatusBar := TStatusBar.Create(Self);
  StatusBar.Parent := Self;
  StatusBar.SimplePanel := True;
  StatusBar.SimpleText := '就绪';
end;

procedure TQmScriptForm.Log(const Msg: string);
begin
  memLog.Lines.Add(FormatDateTime('hh:nn:ss', Now) + '  ' + Msg);
  StatusBar.SimpleText := Msg;
end;

function TQmScriptForm.GenerateScript: string;
var
  IP, Port, Delay: string;
begin
  IP := FServerIP;
  Port := IntToStr(Config.ListenPort);
  Delay := Trim(edtDelay.Text);
  if Delay = '' then Delay := '10000';

  Result := '';
  Result := Result + '[@login]' + #13#10;
  Result := Result + '#IF' + #13#10;
  Result := Result + '#ACT' + #13#10;
  Result := Result + 'DelayCall ' + Delay + ' @DitingSessionCheck' + #13#10;
  Result := Result + '' + #13#10;
  Result := Result + '[@DitingSessionCheck]' + #13#10;
  Result := Result + '#IF' + #13#10;
  Result := Result + '#ACT' + #13#10;
  Result := Result + 'GetPlayInfo IP S$DitingDlldelete' + #13#10;
  Result := Result + 'HttpPost http://' + IP + ':' + Port + '/v1/session/check {"server":"<$SERVERNAME>","character":"<$USERNAME>","ip":"<$STR(S$DitingDlldelete)>","token":"' + Config.AuthToken + '"} json @DitingSessionCheckBack S$DitingSessionCheckBack' + #13#10;
  Result := Result + 'BREAK' + #13#10;
  Result := Result + '' + #13#10;
  Result := Result + '[@DitingSessionCheckBack]' + #13#10;
  Result := Result + '#IF' + #13#10;
  Result := Result + 'CompareText S$DitingSessionCheckBack {"valid":1}' + #13#10;
  Result := Result + '#elseACT' + #13#10;
  Result := Result + 'SENDMSG 5 System Check ----------------------------------------------------------------' + #13#10;
  Result := Result + 'SENDMSG 5 System Check                                                                  ' + #13#10;
  Result := Result + 'SENDMSG 5 System Check  Anti-cheat module failed to load, you will be kicked.          ' + #13#10;
  Result := Result + 'SENDMSG 5 System Check  Close all cheat tools and re-login the game.                   ' + #13#10;
  Result := Result + 'SENDMSG 5 System Check                                                                  ' + #13#10;
  Result := Result + 'SENDMSG 5 System Check ----------------------------------------------------------------' + #13#10;
  Result := Result + 'KICK' + #13#10;
end;

procedure TQmScriptForm.btnBrowseClick(Sender: TObject);
var
  Dir, FoundPath: string;
begin
  Dir := edtDir.Text;
  if SelectDirectory('请选择M2版本目录(如 D:\MirServer)', '', Dir) then
  begin
    edtDir.Text := Dir;
    Log('已选择版本目录: ' + Dir);
    { auto-detect QManage.txt, fixed paths: <dir>\Mir200\Envir\MapQuest_def\QManage.txt }
    FoundPath := '';
    if FileExists(Dir + '\Mir200\Envir\MapQuest_def\QManage.txt') then
      FoundPath := Dir + '\Mir200\Envir\MapQuest_def\QManage.txt'
    else if FileExists(Dir + '\Mir200\Envir\QManage.txt') then
      FoundPath := Dir + '\Mir200\Envir\QManage.txt'
    else if FileExists(Dir + '\Mir200\QManage.txt') then
      FoundPath := Dir + '\Mir200\QManage.txt';
    if FoundPath <> '' then
      Log('检测到QManage.txt: ' + FoundPath)
    else
      Log('警告: 未找到QManage.txt, 预期路径: ' + Dir + '\Mir200\Envir\MapQuest_def\QManage.txt');
  end;
end;

procedure TQmScriptForm.btnCopyClick(Sender: TObject);
begin
  Clipboard.AsText := GenerateScript;
  Log('脚本已复制到剪贴板');
  ShowMessage('脚本已复制到剪贴板, 请粘贴到QManage.txt末尾');
end;

procedure TQmScriptForm.btnStartClick(Sender: TObject);
var
  DirPath, FilePath: string;
  SL, TempSL: TStringList;
  i, LoginIdx: Integer;
  HasDelayCall: Boolean;
  DelayLine, ScriptText: string;
begin
  { auto-find QManage.txt from server directory }
  DirPath := Trim(edtDir.Text);
  if DirPath = '' then
  begin
    ShowMessage('请选择M2版本目录');
    Exit;
  end;
  { strip trailing backslashes }
  while (DirPath <> '') and (DirPath[Length(DirPath)] = '\') do
    Delete(DirPath, Length(DirPath), 1);
  { auto-build QManage.txt path, fixed paths: <dir>\Mir200\Envir\MapQuest_def\QManage.txt }
  FilePath := '';
  if FileExists(DirPath + '\Mir200\Envir\MapQuest_def\QManage.txt') then
    FilePath := DirPath + '\Mir200\Envir\MapQuest_def\QManage.txt'
  else if FileExists(DirPath + '\Mir200\Envir\QManage.txt') then
    FilePath := DirPath + '\Mir200\Envir\QManage.txt'
  else if FileExists(DirPath + '\Mir200\QManage.txt') then
    FilePath := DirPath + '\Mir200\QManage.txt'
  else if FileExists(DirPath + '\Envir\QManage.txt') then
    FilePath := DirPath + '\Envir\QManage.txt'
  else if FileExists(DirPath + '\QManage.txt') then
    FilePath := DirPath + '\QManage.txt';

  if FilePath = '' then
  begin
    ShowMessage('未找到QManage.txt文件!' + #13#10 +
      '预期路径: ' + DirPath + '\Mir200\Envir\MapQuest_def\QManage.txt' + #13#10 +
      '请确认版本目录是否正确(如 D:\MirServer)');
    Exit;
  end;

  Log('开始注入: ' + FilePath);
  SL := TStringList.Create;
  try
    SL.LoadFromFile(FilePath);
    Log('原文件行数: ' + IntToStr(SL.Count));

    { check if already injected }
    if Pos('@DitingSessionCheck', SL.Text) > 0 then
    begin
      if MessageDlg('该文件已包含反外挂脚本, 是否继续追加?(可能重复)',
        mtConfirmation, [mbYes, mbNo], 0) <> mrYes then
      begin
        Log('用户取消了注入');
        Exit;
      end;
    end;

    { create .bak backup }
    if chkBackup.Checked then
    begin
      try
        CopyFile(PChar(FilePath), PChar(FilePath + '.bak'), False);
        Log('已创建备份: ' + FilePath + '.bak');
      except
        Log('警告: 备份创建失败, 继续注入');
      end;
    end;

    { find [@login] label, insert lines after it with ; comment guards,
      never touch original content }
    DelayLine := 'DelayCall ' + Trim(edtDelay.Text) + ' @DitingSessionCheck';
    LoginIdx := -1;

    { locate the [@login] label }
    for i := 0 to SL.Count - 1 do
    begin
      if Trim(UpperCase(SL[i])) = '[@LOGIN]' then
      begin
        LoginIdx := i;
        Break;
      end;
    end;

    { check whether already injected }
    HasDelayCall := False;
    for i := 0 to SL.Count - 1 do
    begin
      if Pos('@DitingSessionCheck', SL[i]) > 0 then
      begin
        HasDelayCall := True;
        Break;
      end;
    end;

    if HasDelayCall then
    begin
      Log('警告: 检测到已注入的反外挂脚本, 跳过以避免重复');
    end
    else if LoginIdx >= 0 then
    begin
      { insert new lines right after the [@login] label }
      Log('找到[@login]标签(第' + IntToStr(LoginIdx + 1) + '行), 插入#IF#ACT代码块');
      SL.Insert(LoginIdx + 1, ';{ ========== AntiCheat - login hook (auto-injected) ========== }');
      SL.Insert(LoginIdx + 2, '#if');
      SL.Insert(LoginIdx + 3, '#act');
      SL.Insert(LoginIdx + 4, DelayLine);
      SL.Insert(LoginIdx + 5, ';{ ========== AntiCheat - login hook end ========== }');
      SL.Insert(LoginIdx + 6, '');
    end
    else
    begin
      { no [@login] label, append a complete [@login] block at the end }
      Log('未找到[@login]标签, 在文件末尾追加完整[@login]代码块');
      SL.Add('');
      SL.Add('[@login]');
      SL.Add(';{ ========== AntiCheat - login hook (auto-injected) ========== }');
      SL.Add('#if');
      SL.Add('#act');
      SL.Add(DelayLine);
      SL.Add(';{ ========== AntiCheat - login hook end ========== }');
    end;

    { append [@DitingSessionCheck] and [@DitingSessionCheckBack] blocks at the bottom,
      guarded by comments }
    if not HasDelayCall then
    begin
      Log('追加[@DitingSessionCheck]和[@DitingSessionCheckBack]代码块');
      SL.Add('');
      SL.Add(';{ ========== AntiCheat - session check (auto-injected) ========== }');
      ScriptText := GenerateScript;
      { append starting from [@DitingSessionCheck] }
      i := Pos('[@DitingSessionCheck]', ScriptText);
      if i > 0 then
        ScriptText := Copy(ScriptText, i, MaxInt);
      TempSL := TStringList.Create;
      try
        TempSL.Text := ScriptText;
        SL.AddStrings(TempSL);
      finally
        TempSL.Free;
      end;
      SL.Add(';{ ========== AntiCheat - session check end ========== }');
    end;

    SL.SaveToFile(FilePath);
    Log('注入完成! 新行数: ' + IntToStr(SL.Count));
    Log('请重启M2引擎并重新加载QManage.txt');
    ShowMessage('注入完成!' + #13#10 + 'File: ' + FilePath + #13#10 + '请重启M2引擎并重新加载QManage.txt');
  finally
    SL.Free;
  end;
end;

procedure TQmScriptForm.FormCreate(Sender: TObject);
begin
end;

end.
