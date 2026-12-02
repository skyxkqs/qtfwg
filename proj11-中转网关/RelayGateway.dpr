program RelayGateway;

{ 擎天网关中转配置器 v1.2
  用途: 部署在国内VPS上, 反向代理海外PHP授权网关(api.php),
        为出海连接不稳的M2服务器提供备用线路。
  安全: 仅转发 /api.php 路径(防开放代理滥用); 通信载荷本身为
        AES/XOR加密信封+HMAC校验, 中转无法解密也无法伪造。
  v1.2: 新增 MAINICON 图标资源 + 右下角托盘常驻(关闭X=收托盘)。
        注意 rc 里图标必须叫 MAINICON(VCL LoadIcon 按此名查找)。 }

{$R 'RelayGateway.res' 'RelayGateway.rc'}
{$R 'skin.res' 'skin.rc'}

uses
  Vcl.Forms,
  uRelayMain in 'uRelayMain.pas',
  uSkin in 'uSkin.pas';

begin
  Application.Initialize;

  { 加载内嵌的 Cyan Night 皮肤(与网关同款), 必须在 CreateForm 之前 }
  LoadEmbeddedSkin;

  Application.MainFormOnTaskbar := True;
  Application.Title := '擎天网关中转';
  Application.CreateForm(TRelayMainForm, RelayMainForm);
  Application.Run;
end.
