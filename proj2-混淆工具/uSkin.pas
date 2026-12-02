unit uSkin;

{ 通用 VCL Styles 皮肤加载单元 (与网关 Cyan Night 同款)

  设计要点:
   1. 皮肤资源类型必须是 VCLSTYLE, 不是 RCDATA。
   2. Vcl.Styles 必须放 interface 段 uses (加载实现在这个单元)。
   3. 必须在 Application.CreateForm 之前 SetStyle。
   4. 判定成败只看 StyleNames 内容 + ActiveStyle.Name, 绝不能看 E.Message ——
      ECustomStyleException 会复用上一次的错误文本, 极易误判。
   5. 【重要】匹配循环里必须直接访问 TStyleManager.StyleNames 属性,
      绝不能把它缓存到局部变量 —— 第一次枚举会抛一次性假异常,
      缓存写法会导致循环一次都不执行(皮肤静默失效); 直接访问属性则第二次就正常。
   6. 若工程 dpr 里存在 RTTI EXPLICIT 指令(花括号写法, 把 RTTI 全清空),
      必须删掉。RTTI 被清空后 Vcl.Styles 的样式类注册机制失效,
      皮肤会"静默失效" —— 不报错, 但界面退回系统经典外观。 }

interface

uses
  Vcl.Controls, Vcl.StdCtrls, Vcl.ExtCtrls, Vcl.Graphics,
  System.UITypes, System.Classes, System.SysUtils,
  Vcl.Themes, Vcl.Styles;

const
  SKIN_RES_NAME = 'STYLE_CYAN';    // skin.rc 里的资源名
  SKIN_INTERNAL = 'Cyan Night';    // 皮肤内部名(SetStyle 用)

function LoadEmbeddedSkin: Boolean;
function IsSkinActive: Boolean;
procedure SkinLog(const S: string);

implementation

var
  GSkinActive: Boolean = False;

procedure SkinLog(const S: string);
var
  F: TextFile;
  Path: string;
begin
  try
    Path := ExtractFilePath(ParamStr(0)) + 'skin.log';
    AssignFile(F, Path);
    if FileExists(Path) then Append(F) else Rewrite(F);
    try
      Writeln(F, FormatDateTime('hh:nn:ss', Now) + '  ' + S);
    finally
      CloseFile(F);
    end;
  except
    { 日志失败绝不影响主流程 }
  end;
end;

function IsSkinActive: Boolean;
begin
  Result := GSkinActive;
end;

function LoadEmbeddedSkin: Boolean;
var
  i: Integer;
begin
  Result := False;
  GSkinActive := False;

  SkinLog('--- LoadEmbeddedSkin begin, res=' + SKIN_RES_NAME
          + ', expect=' + SKIN_INTERNAL);

  { 第 1 步: 注册内嵌资源。报错不代表失败(异常消息会复用上次文本), 吃掉。 }
  try
    TStyleManager.LoadFromResource(HInstance, SKIN_RES_NAME);
    SkinLog('LoadFromResource returned OK');
  except
    on E: Exception do
      SkinLog('LoadFromResource raised (可能无害): ' + E.ClassName + ' : ' + E.Message);
  end;

  { 第 2 步: 仅记录已注册样式名。这一步可能抛假异常, 吃掉, 不影响后续。 }
  try
    for i := 0 to High(TStyleManager.StyleNames) do
      SkinLog('  registered [' + IntToStr(i) + '] ' + TStyleManager.StyleNames[i]);
  except
    on E: Exception do
      SkinLog('enumerate StyleNames raised (可能无害): ' + E.ClassName + ' : ' + E.Message);
  end;

  { 第 3 步: 直接遍历属性匹配并 SetStyle。
    ★ 必须重新访问 TStyleManager.StyleNames 属性, 不要用第 2 步的中间结果 ——
      第一次枚举抛的是一次性假异常, 第二次访问通常是正常的。 }
  try
    for i := 0 to High(TStyleManager.StyleNames) do
      if SameText(TStyleManager.StyleNames[i], SKIN_INTERNAL) then
      begin
        TStyleManager.SetStyle(TStyleManager.StyleNames[i]);
        GSkinActive := True;
        SkinLog('SetStyle OK -> active=' + TStyleManager.ActiveStyle.Name);
        Break;
      end;
  except
    on E: Exception do
      SkinLog('match/SetStyle loop raised: ' + E.ClassName + ' : ' + E.Message);
  end;

  if not GSkinActive then
    SkinLog('FAIL: ' + SKIN_INTERNAL + ' 未出现在已注册样式列表中, 退回系统主题');

  Result := GSkinActive;
end;

end.
