unit MainForm;

interface

uses
  Winapi.Windows, Winapi.Messages, Winapi.ShellAPI, System.SysUtils,
  System.Variants, System.Classes, Vcl.Graphics, Vcl.Controls, Vcl.Forms,
  Vcl.Dialogs, Vcl.ComCtrls, Vcl.StdCtrls, Vcl.ExtCtrls, Vcl.Menus,
  System.Hash, Vcl.Clipbrd, Vcl.FileCtrl, Winapi.TlHelp32;

type
  TForm1 = class(TForm)
    pnlTop: TPanel;
    btnAddFile: TButton;
    btnAddFolder: TButton;
    btnDelete: TButton;
    btnClear: TButton;
    btnCapture: TButton;      { v3新增: 运行/附加目标抓真实窗口 (代码创建, 不在dfm) }
    ckKillAfter: TCheckBox;   { v3新增: 捕获后结束"本次启动的"进程 }
    lblTypeInfo: TLabel;
    lvFiles: TListView;
    pnlBottom: TPanel;
    btnExport: TButton;
    btnCopy: TButton;
    dlgOpen: TOpenDialog;
    dlgSave: TSaveDialog;
    procedure FormCreate(Sender: TObject);
    procedure FormShow(Sender: TObject);
    procedure ListViewResize(Sender: TObject);
    procedure btnAddFileClick(Sender: TObject);
    procedure btnAddFolderClick(Sender: TObject);
    procedure btnDeleteClick(Sender: TObject);
    procedure btnClearClick(Sender: TObject);
    procedure btnCaptureClick(Sender: TObject);
    procedure btnExportClick(Sender: TObject);
    procedure btnCopyClick(Sender: TObject);
    procedure lvFilesDblClick(Sender: TObject);
  private
    { Private declarations }
    function AddFile(const FilePath: string): Boolean;
    function CalcMD5(const FilePath: string): string;
    function IsValidMD5Value(const S: string): Boolean;
    function GetFileSizeStr(const FilePath: string): string;
    function GetFileSizeBytes(const FilePath: string): Int64;
    function GetFileVersionInfo(const FilePath: string; var Company, Product, Desc, Version, OrigName: string): Boolean;
    function GenerateXML: string;
    function GenerateJSON: string;
    function CaptureWindowOfItem(const ExePath: string; KillAfter: Boolean;
      out WCls, WTitle, WSize, Md5U, Md5G: string): Boolean;
    function CountExportRules: Integer;
    procedure WMDropFiles(var Msg: TMessage); message WM_DROPFILES;
  public
    { Public declarations }
  end;

var
  Form1: TForm1;

implementation

{$R *.dfm}

{ ==============================================================================
  v3: 真实窗口采集 —— 与 proj5 插件对齐的"窗口标题MD5"
   插件用两种编码各算一次标题 MD5(UTF-8 / GBK936)并分别比对, 本工具也两种都产出,
   保证生成的 windowMd5 规则在客户端能命中。
  ============================================================================== }
function Md5HexStr(const S: string; AUtf8: Boolean): string;
var
  B: TBytes; H: THashMD5; E: TEncoding;
begin
  if AUtf8 then
    B := TEncoding.UTF8.GetBytes(S)
  else
  begin
    E := TEncoding.GetEncoding(936);
    try B := E.GetBytes(S); finally E.Free; end;
  end;
  H := THashMD5.Create;
  H.Update(B);
  Result := UpperCase(H.HashAsString);
end;

{ 按 exe 文件名查找已运行进程 (附加用) }
function FindProcessByExeName(const ExeName: string): DWORD;
var
  snap: THandle; PE: TProcessEntry32; ok: Boolean;
begin
  Result := 0;
  snap := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if snap = INVALID_HANDLE_VALUE then Exit;
  try
    PE.dwSize := SizeOf(PE);
    ok := Process32First(snap, PE);
    while ok do
    begin
      if SameText(string(PE.szExeFile), ExeName) and (PE.th32ProcessID <> GetCurrentProcessId) then
      begin
        Result := PE.th32ProcessID;
        Break;
      end;
      ok := Process32Next(snap, PE);
    end;
  finally
    CloseHandle(snap);
  end;
end;

{ 枚举目标进程顶层窗口, 选"有标题优先 + 面积最大"的主窗口 }
var
  g_CapPid: DWORD = 0;
  g_CapFound: Boolean = False;
  g_CapHasTitle: Boolean = False;
  g_CapArea: Int64 = 0;
  g_CapCls, g_CapTitle: string;
  g_CapW, g_CapH: Integer;

function EnumCapProc(hWnd: HWND; lParam: LPARAM): BOOL; stdcall;
var
  pid: DWORD; Cls, Title: array[0..511] of WideChar; R: TRect;
  area: Int64; hasT: Boolean; tl: Integer;
begin
  Result := True;
  GetWindowThreadProcessId(hWnd, pid);
  if pid <> g_CapPid then Exit;
  if not IsWindowVisible(hWnd) then Exit;
  tl := GetWindowTextW(hWnd, Title, 512);
  hasT := tl > 0;
  GetWindowRect(hWnd, R);
  area := Int64(R.Right - R.Left) * Int64(R.Bottom - R.Top);
  if (not g_CapFound)
     or (hasT and (not g_CapHasTitle))
     or ((hasT = g_CapHasTitle) and (area > g_CapArea)) then
  begin
    g_CapFound := True; g_CapArea := area; g_CapHasTitle := hasT;
    GetClassNameW(hWnd, Cls, 512);
    g_CapCls := string(Cls);
    if hasT then g_CapTitle := string(Title) else g_CapTitle := '';
    g_CapW := R.Right - R.Left;
    g_CapH := R.Bottom - R.Top;
  end;
end;

procedure TForm1.FormCreate(Sender: TObject);
begin
  Caption := '特征码提取工具-擎天反挂';

  { 初始化列表列 (v3: 增加 窗口标题/类名/尺寸/标题MD5) }
  lvFiles.Columns.Clear;
  lvFiles.Columns.Add.Caption := '#';
  lvFiles.Columns[0].Width := 44;
  lvFiles.Columns.Add.Caption := '文件名';
  lvFiles.Columns[1].Width := 168;
  lvFiles.Columns.Add.Caption := 'MD5';
  lvFiles.Columns[2].Width := 248;
  lvFiles.Columns.Add.Caption := '大小';
  lvFiles.Columns[3].Width := 76;
  lvFiles.Columns.Add.Caption := '进程名特征';
  lvFiles.Columns[4].Width := 150;
  lvFiles.Columns.Add.Caption := '黑名单特征';
  lvFiles.Columns[5].Width := 140;
  lvFiles.Columns.Add.Caption := '窗口标题';
  lvFiles.Columns[6].Width := 150;
  lvFiles.Columns.Add.Caption := '窗口类名';
  lvFiles.Columns[7].Width := 120;
  lvFiles.Columns.Add.Caption := '窗口尺寸';
  lvFiles.Columns[8].Width := 76;
  lvFiles.Columns.Add.Caption := '标题MD5(U8)';
  lvFiles.Columns[9].Width := lvFiles.ClientWidth - 44 - 168 - 248 - 76 - 150 - 140 - 150 - 120 - 76 - 20;

  { v3新增: 捕获窗口按钮 + 结束后勾选 (代码创建, 避开 GBK 编码的 dfm) }
  btnCapture := TButton.Create(Self);
  btnCapture.Parent := pnlTop;
  btnCapture.Left := 360;
  btnCapture.Top := 8;
  btnCapture.Width := 92;
  btnCapture.Height := 33;
  btnCapture.Caption := '捕获窗口';
  btnCapture.OnClick := btnCaptureClick;

  ckKillAfter := TCheckBox.Create(Self);
  ckKillAfter.Parent := pnlTop;
  ckKillAfter.Left := 460;
  ckKillAfter.Top := 16;
  ckKillAfter.Width := 190;
  ckKillAfter.Caption := '捕获后结束本次启动的进程';
  ckKillAfter.Checked := True;

  { 启用拖拽(支持多文件同时拖入) }
  DragAcceptFiles(Handle, True);

  { 列表提示 }
  lvFiles.Hint := '拖入EXE/DLL → 选行 → 点"捕获窗口"抓真实窗口类名/标题/尺寸/标题MD5';
  lvFiles.ShowHint := True;

  { 说明文案更新 }
  if lblTypeInfo <> nil then
  begin
    lblTypeInfo.Left := 660;
    lblTypeInfo.Width := 292;
    lblTypeInfo.Caption := '导出XML v3: processName/fileMd5/blacklist/controlTitle/windowMd5';
  end;
end;
procedure TForm1.FormShow(Sender: TObject);
begin
  Caption := '特征码提取工具-擎天反挂';
end;
procedure TForm1.ListViewResize(Sender: TObject);
begin
  { 窗口大小改变时，最后一列自动填满剩余空间 }
  if lvFiles.Columns.Count >= 10 then
    lvFiles.Columns[9].Width := lvFiles.ClientWidth - 44 - 168 - 248 - 76 - 150 - 140 - 150 - 120 - 76 - 20;
end;





procedure TForm1.WMDropFiles(var Msg: TMessage);
var
  hDrop: THandle;
  FileCount, i, Skipped: Integer;
  FileName: array[0..MAX_PATH] of Char;
begin
  hDrop := Msg.WParam;
  FileCount := DragQueryFile(hDrop, $FFFFFFFF, nil, 0);
  Skipped := 0;
  for i := 0 to FileCount - 1 do
  begin
    DragQueryFile(hDrop, i, FileName, MAX_PATH);
    if not AddFile(string(FileName)) then
      Inc(Skipped);
  end;
  DragFinish(hDrop);
  if Skipped > 0 then
    ShowMessage(Format('已跳过 %d 个MD5计算失败的文件(文件被占用或损坏)', [Skipped]));
end;

procedure TForm1.btnAddFileClick(Sender: TObject);
var
  i, Skipped: Integer;
begin
  dlgOpen.Title := '选择外挂/可疑文件';
  dlgOpen.Filter := '所有文件|*.*|可执行文件|*.exe;*.dll;*.sys|压缩包|*.zip;*.rar';
  dlgOpen.Options := [ofAllowMultiSelect, ofFileMustExist];
  if dlgOpen.Execute then
  begin
    Skipped := 0;
    for i := 0 to dlgOpen.Files.Count - 1 do
      if not AddFile(dlgOpen.Files[i]) then
        Inc(Skipped);
    if Skipped > 0 then
      ShowMessage(Format('已跳过 %d 个MD5计算失败的文件(文件被占用或损坏)', [Skipped]));
  end;
end;

procedure TForm1.btnAddFolderClick(Sender: TObject);
var
  Path: string;
  SR: TSearchRec;
  Skipped: Integer;
  SearchOpen: Boolean;
begin
  if not SelectDirectory('选择包含外挂/可疑文件的文件夹', '', Path) then Exit;
  Skipped := 0;
  SearchOpen := FindFirst(Path + '\*.*', faAnyFile, SR) = 0;
  try
    while SearchOpen do
    begin
      if (SR.Attr and faDirectory) = 0 then
        if not AddFile(Path + '\' + SR.Name) then
          Inc(Skipped);
      SearchOpen := FindNext(SR) = 0;
    end;
  finally
    FindClose(SR);  { 循环中途抛异常也保证释放搜索句柄 }
  end;
  if Skipped > 0 then
    ShowMessage(Format('已跳过 %d 个MD5计算失败的文件(文件被占用或损坏)', [Skipped]));
end;

function TForm1.AddFile(const FilePath: string): Boolean;
var
  Item: TListItem;
  MD5, SizeStr, FileName: string;
  SizeBytes: Int64;
  Company, Product, Desc, Version, OrigName, VerInfo: string;
  ProcessNamePat, Md5Pat, BlacklistPat, ControlTitlePat: string;
begin
  Result := False;
  if not FileExists(FilePath) then Exit;

  { 按完整路径去重: 完整路径存在 SubItems[10](隐藏, 去重用) }
  for Item in lvFiles.Items do
    if (Item.SubItems.Count > 10) and SameText(Item.SubItems[10], FilePath) then Exit;

  FileName := ExtractFileName(FilePath);
  MD5 := CalcMD5(FilePath);
  if MD5 = '' then
  begin
    { MD5计算失败(文件被占用/损坏)不入库, 防止"计算失败"被导出成无效误杀规则 }
    Exit;
  end;
  SizeStr := GetFileSizeStr(FilePath);
  SizeBytes := GetFileSizeBytes(FilePath);

  if GetFileVersionInfo(FilePath, Company, Product, Desc, Version, OrigName) then
    VerInfo := Version + ' / ' + Company
  else
    VerInfo := '-';

  { 特征值: 进程名/黑名单 取自文件名; 窗口标题/类名/尺寸/标题MD5 需"捕获窗口"后填入 }
  ProcessNamePat := FileName;                              { processName -> process }
  Md5Pat := LowerCase(MD5);                                { fileMd5 -> file_hash }
  BlacklistPat := FileName;                                { blacklist -> blacklist }

  { 每个文件1行; 窗口相关列先留空, 由"捕获窗口"填充 }
  Item := lvFiles.Items.Add;
  Item.Caption := IntToStr(lvFiles.Items.Count);
  Item.SubItems.Add(FileName);           { 0:文件名 }
  Item.SubItems.Add(MD5);                { 1:MD5 }
  Item.SubItems.Add(SizeStr);            { 2:大小 }
  Item.SubItems.Add(ProcessNamePat);     { 3:进程名特征 }
  Item.SubItems.Add(BlacklistPat);       { 4:黑名单特征 }
  Item.SubItems.Add('');                 { 5:窗口标题(捕获后填) }
  Item.SubItems.Add('');                 { 6:窗口类名(捕获后填) }
  Item.SubItems.Add('');                 { 7:窗口尺寸(捕获后填) }
  Item.SubItems.Add('');                 { 8:标题MD5-UTF8(捕获后填) }
  Item.SubItems.Add('');                 { 9:标题MD5-GBK(隐藏) }
  Item.SubItems.Add(FilePath);           { 10:完整路径(隐藏, 去重用) }
  Result := True;
end;

{ v3: 运行/附加目标, 抓真实主窗口 → 类名/标题/尺寸/标题MD5(U8+GBK) }
function TForm1.CaptureWindowOfItem(const ExePath: string; KillAfter: Boolean;
  out WCls, WTitle, WSize, Md5U, Md5G: string): Boolean;
var
  pid: DWORD; SI: TStartupInfo; PI: TProcessInformation;
  started: Boolean; tries: Integer;
begin
  Result := False;
  WCls := ''; WTitle := ''; WSize := ''; Md5U := ''; Md5G := '';
  pid := FindProcessByExeName(ExtractFileName(ExePath));
  started := False;
  FillChar(PI, SizeOf(PI), 0);

  if pid = 0 then
  begin
    { 附加不到 -> 启动它 }
    FillChar(SI, SizeOf(SI), 0);
    SI.cb := SizeOf(SI);
    if not CreateProcess(PChar(ExePath), nil, nil, nil, False, 0, nil,
      PChar(ExtractFilePath(ExePath)), SI, PI) then
      Exit;
    started := True;
    pid := PI.dwProcessId;
    CloseHandle(PI.hThread);
  end;

  try
    g_CapPid := pid; g_CapFound := False; g_CapHasTitle := False; g_CapArea := 0;
    for tries := 1 to 40 do                      { 最多等 ~10 秒 }
    begin
      EnumWindows(@EnumCapProc, 0);
      if g_CapFound and g_CapHasTitle then Break;
      if started and (WaitForSingleObject(PI.hProcess, 0) = WAIT_OBJECT_0) then
      begin
        EnumWindows(@EnumCapProc, 0);            { 进程已退出, 最后再抓一次 }
        Break;
      end;
      Sleep(250);
    end;
    if not g_CapFound then Exit;

    WCls := g_CapCls;
    WTitle := g_CapTitle;
    WSize := IntToStr(g_CapW) + 'x' + IntToStr(g_CapH);
    if WTitle <> '' then
    begin
      Md5U := Md5HexStr(WTitle, True);
      Md5G := Md5HexStr(WTitle, False);
    end;
    Result := True;
  finally
    if started then
    begin
      if KillAfter then TerminateProcess(PI.hProcess, 0);
      CloseHandle(PI.hProcess);
    end;
  end;
end;

procedure TForm1.btnCaptureClick(Sender: TObject);
var
  i, okCnt, failCnt: Integer;
  Item: TListItem;
  ExePath, WCls, WTitle, WSize, U, G: string;
begin
  if lvFiles.Items.Count = 0 then
  begin
    ShowMessage('请先添加文件');
    Exit;
  end;
  if MessageDlg('将"运行/附加"目标程序以抓取其真实窗口(类名/标题/尺寸/标题MD5)。'#13#10 +
      '仅处理选中行(未选=全部); 只对 .exe 有效; 请自行确认目标可安全运行。'#13#10#13#10 +
      '继续?', mtConfirmation, [mbYes, mbNo], 0) <> mrYes then Exit;

  Screen.Cursor := crHourGlass;
  try
    okCnt := 0; failCnt := 0;
    for i := 0 to lvFiles.Items.Count - 1 do
    begin
      Item := lvFiles.Items[i];
      if (lvFiles.SelCount > 0) and (not Item.Selected) then Continue;
      ExePath := Item.SubItems[10];
      if not SameText(ExtractFileExt(ExePath), '.exe') then
      begin
        Inc(failCnt);
        Continue;
      end;
      if CaptureWindowOfItem(ExePath, ckKillAfter.Checked, WCls, WTitle, WSize, U, G) then
      begin
        Item.SubItems[5] := WTitle;
        Item.SubItems[6] := WCls;
        Item.SubItems[7] := WSize;
        Item.SubItems[8] := U;
        Item.SubItems[9] := G;
        Inc(okCnt);
      end
      else
        Inc(failCnt);
    end;
    ShowMessage(Format('窗口采集完成: 成功 %d / 未捕获 %d'#13#10 +
      '未捕获=程序无窗口/启动失败/非EXE', [okCnt, failCnt]));
  finally
    Screen.Cursor := crDefault;
  end;
end;

{ 导出规则条数(与 GenerateXML/JSON 实际产出对齐, 供提示文案用) }
function TForm1.CountExportRules: Integer;
var
  i: Integer;
  Item: TListItem;
begin
  Result := 0;
  for i := 0 to lvFiles.Items.Count - 1 do
  begin
    Item := lvFiles.Items[i];
    Inc(Result, 2);                                    { processName + blacklist }
    if IsValidMD5Value(Item.SubItems[1]) then Inc(Result);          { fileMd5 }
    if Item.SubItems[5] <> '' then Inc(Result);                     { controlTitle }
    if IsValidMD5Value(Item.SubItems[8]) then Inc(Result);          { windowMd5 U8 }
    if IsValidMD5Value(Item.SubItems[9]) and
       (not SameText(Item.SubItems[9], Item.SubItems[8])) then Inc(Result);  { windowMd5 GBK }
  end;
end;

{ MD5值合法性: 32位十六进制。导出前过滤"计算失败"/空值, 双保险防误杀规则入库 }
function TForm1.IsValidMD5Value(const S: string): Boolean;
var
  i: Integer;
begin
  Result := Length(S) = 32;
  for i := 1 to Length(S) do
    if not CharInSet(S[i], ['0'..'9', 'a'..'f', 'A'..'F']) then
      Exit(False);
end;


function TForm1.CalcMD5(const FilePath: string): string;
var
  Stream: TFileStream;
  MD5: THashMD5;
  Buffer: array[0..65535] of Byte;
  ReadBytes: Integer;
begin
  Result := '';
  try
    Stream := TFileStream.Create(FilePath, fmOpenRead or fmShareDenyWrite);
    try
      MD5 := THashMD5.Create;
      while True do
      begin
        ReadBytes := Stream.Read(Buffer, SizeOf(Buffer));
        if ReadBytes <= 0 then Break;
        MD5.Update(Buffer, ReadBytes);
      end;
      Result := MD5.HashAsString;
    finally
      Stream.Free;
    end;
  except
    { 失败返回空串, 由AddFile跳过 + 导出过滤双保险, 不产生"计算失败"伪特征 }
    Result := '';
  end;
end;

function TForm1.GetFileSizeStr(const FilePath: string): string;
var
  SR: TSearchRec;
  Size: Int64;
begin
  Result := '未知';
  if FindFirst(FilePath, faAnyFile, SR) = 0 then
  begin
    Size := Int64(SR.FindData.nFileSizeHigh) shl 32 + SR.FindData.nFileSizeLow;
    FindClose(SR);
    if Size < 1024 then
      Result := Format('%d B', [Size])
    else if Size < 1024 * 1024 then
      Result := Format('%.1f KB', [Size / 1024])
    else if Size < 1024 * 1024 * 1024 then
      Result := Format('%.1f MB', [Size / 1024 / 1024])
    else
      Result := Format('%.2f GB', [Size / 1024 / 1024 / 1024]);
  end;
end;

function TForm1.GetFileSizeBytes(const FilePath: string): Int64;
var
  SR: TSearchRec;
begin
  Result := 0;
  if FindFirst(FilePath, faAnyFile, SR) = 0 then
  begin
    Result := Int64(SR.FindData.nFileSizeHigh) shl 32 + SR.FindData.nFileSizeLow;
    FindClose(SR);
  end;
end;

function TForm1.GetFileVersionInfo(const FilePath: string;
  var Company, Product, Desc, Version, OrigName: string): Boolean;
begin
  { 简化：不调用Windows API获取版本信息，避免var参数编译问题
    版本信息列显示"-"，不影响MD5/大小/特征码提取等核心功能 }
  Result := False;
  Company := '';
  Product := '';
  Desc := '';
  Version := '';
  OrigName := '';
end;


function TForm1.GenerateXML: string;
var
  i, ruleId: Integer;
  Item: TListItem;
  FileName, MD5, SizeStr: string;
  WTitle, WCls, WSize, Md5U, Md5G: string;
  Lines: TStringList;
  function X(const S: string): string;
  begin
    Result := StringReplace(S, '&', '&amp;', [rfReplaceAll]);
    Result := StringReplace(Result, '<', '&lt;', [rfReplaceAll]);
    Result := StringReplace(Result, '>', '&gt;', [rfReplaceAll]);
    Result := StringReplace(Result, '"', '&quot;', [rfReplaceAll]);
  end;
  procedure AddRule(kind, pattern, name, remark: string);
  begin
    Inc(ruleId);
    Lines.Add(Format('  <rule id="exp-%s" name="%s" kind="%s" action="kick" category="" source="工具" remark="%s" enabled="true">%s</rule>',
      [Format('%.4d', [ruleId]), X(name), X(kind), X(remark), X(pattern)]));
  end;
begin
  ruleId := 0;
  Lines := TStringList.Create;
  try
    Lines.Add('<?xml version="1.0" encoding="utf-8"?>');
    Lines.Add('<featureRules version="3" builtInVersion="qishi-tool" savedUtc="' +
      FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', Now) + 'Z">');
    for i := 0 to lvFiles.Items.Count - 1 do
    begin
      Item := lvFiles.Items[i];
      FileName := Item.SubItems[0];
      MD5 := Item.SubItems[1];
      SizeStr := Item.SubItems[2];
      WTitle := Item.SubItems[5];
      WCls := Item.SubItems[6];
      WSize := Item.SubItems[7];
      Md5U := Item.SubItems[8];
      Md5G := Item.SubItems[9];

      { 与 import_features.php 的 kindMap 对齐:
        processName->process, fileMd5->file_hash, blacklist->blacklist,
        controlTitle->window, windowMd5->window_md5 }
      AddRule('processName', FileName,
        Format('%s [进程名]', [FileName]), Format('Size:%s', [SizeStr]));
      if IsValidMD5Value(MD5) then
        AddRule('fileMd5', LowerCase(MD5),
          Format('%s [MD5]', [FileName]), Format('MD5:%s Size:%s', [Copy(MD5, 1, 8), SizeStr]));
      AddRule('blacklist', FileName,
        Format('%s [黑名单关键词]', [FileName]), Format('Size:%s', [SizeStr]));

      { 窗口: 仅"捕获窗口"后有值才导出 }
      if WTitle <> '' then
        AddRule('controlTitle', WTitle,
          Format('%s [窗口标题]', [FileName]),
          Format('类名:%s 尺寸:%s', [WCls, WSize]));
      if IsValidMD5Value(Md5U) then
        AddRule('windowMd5', Md5U,
          Format('%s [窗口标题MD5-U8]', [FileName]),
          Format('标题:%s 类名:%s 尺寸:%s', [WTitle, WCls, WSize]));
      if IsValidMD5Value(Md5G) and (not SameText(Md5G, Md5U)) then
        AddRule('windowMd5', Md5G,
          Format('%s [窗口标题MD5-GBK]', [FileName]),
          Format('标题:%s 类名:%s 尺寸:%s', [WTitle, WCls, WSize]));
    end;
    Lines.Add('</featureRules>');
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;


function TForm1.GenerateJSON: string;
var
  i: Integer;
  Item: TListItem;
  FileName, MD5, SizeStr, WTitle, WCls, WSize, Md5U, Md5G: string;
  Rules, OutL: TStringList;
  function JEsc(const S: string): string;
  begin
    Result := StringReplace(S, '\', '\\', [rfReplaceAll]);
    Result := StringReplace(Result, '"', '\"', [rfReplaceAll]);
    Result := StringReplace(Result, #13, '\r', [rfReplaceAll]);
    Result := StringReplace(Result, #10, '\n', [rfReplaceAll]);
    Result := StringReplace(Result, #9, '\t', [rfReplaceAll]);
  end;
  procedure AddRule(JType, Pattern, RName: string);
  begin
    Rules.Add(Format('    {"name": "%s", "type": "%s", "pattern": "%s", "action": "kick", "enabled": true}',
      [JEsc(RName), JType, JEsc(Pattern)]));
  end;
begin
  Rules := TStringList.Create;
  try
    for i := 0 to lvFiles.Items.Count - 1 do
    begin
      Item := lvFiles.Items[i];
      FileName := Item.SubItems[0];
      MD5 := Item.SubItems[1];
      SizeStr := Item.SubItems[2];
      WTitle := Item.SubItems[5];
      WCls := Item.SubItems[6];
      WSize := Item.SubItems[7];
      Md5U := Item.SubItems[8];
      Md5G := Item.SubItems[9];

      AddRule('process', FileName, Format('%s [进程名 Size:%s]', [FileName, SizeStr]));
      if IsValidMD5Value(MD5) then
        AddRule('file_hash', LowerCase(MD5),
          Format('%s [MD5:%s Size:%s]', [FileName, Copy(MD5, 1, 8), SizeStr]));
      AddRule('blacklist', FileName, Format('%s [黑名单关键词 Size:%s]', [FileName, SizeStr]));
      if WTitle <> '' then
        AddRule('window', WTitle, Format('%s [窗口标题 类名:%s 尺寸:%s]', [FileName, WCls, WSize]));
      if IsValidMD5Value(Md5U) then
        AddRule('window_md5', Md5U, Format('%s [窗口标题MD5-U8 标题:%s]', [FileName, WTitle]));
      if IsValidMD5Value(Md5G) and (not SameText(Md5G, Md5U)) then
        AddRule('window_md5', Md5G, Format('%s [窗口标题MD5-GBK 标题:%s]', [FileName, WTitle]));
    end;

    OutL := TStringList.Create;
    try
      OutL.Add('{');
      OutL.Add('  "version": 3,');
      OutL.Add('  "author": "擎天反挂",');
      OutL.Add('  "date": "' + FormatDateTime('yyyy-mm-dd', Now) + '",');
      OutL.Add('  "count": ' + IntToStr(Rules.Count) + ',');
      OutL.Add('  "features": [');
      for i := 0 to Rules.Count - 1 do
        if i < Rules.Count - 1 then
          OutL.Add(Rules[i] + ',')
        else
          OutL.Add(Rules[i]);
      OutL.Add('  ]');
      OutL.Add('}');
      Result := OutL.Text;
    finally
      OutL.Free;
    end;
  finally
    Rules.Free;
  end;
end;

procedure TForm1.btnExportClick(Sender: TObject);
var
  ExportText: string;
  SL: TStringList;
  FormatIdx: Integer;
begin
  if lvFiles.Items.Count = 0 then
  begin
    ShowMessage('请先添加文件');
    Exit;
  end;

  FormatIdx := MessageDlg('选择导出格式:'#13#10'  [是] = XML格式(可直接导入PHP网关)'#13#10'  [否] = JSON格式(API导入用)',
    mtConfirmation, [mbYes, mbNo, mbCancel], 0);

  if FormatIdx = mrYes then
  begin
    ExportText := GenerateXML;
    dlgSave.Filter := 'XML文件|*.xml';
    dlgSave.FileName := 'features_' + FormatDateTime('yyyymmdd_hhnnss', Now) + '.xml';
    dlgSave.Title := '导出特征库XML(可直接导入PHP网关)';
  end
  else if FormatIdx = mrNo then
  begin
    ExportText := GenerateJSON;
    dlgSave.Filter := 'JSON文件|*.json';
    dlgSave.FileName := 'features_' + FormatDateTime('yyyymmdd_hhnnss', Now) + '.json';
    dlgSave.Title := '导出特征库JSON(API导入用)';
  end
  else
    Exit;

  if dlgSave.Execute then
  begin
    SL := TStringList.Create;
    try
      SL.Text := ExportText;
      { PHP的simplexml对BOM敏感, 必须写无BOM的UTF-8, 否则导入报"XML解析失败" }
      SL.SaveToFile(dlgSave.FileName, TEncoding.GetEncoding(65001));
      ShowMessage(Format('导出成功!'#13#10'共 %d 个文件 / %d 条特征'#13#10'文件: %s'#13#10#13#10'可在PHP网关→特征库管理→导入特征库', [lvFiles.Items.Count, CountExportRules, dlgSave.FileName]));
    finally
      SL.Free;
    end;
  end;
end;

procedure TForm1.btnCopyClick(Sender: TObject);
var
  CopyText: string;
  FormatIdx: Integer;
begin
  if lvFiles.Items.Count = 0 then
  begin
    ShowMessage('请先添加文件');
    Exit;
  end;

  FormatIdx := MessageDlg('选择复制格式:'#13#10'  [是] = XML格式(可直接导入PHP网关)'#13#10'  [否] = JSON格式(API导入用)',
    mtConfirmation, [mbYes, mbNo, mbCancel], 0);

  if FormatIdx = mrYes then
    CopyText := GenerateXML
  else if FormatIdx = mrNo then
    CopyText := GenerateJSON
  else
    Exit;

  Clipboard.AsText := CopyText;
  ShowMessage(Format('已复制 %d 条特征到剪贴板'#13#10#13#10'可在PHP网关→特征库管理→导入特征库→粘贴导入', [CountExportRules]));
end;


procedure TForm1.btnDeleteClick(Sender: TObject);
var
  i: Integer;
begin
  { 删除选中的文件 }
  for i := lvFiles.Items.Count - 1 downto 0 do
    if lvFiles.Items[i].Selected then
      lvFiles.Items[i].Free;
end;

procedure TForm1.btnClearClick(Sender: TObject);
begin
  { 清空所有文件 }
  lvFiles.Items.Clear;
end;

procedure TForm1.lvFilesDblClick(Sender: TObject);
begin
  { 双击列表项，可扩展为查看详情 }
  if lvFiles.Selected <> nil then
    ShowMessage('文件: ' + lvFiles.Selected.SubItems[0] + #13#10 +
                'MD5: ' + lvFiles.Selected.SubItems[1]);
end;

end.
