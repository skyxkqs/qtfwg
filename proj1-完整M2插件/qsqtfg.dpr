library qsqtfg;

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
  uObfs2,
  uUtils,
  uCmdObfuscate,
  uAuthCore,
  uAuthForm,
  uCmdHandler,
  uAntiDebug,
  uAcCheck,
  uAntiCheatSpeed,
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
  g_AuthFilePath := ExtractFilePath(GetModuleName(HInstance)) + DecStrGbk([$63, $47, $27, $0C, $FC, $DB, $F0, $81, $7B, $47, $3E, $11]);

  g_IsAuthOK      := False;
  g_VersionFileOK := False;

  LoadConfig;
  { 封挂网关配置: MenuDemo.ini网关地址 + 从引擎!Setup.txt提取区服名 }
  LoadAcConfig;
  { v2.2.3 的二代混淆映射自检日志已移除(2026-09-26, 用户"不用在M2输出")——
    映射表打在 M2 日志有泄露混名风险; 核对需求由混淆端/验证脚本承担 }
  { v2.0.27: 巡航配置随M2启动加载(原只在保存后加载, M2重启后配置全回默认值) }
  LoadCruiseConfig;
  g_MachineCode := GetFinalMachineCode;

  { 反调试检测: 服务器进程被调试说明有人逆向插件, 记日志留痕(不阻断,
    避免误报影响业务; 日志出现此行时人工排查服务器安全) }
  try
    g_DebuggerDetected := DetectDebugger;
  except
    g_DebuggerDetected := '';
  end;

  WriteDebugLog('========================================');
  WriteDebugLog('插件初始化');
  WriteDebugLog('机器码: ' + g_MachineCode);
  if g_DebuggerDetected <> '' then
  begin
    WriteDebugLog('[安全警告] 检测到调试环境: ' + g_DebuggerDetected);
    M2Log('[安全警告] 检测到调试环境: ' + g_DebuggerDetected, True);
  end;

  if not g_VersionFileOK then
  begin
    // 授权环境失败统一延迟到 EngineStartComplete 底部输出
  end
  else
  begin
    g_IsAuthOK := CheckLocalAuthFile;
    // 未授权提示延迟到 EngineStartComplete 底部统一输出
  end;

  { v2.4: 封挂已移到「反挂下发网关」—— 由网关按区服开关把封挂模块下发给客户端;
    M2 侧不再做反向校验/踢无心跳玩家(原 AcCheckStart 调用已移除, uAcCheck 单元已删)。
    封速模块仍独立运行, 其网关端点/令牌由 LoadAcConfig 提供。 }
  { 已恢复完整版: 反向校验线程(授权通过且封挂开启时才工作, 其余情况自动休眠) }
  AcCheckStart;

  // 插件描述 (加密, GBK中文)
  S := DecStr([$51, $70, $1D, $58, $50, $66, $16, $58, $A0, $D1, $EA, $86]);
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
    MenuCap := DecStr([$D4, $D0, $9C, $CD, $2A, $5A, $6F, $4E, $D8, $EE, $9E, $D0]);
  g_AppFunc.Menu.Add(g_AppFunc.PluginID, MainMenu,
    PAnsiChar(MenuCap), 1001, Menu_ShowAuthClick);
  end;
end;

procedure UnInit; stdcall;
begin
  { v2.0: 先Join复核线程再停反向校验 —— 线程还活着时卸载DLL会跑已卸载代码 }
  StopOnlineCheck;
  AcCheckStop;
  M2Log('CDK 授权插件已卸载', False);
end;

exports
  Init,
  UnInit,
  HookNpcLoadConditionCmd,
  HookNpcConditionProcess,
  HookNpcLoadActionCmd,
  HookNpcActionProcess,
  HookEngineStartComplete,
  HookPlayerLogin4,
  HookPlayerFree,
  HookPlayerRun,
  HookPlayerProcessMsgBegin,
  HookPkAttackChain name 'HookBaseObjectAttack',   { v2.0.33: 封挂直通+被打记录 }
  HookPkMagicChain name 'HookBaseObjectMagicAttack',
  HookUserCommand,
  { v2.2.3: 二代混淆文件级解密钩子(脚本首行 ;-------****------- 触发) }
  HookDecryptScriptFile,
  { v2.1: 授权核心导出(供VMP按名保护授权判定函数) }
  CheckLocalAuthFile name 'uAuthCore_CheckLocalAuthFile',
  AuthVerifyCDK name 'uAuthCore_VerifyCDKWithGateway',
  GetFinalMachineCode name 'uAuthCore_GetFinalMachineCode',
  GetVersionFileHash name 'uAuthCore_GetVersionFileHash',
  StartupOnlineCheck name 'uAuthCore_StartupOnlineCheck',
  AuthOnlineReviewEntry name 'uAuthCore_OnlineReview',
  { v2.1: 密钥/公钥导出(供VMP按名保护公钥与命令表解密密钥逻辑) }
  uCrypto.RegisterPublicKeyRaw name 'uCrypto_RegisterPublicKeyRaw',
  uCrypto.RegisterPublicKey name 'uCrypto_RegisterPublicKey',
  uCrypto.CryptoPubKeyAvailable name 'uCrypto_CryptoPubKeyAvailable',
  uCmdObfuscate.DecodeObfuscatedCommand name 'uCmdObfuscate_DecodeObfuscatedCommand';

begin
  // 关键区初始化由各单元 initialization 段完成
end.


