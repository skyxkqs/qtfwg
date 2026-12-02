unit uWrapper;

interface

uses
  System.SysUtils, System.Classes, System.IOUtils, Winapi.Windows;

type
  TWrapperConfig = record
    ServerIP: string;
    ServerPort: Integer;
    EncryptKey: string;
    Signatures: string;
    GatewayURL: string;
  end;

  TGroupIconDir = packed record
    idReserved: Word;
    idType: Word;
    idCount: Word;
  end;
  PGroupIconDir = ^TGroupIconDir;

  TGroupIconDirEntry = packed record
    bWidth: Byte;
    bHeight: Byte;
    bColorCount: Byte;
    bReserved: Byte;
    wPlanes: Word;
    wBitCount: Word;
    dwBytesInRes: DWORD;
    nID: Word;
  end;
  PGroupIconDirEntry = ^TGroupIconDirEntry;

  TIconCopyCtx = record
    hUpdate: THandle;
    hSource: HMODULE;
  end;

  TWrapperProgress = procedure(Sender: TObject; Percent: Integer; Msg: string) of object;

  TLauncherWrapper = class
  private
    FTemplatePath: string;
    FOnProgress: TWrapperProgress;
    function XorCrypt(const Data: TBytes; const Key: string): TBytes;
    procedure DoProgress(Percent: Integer; Msg: string);
    procedure CopyIconAndVersion(const SourceFile, TargetFile: string);
  public
    constructor Create(const ATemplatePath: string);
    function Wrap(const OriginalLauncher: string; const OutputPath: string;
      const Config: TWrapperConfig): Boolean;
    property OnProgress: TWrapperProgress
      read FOnProgress write FOnProgress;
  end;

implementation

const
  RES_TYPE_LAUNCHER = 'ORIGINAL_LAUNCHER';
  RES_TYPE_CONFIG = 'AC_CONFIG';
  RES_ID_LAUNCHER = 100;
  RES_ID_CONFIG = 101;

function EnumGroupIconCallback(hModule: HMODULE; lpszType, lpszName: PChar; lParam: LONG_PTR): BOOL; stdcall;
var
  hRes: HRSRC;
  hGlobal: HGLOBAL;
  pData: Pointer;
  dwSize: DWORD;
  Ctx: TIconCopyCtx;
  pDir: PGroupIconDir;
  pEntry: PGroupIconDirEntry;
  i: Integer;
  IconID: Integer;
begin
  Ctx := PIconCopyCtx(lParam)^;
  hRes := FindResource(hModule, lpszName, RT_GROUP_ICON);
  if hRes = 0 then begin Result := True; Exit; end;
  dwSize := SizeofResource(hModule, hRes);
  hGlobal := LoadResource(hModule, hRes);
  pData := LockResource(hGlobal);
  // write icon group
  UpdateResource(Ctx.hUpdate, RT_GROUP_ICON, lpszName, 0, pData, dwSize);
  // enumerate icon group entries, copy each icon image
  pDir := PGroupIconDir(pData);
  pEntry := PGroupIconDirEntry(PByte(pData) + SizeOf(TGroupIconDir));
  for i := 0 to pDir.idCount - 1 do
  begin
    IconID := pEntry.nID;
    hRes := FindResource(hModule, MAKEINTRESOURCE(IconID), RT_ICON);
    if hRes <> 0 then
    begin
      dwSize := SizeofResource(hModule, hRes);
      hGlobal := LoadResource(hModule, hRes);
      pData := LockResource(hGlobal);
      UpdateResource(Ctx.hUpdate, RT_ICON, MAKEINTRESOURCE(IconID), 0, pData, dwSize);
    end;
    Inc(pEntry);
  end;
  Result := False; // only copy the first icon group
end;

{ TLauncherWrapper }

constructor TLauncherWrapper.Create(const ATemplatePath: string);
begin
  FTemplatePath := ATemplatePath;
end;

function TLauncherWrapper.XorCrypt(const Data: TBytes; const Key: string): TBytes;
var
  i: Integer;
begin
  Result := Copy(Data, 0, Length(Data));
  for i := 0 to Length(Result) - 1 do
    Result[i] := Result[i] xor Ord(Key[(i mod Length(Key)) + 1]);
end;

procedure TLauncherWrapper.DoProgress(Percent: Integer; Msg: string);
begin
  if Assigned(FOnProgress) then
    FOnProgress(Self, Percent, Msg);
end;

function TLauncherWrapper.Wrap(const OriginalLauncher: string;
  const OutputPath: string; const Config: TWrapperConfig): Boolean;
var
  LauncherBytes, ConfigBytes, EncLauncher, EncConfig: TBytes;
  ConfigJson: string;
  hUpdate: THandle;
  Success: Boolean;
begin
  Result := False;

  if not FileExists(FTemplatePath) then
  begin
    DoProgress(0, '错误: 模板文件不存在');
    Exit;
  end;
  if not FileExists(OriginalLauncher) then
  begin
    DoProgress(0, '错误: 原始登录器不存在');
    Exit;
  end;

  try
    DoProgress(10, '读取原始登录器...');
    LauncherBytes := TFile.ReadAllBytes(OriginalLauncher);

    DoProgress(30, '加密配置...');
    ConfigJson := Format(
      '{"server_ip":"%s","server_port":%d,"encrypt_key":"%s","gateway_url":"%s","signatures":%s}',
      [Config.ServerIP, Config.ServerPort, Config.EncryptKey,
       Config.GatewayURL, Config.Signatures]);
    ConfigBytes := TEncoding.UTF8.GetBytes(ConfigJson);

    DoProgress(50, '加密登录器...');
    EncLauncher := XorCrypt(LauncherBytes, Config.EncryptKey);
    EncConfig := XorCrypt(ConfigBytes, Config.EncryptKey);

    DoProgress(60, '复制模板...');
    TFile.Copy(FTemplatePath, OutputPath, True);

    DoProgress(70, '嵌入资源...');
    hUpdate := BeginUpdateResource(PChar(OutputPath), False);
    if hUpdate = 0 then
    begin
      DoProgress(0, '错误: 无法打开资源');
      Exit;
    end;

    Success := UpdateResource(hUpdate, PChar(RES_TYPE_LAUNCHER),
      MAKEINTRESOURCE(RES_ID_LAUNCHER), 0, @EncLauncher[0], Length(EncLauncher));

    if Success then
      Success := UpdateResource(hUpdate, PChar(RES_TYPE_CONFIG),
        MAKEINTRESOURCE(RES_ID_CONFIG), 0, @EncConfig[0], Length(EncConfig));

    if not Success then
    begin
      EndUpdateResource(hUpdate, True);
      DoProgress(0, '错误: 嵌入资源失败');
      Exit;
    end;

    EndUpdateResource(hUpdate, False);

    // copy original launcher icon and version info
    DoProgress(85, '复制图标和版本信息...');
    CopyIconAndVersion(OriginalLauncher, OutputPath);

    DoProgress(100, '封装完成: ' + OutputPath);
    Result := True;

  except
    on E: Exception do
      DoProgress(0, '错误: ' + E.Message);
  end;
end;

procedure TLauncherWrapper.CopyIconAndVersion(const SourceFile, TargetFile: string);
var
  hSource: HMODULE;
  hUpdate: THandle;
  Ctx: TIconCopyCtx;
  hRes: HRSRC;
  hGlobal: HGLOBAL;
  pData: Pointer;
  dwSize: DWORD;
begin
  hSource := LoadLibraryEx(PChar(SourceFile), 0, LOAD_LIBRARY_AS_DATAFILE or LOAD_LIBRARY_AS_IMAGE_RESOURCE);
  if hSource = 0 then Exit;
  try
    hUpdate := BeginUpdateResource(PChar(TargetFile), False);
    if hUpdate = 0 then Exit;
    try
      // copy icons
      Ctx.hUpdate := hUpdate;
      Ctx.hSource := hSource;
      EnumResourceNames(hSource, RT_GROUP_ICON, @EnumGroupIconCallback, LONG_PTR(@Ctx));
      // copy version info
      hRes := FindResource(hSource, MAKEINTRESOURCE(1), RT_VERSION);
      if hRes <> 0 then
      begin
        dwSize := SizeofResource(hSource, hRes);
        hGlobal := LoadResource(hSource, hRes);
        pData := LockResource(hGlobal);
        UpdateResource(hUpdate, RT_VERSION, MAKEINTRESOURCE(1), 0, pData, dwSize);
      end;
      EndUpdateResource(hUpdate, False);
    except
      EndUpdateResource(hUpdate, True);
    end;
  finally
    FreeLibrary(hSource);
  end;
end;

end.
