library qtzngj;

{===============================================================================}
{  CDK 授权插件 - 模块化版本                                                    }
{  编译设置: 关闭调试信息 / 开启优化 / 关闭栈帧  (反编译防护)                    }
{  敏感字符串运行时解密, 静态分析无法直接搜索到 URL / 密钥 / QQ                  }
{===============================================================================}

{$WARN UNSAFE_CODE OFF}
{$WARN UNSAFE_TYPE OFF}
{$WARN UNSAFE_CAST OFF}

{---- 反编译防护: 编译期设置 ----}
{$D-}   // 不生成调试信息
{$L-}   // 不生成本地符号信息
{$Y-}   // 不生成引用信息
{$O+}   // 开启代码优化
{$W-}   // 不生成栈帧 (减小体积, 增加反编译难度)
{ ON}
{ EXPLICIT METHODS([]) PROPERTIES([]) FIELDS([])}

uses
  Windows,
  SysUtils,
  Classes,
  CRCUtils,
  PluginTypeDef,
  PluginInterface,
  PluginDelphiUtils,
  Vcl.Forms,
  Vcl.StdCtrls,
  Vcl.Dialogs,
  Vcl.Graphics,
  Vcl.Clipbrd,
  System.Net.HttpClient,
  System.JSON,
  System.IniFiles,
  System.NetEncoding,
  System.Hash,
  System.DateUtils,
  Winapi.Winsock2,
  uStrCrypt,
  uCrypto,
  uUtils,
  uAuthCore,
  uAuthForm,
  uCruiseCmd;



function Init(AppFunc: PAppFuncDef; AppFuncCrc: DWORD;
  ExtParam: DWORD; Desc: PAnsiChar; var DescLen: DWORD): BOOL; stdcall;
var
  S: AnsiString;
  MainMenu: _TMenuItem;
  CopyLen: DWORD;
  AuthName, MenuCap: AnsiString;  { AuthName: 兼容保留; MenuCap: 传引擎菜单名(GBK字节) }
begin
  Result := True;
  if Crc32(PByte(AppFunc), SizeOf(TAppFuncDef)) <> AppFuncCrc then
  begin
    Result := False;
    Exit;
  end;

  g_AppFunc := AppFunc^;

  // 授权文件路径 (加密字符串, 按GBK解码保证中文文件名正确)
  g_AuthFilePath := ExtractFilePath(GetModuleName(HInstance)) + DecStrGbk([$63, $40, $2C, $16, $FD, $D6, $F0, $81, $7B, $47, $3E, $11]);

  g_IsAuthOK      := False;
  g_VersionFileOK := False;

  LoadConfig;
  { 授权配置: qsqtfg.ini 的 LastCheck/PubKeys/PubKeyVersion }
  LoadAcConfig;
  { v2.0.27: 巡航配置随M2启动加载(原只在保存后加载, M2重启后配置全回默认值) }
  LoadCruiseConfig;
  g_MachineCode := GetFinalMachineCode;

  WriteDebugLog('========================================');
  WriteDebugLog('插件初始化');
  WriteDebugLog('机器码: ' + g_MachineCode);
  if not g_VersionFileOK then
  begin
    // 授权环境失败统一延迟到 EngineStartComplete 底部输出
  end
  else
  begin
    g_IsAuthOK := CheckLocalAuthFile;
    // 未授权提示延迟到 EngineStartComplete 底部统一输出
  end;

  // 插件描述 (加密, GBK中文)
  S := DecStr([$D5, $D2, $9A, $94, $4C, $7B, $1A, $2C, $AB, $E6, $ED, $82, $5E, $1F, $61, $19]);
  if (Desc <> nil) and (DescLen > 0) then
  begin
    CopyLen := Length(S);
    if CopyLen >= DescLen then CopyLen := DescLen - 1;
    Move(S[1], Desc^, CopyLen);
    Desc[CopyLen] := #0;
    DescLen := CopyLen;
  end;

  // 注册菜单 (加密菜单名)
  MainMenu := g_AppFunc.Menu.GetMainMenu;
  if MainMenu <> nil then
  begin
    MenuCap := DecStr([$D5, $D2, $9A, $94, $4C, $7B, $1A, $2C, $AB, $E6, $ED, $82, $5E, $1F, $61, $19]);
  g_AppFunc.Menu.Add(g_AppFunc.PluginID, MainMenu,
    PAnsiChar(MenuCap), 1001, Menu_ShowAuthClick);
  end;
end;

procedure UnInit; stdcall;
begin
  { v2.0: 先Join复核线程再停反向校验 —— 线程还活着时卸载DLL会跑已卸载代码 }
  StopOnlineCheck;
  M2Log('CDK 授权插件已卸载', False);
end;

exports
  Init,
  UnInit,
  HookEngineStartComplete,
  HookPkAttackChain name 'HookBaseObjectAttack',   { v2.0.33: 被打记录 }
  HookPkMagicChain name 'HookBaseObjectMagicAttack',
  HookUserCommand,
  { v2.1: 授权核心导出(供VMP按名保护授权判定函数) }
  CheckLocalAuthFile name 'uAuthCore_CheckLocalAuthFile',
  AuthVerifyCDK name 'uAuthCore_VerifyCDKWithGateway',
  GetFinalMachineCode name 'uAuthCore_GetFinalMachineCode',
  GetVersionFileHash name 'uAuthCore_GetVersionFileHash',
  StartupOnlineCheck name 'uAuthCore_StartupOnlineCheck',
  AuthOnlineReviewEntry name 'uAuthCore_OnlineReview',
  { v2.1: 密钥/公钥导出(供VMP按名保护公钥逻辑) }
  uCrypto.RegisterPublicKeyRaw name 'uCrypto_RegisterPublicKeyRaw',
  uCrypto.RegisterPublicKey name 'uCrypto_RegisterPublicKey',
  uCrypto.CryptoPubKeyAvailable name 'uCrypto_CryptoPubKeyAvailable';

begin
  // 关键区初始化由各单元 initialization 段完成
end.


