unit uVmpMark;
{==================================================================}
{ VMP 保护标记单元 (Win32 / Win64 通用)                            }
{------------------------------------------------------------------}
{ 用法:                                                           }
{  1) 在需要保护的单元 uses 本单元;                                }
{  2) 函数体:                                                    }
{       VMProtectBeginVirtualization('项目.模块.函数');            }
{       try                                                       }
{         ... 原函数体 ...                                        }
{       finally                                                   }
{         VMProtectEnd;                                           }
{       end;                                                      }
{     try/finally 保证 Exit/异常路径也能配对 End (漏 End 会扩大   }
{     保护域, 属于事故高发点)。                                    }
{  3) 默认 USE_VMP 关闭 —— 普通编译不引入 SDK 依赖, 产物可直接跑;  }
{     打包前用 -DUSE_VMP 重编 (并保证 VMProtectSDK32/64.dll 在     }
{     编译产物目录), 再交给 VMProtect。                            }
{  4) 打包完成后 VMP 会内联保护码, 发布产物不再依赖 SDK DLL。      }
{==================================================================}
interface

{ 默认关闭: 正常构建无 VMProtectSDK 运行时依赖。
  需要生成"可交给 VMP 的带标记二进制"时, 用命令行 -DUSE_VMP 打开。 }
{.$DEFINE USE_VMP}

uses SysUtils;

const
  {$IFDEF WIN64}
  VMP_SDK_DLL = 'VMProtectSDK64.dll';
  {$ELSE}
  VMP_SDK_DLL = 'VMProtectSDK32.dll';
  {$ENDIF}

{$IFDEF USE_VMP}
procedure VMProtectBegin(const aName: PAnsiChar); stdcall;
  external VMP_SDK_DLL name 'VMProtectBegin';
procedure VMProtectBeginMutation(const aName: PAnsiChar); stdcall;
  external VMP_SDK_DLL name 'VMProtectBeginMutation';
procedure VMProtectBeginVirtualization(const aName: PAnsiChar); stdcall;
  external VMP_SDK_DLL name 'VMProtectBeginVirtualization';
procedure VMProtectBeginUltra(const aName: PAnsiChar); stdcall;
  external VMP_SDK_DLL name 'VMProtectBeginUltra';
procedure VMProtectEnd; stdcall;
  external VMP_SDK_DLL name 'VMProtectEnd';
{$ELSE}
{ 无 VMP 时空实现: 保证工程在任何环境下都能编译运行 }
procedure VMProtectBegin(const aName: PAnsiChar); stdcall;
procedure VMProtectBeginMutation(const aName: PAnsiChar); stdcall;
procedure VMProtectBeginVirtualization(const aName: PAnsiChar); stdcall;
procedure VMProtectBeginUltra(const aName: PAnsiChar); stdcall;
procedure VMProtectEnd; stdcall;
{$ENDIF}

implementation

{$IFNDEF USE_VMP}
procedure VMProtectBegin(const aName: PAnsiChar); begin end;
procedure VMProtectBeginMutation(const aName: PAnsiChar); begin end;
procedure VMProtectBeginVirtualization(const aName: PAnsiChar); begin end;
procedure VMProtectBeginUltra(const aName: PAnsiChar); begin end;
procedure VMProtectEnd; begin end;
{$ENDIF}

end.
