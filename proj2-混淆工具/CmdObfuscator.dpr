program CmdObfuscator;

uses
  System.SysUtils,
  System.IOUtils,
  Vcl.Forms,
  MainUnit in 'MainUnit.pas' {MainForm},
  uSkin in 'uSkin.pas';

{$R *.res}
{$R 'skin.res' 'skin.rc'}

begin
  { v1.7 命令行模式: CmdObfuscator.exe /obfs2 <脚本目录>
    二代HMAC集合版混淆(23命令×20变体=460混名, 无GUI, 强制备份到 backup\),
    便于批量/脚本化调用。 }
  if (ParamCount >= 2) and SameText(ParamStr(1), '/obfs2') then
  begin
    RunObfs2Console(ParamStr(2));
    Exit;
  end;

  { v1.9 命令行还原模式: CmdObfuscator.exe /restore <脚本目录>
    对带首行标记的二代混淆文件做 HMAC 还原(去标记 + 混名->命令名),
    无标记文件跳过不触碰; 无GUI, 强制备份到 backup\。 }
  if (ParamCount >= 2) and SameText(ParamStr(1), '/restore') then
  begin
    RunRestoreConsole(ParamStr(2));
    Exit;
  end;

  Application.Initialize;

  { 加载内嵌的 Cyan Night 皮肤(与网关同款)。
    必须在 CreateForm 之前 —— 皮肤要在窗体创建前就位,
    VCL 才会在控件首次绘制时走皮肤管线。失败会退回系统默认主题, 不影响功能。 }
  LoadEmbeddedSkin;

  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
