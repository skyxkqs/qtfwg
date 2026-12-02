unit MainUnit;

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Variants,
  System.Generics.Collections, System.Classes,
  System.Types, System.StrUtils, Vcl.Graphics, Vcl.Controls,
  Vcl.Forms, Vcl.Dialogs, Vcl.StdCtrls, Vcl.ExtCtrls, Vcl.FileCtrl,
  System.IOUtils;

type
  TCmdMap = record
    Obf:  string;
    Real: string;
  end;

  TMainForm = class(TForm)
    lblDir: TLabel;
    edtDir: TEdit;
    btnBrowse: TButton;
    rgMode: TRadioGroup;
    chkBackup: TCheckBox;
    btnStart: TButton;
    memoLog: TMemo;
    lblStatus: TLabel;
    procedure btnBrowseClick(Sender: TObject);
    procedure btnStartClick(Sender: TObject);
    procedure FormCreate(Sender: TObject);
  private
    function NormalizeCheckQuestionMark(const Content: string; var FixCount: Integer): string;
    function ProtectMsgboxWithAt(var Content: string): Integer;
    procedure RestoreMsgboxWithAt(var Content: string; KeepCount: Integer);
    { AddDlgEx 命令后的参数文本(路径/对话文本)整行尾不参与混淆 }
    function ProtectAddDlgExText(var Content: string; Keep: TStrings): Integer;
    procedure RestoreAddDlgExText(var Content: string; Keep: TStrings);
    { Private declarations }
    procedure Log(const Msg: string);
    procedure ProcessFile(const FileName, BaseDir, BackupDir: string;
      Mode: Integer; DoBackup: Boolean; var Changed: Integer);
    function  GetSortedIndices(IsObfuscate: Boolean): TArray<Integer>;
  public
    { Public declarations }
  end;

var
  MainForm: TMainForm;

const
  { 【已废弃】原 JH0000_MAP_CONTENT(Base64 XOR 密文) 属于一代混淆体系残留,
    一代混淆已取消(v1.8), 该常量全工程无任何读取点, 故已删除以免旧映射痕迹外泄。
    运行时仍会生成 JH0000.map 作为占位标记(内容为随机32位字符), 见下方生成逻辑。 }

  CMD_MAP_COUNT = 200;
  CMD_MAP: array[0..199] of TCmdMap = (
    (Obf:'WDK17VGYIBEAPX4'; Real:'CHECKGAMEGOLD'),
    (Obf:'PY9QICVX6QSU'; Real:'CHECKGAMEGOLD'),
    (Obf:'1IT15ACLADS9'; Real:'CHECKGAMEGOLD'),
    (Obf:'OY84CNC0I8QC3R'; Real:'CHECKGAMEGOLD'),
    (Obf:'YG7DYB4CHAO54G2'; Real:'CHECKGAMEGOLD'),
    (Obf:'H9V2W8D7TOSL'; Real:'CHECKGAMEGOLD'),
    (Obf:'2I2G9AAT38OYG8'; Real:'CHECKGAMEGOLD'),
    (Obf:'1TH2CFO9HLF2O'; Real:'CHECKGAMEGOLD'),
    (Obf:'KT5RC8B8J9Q4A'; Real:'CHECKGAMEGOLD'),
    (Obf:'RGH8JUZOIJ4P'; Real:'CHECKGAMEGOLD'),
    (Obf:'3KY9TA6M47LP6L'; Real:'CHECKGAMEGOLD'),
    (Obf:'0YBM5CA2RDPNDR'; Real:'CHECKGAMEGOLD'),
    (Obf:'32GIY0D5NGRF'; Real:'CHECKGAMEGOLD'),
    (Obf:'J5P428V4ANCE'; Real:'CHECKGAMEGOLD'),
    (Obf:'GYVYKMGA1ABSDL62'; Real:'CHECKGAMEGOLD'),
    (Obf:'HCEQPISZ4P1U2'; Real:'CHECKGAMEGOLD'),
    (Obf:'180AB2D4NU906N5H'; Real:'CHECKGAMEGOLD'),
    (Obf:'6LN9CMYUR6BWA8'; Real:'CHECKGAMEGOLD'),
    (Obf:'69XKED15SLJVWSP'; Real:'CHECKGAMEGOLD'),
    (Obf:'NPYNDGUX8Q308K'; Real:'CHECKGAMEGOLD'),
    (Obf:'ZUCICXUEJ3XWM'; Real:'CHECKGAMEGIRD'),
    (Obf:'6NI0BFROUYZOD'; Real:'CHECKGAMEGIRD'),
    (Obf:'SKMYB2S2ES7TU'; Real:'CHECKGAMEGIRD'),
    (Obf:'QB9D5B1DMFFT'; Real:'CHECKGAMEGIRD'),
    (Obf:'ZB76W6A2EHODGFG'; Real:'CHECKGAMEGIRD'),
    (Obf:'Q7OUDRSAO3MZC'; Real:'CHECKGAMEGIRD'),
    (Obf:'B6MIAQLEEE7MXYQ'; Real:'CHECKGAMEGIRD'),
    (Obf:'HAQ6F0RG8BKZWOIR'; Real:'CHECKGAMEGIRD'),
    (Obf:'OUXWUG5X7RCD4J'; Real:'CHECKGAMEGIRD'),
    (Obf:'270FPB8QBZUSG'; Real:'CHECKGAMEGIRD'),
    (Obf:'3T9Q7015EP3WW4YQ'; Real:'CHECKGAMEGIRD'),
    (Obf:'VTZ7KDV560P4'; Real:'CHECKGAMEGIRD'),
    (Obf:'7N5QVHK4TRQPX'; Real:'CHECKGAMEGIRD'),
    (Obf:'OJ7CC5SANVMZ1'; Real:'CHECKGAMEGIRD'),
    (Obf:'9VOP8JCBV636'; Real:'CHECKGAMEGIRD'),
    (Obf:'U7OO7TNLPY6VB'; Real:'CHECKGAMEGIRD'),
    (Obf:'IEST6J272FNM69L'; Real:'CHECKGAMEGIRD'),
    (Obf:'14XA22Q573TB2C'; Real:'CHECKGAMEGIRD'),
    (Obf:'K3P42QU2A9O4TA6D'; Real:'CHECKGAMEGIRD'),
    (Obf:'U773LHQ8AIFA6DI'; Real:'CHECKGAMEGIRD'),
    (Obf:'RF3CC7E6N4XFC'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'E5QDJUISFV093JT9'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'99P3902W2UZRX5I'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'HX55XSR08RH4'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'XH9KYA5UE86BPF4'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'QUUN6AD9FZU5RUXU'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'EB5N26LCZOGRR'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'9LQT6RSH8WCEEUGY'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'02ARP8ELI8Y7N'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'9RCTMV8IZGFIM'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'JWDD7Y5V4F2OERC'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'WB9XYB6G3LODW41R'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'T1NS3OOXDBVB'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'RFGLOXYD6JAKJA'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'ME6MULDPWE1EWI'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'5BEQW0LLC1CW873N'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'4YFNSCDC1IGY2'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'2ATEY1CXARA9EKK'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'N0OV8KZ8AXYAEG1V'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'Q1104OQD2VFPOJ5W'; Real:'CHECKGAMEDIAMOND'),
    (Obf:'MZDH887OC2MP92S'; Real:'GAMEGOLD'),
    (Obf:'22CHYWYNL6CRRFD'; Real:'GAMEGOLD'),
    (Obf:'9GX6HJN8V2H04Y'; Real:'GAMEGOLD'),
    (Obf:'5J5413I3Q4A6'; Real:'GAMEGOLD'),
    (Obf:'TAYD3FKLOY5TT6I3'; Real:'GAMEGOLD'),
    (Obf:'W4HQURFK87RL1QR8'; Real:'GAMEGOLD'),
    (Obf:'1OOL4OQKAJ2S1CC9'; Real:'GAMEGOLD'),
    (Obf:'MD0T1XXVDHU3CE2'; Real:'GAMEGOLD'),
    (Obf:'POG5Q6GMPG8SB6F'; Real:'GAMEGOLD'),
    (Obf:'H1NV4EZ6M83JY2'; Real:'GAMEGOLD'),
    (Obf:'ZEMG2TAC9UG4'; Real:'GAMEGOLD'),
    (Obf:'MOVD9LQ6UGD2OHE'; Real:'GAMEGOLD'),
    (Obf:'UYER1CILBRBJVZUS'; Real:'GAMEGOLD'),
    (Obf:'6QBTK8JNJRI8B1I1'; Real:'GAMEGOLD'),
    (Obf:'BA1VQFMX02AUD97'; Real:'GAMEGOLD'),
    (Obf:'LPLPZ1CDMP9NZBP8'; Real:'GAMEGOLD'),
    (Obf:'ZBDELNPUCH4630'; Real:'GAMEGOLD'),
    (Obf:'4UKHCS6BDP2C6Y9'; Real:'GAMEGOLD'),
    (Obf:'LUH23WPYUITNLO'; Real:'GAMEGOLD'),
    (Obf:'Z3ATT1NDYOW6U'; Real:'GAMEGOLD'),
    (Obf:'VUOF2IJA4ZSQ'; Real:'GameGird'),
    (Obf:'IP7V7SVM3V3OTAL'; Real:'GameGird'),
    (Obf:'B78HO1G2N24P'; Real:'GameGird'),
    (Obf:'K8DUKS0V3Q05MT'; Real:'GameGird'),
    (Obf:'M6UPS0TRM00CZXJV'; Real:'GameGird'),
    (Obf:'6PBJDQPEMKUK9BPO'; Real:'GameGird'),
    (Obf:'HXA1V3ZJZ2EMB2'; Real:'GameGird'),
    (Obf:'JTJKZVQI2ENX'; Real:'GameGird'),
    (Obf:'RBMMCE1LR5Y0'; Real:'GameGird'),
    (Obf:'DX0T2YYIW6PXJTP'; Real:'GameGird'),
    (Obf:'P1WU9PWWOSQJH7B'; Real:'GameGird'),
    (Obf:'X0ZCP3B59VF78ENZ'; Real:'GameGird'),
    (Obf:'2MSIV8RWLJK6W'; Real:'GameGird'),
    (Obf:'JQNLWTYJ7WY41NVH'; Real:'GameGird'),
    (Obf:'BON13SNG4PWJAK4W'; Real:'GameGird'),
    (Obf:'17FI4C56POUSWA'; Real:'GameGird'),
    (Obf:'S2KLRG6SPRKZX9'; Real:'GameGird'),
    (Obf:'985N3PALWGE7U'; Real:'GameGird'),
    (Obf:'AJAKW0VGUL87BSU'; Real:'GameGird'),
    (Obf:'W64PBUYWJO7P'; Real:'GameGird'),
    (Obf:'UKBUM5MVQI4Z1'; Real:'GameDiamond'),
    (Obf:'OD2BFSWAP1RJ'; Real:'GameDiamond'),
    (Obf:'CNAQUACLOIB1'; Real:'GameDiamond'),
    (Obf:'527UKXJ5BTIUL'; Real:'GameDiamond'),
    (Obf:'RU6CUE65A2JN8'; Real:'GameDiamond'),
    (Obf:'D6TZPJJWDL3GD15D'; Real:'GameDiamond'),
    (Obf:'PECXXNVAQWPC'; Real:'GameDiamond'),
    (Obf:'T2YHBCZSMZOXATK'; Real:'GameDiamond'),
    (Obf:'C7LA4BFBYGWJ9'; Real:'GameDiamond'),
    (Obf:'AD2GLCQ0CZCJ1Z3'; Real:'GameDiamond'),
    (Obf:'6D3YMAXKRWDDY47'; Real:'GameDiamond'),
    (Obf:'MRKR7O2A1EF8MUX'; Real:'GameDiamond'),
    (Obf:'M7XB57WDDFNS'; Real:'GameDiamond'),
    (Obf:'6UFVSTR1KT9KOT5'; Real:'GameDiamond'),
    (Obf:'NY5Y14R7JJR57J'; Real:'GameDiamond'),
    (Obf:'W04RB10QZ6MQ6XMC'; Real:'GameDiamond'),
    (Obf:'VTABTI85AVA0'; Real:'GameDiamond'),
    (Obf:'J8YX3ITUNK96687'; Real:'GameDiamond'),
    (Obf:'4DE6OC7A8MRK1ERH'; Real:'GameDiamond'),
    (Obf:'2TQE14ILZ8G20'; Real:'GameDiamond'),
    (Obf:'MUGSSMSSKQ5C'; Real:'MAPMOVE'),
    (Obf:'J2YWJ9853HBXXP'; Real:'MAPMOVE'),
    (Obf:'COAVWOKOJN5ACN6'; Real:'MAPMOVE'),
    (Obf:'UF8U9P6NDMXZ'; Real:'MAPMOVE'),
    (Obf:'OFVRS2MSDT7YPCL'; Real:'MAPMOVE'),
    (Obf:'Y8T4X2IAMK47S8UG'; Real:'MAPMOVE'),
    (Obf:'K68TUWSAWWV8U8J'; Real:'MAPMOVE'),
    (Obf:'Y5MYWNO7DPEWEV'; Real:'MAPMOVE'),
    (Obf:'ZEYJ5KC7QD4J5SP'; Real:'MAPMOVE'),
    (Obf:'B8JG4L8ZK75Y'; Real:'MAPMOVE'),
    (Obf:'Y4DFVM8AFXUB0LN'; Real:'MAPMOVE'),
    (Obf:'UV7ED9DV92YTE'; Real:'MAPMOVE'),
    (Obf:'FGOQ5LT7ASBQN16'; Real:'MAPMOVE'),
    (Obf:'TGD28JS5EMPM7'; Real:'MAPMOVE'),
    (Obf:'YICXZWK2GCX7C3'; Real:'MAPMOVE'),
    (Obf:'JN7XJKOIMGS69X74'; Real:'MAPMOVE'),
    (Obf:'7YWLMZ6TD3V7'; Real:'MAPMOVE'),
    (Obf:'DTERABPW2C9R5HE'; Real:'MAPMOVE'),
    (Obf:'P572KF8P9XYLD3'; Real:'MAPMOVE'),
    (Obf:'FC2TGUGXUM1ICF3'; Real:'MAPMOVE'),
    (Obf:'GWAHMC3QGSOK4IXX'; Real:'SENDMSG'),
    (Obf:'RNUMFC58KR24'; Real:'SENDMSG'),
    (Obf:'6PQL1WE41O8O'; Real:'SENDMSG'),
    (Obf:'MOB8NI62QTPQBEC2'; Real:'SENDMSG'),
    (Obf:'PVE6H4ARA1YOQC'; Real:'SENDMSG'),
    (Obf:'QT4UPEX3UZQC'; Real:'SENDMSG'),
    (Obf:'DV9OBYRFGO2R'; Real:'SENDMSG'),
    (Obf:'58ULM78WC3X1W'; Real:'SENDMSG'),
    (Obf:'KE31HU2UHHSJD6'; Real:'SENDMSG'),
    (Obf:'C0GVPXWFE94M61H'; Real:'SENDMSG'),
    (Obf:'ALCP0O8W7VIP2XJT'; Real:'SENDMSG'),
    (Obf:'6AN44T178WJW74C'; Real:'SENDMSG'),
    (Obf:'84Z8K0A83BQJBI'; Real:'SENDMSG'),
    (Obf:'4BF4N7NO4RUO4'; Real:'SENDMSG'),
    (Obf:'FIDAH71SMBLSY'; Real:'SENDMSG'),
    (Obf:'TCECUCOHPOTAI6J'; Real:'SENDMSG'),
    (Obf:'7U2AQP60VKR6H0M'; Real:'SENDMSG'),
    (Obf:'QIJ7D9CYOJ2AAXU'; Real:'SENDMSG'),
    (Obf:'WJSNUX713A31DBCL'; Real:'SENDMSG'),
    (Obf:'2X9GZ18YG4BDPH'; Real:'SENDMSG'),
    (Obf:'WV9QESMJKTBL6Z'; Real:'SENDMOVEMSG'),
    (Obf:'JFQNL1MVJS6X'; Real:'SENDMOVEMSG'),
    (Obf:'F87HOCGV3D2TZZ0'; Real:'SENDMOVEMSG'),
    (Obf:'1NAJPGJ2R12W47'; Real:'SENDMOVEMSG'),
    (Obf:'POAVOJHFOG5VQPR'; Real:'SENDMOVEMSG'),
    (Obf:'R1RNSAMKKG175'; Real:'SENDMOVEMSG'),
    (Obf:'ZUX20UTEFDX1I'; Real:'SENDMOVEMSG'),
    (Obf:'Q1SEIHVK2S7B78F'; Real:'SENDMOVEMSG'),
    (Obf:'Z0AYYHVD5GPTWBN'; Real:'SENDMOVEMSG'),
    (Obf:'GWLQMXCZ4J62'; Real:'SENDMOVEMSG'),
    (Obf:'CPIVT5K6VY5D86'; Real:'SENDMOVEMSG'),
    (Obf:'4KOQ7KVFEVOWEG'; Real:'SENDMOVEMSG'),
    (Obf:'TT49M04KZ2HWX02'; Real:'SENDMOVEMSG'),
    (Obf:'5RI44CL0F7FO81G3'; Real:'SENDMOVEMSG'),
    (Obf:'4RVFC5FZ6DPP'; Real:'SENDMOVEMSG'),
    (Obf:'MEYT1XJ4KMTVS5'; Real:'SENDMOVEMSG'),
    (Obf:'AG5B7WRMCS05C9LM'; Real:'SENDMOVEMSG'),
    (Obf:'N4KAACM5XOUSB8'; Real:'SENDMOVEMSG'),
    (Obf:'AYDCQNSCL044ZZ'; Real:'SENDMOVEMSG'),
    (Obf:'I3EDUSC8592IY0'; Real:'SENDMOVEMSG'),
    (Obf:'DR2OHJA2Q66RDPI'; Real:'MESSAGEBOX'),
    (Obf:'QUCEKJ2CRZ6OE1I'; Real:'MESSAGEBOX'),
    (Obf:'9QYVZFFUQ9J4NN'; Real:'MESSAGEBOX'),
    (Obf:'ZUC8NJ8ETOER'; Real:'MESSAGEBOX'),
    (Obf:'2QRODWGZYN0EC'; Real:'MESSAGEBOX'),
    (Obf:'AFJ0RO4S1XR9'; Real:'MESSAGEBOX'),
    (Obf:'5MUNJDDXMODWCJE6'; Real:'MESSAGEBOX'),
    (Obf:'CFLSDP32RBIG'; Real:'MESSAGEBOX'),
    (Obf:'JTDJT53QBVW6'; Real:'MESSAGEBOX'),
    (Obf:'RNS8DIHO94LK'; Real:'MESSAGEBOX'),
    (Obf:'S69ZWKOQNPZ5XC'; Real:'MESSAGEBOX'),
    (Obf:'G09ZQMPX271MSE'; Real:'MESSAGEBOX'),
    (Obf:'Q1C2ZXO0ZGLRMEL'; Real:'MESSAGEBOX'),
    (Obf:'MN2H7OJEITAX8KEG'; Real:'MESSAGEBOX'),
    (Obf:'ARCON8FEN5M1XVQ'; Real:'MESSAGEBOX'),
    (Obf:'0Q4GDLZP5EVQSFC1'; Real:'MESSAGEBOX'),
    (Obf:'4PBMQHBA2JA0OPSL'; Real:'MESSAGEBOX'),
    (Obf:'70SFP86S5V1VU'; Real:'MESSAGEBOX'),
    (Obf:'REB47HHIIXKHDG2Q'; Real:'MESSAGEBOX'),
    (Obf:'2ZEZPOIFBA2PB'; Real:'MESSAGEBOX')
  );


  { 每个 Real 对应混淆池大小 = 20 }
  OBF_POOL_SIZE = 20;
  OBF_REALS: array[0..9] of string = (
    'CHECKGAMEGOLD',
    'CHECKGAMEGIRD',
    'CHECKGAMEDIAMOND',
    'GAMEGOLD',
    'GameGird',
    'GameDiamond',
    'MAPMOVE',
    'SENDMSG',
    'SENDMOVEMSG',
    'MESSAGEBOX'
  );

  { ============ 二代混淆 (v1.6): HMAC 密钥派生命名 + 多对一防频率分析 ============
    混名 = HMAC-SHA256(KEY, 命令派生串) 前12位大写hex, 映射运行时生成不落盘:
      变体0 = HMAC(KEY, 'EQUAL')            ← 无后缀原始混名, 兼容旧混淆文件
      变体N = HMAC(KEY, 'EQUAL#N') (N=1~19) ← 带序号派生
    每命令 OBFS2_VARIANTS 个混名, 混淆时每次命中随机挑一个(同一代池轮换);
    还原端(qsqtfg.dll 2.2.4+ HookDecryptScriptFile)把 20 个全算出逐一替换。
    脚本首行 ;-------****------- 标记 → M2 加载时还原为标准命令名, 引擎原生解析。
    ⚠ KEY / CMDS / VARIANTS 必须与 proj1 uObfs2.pas 成对同步!
      (变体数不一致 = 混淆端用到的混名还原端没有 = 功能静默失效) }
  OBFS2_KEY      = 'QT-OBFS2-CORE-7F3A9D';   { 2026 改名: 必须与 proj1 uObfs2.pas 完全一致 }
  { v1.7 集合版: 23 命令 × 20 变体 = 460 混名。
    组成: 一代 10 命令(CHECKGAMEGOLD/CHECKGAMEGIRD/CHECKGAMEDIAMOND/GAMEGOLD/
          GAMEGIRD/GAMEDIAMOND/MAPMOVE/SENDMSG/SENDMOVEMSG/MESSAGEBOX,
          一代认领限制[SENDMSG仅类型6/MAPMOVE仅无范围]二代架构性消除)
        + 二代原有 4(EQUAL/GOTO/LARGE/SMALL)
        + 新增 9(RENEWLEVEL/GETRANDOMTEXT/ADDTEXTLISTEX/CHECKTEXTLIST/
          GETRANDOMLINETEXT/OPENMERCHANTBIGDLG/CHECKUSEITEM/GIVEFENGHAO/RECYCFENGHAO)。
    变量形态 <$GAMEGOLD> 等仍走 $豁免不混(与一代行为等价), 动作形态 GAMEGOLD +100 照混。
    ⚠ 命令名统一大写登记: 还原端替换回登记名, 引擎解析大小写不敏感, 无行为差异。 }
  OBFS2_CMDS: array[0..28] of string = (
    'EQUAL', 'GOTO', 'LARGE', 'SMALL',
    'CHECKGAMEGOLD', 'CHECKGAMEGIRD', 'CHECKGAMEDIAMOND',
    'GAMEGOLD', 'GAMEGIRD', 'GAMEDIAMOND',
    'MAPMOVE', 'SENDMSG', 'SENDMOVEMSG', 'MESSAGEBOX',
    'RENEWLEVEL', 'GETRANDOMTEXT', 'ADDTEXTLISTEX',
    'CHECKTEXTLIST', 'GETRANDOMLINETEXT',
    'OPENMERCHANTBIGDLG', 'CHECKUSEITEM',
    'GIVEFENGHAO', 'RECYCFENGHAO',
    '#IF', '#ACT', '#SAY', '#ELSEACT', 'CHECKITEMW',
    '$STR'
  );
  OBFS2_VARIANTS = 20;
  OBFS2_MARK = ';=======QT-SCRIPT-SEAL=======';

{ v1.6 命令行二代混淆入口: CmdObfuscator.exe /obfs2 <脚本目录> (无GUI, 强制备份) }
procedure RunObfs2Console(const Dir: string);
{ v1.9 命令行二代还原入口: CmdObfuscator.exe /restore <脚本目录> (无GUI, 强制备份)
  仅处理带首行标记 ;-------****------- 的二代混淆文件, 无标记文件不触碰。 }
procedure RunRestoreConsole(const Dir: string);

implementation

uses
  uHmac;

{$R *.dfm}

{ ============ v1.6 二代 HMAC 混淆核心 (unit-level, GUI 与命令行共用) ============ }

type
  TPoolMap = TDictionary<string, TArray<Integer>>;

var
  g_Obf2Map: TArray<TCmdMap> = nil;   { 二代映射平铺 80 条: Obf=hex混名, Real=命令名 }
  g_Obf2Pool: TPoolMap = nil;         { Real 命令 -> 20 个混名在 g_Obf2Map 里的下标 }

function Obfs2HexName(const Cmd: string; Variant: Integer = 0): string;
begin
  if Variant = 0 then
    { 变体0: 无后缀 —— 与 2.2.3 时代存量混淆文件兼容 }
    Result := Copy(UpperCase(HmacSha256Hex(OBFS2_KEY, UpperCase(Trim(Cmd)))), 1, 12)
  else
    Result := Copy(UpperCase(HmacSha256Hex(OBFS2_KEY,
               UpperCase(Trim(Cmd)) + '#' + IntToStr(Variant))), 1, 12);
end;

procedure BuildObfs2Map;
var
  I, V, K, Base, Total: Integer;
  Seen: TArray<string>;
  Idx: TArray<Integer>;
begin
  if g_Obf2Map <> nil then Exit;
  { v1.6 多对一: 每命令 OBFS2_VARIANTS 个混名(变体0=无后缀兼容存量, 1~19=#N 派生),
    平铺进 g_Obf2Map, 同时建 Real->下标池 供逐命中随机挑。
    碰撞断言: 80 个 12 位 hex 理论碰撞 10^-11 级, 真撞上(换 KEY 即解)绝不带病上线。 }
  SetLength(g_Obf2Map, Length(OBFS2_CMDS) * OBFS2_VARIANTS);
  SetLength(Seen, Length(g_Obf2Map));
  Total := 0;
  for I := 0 to High(OBFS2_CMDS) do
    for V := 0 to OBFS2_VARIANTS - 1 do
    begin
      Base := I * OBFS2_VARIANTS + V;
      g_Obf2Map[Base].Real := OBFS2_CMDS[I];
      g_Obf2Map[Base].Obf  := Obfs2HexName(OBFS2_CMDS[I], V);
      for K := 0 to Total - 1 do
        if Seen[K] = g_Obf2Map[Base].Obf then
          raise Exception.Create('OBFS2 混名碰撞: ' + g_Obf2Map[Base].Obf +
                 ' —— 请更换 OBFS2_KEY');
      Seen[Total] := g_Obf2Map[Base].Obf;
      Inc(Total);
    end;
  g_Obf2Pool := TPoolMap.Create;
  for I := 0 to High(OBFS2_CMDS) do
  begin
    SetLength(Idx, OBFS2_VARIANTS);
    for V := 0 to OBFS2_VARIANTS - 1 do
      Idx[V] := I * OBFS2_VARIANTS + V;
    g_Obf2Pool.Add(OBFS2_CMDS[I], Idx);
  end;
end;

function HasObfs2Mark(const Content: string): Boolean;
begin
  Result := (Length(Content) >= Length(OBFS2_MARK)) and
            (Copy(Content, 1, Length(OBFS2_MARK)) = OBFS2_MARK);
end;

{ 去掉首行标记(兼容 CRLF/LF/CR 行尾) }
function StripObfs2Mark(const Content: string): string;
var
  P: Integer;
begin
  Result := Content;
  if not HasObfs2Mark(Result) then Exit;
  P := Length(OBFS2_MARK) + 1;
  if (P <= Length(Result)) and (Result[P] = #13) then Inc(P);
  if (P <= Length(Result)) and (Result[P] = #10) then Inc(P);
  Result := Copy(Result, P, MaxInt);
end;

function CountWordCI(const Text, Word: string): Integer;
var
  UpText, UpWord: string;
  P, From: Integer;
begin
  Result := 0;
  UpText := UpperCase(Text);
  UpWord := UpperCase(Word);
  From := 1;
  P := PosEx(UpWord, UpText, From);
  while P > 0 do
  begin
    Inc(Result);
    From := P + Length(Word);
    P := PosEx(UpWord, UpText, From);
  end;
end;

{-------------------------------------------------------------------------------}
{  脚本编码统一 (M2引擎原生GBK):
    读取: BOM优先识别(UTF-8/UTF-16); 无BOM先按严格UTF-8试解码(失败即GBK)。
    写回: 统一GBK(936)无BOM —— UTF-8/UTF-16输入会被转换, 保证引擎读到的
    永远是它认识的编码, 杜绝乱码; 原文件有备份兜底。 }
{-------------------------------------------------------------------------------}
type
  TScriptEncKind = (ekGbk, ekUtf8, ekUtf8Bom, ekUtf16LE, ekUtf16BE);

function DetectScriptEncoding(const Buf: TBytes): TScriptEncKind;
begin
  if Length(Buf) >= 3 then
    if (Buf[0] = $EF) and (Buf[1] = $BB) and (Buf[2] = $BF) then Exit(ekUtf8Bom);
  if Length(Buf) >= 2 then
  begin
    if (Buf[0] = $FF) and (Buf[1] = $FE) then Exit(ekUtf16LE);
    if (Buf[0] = $FE) and (Buf[1] = $FF) then Exit(ekUtf16BE);
  end;
  { 无BOM: 严格UTF-8解码失败即按GBK(M2引擎原生ANSI 936) }
  try
    if Length(Buf) > 0 then
      TEncoding.UTF8.GetString(Buf);
    Result := ekUtf8;
  except
    Result := ekGbk;
  end;
end;

function DecodeScriptBytes(const Buf: TBytes; Kind: TScriptEncKind): string;
var
  Body: TBytes;
begin
  Result := '';
  case Kind of
    ekUtf8, ekUtf8Bom:
      begin
        if Kind = ekUtf8Bom then
          Body := Copy(Buf, 3, Length(Buf) - 3)
        else
          Body := Buf;
        if Length(Body) > 0 then
          Result := TEncoding.UTF8.GetString(Body);
      end;
    ekUtf16LE:
      begin
        Body := Copy(Buf, 2, Length(Buf) - 2);
        if Length(Body) > 0 then
          Result := TEncoding.Unicode.GetString(Body);
      end;
    ekUtf16BE:
      begin
        Body := Copy(Buf, 2, Length(Buf) - 2);
        if Length(Body) > 0 then
          Result := TEncoding.BigEndianUnicode.GetString(Body);
      end;
  else { ekGbk }
    if Length(Buf) > 0 then
      Result := TEncoding.GetEncoding(936).GetString(Buf);
  end;
end;

function ScriptEncName(Kind: TScriptEncKind): string;
begin
  case Kind of
    ekUtf8:    Result := 'UTF-8(无BOM)';
    ekUtf8Bom: Result := 'UTF-8(BOM)';
    ekUtf16LE: Result := 'UTF-16LE';
    ekUtf16BE: Result := 'UTF-16BE';
  else
    Result := 'GBK/ANSI';
  end;
end;

{-------------------------------------------------------------------------------}
{  建立 Real 命令 -> 混淆池索引数组 (200条映射中, 每个Real对应20个Obf下标)     }
{-------------------------------------------------------------------------------}
function BuildPoolIndex2: TPoolMap;
var
  i: Integer;
  realName: string;
  tmp: TArray<Integer>;
  j, k: Integer;
begin
  Result := TPoolMap.Create;
  // ① 先为每个 Real 预分配池槽位(OBF_POOL_SIZE 个, 初始-1表示空)
  for i := 0 to CMD_MAP_COUNT - 1 do
  begin
    realName := CMD_MAP[i].Real;
    if not Result.ContainsKey(realName) then
    begin
      SetLength(tmp, OBF_POOL_SIZE);
      for j := 0 to High(tmp) do tmp[j] := -1;
      Result.Add(realName, tmp);
    end;
  end;
  // ② 把每条 CMD_MAP 索引填进对应 Real 的池
  for i := 0 to CMD_MAP_COUNT - 1 do
  begin
    realName := CMD_MAP[i].Real;
    tmp := Result[realName];
    k := -1;
    for j := 0 to High(tmp) do
      if tmp[j] = -1 then begin k := j; Break; end;
    if k >= 0 then tmp[k] := i;
    Result[realName] := tmp;
  end;
  // ③ 裁剪每个 Real 池尾部未使用的 -1 槽位
  for realName in Result.Keys.ToArray do
  begin
    tmp := Result[realName];
    j := Length(tmp);
    while (j > 0) and (tmp[j-1] = -1) do Dec(j);
    if j <> Length(tmp) then
    begin
      SetLength(tmp, j);
      Result[realName] := tmp;
    end;
  end;
end;

{-------------------------------------------------------------------------------}
{  随机池版替换: 每次匹配到 RealName, 从其 20 个 Obf 池中随机挑一个替换        }
{  (使脚本中同一个命令多次出现时, 每处混淆名都不一样, 加大破解难度)             }
{-------------------------------------------------------------------------------}
function ReplaceWordRandomPool(const Text, RealName: string; Pool: TPoolMap): string;
var
  i, PatLen, SearchFrom: Integer;
  LeftOK, RightOK, IsVarRef: Boolean;
  UpperText, UpperFrom: string;
  indices: TArray<Integer>;
  pickIdx: Integer;

  function IsWordChar(C: Char): Boolean;
  begin
    Result := (C in ['A'..'Z', 'a'..'z', '0'..'9', '_']);
  end;

begin
  Result := '';
  PatLen := Length(RealName);
  if PatLen = 0 then Exit;
  if not Pool.TryGetValue(RealName, indices) then Exit(Text);
  if Length(indices) = 0 then Exit(Text);
  UpperText := UpperCase(Text);
  UpperFrom := UpperCase(RealName);
  SearchFrom := 1;
  i := PosEx(UpperFrom, UpperText, SearchFrom);
  while i > 0 do
  begin
    LeftOK := (i = 1) or (not IsWordChar(Text[i - 1]));
    RightOK := (i + PatLen > Length(Text)) or (not IsWordChar(Text[i + PatLen]));
    IsVarRef := (i > 1) and (Text[i - 1] = '$');

    if LeftOK and RightOK and (not IsVarRef) then
    begin
      pickIdx := indices[Random(Length(indices))];
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom) + CMD_MAP[pickIdx].Obf;
      SearchFrom := i + PatLen;
    end
    else
    begin
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom + 1);
      SearchFrom := i + 1;
    end;
    i := PosEx(UpperFrom, UpperText, SearchFrom);
  end;
  Result := Result + Copy(Text, SearchFrom, MaxInt);
end;

{-------------------------------------------------------------------------------}
{  随机池版 SENDMSG 6 替换: 每次命中 SENDMSG 6 都随机挑池中一个 Obf            }
{-------------------------------------------------------------------------------}
function ReplaceSendMsg6RandomPool(const Text, RealName: string; Pool: TPoolMap;
  var Count: Integer): string;
var
  i, PatLen, SearchFrom, TypePos, pickIdx: Integer;
  LeftOK, RightOK, DoReplace: Boolean;
  UpperText, UpperFrom: string;
  indices: TArray<Integer>;

  function IsWordChar(C: Char): Boolean;
  begin
    Result := (C in ['A'..'Z', 'a'..'z', '0'..'9', '_']);
  end;

begin
  Result := '';
  Count := 0;
  PatLen := Length(RealName);
  if PatLen = 0 then Exit(Text);
  if not Pool.TryGetValue(RealName, indices) then Exit(Text);
  if Length(indices) = 0 then Exit(Text);
  UpperText := UpperCase(Text);
  UpperFrom := UpperCase(RealName);
  SearchFrom := 1;
  i := PosEx(UpperFrom, UpperText, SearchFrom);
  while i > 0 do
  begin
    LeftOK := (i = 1) or (not IsWordChar(Text[i - 1]));
    RightOK := (i + PatLen > Length(Text)) or (not IsWordChar(Text[i + PatLen]));
    DoReplace := False;
    if LeftOK and RightOK then
    begin
      TypePos := i + PatLen;
      while (TypePos <= Length(Text)) and
            ((Text[TypePos] = ' ') or (Text[TypePos] = #9)) do
        Inc(TypePos);
      if (TypePos <= Length(Text)) and (Text[TypePos] = '6') and
         ((TypePos + 1 > Length(Text)) or (not IsWordChar(Text[TypePos + 1]))) then
        DoReplace := True;
    end;

    if DoReplace then
    begin
      pickIdx := indices[Random(Length(indices))];
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom) + CMD_MAP[pickIdx].Obf;
      SearchFrom := i + PatLen;
      Inc(Count);
    end
    else
    begin
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom + 1);
      SearchFrom := i + 1;
    end;
    i := PosEx(UpperFrom, UpperText, SearchFrom);
  end;
  Result := Result + Copy(Text, SearchFrom, MaxInt);
end;

{-------------------------------------------------------------------------------}
{-------------------------------------------------------------------------------}
{  随机池版 MAPMOVE 替换: 无第4参数(范围)才替换命令名; 带范围保留原命令           }
{  (原生MAPMOVE带范围由引擎内部随机落点; 混淆成ObfName会走插件回调,            }
{   而SDK SpaceMove第5参不是范围, 只能精确到点, 导致带范围也固定坐标)          }
{-------------------------------------------------------------------------------}
function ReplaceMapMoveKeepRangeRandomPool(const Text, RealName: string; Pool: TPoolMap;
  var Count: Integer): string;
var
  i, PatLen, SearchFrom, pickIdx: Integer;
  LeftOK, RightOK, BoundsOK, DoReplace: Boolean;
  UpperText, UpperFrom: string;
  indices: TArray<Integer>;

  function IsWordChar(C: Char): Boolean;
  begin
    Result := (C in ['A'..'Z', 'a'..'z', '0'..'9', '_']);
  end;
  { 统计命令名之后、行尾之前按空白分隔的参数个数 }
  function CountArgsAfterCmd(StartPos: Integer): Integer;
  var
    k: Integer;
    inWord: Boolean;
  begin
    Result := 0;
    k := StartPos;
    inWord := False;
    while (k <= Length(Text)) and (Text[k] <> #13) and (Text[k] <> #10) do
    begin
      if (Text[k] = ' ') or (Text[k] = #9) then
        inWord := False
      else if not inWord then
      begin
        inWord := True;
        Inc(Result);
      end;
      Inc(k);
    end;
  end;

begin
  Result := '';
  Count := 0;
  PatLen := Length(RealName);
  if PatLen = 0 then Exit(Text);
  if not Pool.TryGetValue(RealName, indices) then Exit(Text);
  if Length(indices) = 0 then Exit(Text);
  UpperText := UpperCase(Text);
  UpperFrom := UpperCase(RealName);
  SearchFrom := 1;
  i := PosEx(UpperFrom, UpperText, SearchFrom);
  while i > 0 do
  begin
    LeftOK := (i = 1) or (not IsWordChar(Text[i - 1]));
    RightOK := (i + PatLen > Length(Text)) or (not IsWordChar(Text[i + PatLen]));
    BoundsOK := LeftOK and RightOK;
    DoReplace := False;
    if BoundsOK then
      { 参数数 < 4: 无范围, 允许混淆; >= 4: 带范围, 保留原命令走引擎原生 }
      DoReplace := (CountArgsAfterCmd(i + PatLen) < 4);
    if DoReplace then
    begin
      pickIdx := indices[Random(Length(indices))];
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom) + CMD_MAP[pickIdx].Obf;
      SearchFrom := i + PatLen;
      Inc(Count);
    end
    else
    begin
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom + 1);
      SearchFrom := i + 1;
    end;
    i := PosEx(UpperFrom, UpperText, SearchFrom);
  end;
  Result := Result + Copy(Text, SearchFrom, MaxInt);
end;

{  给定单条命令原文(如 "MAPMOVE 3 330 330"), 返回 N 份不同混淆结果             }
{-------------------------------------------------------------------------------}
function ObfuscateSingleCmdNTimes(const CmdText: string; N: Integer;
  Pool: TPoolMap): TArray<string>;
var
  i, rIdx, c: Integer;
  keys: TArray<string>;
begin
  SetLength(Result, N);
  for i := 0 to N - 1 do
  begin
    Result[i] := CmdText;
    // SENDMSG 6 先行
    if Pool.ContainsKey('SENDMSG') then
    begin
      c := 0;
      Result[i] := ReplaceSendMsg6RandomPool(Result[i], 'SENDMSG', Pool, c);
    end;
    if Assigned(Pool) then
    begin
      keys := Pool.Keys.ToArray;
      for rIdx := 0 to High(keys) do
      begin
        if SameText(keys[rIdx], 'SENDMSG') then Continue;
        Result[i] := ReplaceWordRandomPool(Result[i], keys[rIdx], Pool);
      end;
    end;
  end;
end;


{-------------------------------------------------------------------------------}
{  单词边界替换: 只替换独立出现的 FromStr, 不替换嵌在其他单词中的子串             }
{  例如替换 GAMEGOLD 时, 不会误伤 CHECKGAMEGOLD                                  }
{-------------------------------------------------------------------------------}
{-------------------------------------------------------------------------------}
{  预处理:把 CHECKGAMEGOLD/GIRD/DIAMOND 后面的 ? 操作符改成 >               }
{-------------------------------------------------------------------------------}
function TMainForm.NormalizeCheckQuestionMark(const Content: string; var FixCount: Integer): string;
var
  i, j, CmdLen: Integer;
  UpperContent: string;
  CmdNames: array[0..2] of string;
  Found: Boolean;
begin
  Result := Content;
  UpperContent := UpperCase(Content);
  CmdNames[0] := 'CHECKGAMEGOLD';
  CmdNames[1] := 'CHECKGAMEGIRD';
  CmdNames[2] := 'CHECKGAMEDIAMOND';

  i := 1;
  while i <= Length(UpperContent) do
  begin
    Found := False;
    for j := 0 to 2 do
    begin
      CmdLen := Length(CmdNames[j]);
      if (i + CmdLen - 1 <= Length(UpperContent)) and
         (Copy(UpperContent, i, CmdLen) = CmdNames[j]) then
      begin
        i := i + CmdLen;
        while (i <= Length(Result)) and (Result[i] = ' ') do
          Inc(i);
        if (i <= Length(Result)) and (Result[i] = '?') then
        begin
          { 引擎读不了 ? 运算符(参数会错位), 统一改成 > (实战验证可用) }
          Result[i] := '>';
          Inc(FixCount);
        end;
        Found := True;
        Break;
      end;
    end;
    if not Found then
      Inc(i);
  end;
end;

{-------------------------------------------------------------------------------}
{  保护带@参数的MESSAGEBOX:只把命令名替换成占位符,@参数保留不动               }
{  原因:g_AppFunc.Npc.MessageBox接口不支持@自定义按钮,带@的必须让引擎自己处理 }
{-------------------------------------------------------------------------------}
function TMainForm.ProtectMsgboxWithAt(var Content: string): Integer;
var
  i, CmdLen, LineEnd: Integer;
  UpperContent: string;
  Count: Integer;
  LineContent: string;
begin
  Result := 0;
  Count := 0;
  UpperContent := UpperCase(Content);
  CmdLen := Length('MESSAGEBOX');

  i := 1;
  while i <= Length(UpperContent) do
  begin
    if (i + CmdLen - 1 <= Length(UpperContent)) and
       (Copy(UpperContent, i, CmdLen) = 'MESSAGEBOX') and
       ((i = 1) or (not (UpperContent[i - 1] in ['A'..'Z', 'a'..'z', '0'..'9', '_']))) then
    begin
      { 找到行尾(换行或文件结束) }
      LineEnd := i + CmdLen;
      while (LineEnd <= Length(Content)) and
            (Content[LineEnd] <> #13) and (Content[LineEnd] <> #10) do
        Inc(LineEnd);

      { 检查MESSAGEBOX到行尾之间是否包含@参数 }
      LineContent := Copy(Content, i + CmdLen, LineEnd - i - CmdLen);
      if Pos('@', LineContent) > 0 then
      begin
        { 只替换MESSAGEBOX命令名为占位符,@参数和消息内容保留不动 }
        Inc(Count);
        Content := Copy(Content, 1, i - 1) +
                   Format('__KEEP_MSGBOX_%03d__', [Count]) +
                   Copy(Content, i + CmdLen, Length(Content) - i - CmdLen + 1);
        UpperContent := UpperCase(Content);
        Log(Format('  [保护] MESSAGEBOX带@参数,不混淆 (第%d处)', [Count]));
        i := i + Length(Format('__KEEP_MSGBOX_%03d__', [Count]));
        Result := Count;
        Continue;
      end;
      i := i + CmdLen;
    end
    else
      Inc(i);
  end;
end;

{-------------------------------------------------------------------------------}
{  还原:把占位符还原成MESSAGEBOX                                                }
{-------------------------------------------------------------------------------}
procedure TMainForm.RestoreMsgboxWithAt(var Content: string; KeepCount: Integer);
var
  i: Integer;
  Placeholder: string;
begin
  if KeepCount <= 0 then KeepCount := 100;
  for i := 1 to KeepCount do
  begin
    Placeholder := Format('__KEEP_MSGBOX_%03d__', [i]);
    { 占位符编号可能有空洞(原文冲突被消耗), 跳过继续;
      旧版Break会使其后所有占位符永久残留, MESSAGEBOX命令丢失 }
    if Pos(Placeholder, Content) = 0 then Continue;
    Content := StringReplace(Content, Placeholder, 'MESSAGEBOX', [rfReplaceAll]);
  end;
end;

{-------------------------------------------------------------------------------}
{  AddDlgEx 行内只保护 .txt 参数(引用文件路径), 其余内容照常混淆              }
{  引用文件本身在目录扫描阶段会被整体跳过(见 CollectAddDlgExRefs)              }
{-------------------------------------------------------------------------------}
function AddDlgExProtectRaw(var Content: string; Keep: TStrings): Integer;
var
  P, LineStart, LineEnd, EolEnd, TokStart, TokEnd, Count: Integer;
  Line, Tok, Placeholder: string;
  SB: TStringBuilder;

  function IsWordChar(C: Char): Boolean;
  begin
    Result := C in ['A'..'Z', '0'..'9', '_'];
  end;

  function LineHasAddDlgEx(const S: string): Boolean;
  var
    k, n: Integer;
    U: string;
  begin
    Result := False;
    U := UpperCase(S);
    n := Length('ADDDLGEX');
    k := Pos('ADDDLGEX', U);
    while k > 0 do
    begin
      if ((k = 1) or (not IsWordChar(U[k - 1]))) and
         ((k + n > Length(U)) or (not IsWordChar(U[k + n]))) then
      begin
        Result := True;
        Exit;
      end;
      k := PosEx('ADDDLGEX', U, k + 1);
    end;
  end;

  function IsTxtToken(const T: string): Boolean;
  var
    X: string;
  begin
    X := Trim(T);
    while (X <> '') and (X[Length(X)] in ['"', '''']) do
      Delete(X, Length(X), 1);
    while (X <> '') and (X[1] in ['"', '''']) do
      Delete(X, 1, 1);
    Result := EndsText('.txt', X);
  end;

begin
  Result := 0;
  Count := 0;
  if Keep = nil then Exit;
  SB := TStringBuilder.Create(Length(Content) + 32);
  try
    P := 1;
    while P <= Length(Content) do
    begin
      LineStart := P;
      LineEnd := P;
      while (LineEnd <= Length(Content)) and
            (Content[LineEnd] <> #13) and (Content[LineEnd] <> #10) do
        Inc(LineEnd);
      Line := Copy(Content, LineStart, LineEnd - LineStart);

      if LineHasAddDlgEx(Line) then
      begin
        { 逐 token 复制; 只把 .txt 路径换成占位符, 空格/其他参数原样保留 }
        TokStart := 1;
        while TokStart <= Length(Line) do
        begin
          while (TokStart <= Length(Line)) and (Line[TokStart] in [' ', #9]) do
          begin
            SB.Append(Line[TokStart]);
            Inc(TokStart);
          end;
          if TokStart > Length(Line) then Break;
          TokEnd := TokStart;
          while (TokEnd <= Length(Line)) and (not (Line[TokEnd] in [' ', #9])) do
            Inc(TokEnd);
          Tok := Copy(Line, TokStart, TokEnd - TokStart);
          if IsTxtToken(Tok) then
          begin
            Inc(Count);
            Keep.Add(Tok);
            Placeholder := Format('__KEEPDLG_%04d__', [Count]);
            SB.Append(Placeholder);
            Result := Count;
          end
          else
            SB.Append(Tok);
          TokStart := TokEnd;
        end;
      end
      else
        SB.Append(Line);

      { 原样追加行尾 CR/LF }
      EolEnd := LineEnd;
      while (EolEnd <= Length(Content)) and (Content[EolEnd] in [#13, #10]) do
        Inc(EolEnd);
      if EolEnd > LineEnd then
        SB.Append(Copy(Content, LineEnd, EolEnd - LineEnd));
      P := EolEnd;
    end;
    Content := SB.ToString;
  finally
    SB.Free;
  end;
end;

procedure AddDlgExRestoreRaw(var Content: string; Keep: TStrings);
var
  i: Integer;
  Placeholder: string;
begin
  if Keep = nil then Exit;
  for i := 0 to Keep.Count - 1 do
  begin
    Placeholder := Format('__KEEPDLG_%04d__', [i + 1]);
    if Pos(Placeholder, Content) = 0 then Continue;
    Content := StringReplace(Content, Placeholder, Keep[i], [rfReplaceAll]);
  end;
end;

{ 引用路径归一化: 去引号/统一反斜杠/去掉开头的 .\ 与 ..\ 段.
  脚本里常见 ..\QuestDiary\04游戏对话\xxx.txt, 归一化后为
  QuestDiary\04游戏对话\xxx.txt, 用于按路径尾部匹配被引用的文件 }
function NormalizeDlgExRef(const Ref: string): string;
var
  S: string;
begin
  S := Trim(Ref);
  while (S <> '') and (S[Length(S)] in ['"', '''']) do Delete(S, Length(S), 1);
  while (S <> '') and (S[1] in ['"', '''']) do Delete(S, 1, 1);
  S := StringReplace(S, '/', '\', [rfReplaceAll]);
  repeat
    if Copy(S, 1, 3) = '..\' then Delete(S, 1, 3)
    else if Copy(S, 1, 2) = '.\' then Delete(S, 1, 2)
    else if (S <> '') and (S[1] = '\') then Delete(S, 1, 1)
    else Break;
  until S = '';
  Result := S;
end;

{ 扫描目录内所有脚本的 AddDlgEx 行, 收集其 .txt 引用路径(归一化尾部).
  返回列表用于在混淆阶段整体跳过这些被引用的文本/对话文件. }
function CollectAddDlgExRefs(const Dir: string): TStringList;
var
  Files: TStringDynArray;
  f, Content, Line, Tok: string;
  Raw: TBytes;
  Enc: TScriptEncKind;
  P, LineStart, LineEnd, TokStart, TokEnd: Integer;
begin
  Result := TStringList.Create;
  Result.CaseSensitive := False;
  Result.Duplicates := dupIgnore;
  Result.Sorted := True;
  try
    Files := TDirectory.GetFiles(Dir, '*.txt', TSearchOption.soAllDirectories);
  except
    Exit;
  end;
  for f in Files do
  begin
    if EndsText('.bak', f) then Continue;
    try
      Raw := TFile.ReadAllBytes(f);
      Enc := DetectScriptEncoding(Raw);
      Content := DecodeScriptBytes(Raw, Enc);
    except
      Continue;
    end;
    P := 1;
    while P <= Length(Content) do
    begin
      LineStart := P;
      LineEnd := P;
      while (LineEnd <= Length(Content)) and
            (Content[LineEnd] <> #13) and (Content[LineEnd] <> #10) do
        Inc(LineEnd);
      Line := Copy(Content, LineStart, LineEnd - LineStart);
      if Pos('ADDDLGEX', UpperCase(Line)) > 0 then
      begin
        TokStart := 1;
        while TokStart <= Length(Line) do
        begin
          while (TokStart <= Length(Line)) and (Line[TokStart] in [' ', #9]) do
            Inc(TokStart);
          if TokStart > Length(Line) then Break;
          TokEnd := TokStart;
          while (TokEnd <= Length(Line)) and (not (Line[TokEnd] in [' ', #9])) do
            Inc(TokEnd);
          Tok := NormalizeDlgExRef(Copy(Line, TokStart, TokEnd - TokStart));
          if (Tok <> '') and EndsText('.txt', Tok) then
            Result.Add(Tok);
          TokStart := TokEnd;
        end;
      end;
      P := LineEnd;
      while (P <= Length(Content)) and (Content[P] in [#13, #10]) do Inc(P);
    end;
  end;
end;

{ 当前文件是否命中 AddDlgEx 引用列表(按路径尾部匹配, 忽略大小写) }
function IsAddDlgExRefTarget(const FileName: string; Refs: TStrings): Boolean;
var
  i: Integer;
  Full, Tail: string;
begin
  Result := False;
  if (Refs = nil) or (Refs.Count = 0) then Exit;
  Full := LowerCase(StringReplace(FileName, '/', '\', [rfReplaceAll]));
  for i := 0 to Refs.Count - 1 do
  begin
    Tail := LowerCase(Refs[i]);
    if Tail = '' then Continue;
    if EndsText(Tail, Full) and
       ((Length(Full) = Length(Tail)) or (Full[Length(Full) - Length(Tail)] = '\')) then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

{ 内容特征兜底: 独立扫描到"纯对话/界面文本"时(没有 AddDlgEx 引用线索),
  按富文本标记判定并跳过, 防止其中的 $STR 被混淆。
  判定: 含 <$STR / <&TEXT / <&IMG 等富文本标记, 且不含 #IF/#ACT/#SAY/#ELSEACT/[@ 脚本结构。 }
function LooksLikeRichTextFile(const Content: string): Boolean;
var
  U: string;
begin
  Result := False;
  if Content = '' then Exit;
  U := UpperCase(Content);
  if (Pos('<$STR', U) = 0) and (Pos('<&TEXT', U) = 0) and
     (Pos('<&IMG', U) = 0) then
    Exit;
  if (Pos('#IF', U) > 0) or (Pos('#ACT', U) > 0) or
     (Pos('#SAY', U) > 0) or (Pos('#ELSEACT', U) > 0) or
     (Pos('[@', U) > 0) then
    Exit;
  Result := True;
end;

function TMainForm.ProtectAddDlgExText(var Content: string; Keep: TStrings): Integer;
begin
  Result := AddDlgExProtectRaw(Content, Keep);
  if Result > 0 then
    Log(Format('  [保护] AddDlgEx 引用 .txt 参数不混淆 (%d处)', [Result]));
end;

procedure TMainForm.RestoreAddDlgExText(var Content: string; Keep: TStrings);
begin
  AddDlgExRestoreRaw(Content, Keep);
end;



function ReplaceWord(const Text, FromStr, ToStr: string): string;
var
  i, PatLen, SearchFrom: Integer;
  LeftOK, RightOK, IsVarRef: Boolean;
  UpperText, UpperFrom: string;

  function IsWordChar(C: Char): Boolean;
  begin
    Result := (C in ['A'..'Z', 'a'..'z', '0'..'9', '_']);
  end;

begin
  Result := '';
  PatLen := Length(FromStr);
  if PatLen = 0 then Exit;
  // 大小写不敏感匹配: 用大写副本查找, 原始文本替换
  UpperText := UpperCase(Text);
  UpperFrom := UpperCase(FromStr);
  SearchFrom := 1;
  i := PosEx(UpperFrom, UpperText, SearchFrom);
  while i > 0 do
  begin
    // 左边界: 串首 或 左侧不是单词字符
    LeftOK := (i = 1) or (not IsWordChar(Text[i - 1]));
    // 右边界: 串尾 或 右侧不是单词字符
    RightOK := (i + PatLen > Length(Text)) or (not IsWordChar(Text[i + PatLen]));
    // 跳过变量引用: 前面是$的不混淆(如 $GAMEGOLD 或 <$GAMEGOLD>)
    IsVarRef := (i > 1) and (Text[i - 1] = '$');

    if LeftOK and RightOK and (not IsVarRef) then
    begin
      // 独立单词, 执行替换
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom) + ToStr;
      SearchFrom := i + PatLen;
    end
    else
    begin
      // 嵌在其他单词中, 跳过该匹配, 保留到下一个字符继续搜索
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom + 1);
      SearchFrom := i + 1;
    end;
    i := PosEx(UpperFrom, UpperText, SearchFrom);
  end;
  Result := Result + Copy(Text, SearchFrom, MaxInt);
end;

{-------------------------------------------------------------------------------}
{  SENDMSG专用替换: 仅当SENDMSG后第一个参数词恰为"6"时才替换命令名            }
{  (只混淆 SENDMSG 6; 类型1-5/7-8保留原命令名, 由引擎原生SENDMSG处理)          }
{  "6"后必须是词边界: "61"/"6abc"/变量(<$..>)等一律不替换                      }
{-------------------------------------------------------------------------------}
function ReplaceSendMsg6(const Text, FromStr, ToStr: string;
  var Count: Integer): string;
var
  i, PatLen, SearchFrom, TypePos: Integer;
  LeftOK, RightOK, DoReplace: Boolean;
  UpperText, UpperFrom: string;

  function IsWordChar(C: Char): Boolean;
  begin
    Result := (C in ['A'..'Z', 'a'..'z', '0'..'9', '_']);
  end;

begin
  Result := '';
  Count := 0;
  PatLen := Length(FromStr);
  if PatLen = 0 then Exit(Text);
  UpperText := UpperCase(Text);
  UpperFrom := UpperCase(FromStr);
  SearchFrom := 1;
  i := PosEx(UpperFrom, UpperText, SearchFrom);
  while i > 0 do
  begin
    LeftOK := (i = 1) or (not IsWordChar(Text[i - 1]));
    RightOK := (i + PatLen > Length(Text)) or (not IsWordChar(Text[i + PatLen]));
    DoReplace := False;
    if LeftOK and RightOK then
    begin
      { 跳过SENDMSG后的空白(空格/Tab), 定位第一个参数词 }
      TypePos := i + PatLen;
      while (TypePos <= Length(Text)) and
            ((Text[TypePos] = ' ') or (Text[TypePos] = #9)) do
        Inc(TypePos);
      { 参数词恰为"6"且后随词边界(空白/行尾/非单词字符)才替换 }
      if (TypePos <= Length(Text)) and (Text[TypePos] = '6') and
         ((TypePos + 1 > Length(Text)) or (not IsWordChar(Text[TypePos + 1]))) then
        DoReplace := True;
    end;

    if DoReplace then
    begin
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom) + ToStr;
      SearchFrom := i + PatLen;
      Inc(Count);
    end
    else
    begin
      { 不替换(非类型6/非独立词): 保留该匹配首字符, 从下一字符继续搜索 }
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom + 1);
      SearchFrom := i + 1;
    end;
    i := PosEx(UpperFrom, UpperText, SearchFrom);
  end;
  Result := Result + Copy(Text, SearchFrom, MaxInt);
end;

{ 二代混淆/还原核心。
  IsObf=True : 混淆(Real->Obf 词边界替换, 命中后首行插标记)。
               幂等: 已有标记或无命中 → Already=True 且不修改。
  IsObf=False: 还原(须有标记 → Obf->Real + 去标记); 无标记 → Already=True。
  Count = 替换处数。 }
{ 二代专用: Real 命令的每次命中随机挑该命令的 20 个混名之一写入(同一代池轮换)。
  与 ReplaceWordRandomPool 同逻辑, 区别仅在取混名处指向 g_Obf2Map(二代表)。 }
function ReplaceWordObfs2Pool(const Text, RealName: string): string;
var
  i, PatLen, SearchFrom, pickIdx: Integer;
  LeftOK, RightOK, IsRef: Boolean;
  UpperText, UpperFrom: string;
  indices: TArray<Integer>;

  function IsWordChar(C: Char): Boolean;
  begin
    Result := (C in ['A'..'Z', 'a'..'z', '0'..'9', '_']);
  end;

begin
  Result := '';
  PatLen := Length(RealName);
  if PatLen = 0 then Exit(Text);
  if (g_Obf2Pool = nil) or (not g_Obf2Pool.TryGetValue(RealName, indices)) then
    Exit(Text);
  if Length(indices) = 0 then Exit(Text);
  UpperText := UpperCase(Text);
  UpperFrom := UpperCase(RealName);
  SearchFrom := 1;
  i := PosEx(UpperFrom, UpperText, SearchFrom);
  while i > 0 do
  begin
    LeftOK := (i = 1) or (not IsWordChar(Text[i - 1]));
    RightOK := (i + PatLen > Length(Text)) or (not IsWordChar(Text[i + PatLen]));
    { 引用前缀豁免: 前面是 $ 的变量引用(<$GAMEGOLD>), 或前面是 @/@ 的按钮标签
      (@@SENDMSG 按钮回调) —— 都不是命令调用, 混淆会破坏引擎语义 }
    IsRef := (i > 1) and (Text[i - 1] = '$');
    if (not IsRef) and (i > 1) and (Text[i - 1] = '@') then
      IsRef := True;

    if LeftOK and RightOK and (not IsRef) then
    begin
      pickIdx := indices[Random(Length(indices))];
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom) + g_Obf2Map[pickIdx].Obf;
      SearchFrom := i + PatLen;
    end
    else
    begin
      Result := Result + Copy(Text, SearchFrom, i - SearchFrom + 1);
      SearchFrom := i + 1;
    end;
    i := PosEx(UpperFrom, UpperText, SearchFrom);
  end;
  Result := Result + Copy(Text, SearchFrom, MaxInt);
end;

function Obfs2ProcessContent(const Content: string; IsObf: Boolean;
  out Count: Integer; out Already: Boolean): string;
var
  I, J: Integer;
begin
  Result := Content;
  Count := 0;
  Already := False;
  BuildObfs2Map;
  if IsObf then
  begin
    if HasObfs2Mark(Content) then
    begin
      Already := True;
      Exit;
    end;
    { v1.6 多对一: 按命令统计命中(防 80 条平铺重复计数), 每次命中随机挑 20 混名之一 }
    for I := 0 to High(OBFS2_CMDS) do
    begin
      J := CountWordCI(Result, OBFS2_CMDS[I]);
      if J > 0 then
      begin
        Count := Count + J;
        Result := ReplaceWordObfs2Pool(Result, OBFS2_CMDS[I]);
      end;
    end;
    if Result <> Content then
      Result := OBFS2_MARK + #13#10 + Result
    else
      Already := True;
  end
  else
  begin
    { v2.1: 还原不再强制要求首行标记 —— 兼容"半还原"存量文件:
      早期(23命令)工具还原时已把首行标记去掉, 但当时清单未包含的命令(如 #IF/#ACT/
      #SAY/#ELSEACT/CHECKITEMW/$STR)其混名仍残留为 12 位 hex。混名是唯一 12 位大写
      hex, 明文脚本几乎不可能误命中, 故标记缺失时照常做 混名->命令名 替换。 }
    if HasObfs2Mark(Content) then
      Result := StripObfs2Mark(Content)
    else
      Result := Content;
    for I := 0 to High(g_Obf2Map) do
    begin
      Count := Count + CountWordCI(Result, g_Obf2Map[I].Obf);
      Result := ReplaceWord(Result, g_Obf2Map[I].Obf, g_Obf2Map[I].Real);
    end;
    if Result = Content then
      Already := True;
  end;
end;

{ v1.6 命令行二代混淆: 遍历目录全部 txt, 统一GBK写回, 强制备份到 exe 目录 backup\
  输出: 同时写 obfs2_cli.log(GUI 子系统无控制台也能留痕) + 尽力 Writeln }
procedure Obfs2Log(const S: string);
begin
  try
    TFile.AppendAllText(ExtractFilePath(ParamStr(0)) + 'obfs2_cli.log',
      S + #13#10, TEncoding.GetEncoding(936));
  except
  end;
  try
    Writeln(S);
  except
  end;
end;

procedure RunObfs2Console(const Dir: string);
var
  Files: TStringDynArray;
  f, BackupDir, RelPath, DestPath, LogPath: string;
  Raw: TBytes;
  Enc: TScriptEncKind;
  Content, Out2, Orig: string;
  Count, Changed, N, BackupStamp: Integer;
  Already: Boolean;
  KeepList: TStringList;
  DlgExRefs: TStringList;
begin
  LogPath := ExtractFilePath(ParamStr(0)) + 'obfs2_cli.log';
  try
    TFile.WriteAllText(LogPath, '', TEncoding.GetEncoding(936));
  except
  end;
  try
    Files := TDirectory.GetFiles(Dir, '*.txt', TSearchOption.soAllDirectories);
  except
    on E: Exception do
    begin
      Obfs2Log('[ERROR] 扫描目录失败: ' + E.Message);
      Exit;
    end;
  end;
  Obfs2Log(Format('二代混淆(HMAC): 目录=%s  文件=%d', [Dir, Length(Files)]));
  Obfs2Log('KEY=' + OBFS2_KEY + '  变体数: ' + IntToStr(OBFS2_VARIANTS) + '/命令');
  { v1.7: 动态列出命令清单(扩表后不再硬编码) }
  Obfs2Log('命令清单(' + IntToStr(Length(OBFS2_CMDS)) + '个×' +
    IntToStr(OBFS2_VARIANTS) + '变体): ' + string.Join('/', OBFS2_CMDS));
  { AddDlgEx 引用的 .txt 文件本身不参与混淆 }
  DlgExRefs := CollectAddDlgExRefs(Dir);
  if DlgExRefs.Count > 0 then
    Obfs2Log(Format('AddDlgEx 引用文件保护: %d 个 -> %s',
      [DlgExRefs.Count, DlgExRefs.CommaText]));
  BackupDir := ExtractFilePath(ParamStr(0)) + 'backup\' +
    FormatDateTime('yyyymmdd_hhnnss', Now) + '_obfs2';
  Changed := 0;
  N := 0;
  BackupStamp := 0;
  for f in Files do
  begin
    if EndsText('.bak', f) then Continue;
    if IsAddDlgExRefTarget(f, DlgExRefs) then
    begin
      Obfs2Log('[跳过] AddDlgEx 引用文件不混淆: ' + f);
      Continue;
    end;
    Inc(N);
    try
      Raw := TFile.ReadAllBytes(f);
      Enc := DetectScriptEncoding(Raw);
      Content := DecodeScriptBytes(Raw, Enc);
    except
      on E: Exception do
      begin
        Obfs2Log('[READ-ERR] ' + f + ' -> ' + E.Message);
        Continue;
      end;
    end;
    { 独立扫描兜底: 纯对话/界面文本(无脚本结构)不混淆 }
    if LooksLikeRichTextFile(Content) then
    begin
      Obfs2Log('[跳过] 对话/界面文本文件(无脚本结构)不混淆: ' + f);
      Continue;
    end;
    Orig := Content;
    KeepList := TStringList.Create;
    try
      { AddDlgEx 行尾参数(路径/对话文本)不参与混淆 }
      AddDlgExProtectRaw(Content, KeepList);
      Out2 := Obfs2ProcessContent(Content, True, Count, Already);
      if KeepList.Count > 0 then
      begin
        AddDlgExRestoreRaw(Out2, KeepList);
        Obfs2Log(Format('  [保护] AddDlgEx 引用 .txt 参数不混淆 (%d处)  %s', [KeepList.Count, f]));
      end;
    finally
      KeepList.Free;
    end;
    if Already or (Out2 = Orig) then Continue;
    try
      { 备份原文件(保留相对路径) }
      RelPath  := ExtractRelativePath(IncludeTrailingPathDelimiter(Dir), f);
      DestPath := BackupDir + '\' + RelPath;
      ForceDirectories(ExtractFilePath(DestPath));
      TFile.Copy(f, DestPath, True);
      Inc(BackupStamp);
      TFile.WriteAllText(f, Out2, TEncoding.GetEncoding(936));
      Inc(Changed);
      Obfs2Log(Format('[OK] %d处  %s', [Count, f]));
    except
      on E: Exception do
        Obfs2Log('[WRITE-ERR] ' + f + ' -> ' + E.Message);
    end;
  end;
  Obfs2Log(Format('完成: 扫描 %d, 混淆 %d, 备份 %d -> %s',
    [N, Changed, BackupStamp, BackupDir]));
  DlgExRefs.Free;
end;

{ v1.9 命令行二代还原: 遍历目录全部 txt, 对首行带标记的文件做 HMAC 还原
  (去标记 + 混名->命令名), 统一 GBK 写回, 强制备份到 exe 目录 backup\。
  无标记文件 = 非二代混淆产物, 一律跳过不触碰(与 GUI 反混淆模式语义一致)。 }
procedure RunRestoreConsole(const Dir: string);
var
  Files: TStringDynArray;
  f, BackupDir, RelPath, DestPath, LogPath: string;
  Raw: TBytes;
  Enc: TScriptEncKind;
  Content, Out2: string;
  Count, Changed, N, BackupStamp, Skipped: Integer;
  Already: Boolean;
begin
  LogPath := ExtractFilePath(ParamStr(0)) + 'obfs2_cli.log';
  try
    TFile.WriteAllText(LogPath, '', TEncoding.GetEncoding(936));
  except
  end;
  try
    Files := TDirectory.GetFiles(Dir, '*.txt', TSearchOption.soAllDirectories);
  except
    on E: Exception do
    begin
      Obfs2Log('[ERROR] 扫描目录失败: ' + E.Message);
      Exit;
    end;
  end;
  Obfs2Log(Format('二代还原(HMAC): 目录=%s  文件=%d', [Dir, Length(Files)]));
  Obfs2Log('KEY=' + OBFS2_KEY + '  变体数: ' + IntToStr(OBFS2_VARIANTS) + '/命令');
  BackupDir := ExtractFilePath(ParamStr(0)) + 'backup\' +
    FormatDateTime('yyyymmdd_hhnnss', Now) + '_restore';
  Changed := 0;
  N := 0;
  BackupStamp := 0;
  Skipped := 0;
  for f in Files do
  begin
    if EndsText('.bak', f) then Continue;
    Inc(N);
    try
      Raw := TFile.ReadAllBytes(f);
      Enc := DetectScriptEncoding(Raw);
      Content := DecodeScriptBytes(Raw, Enc);
    except
      on E: Exception do
      begin
        Obfs2Log('[READ-ERR] ' + f + ' -> ' + E.Message);
        Continue;
      end;
    end;
    { v2.1: 不再要求首行标记 —— 无标记但含二代混名的"半还原"文件也要还原 }
    Out2 := Obfs2ProcessContent(Content, False, Count, Already);
    if Already or (Out2 = Content) then
    begin
      Inc(Skipped);
      Continue;
    end;
    try
      { 备份原文件(保留相对路径) }
      RelPath  := ExtractRelativePath(IncludeTrailingPathDelimiter(Dir), f);
      DestPath := BackupDir + '\' + RelPath;
      ForceDirectories(ExtractFilePath(DestPath));
      TFile.Copy(f, DestPath, True);
      Inc(BackupStamp);
      TFile.WriteAllText(f, Out2, TEncoding.GetEncoding(936));
      Inc(Changed);
      Obfs2Log(Format('[OK] %d处  %s', [Count, f]));
    except
      on E: Exception do
        Obfs2Log('[WRITE-ERR] ' + f + ' -> ' + E.Message);
    end;
  end;
  Obfs2Log(Format('完成: 扫描 %d, 还原 %d, 跳过(无需处理) %d, 备份 %d -> %s',
    [N, Changed, Skipped, BackupStamp, BackupDir]));
end;

procedure TMainForm.FormCreate(Sender: TObject);
begin
  Randomize;
  edtDir.Text := ExtractFilePath(Application.ExeName);
end;

procedure TMainForm.Log(const Msg: string);
begin
  memoLog.Lines.Add(Msg);
  SendMessage(memoLog.Handle, EM_SCROLLCARET, 0, 0);
  Application.ProcessMessages;
end;

function TMainForm.GetSortedIndices(IsObfuscate: Boolean): TArray<Integer>;
var
  i, j, tmp: Integer;
  lenA, lenB: Integer;
begin
  SetLength(Result, Length(CMD_MAP));
  for i := 0 to High(CMD_MAP) do
    Result[i] := i;
  // 按"被替换字符串"长度降序排列 (单词边界替换后非必须, 保留以增加安全性)
  for i := 0 to High(Result) - 1 do
    for j := i + 1 to High(Result) do
    begin
      if IsObfuscate then
      begin
        lenA := Length(CMD_MAP[Result[i]].Real);
        lenB := Length(CMD_MAP[Result[j]].Real);
      end
      else
      begin
        lenA := Length(CMD_MAP[Result[i]].Obf);
        lenB := Length(CMD_MAP[Result[j]].Obf);
      end;
      if lenB > lenA then
      begin
        tmp := Result[i];
        Result[i] := Result[j];
        Result[j] := tmp;
      end;
    end;
end;

procedure TMainForm.ProcessFile(const FileName, BaseDir, BackupDir: string;
  Mode: Integer; DoBackup: Boolean; var Changed: Integer);
{ Mode: 0=反混淆(二代标记文件走HMAC还原,其余走一代200表)
        1=一代混淆(随机池20选1; v1.8 已停用, GUI 无入口, 代码保留可回退)
        2=二代混淆(HMAC 密钥派生 + 首行标记, 幂等) }
var
  Content: string;
  idx: Integer;
  FromStr, ToStr: string;
  bChanged: Boolean;
  indices: TArray<Integer>;
  RelPath, DestPath: string;
  ReplaceCount, SearchPos, QMarkFixes, MsgboxKeepCount: Integer;
  { AddDlgEx 行尾文本占位(混淆期间保护, 写回前还原) }
  AddDlgExKeep: TStringList;
  { v2.0 多混淆池 }
  Pool: TPoolMap;
  rIdx: Integer;
  RealName: string;
  { 编码统一 }
  RawBytes: TBytes;
  EncKind: TScriptEncKind;
  { v1.6 二代 }
  Obf2Skip: Boolean;
begin
  try
    RawBytes := TFile.ReadAllBytes(FileName);
  except
    on E: Exception do
    begin
      Log('[READ-ERR] ' + FileName + ' -> ' + E.Message);
      Exit;
    end;
  end;
  EncKind := DetectScriptEncoding(RawBytes);
  try
    Content := DecodeScriptBytes(RawBytes, EncKind);
  except
    on E: Exception do
    begin
      Log('[DECODE-ERR] ' + FileName + ' (' + ScriptEncName(EncKind) + ') -> ' + E.Message);
      Exit;
    end;
  end;
  if EncKind <> ekGbk then
    Log('[编码] ' + FileName + ': ' + ScriptEncName(EncKind) + ' -> 统一写回GBK(引擎原生)');
  bChanged := False;

  { 独立扫描兜底: 纯对话/界面文本(无脚本结构, 含 <$STR/<&TEXT 等) 不混淆 }
  if (Mode <> 0) and LooksLikeRichTextFile(Content) then
  begin
    Log('[跳过] 对话/界面文本文件(无脚本结构)不混淆: ' + FileName);
    Exit;
  end;

  { v1.4: SENDMSG 仅混淆类型6 (类型1-5/7-8保留原命令名走引擎原生SENDMSG);
    其余命令(CHECK*/GAMEGOLD/GameGird/GameDiamond/MAPMOVE/SENDMOVEMSG/MESSAGEBOX)
    命令名全量混淆, 与旧版一致。
    CHECK 系列的 ? 运算符统一改写成 > (引擎解析 ? 参数会错位, 已实测不行;
    > 实战验证可用)。
    反混淆模式全量还原所有映射(含旧版混淆过的脚本)。 }

  { 混淆前预处理1: 把 CHECKGAMEGOLD/GIRD/DIAMOND 后的 ? 改成 > (仅一代模式) }
  if Mode = 1 then
  begin
    QMarkFixes := 0;
    Content := NormalizeCheckQuestionMark(Content, QMarkFixes);
    if QMarkFixes > 0 then
    begin
      Log('[文件] ' + FileName);
      Log(Format('  [预处理] CHECK 系列 ? -> > (%d处)', [QMarkFixes]));
      bChanged := True;
    end;
  end;

  { 混淆前预处理2: 保护带@参数的MESSAGEBOX(不混淆,让引擎处理自定义按钮; 仅一代) }
  MsgboxKeepCount := 0;
  if Mode = 1 then
    MsgboxKeepCount := ProtectMsgboxWithAt(Content);

  { 混淆前预处理3: AddDlgEx 命令后的参数文本(路径/对话文本)整行尾不混淆, 一/二代都生效 }
  AddDlgExKeep := TStringList.Create;
  if Mode <> 0 then
    ProtectAddDlgExText(Content, AddDlgExKeep);

    if Mode = 1 then
  begin
    {---- v2.0 混淆模式: 同一个 Real 命令 -> 从 20 个混淆池中随机挑一个 ----}
    Pool := BuildPoolIndex2;
    try
      { ① SENDMSG 单独走类型6 检测 + 随机池 }
      if Pool.ContainsKey('SENDMSG') and (Pos('SENDMSG', UpperCase(Content)) > 0) then
      begin
        ReplaceCount := 0;
        Content := ReplaceSendMsg6RandomPool(Content, 'SENDMSG', Pool, ReplaceCount);
        if ReplaceCount > 0 then
        begin
          if not bChanged then
            Log('[文件] ' + FileName);
          bChanged := True;
          Log(Format('  [替换] SENDMSG(仅类型6) -> 随机池20选1 (%d处)', [ReplaceCount]));
        end;
      end;
      { ③ MAPMOVE 专用: 无第4参数(范围)才混淆;
        带范围保留原命令名走引擎原生(原生范围随机会生效), 单列在②之前处理 }
      if Pool.ContainsKey('MAPMOVE') and (Pos('MAPMOVE', UpperCase(Content)) > 0) then
      begin
        ReplaceCount := 0;
        Content := ReplaceMapMoveKeepRangeRandomPool(Content, 'MAPMOVE', Pool, ReplaceCount);
        if ReplaceCount > 0 then
        begin
          if not bChanged then
            Log('[文件] ' + FileName);
          bChanged := True;
          Log(Format('  [替换] MAPMOVE(仅无范围) -> 随机池20选1 (%d处)', [ReplaceCount]));
        end;
      end;
      { ② 其他 9 个 Real: 全量随机池替换 (每次命中 -> 挑池中的不同混淆名) }
      { ② 其他 9 个 Real: 全量随机池替换 (每次命中 -> 挑池中的不同混淆名) }
      for rIdx := 0 to High(OBF_REALS) do
      begin
        RealName := OBF_REALS[rIdx];
        if SameText(RealName, 'SENDMSG') or SameText(RealName, 'MAPMOVE') then Continue; // 已单独处理
        if Pos(UpperCase(RealName), UpperCase(Content)) > 0 then
        begin
          { 统计命中次数(日志用) }
          ReplaceCount := 0;
          SearchPos := 1;
          while PosEx(UpperCase(RealName), UpperCase(Content), SearchPos) > 0 do
          begin
            Inc(ReplaceCount);
            SearchPos := PosEx(UpperCase(RealName), UpperCase(Content), SearchPos) + Length(RealName);
          end;
          { 随机池替换 }
          Content := ReplaceWordRandomPool(Content, RealName, Pool);
          if not bChanged then
            Log('[文件] ' + FileName);
          bChanged := True;
          Log(Format('  [替换] %s -> 随机池20选1 (%d处)', [RealName, ReplaceCount]));
        end;
      end;
    finally
      Pool.Free;
    end;
  end
  else if Mode = 2 then
  begin
    {---- v1.6 二代 HMAC 混淆: 4命令×20混名池随机替换 + 首行标记, 幂等(已有标记跳过) ----}
    Content := Obfs2ProcessContent(Content, True, ReplaceCount, Obf2Skip);
    if not Obf2Skip then
    begin
      if not bChanged then
        Log('[文件] ' + FileName);
      bChanged := True;
      Log(Format('  [二代混淆] EQUAL/GOTO/LARGE/SMALL -> HMAC混名 (%d处), 首行已加标记', [ReplaceCount]));
    end;
  end
  else
  begin
    {---- 反混淆模式: 先二代HMAC还原(标记可选, 兼容"半还原"存量文件); 再一代200表兜底 ----}
    Content := Obfs2ProcessContent(Content, False, ReplaceCount, Obf2Skip);
    if not Obf2Skip then
    begin
      if not bChanged then
        Log('[文件] ' + FileName);
      bChanged := True;
      Log(Format('  [二代还原] HMAC混名 -> 命令名 (%d处)', [ReplaceCount]));
    end;
    {---- 一代: 200 条 (Obf->Real) 全量还原, 1:1 遍历即可 ----}
    indices := GetSortedIndices(False);
    for idx in indices do
    begin
      FromStr := CMD_MAP[idx].Obf;
      ToStr   := CMD_MAP[idx].Real;
      if Pos(UpperCase(FromStr), UpperCase(Content)) > 0 then
      begin
        ReplaceCount := 0;
        SearchPos := 1;
        while PosEx(UpperCase(FromStr), UpperCase(Content), SearchPos) > 0 do
        begin
          Inc(ReplaceCount);
          SearchPos := PosEx(UpperCase(FromStr), UpperCase(Content), SearchPos) + Length(FromStr);
        end;
        if not bChanged then
          Log('[文件] ' + FileName);
        Content := ReplaceWord(Content, FromStr, ToStr);
        bChanged := True;
        Log(Format('  [还原] %s -> %s (%d处)', [FromStr, ToStr, ReplaceCount]));
      end;
    end;
  end;{ 混淆后还原: 把带@参数的MESSAGEBOX从占位符还原 }
  if (Mode = 1) and (MsgboxKeepCount > 0) then
    RestoreMsgboxWithAt(Content, MsgboxKeepCount);

  { 还原 AddDlgEx 行尾原文(占位符 -> 原始参数文本) }
  if AddDlgExKeep.Count > 0 then
    RestoreAddDlgExText(Content, AddDlgExKeep);

  if bChanged then
  begin
    try
      if DoBackup and (BackupDir <> '') then
      begin
        RelPath  := ExtractRelativePath(IncludeTrailingPathDelimiter(BaseDir), FileName);
        DestPath := BackupDir + '\' + RelPath;  { 取消.bak后缀,直接用原文件名 }
        ForceDirectories(ExtractFilePath(DestPath));
        TFile.Copy(FileName, DestPath, True);
      end;
      { 统一GBK(936)输出: M2引擎原生编码, 中文不会乱码 }
      TFile.WriteAllText(FileName, Content, TEncoding.GetEncoding(936));
      Inc(Changed);
      Log('[OK] ' + FileName);
    except
      on E: Exception do
        Log('[WRITE-ERR] ' + FileName + ' -> ' + E.Message);
    end;
  end;
  AddDlgExKeep.Free;
end;

procedure TMainForm.btnBrowseClick(Sender: TObject);
var
  Dir: string;
begin
  Dir := edtDir.Text;
  if SelectDirectory('选择脚本文件夹', '', Dir) then
    edtDir.Text := Dir;
end;

procedure TMainForm.btnStartClick(Sender: TObject);
var
  Dir: string;
  Files: TStringDynArray;
  f: string;
  Mode: Integer;
  DoBackup: Boolean;
  ChangedCount: Integer;
  i: Integer;
  BackupDir: string;
  JhMapContent: string;
  idx: Integer;
  DlgExRefs: TStringList;
begin
  Dir := Trim(edtDir.Text);
  if (Dir = '') or not DirectoryExists(Dir) then
  begin
    ShowMessage('请选择有效的文件夹！');
    Exit;
  end;
  { v1.8: 一代混淆已取消, GUI 只剩两项(0=反混淆 1=二代混淆)。
    映射到 ProcessFile 的 Mode 语义(0=反混淆 1=一代混淆[已停用] 2=二代混淆) }
  case rgMode.ItemIndex of
    0: Mode := 0;
    1: Mode := 2;
  else
    ShowMessage('一代混淆已取消，请选择反混淆或二代混淆。');
    Exit;
  end;
  DoBackup := chkBackup.Checked;
  memoLog.Clear;
  ChangedCount := 0;
  btnStart.Enabled := False;
  try
    Log('========================================');
    Log('v1.8: 二代HMAC集合版(23命令×20混名=460, qsqtfg 2.2.5+ 还原); 一代混淆已取消, 仅保留一代反混淆');
    case Mode of
      0: Log('模式: 反混淆 (带二代标记->HMAC还原; 其余->一代200表全量还原)');
      2: Log('模式: 二代混淆 (HMAC密钥派生, 首行加标记, 幂等; 需 qsqtfg.dll 2.2.3+ 才能还原)');
    end;
    Log('目录: ' + Dir);
    BackupDir := '';
    if DoBackup then
    begin
      BackupDir := ExtractFilePath(Application.ExeName) + 'backup\' +
        FormatDateTime('yyyymmdd_hhnnss', Now);
      ForceDirectories(BackupDir);
      Log('备份目录: ' + BackupDir);
    end
    else
      Log('备份: 否');
    Log('========================================');
    try
      Files := TDirectory.GetFiles(Dir, '*.txt', TSearchOption.soAllDirectories);
    except
      on E: Exception do
      begin
        Log('[ERROR] 扫描目录失败: ' + E.Message);
        Exit;
      end;
    end;
    Log('找到 ' + IntToStr(Length(Files)) + ' 个 txt 文件，开始处理...');
    { 混淆模式: 先收集 AddDlgEx 引用的 .txt 文件, 这些文件本身不参与混淆 }
    DlgExRefs := nil;
    if Mode <> 0 then
    begin
      DlgExRefs := CollectAddDlgExRefs(Dir);
      if DlgExRefs.Count > 0 then
        Log(Format('AddDlgEx 引用文件保护: %d 个 -> %s',
          [DlgExRefs.Count, DlgExRefs.CommaText]));
    end;
    Log('');
    for i := 0 to High(Files) do
    begin
      f := Files[i];
      if EndsText('.bak', f) then Continue;
      if IsAddDlgExRefTarget(f, DlgExRefs) then
      begin
        Log('[跳过] AddDlgEx 引用文件不混淆: ' + f);
        Continue;
      end;
      ProcessFile(f, Dir, BackupDir, Mode, DoBackup, ChangedCount);
      lblStatus.Caption := Format('进度: %d / %d', [i + 1, Length(Files)]);
      Application.ProcessMessages;
    end;
    DlgExRefs.Free;
    Log('');
    Log('========================================');
    Log(Format('完成: 共扫描 %d 个文件, 修改 %d 个', [Length(Files), ChangedCount]));
    Log('========================================');
    { 混淆模式生成JH0000.map到程序目录(随机32位字符)。
      v1.8: 一代混淆已取消, 但 JH0000.map 正常保留——
      二代混淆(Mode=2)照常生成; 反混淆(Mode=0)不生成;
      未来若恢复一代入口(Mode=1)亦兼容。 }
    if Mode <> 0 then
    begin
      try
        JhMapContent := '';
        for idx := 1 to 32 do
        begin
          if (idx mod 2 = 1) then
            JhMapContent := JhMapContent + Chr(Ord('A') + Random(26))
          else
            JhMapContent := JhMapContent + Chr(Ord('0') + Random(10));
        end;
        TFile.WriteAllText(ExtractFilePath(Application.ExeName) + 'JH0000.map',
          JhMapContent, TEncoding.GetEncoding(936));
        Log('JH0000.map 已生成到程序目录(随机32位: ' + JhMapContent + ')');
      except
        on E: Exception do
          Log('[ERROR] JH0000.map生成失败: ' + E.Message);
      end;
    end;
    lblStatus.Caption := '完成';
  finally
    btnStart.Enabled := True;
  end;
end;

end.
