program SpawnTool;

{ 擎天智能 · LF 刷怪配置器
   · VCL 皮肤内嵌 Cyan Night（STYLE_CYAN，做法与 proj6 完全一致）
   · 主界面无日志区；点「开始处理」/「取消智能刷怪」时弹出 HUD 浮窗输出日志
   注意：本 dpr 绝不能加 RTTI EXPLICIT 指令 —— 会清空 RTTI 导致皮肤静默失效。 }

uses
  System.SysUtils, System.Classes,
  Vcl.Forms, Vcl.Styles, Vcl.Themes,
  uSpawnCore in 'uSpawnCore.pas',
  uSpawnGen in 'uSpawnGen.pas',
  uHud in 'uHud.pas',
  uMain in 'uMain.pas';

{ 内嵌皮肤资源（rc 里：STYLE_CYAN VCLSTYLE "styles\\CyanNight.vsf"），
  已用 cgrc.exe -c65001 SpawnTool.rc 预编译为 SpawnTool.res。 }
{$R 'SpawnTool.res'}

const
  STYLE_RES_NAME = 'STYLE_CYAN';     // 资源名
  STYLE_INTERNAL = 'Cyan Night';     // vsf 内部名

procedure DBG(const S: string);
var
  f: Text;
  P: string;
begin
  Exit;  { v1.2: style_debug.log 停止输出(用户要求)。排皮肤问题时删除本行即可恢复诊断。 }
  try
    P := ExtractFilePath(ParamStr(0)) + 'style_debug.log';
    AssignFile(f, P);
    if FileExists(P) then Append(f) else Rewrite(f);
    WriteLn(f, S);
    Flush(f);
    CloseFile(f);
  except
  end;
end;

var
  F: TMainForm;
  i: Integer;
  ok: Boolean;
begin
  Application.Initialize;
  Application.Title := '擎天智能 · LF 刷怪配置器 ' + uMain.APP_VER;

  DBG('--- begin, res=' + STYLE_RES_NAME + ', expect=' + STYLE_INTERNAL);

  { 第 1 步：注册内嵌资源。注意——这一步"报错"不代表失败（ECustomStyleException
    会复用上一次的错误文本），资源其实已注册成功。所以只记录，由第 2/3 步判定。 }
  try
    TStyleManager.LoadFromResource(HInstance, STYLE_RES_NAME);
    DBG('LoadFromResource returned OK');
  except
    on E: Exception do
      DBG('LoadFromResource raised (可能无害): ' + E.ClassName + ' : ' + E.Message);
  end;

  { 第 2 步：枚举真实注册名（用于诊断与精确选中） }
  try
    for i := 0 to High(TStyleManager.StyleNames) do
      DBG('  registered [' + IntToStr(i) + '] ' + TStyleManager.StyleNames[i]);
  except
    on E: Exception do
      DBG('enumerate StyleNames raised: ' + E.ClassName + ' : ' + E.Message);
  end;

  { 第 3 步：用内部名精确匹配 StyleNames 再 SetStyle（绝不 fallback 到别的样式） }
  ok := False;
  for i := 0 to High(TStyleManager.StyleNames) do
    if SameText(TStyleManager.StyleNames[i], STYLE_INTERNAL) then
    begin
      try
        TStyleManager.SetStyle(TStyleManager.StyleNames[i]);
        ok := True;
        DBG('SetStyle OK -> active=' + TStyleManager.ActiveStyle.Name);
      except
        on E: Exception do
          DBG('SetStyle FAILED: ' + E.ClassName + ' : ' + E.Message);
      end;
      Break;
    end;
  if not ok then
    DBG('FAIL: ' + STYLE_INTERNAL + ' 未出现在已注册样式列表中，退回系统主题');

  Application.CreateForm(TMainForm, F);
  F.BuildUI;
  Application.Run;
end.
