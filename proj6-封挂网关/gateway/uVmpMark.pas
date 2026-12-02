﻿unit uVmpMark;
{==================================================================}
{ VMP 保护标记单元 - 网关 AntiCheatService (Win32)                }
{------------------------------------------------------------------}
{ 用法:                                                           }
{  1) 安装 VMProtect 后, 确保其 SDK 里 Delphi 声明路径可用         }
{     或按本机 {VMP}\SDK\Delphi 的 VMProtectSDK 声明微调下面引用.  }
{  2) 在要保护的“函数体顶部”插入:                                 }
{       VMProtectBeginVirtualization('标记名');  { 虚拟化(最强) }   }
{       // 或 VMProtectBeginMutation(...) 变异 / VMProtectBeginUltra(...) }
{     在“函数体末尾”(或 return 前) 插入:                         }
{       VMProtectEnd;                                             }
{  3) 关掉本文件 {DEFINE USE_VMP} 即切回普通编译(无VMP时也可跑).    }
{  4) 用 VMProtect 打开 exe 时, 勾选带VMProtectBegin标记的函数     }
{     或让 VMP“按源标记”自动识别, 即可完成脱壳(不再依赖SDK DLL).   }
{==================================================================}
interface

{$DEFINE USE_VMP}   // 开启 VMP 标记; 移除此行即整体关闭

uses SysUtils;

{$IFDEF USE_VMP}
// VMP 依赖期由 VMProtectSDK32.dll 提供桩; 正式发布时标记被替换为保护码
procedure VMProtectBegin(const aName: AnsiString); stdcall;
  external 'VMProtectSDK32' name 'VMProtectBegin';
procedure VMProtectBeginMutation(const aName: AnsiString); stdcall;
  external 'VMProtectSDK32' name 'VMProtectBeginMutation';
procedure VMProtectBeginVirtualization(const aName: AnsiString); stdcall;
  external 'VMProtectSDK32' name 'VMProtectBeginVirtualization';
procedure VMProtectBeginUltra(const aName: AnsiString); stdcall;
  external 'VMProtectSDK32' name 'VMProtectBeginUltra';
procedure VMProtectEnd; stdcall;
  external 'VMProtectSDK32' name 'VMProtectEnd';
{$ELSE}
// 无 VMP 时空实现: 保证工程在任何环境下都能编译运行
procedure VMProtectBegin(const aName: AnsiString); stdcall;
procedure VMProtectBeginMutation(const aName: AnsiString); stdcall;
procedure VMProtectBeginVirtualization(const aName: AnsiString); stdcall;
procedure VMProtectBeginUltra(const aName: AnsiString); stdcall;
procedure VMProtectEnd; stdcall;
{$ENDIF}

implementation

{$IFNDEF USE_VMP}
procedure VMProtectBegin(const aName: AnsiString); begin end;
procedure VMProtectBeginMutation(const aName: AnsiString); begin end;
procedure VMProtectBeginVirtualization(const aName: AnsiString); begin end;
procedure VMProtectBeginUltra(const aName: AnsiString); begin end;
procedure VMProtectEnd; begin end;
{$ENDIF}

end.
