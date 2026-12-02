unit uPluginGenerator;

interface

uses
  Windows, SysUtils, Classes, System.JSON, System.NetEncoding;

function GeneratePluginDLL(const TemplateDLL, OutputDLL, ServerIP: string;
  ServerPort: Integer; const EncryptKey, AuthToken: string; DisableVM: Boolean;
  out ErrMsg: string): Boolean;

implementation

function GeneratePluginDLL(const TemplateDLL, OutputDLL, ServerIP: string;
  ServerPort: Integer; const EncryptKey, AuthToken: string; DisableVM: Boolean;
  out ErrMsg: string): Boolean;
var
  hUpdate: THandle;
  ConfigJson: string;
  bytes: TBytes;
  JSONObj: TJSONObject;
begin
  Result := False;
  ErrMsg := '';

  if not FileExists(TemplateDLL) then
  begin
    ErrMsg := 'Template DLL not found: ' + TemplateDLL;
    Exit;
  end;

  try
    CopyFile(PChar(TemplateDLL), PChar(OutputDLL), False);
  except
    on E: Exception do
    begin
      ErrMsg := 'Copy DLL failed: ' + E.Message;
      Exit;
    end;
  end;

  JSONObj := TJSONObject.Create;
  try
    { v2.2 P0-1: client_token=客户端部署令牌(与网关 M2 令牌分离, 仅能注册会话);
      encrypt_key 已废弃(v1.5 通道密钥动态派生), 不再写入 }
    JSONObj.AddPair('server_ip', ServerIP);
    JSONObj.AddPair('server_port', TJSONNumber.Create(ServerPort));
    JSONObj.AddPair('client_token', AuthToken);
    JSONObj.AddPair('disable_vm', TJSONBool.Create(DisableVM));
    ConfigJson := JSONObj.ToString;
  finally
    JSONObj.Free;
  end;

  bytes := TEncoding.UTF8.GetBytes(ConfigJson);

  hUpdate := BeginUpdateResource(PChar(OutputDLL), False);
  if hUpdate = 0 then
  begin
    ErrMsg := 'BeginUpdateResource failed, last error: ' + IntToStr(GetLastError);
    Exit;
  end;

  try
    if not UpdateResource(hUpdate, PChar(10), 'AC_CONFIG', 0,
       @bytes[0], Length(bytes)) then
    begin
      ErrMsg := 'UpdateResource failed, last error: ' + IntToStr(GetLastError);
      EndUpdateResource(hUpdate, True);
      Exit;
    end;

    if not EndUpdateResource(hUpdate, False) then
    begin
      ErrMsg := 'EndUpdateResource failed, last error: ' + IntToStr(GetLastError);
      Exit;
    end;

    Result := True;
  except
    on E: Exception do
    begin
      EndUpdateResource(hUpdate, True);
      ErrMsg := 'Write resource exception: ' + E.Message;
    end;
  end;
end;

end.
