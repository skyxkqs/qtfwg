program FeatureGenerator;

uses
  Vcl.Forms,
  MainForm in 'MainForm.pas' {Form1},
  uSkin in 'uSkin.pas';

{$R 'FeatureGenerator.res' 'FeatureGenerator.rc'}
{$R 'skin.res' 'skin.rc'}

begin
  Application.Initialize;

  { 加载内嵌的 Cyan Night 皮肤(与网关同款), 必须在 CreateForm 之前 }
  LoadEmbeddedSkin;

  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TForm1, Form1);
  Application.Run;
end.
