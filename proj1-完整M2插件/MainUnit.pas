unit MainUnit;

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Variants,
  System.Classes, System.Types, System.StrUtils, Vcl.Graphics, Vcl.Controls,
  Vcl.Forms, Vcl.Dialogs, Vcl.StdCtrls, Vcl.ExtCtrls, Vcl.FileCtrl,
  System.IOUtils;

type
  TCmdMap = record
    Obf:  string;
    Real: string;
  end;

  TMainForm = class(TForm)
    lblDir: TLabel;
    edtDir: TEdit;
    btnBrowse: TButton;
    rgMode: TRadioGroup;
    chkBackup: TCheckBox;
    btnStart: TButton;
    memoLog: TMemo;
    lblStatus: TLabel;
    procedure btnBrowseClick(Sender: TObject);
    procedure btnStartClick(Sender: TObject);
    procedure FormCreate(Sender: TObject);
  private
    { Private declarations }
    procedure Log(const Msg: string);
    procedure ProcessFile(const FileName, BaseDir, BackupDir: string;
      IsObfuscate: Boolean; DoBackup: Boolean; var Changed: Integer;
      var ReportLines: TStringList);
    function  GetSortedIndices(IsObfuscate: Boolean): TArray<Integer>;
  public
    { Public declarations }
  end;

var
  MainForm: TMainForm;

const
  // v1.1: 8个动作命令 + 3个货币CHECK条件命令 = 11个
  CMD_MAP: array[0..9] of TCmdMap = (
    // CHECK条件命令 (整体混淆, 无CHECK前缀, 长串优先替换)
    (Obf:'A1B2C3D4E5F6'; Real:'CHECKGAMEGOLD'),
    (Obf:'G7H8I9J0K1L2'; Real:'CHECKGAMEGIRD'),
    (Obf:'M3N4O5P6Q7R8'; Real:'CHECKGAMEDIAMOND'),
    // 动作命令
    (Obf:'K3M9P2R8T5X7';   Real:'GAMEGOLD'),
    (Obf:'M5P7R9T1X3K6Q2'; Real:'GameGird'),
    (Obf:'Q2W4E6R8T0Y2U4'; Real:'GameDiamond'),
    (Obf:'K6L8Z0X2C4V6B8'; Real:'MAPMOVE'),
    (Obf:'N1M3Q5W7E9R1T3'; Real:'SENDMSG'),
    (Obf:'L8Z0X2C4V6B8N0'; Real:'SENDMOVEMSG'),
    (Obf:'Q1W3E5R7T9Y1U3'; Real:'MESSAGEBOX')
  );

implementation

{$R *.dfm}

{-------------------------------------------------------------------------------}
{  单词边界替换: 只替换独立出现的 FromStr, 不替换嵌在其他单词中的子串             }
{-------------------------------------------------------------------------------}
function ReplaceWord(const Text, FromStr, ToStr: string): string;
var
  i, PatLen, SearchFrom: Integer;
  LeftOK, RightOK: Boolean;

  function IsWordChar(C: Char): Boolean;
  begin
    Result := (C in ['A'..'Z', 'a'..'z', '0'..'9', '_']);
  end;

begin
  Result := '';
  PatLen := Length(FromStr);
  if PatLen = 0 then Exit;
  SearchFrom := 1;
  i := PosEx(FromStr, Text, SearchFrom);
  while i > 0 do
  begin
    LeftOK := (i = 1) or (not IsWordChar(Text[i - 1]));
    RightOK := (i + PatLen > Length(Text)) or (not IsWordChar(Text[i + PatLen]));

    if LeftOK and RightOK then
    begin
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom) + ToStr;
      SearchFrom := i + PatLen;
    end
    else
    begin
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom + 1);
      SearchFrom := i + 1;
    end;
    i := PosEx(FromStr, Text, SearchFrom);
  end;
  Result := Result + Copy(Text, SearchFrom, MaxInt);
end;

{-------------------------------------------------------------------------------}
{  保护 <$...> 变量: 替换成占位符, 混淆完成后还原                                }
{  例如 <$GAMEDIAMOND> 不会被混淆成 <$Q2W4E6R8T0Y2U4>                          }
{-------------------------------------------------------------------------------}
procedure ProtectVariables(var Content: string; Vars: TStringList);
var
  StartPos, EndPos: Integer;
  VarText: string;
begin
  Vars.Clear;
  StartPos := Pos('<$', Content);
  while StartPos > 0 do
  begin
    EndPos := PosEx('>', Content, StartPos);
    if EndPos = 0 then Break;
    VarText := Copy(Content, StartPos, EndPos - StartPos + 1);
    Vars.Add(VarText);
    Content := Copy(Content, 1, StartPos - 1)
      + '__PVAR' + IntToStr(Vars.Count - 1) + '__'
      + Copy(Content, EndPos + 1, MaxInt);
    StartPos := Pos('<$', Content);
  end;
end;

procedure RestoreVariables(var Content: string; Vars: TStringList);
var
  i: Integer;
begin
  for i := 0 to Vars.Count - 1 do
    Content := StringReplace(Content, '__PVAR' + IntToStr(i) + '__',
      Vars[i], [rfReplaceAll]);
end;

{-------------------------------------------------------------------------------}
{  统计子串出现次数                                                              }
{-------------------------------------------------------------------------------}
function CountOccurrences(const Text, Sub: string): Integer;
var
  PosIdx: Integer;
begin
  Result := 0;
  if Sub = '' then Exit;
  PosIdx := Pos(Sub, Text);
  while PosIdx > 0 do
  begin
    Inc(Result);
    PosIdx := PosEx(Sub, Text, PosIdx + Length(Sub));
  end;
end;

procedure TMainForm.FormCreate(Sender: TObject);
begin
  edtDir.Text := ExtractFilePath(Application.ExeName);
end;

procedure TMainForm.Log(const Msg: string);
begin
  memoLog.Lines.Add(Msg);
  SendMessage(memoLog.Handle, EM_SCROLLCARET, 0, 0);
  Application.ProcessMessages;
end;

function TMainForm.GetSortedIndices(IsObfuscate: Boolean): TArray<Integer>;
var
  i, j, tmp: Integer;
  lenA, lenB: Integer;
begin
  SetLength(Result, Length(CMD_MAP));
  for i := 0 to High(CMD_MAP) do
    Result[i] := i;
  // 按被替换串长度降序, 长串优先
  for i := 0 to High(Result) - 1 do
    for j := i + 1 to High(Result) do
    begin
      if IsObfuscate then
      begin
        lenA := Length(CMD_MAP[Result[i]].Real);
        lenB := Length(CMD_MAP[Result[j]].Real);
      end
      else
      begin
        lenA := Length(CMD_MAP[Result[i]].Obf);
        lenB := Length(CMD_MAP[Result[j]].Obf);
      end;
      if lenB > lenA then
      begin
        tmp := Result[i];
        Result[i] := Result[j];
        Result[j] := tmp;
      end;
    end;
end;

procedure TMainForm.ProcessFile(const FileName, BaseDir, BackupDir: string;
  IsObfuscate: Boolean; DoBackup: Boolean; var Changed: Integer;
  var ReportLines: TStringList);
var
  Content: string;
  idx: Integer;
  FromStr, ToStr: string;
  bChanged: Boolean;
  indices: TArray<Integer>;
  RelPath, DestPath: string;
  Vars: TStringList;
  CmdCounts: array of Integer;
  FileReport: string;
  Cnt: Integer;
begin
  try
    Content := TFile.ReadAllText(FileName, TEncoding.Default);
  except
    on E: Exception do
    begin
      Log('[READ-ERR] ' + FileName + ' -> ' + E.Message);
      Exit;
    end;
  end;

  // 保护 <$...> 变量不被混淆
  Vars := TStringList.Create;
  try
    ProtectVariables(Content, Vars);

    bChanged := False;
    SetLength(CmdCounts, Length(CMD_MAP));
    for idx := 0 to High(CMD_MAP) do
      CmdCounts[idx] := 0;

    indices := GetSortedIndices(IsObfuscate);
    for idx in indices do
    begin
      if IsObfuscate then
      begin
        FromStr := CMD_MAP[idx].Real;
        ToStr   := CMD_MAP[idx].Obf;
      end
      else
      begin
        FromStr := CMD_MAP[idx].Obf;
        ToStr   := CMD_MAP[idx].Real;
      end;

      Cnt := CountOccurrences(Content, FromStr);
      if Cnt > 0 then
      begin
        CmdCounts[idx] := Cnt;
        Content := ReplaceWord(Content, FromStr, ToStr);
        bChanged := True;
      end;
    end;

    // 还原 <$...> 变量
    RestoreVariables(Content, Vars);
  finally
    Vars.Free;
  end;

  if bChanged then
  begin
    try
      // 备份: 保留原文件名, 不加 .bak 后缀
      if DoBackup and (BackupDir <> '') then
      begin
        RelPath  := ExtractRelativePath(IncludeTrailingPathDelimiter(BaseDir), FileName);
        DestPath := BackupDir + '\' + RelPath;
        ForceDirectories(ExtractFilePath(DestPath));
        TFile.Copy(FileName, DestPath, True);
      end;
      TFile.WriteAllText(FileName, Content, TEncoding.Default);
      Inc(Changed);

      // 生成该文件的混淆报告
      FileReport := '[OK] ' + FileName;
      ReportLines.Add(FileReport);
      for idx := 0 to High(CMD_MAP) do
      begin
        if CmdCounts[idx] > 0 then
        begin
          if IsObfuscate then
            ReportLines.Add(Format('    %s -> %s  (%d处)',
              [CMD_MAP[idx].Real, CMD_MAP[idx].Obf, CmdCounts[idx]]))
          else
            ReportLines.Add(Format('    %s -> %s  (%d处)',
              [CMD_MAP[idx].Obf, CMD_MAP[idx].Real, CmdCounts[idx]]));
        end;
      end;

      Log(FileReport);
    except
      on E: Exception do
        Log('[WRITE-ERR] ' + FileName + ' -> ' + E.Message);
    end;
  end;
end;

procedure TMainForm.btnBrowseClick(Sender: TObject);
var
  Dir: string;
begin
  Dir := edtDir.Text;
  if SelectDirectory('选择脚本文件夹', '', Dir) then
    edtDir.Text := Dir;
end;

procedure TMainForm.btnStartClick(Sender: TObject);
var
  Dir: string;
  Files: TStringDynArray;
  f: string;
  IsObfuscate: Boolean;
  DoBackup: Boolean;
  ChangedCount: Integer;
  i: Integer;
  BackupDir: string;
  ReportLines: TStringList;
begin
  Dir := Trim(edtDir.Text);
  if (Dir = '') or not DirectoryExists(Dir) then
  begin
    ShowMessage('请选择有效的文件夹！');
    Exit;
  end;
  IsObfuscate := (rgMode.ItemIndex = 1);
  DoBackup := chkBackup.Checked;
  memoLog.Clear;
  ChangedCount := 0;
  ReportLines := TStringList.Create;
  btnStart.Enabled := False;
  try
    Log('========================================');
    Log('版本: v1.1  (8动作 + 3CHECK = 11命令)');
    Log('特性: <$...>变量不混淆 / 混淆报告 / 备份无后缀');
    if IsObfuscate then
      Log('模式: 混淆 (真实命令名 -> 混淆名)')
    else
      Log('模式: 反混淆 (混淆名 -> 真实命令名)');
    Log('目录: ' + Dir);
    BackupDir := '';
    if DoBackup then
    begin
      BackupDir := ExtractFilePath(Application.ExeName) + 'backup\' +
        FormatDateTime('yyyymmdd_hhnnss', Now);
      ForceDirectories(BackupDir);
      Log('备份目录: ' + BackupDir);
    end
    else
      Log('备份: 否');
    Log('========================================');
    try
      Files := TDirectory.GetFiles(Dir, '*.txt', TSearchOption.soAllDirectories);
    except
      on E: Exception do
      begin
        Log('[ERROR] 扫描目录失败: ' + E.Message);
        Exit;
      end;
    end;
    Log('找到 ' + IntToStr(Length(Files)) + ' 个 txt 文件，开始处理...');
    Log('');
    for i := 0 to High(Files) do
    begin
      f := Files[i];
      if EndsText('.bak', f) then Continue;
      ProcessFile(f, Dir, BackupDir, IsObfuscate, DoBackup, ChangedCount, ReportLines);
      lblStatus.Caption := Format('进度: %d / %d', [i + 1, Length(Files)]);
      Application.ProcessMessages;
    end;
    Log('');
    Log('========================================');
    Log(Format('完成: 共扫描 %d 个文件, 修改 %d 个', [Length(Files), ChangedCount]));
    Log('========================================');

    // 输出混淆详细报告
    if ReportLines.Count > 0 then
    begin
      Log('');
      Log('========== 混淆详情报告 ==========');
      for i := 0 to ReportLines.Count - 1 do
        Log(ReportLines[i]);
      Log('==================================');
    end;

    lblStatus.Caption := '完成';
  finally
    ReportLines.Free;
    btnStart.Enabled := True;
  end;
end;

end.
