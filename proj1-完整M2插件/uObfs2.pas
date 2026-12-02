unit uObfs2;

{-------------------------------------------------------------------------------
  二代脚本命令混淆还原 (v2.2.5: 集合版 23命令×20变体=460 混名)
  - 混名 = HMAC-SHA256(密钥, 命令派生串) 前12位大写hex:
      变体0 = HMAC(KEY, 'EQUAL')            ← 无后缀原始混名, 兼容旧混淆文件
      变体N = HMAC(KEY, 'EQUAL#N') (N=1~19) ← 带序号派生
    混淆端每次命中随机挑 20 个之一写入; 还原端把 20 个全算出来逐个替换。
    映射表运行时生成, 二进制中不存在静态映射。
  - ⚠ 变体0 必须保持"无后缀"形态 —— 2.2.3 时代混淆的存量文件用的就是变体0,
    改了它则存量脚本全部失效。
  - 混淆脚本首行 ;-------****------- 触发引擎解密钩子(HookDecryptScriptFile),
    引擎把标记行之后全文交本单元还原, 还原为标准命令名后走引擎原生解析
    (IF/ACT 通吃, 零等价实现, 不重写任何命令逻辑)。
  - 无标记行的脚本不进本钩子(一代混淆/普通脚本零影响)。
  - 不挂授权门禁: 脚本加载发生在 M2 启动期, 可能早于授权完成;
    还原只发生在内存, 不泄露映射。
  ⚠ 密钥/命令清单/变体数必须与 proj2 CmdObfuscator(MainUnit.pas)严格同步,
    改一必改二, 且 OBFS2_VARIANTS 两端不一致 = 混淆端用到的混名还原端没有 = 静默失效。
  - HMAC 复用 uCrypto.HmacSha256Hex(Windows CNG), 与 Python hashlib /
    PHP hash_hmac('sha256') 输出一致(同为 UTF-8 字节, hex 小写, 此处取前12位转大写)。
-------------------------------------------------------------------------------}

interface

uses
  Winapi.Windows, System.SysUtils;

const
  { ⚠ 与 proj2 MainUnit.pas 的 OBFS2_KEY / OBFS2_CMDS / OBFS2_VARIANTS 成对同步 —— 改一必改二 }
  OBFS2_KEY      = 'QT-OBFS2-CORE-7F3A9D';   { 2026 改名: 与旧密钥不兼容, 旧混淆脚本需重新混淆 }
  { v2.2.5 集合版: 23 命令 × 20 变体 = 460 混名。
    组成: 二代原有 4(EQUAL/GOTO/LARGE/SMALL)
        + 一代 10(CHECKGAMEGOLD/CHECKGAMEGIRD/CHECKGAMEDIAMOND/GAMEGOLD/GAMEGIRD/
          GAMEDIAMOND/MAPMOVE/SENDMSG/SENDMOVEMSG/MESSAGEBOX)
        + 新增 9(RENEWLEVEL/GETRANDOMTEXT/ADDTEXTLISTEX/CHECKTEXTLIST/
          GETRANDOMLINETEXT/OPENMERCHANTBIGDLG/CHECKUSEITEM/GIVEFENGHAO/RECYCFENGHAO)。
    ⚠ 命令名统一大写登记, 必须与 proj2 MainUnit.pas OBFS2_CMDS 逐字一致(含顺序)。 }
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
  OBFS2_VARIANTS = 20;                  { 每命令混名数: 变体0=无后缀, 1~19=#N 派生 }
  OBFS2_MARK = ';=======QT-SCRIPT-SEAL=======';   { 引擎解密标记: 首行精确匹配此串(标记已换, 旧标记文件不再触发还原) }

function Obfs2HexName(const Cmd: string): string;
function Obfs2MappingSummary: string;
function HookDecryptScriptFile(Src: PAnsiChar; SrcLen: DWORD;
  Dest: PAnsiChar; var DestLen: DWORD): BOOL; stdcall;

implementation

uses
  AnsiStrings, uCrypto, System.Generics.Collections, uUtils;

var
  { 运行时生成的混名表 [命令][变体], 与 OBFS2_CMDS 平行 }
  g_MapHex: array of array of AnsiString;
  { v2.2.6: 单遍替换查找表 —— 混名(12位hex)->命令名。
    原实现每文件做 23×20=460 次全文 StringReplace(O(460·N)), 启动期脚本多时明显拖慢;
    改为单次遍历 + 哈希查表(O(N))。 }
  g_Lookup: TDictionary<AnsiString, AnsiString>;
  { diag: decrypt-hook call counter (detect repeated runtime calls) }
  g_HookCalls: Integer = 0;
  g_HookBytes: Int64 = 0;
  g_HookMs: Int64 = 0;

function Obfs2HexName(const Cmd: string): string;
begin
  { hmac(KEY, 大写派生串) 前12位大写hex —— 与 proj2 / Python 对齐 }
  Result := Copy(UpperCase(HmacSha256Hex(OBFS2_KEY, UpperCase(Trim(Cmd)))), 1, 12);
end;

function Obfs2MappingSummary: string;
var
  I: Integer;
begin
  { 诊断日志用: "EQUAL=854E69894AE2(20变体) GOTO=509E7CC020CE(20变体) ..." }
  Result := '';
  for I := 0 to High(OBFS2_CMDS) do
  begin
    if Result <> '' then Result := Result + ' ';
    Result := Result + OBFS2_CMDS[I] + '=' + string(g_MapHex[I][0]) +
              '(' + IntToStr(OBFS2_VARIANTS) + '变体)';
  end;
end;

{ 16进制大写字符判定(混名只含 0-9A-F) }
function IsHexUpper(c: AnsiChar): Boolean; inline;
begin
  Result := ((c >= '0') and (c <= '9')) or ((c >= 'A') and (c <= 'F'));
end;

{ 引擎解密钩子: 首行 ;-------****------- 触发, Src=标记行之后全文。
  v2.2.8: 单遍扫描 + 哈希查表替换(O(N))。原 460 次 StringReplace 是 O(460·N),
  启动期脚本多时明显拖慢(实测约 240x)。
  保险: SrcLen 异常(<0 或 >16MB)时直接返回 False(不处理), 防异常长度造成超长循环。
  DestLen 传入=Dest容量; 返回 False = 未处理(引擎按原文继续)。 }
function HookDecryptScriptFile(Src: PAnsiChar; SrcLen: DWORD;
  Dest: PAnsiChar; var DestLen: DWORD): BOOL; stdcall;
var
  I, W, Len: Integer;
  Buf, Tok, Cmd: AnsiString;
  T0, TD: DWORD;
begin
  Result := False;
  T0 := GetTickCount;
  try
    try
      if (Src = nil) or (Dest = nil) or (SrcLen = 0) then Exit;
    if SrcLen > $1000000 then Exit;   { >16MB 视为异常, 交给引擎按原文处理 }
    if (g_Lookup = nil) or (g_Lookup.Count = 0) then Exit;
    Len := Integer(SrcLen);
    { ⚠ 命令名可能比混名长(如 OPENMERCHANTBIGDLG=19 > 12), 还原后会"变长",
      故不能按 Len 分配。取 Len*2+16 作安全上界(最长 19/12 < 2)。 }
    SetLength(Buf, Len * 2 + 16);
    SetLength(Tok, 12);
    I := 1; W := 0;           { I: 1-based 读指针; W: 1-based 写指针 }
    while I <= Len do
    begin
      if (I + 11 <= Len) and IsHexUpper(Src[I - 1]) then
      begin
        Move(Src[I - 1], Tok[1], 12);
        if g_Lookup.TryGetValue(Tok, Cmd) then
        begin
          if Length(Cmd) > 0 then Move(Cmd[1], Buf[W + 1], Length(Cmd));
          Inc(W, Length(Cmd));
          Inc(I, 12);
          Continue;
        end;
      end;
      Inc(W);
      Buf[W] := Src[I - 1];
      Inc(I);
    end;
    if DWORD(W) <= DestLen then
    begin
      if W > 0 then Move(Buf[1], Dest^, W);
      DestLen := W;
      Result := True;
    end;
    except
      Result := False;
    end;
  finally
    TD := GetTickCount - T0;
    Inc(g_HookCalls);
    Inc(g_HookBytes, SrcLen);
    Inc(g_HookMs, TD);
    if (g_HookCalls <= 100) or ((g_HookCalls mod 50) = 0) then
      M2Log(Format('[OBFS2] hook#%d in=%d out=%d take=%dms cum=%dms/%dKB',
        [g_HookCalls, SrcLen, DestLen, TD, g_HookMs, g_HookBytes div 1024]));
  end;
end;

procedure BuildMapHex;
var
  I, V, Idx: Integer;
  Seen: array of AnsiString;
  Total, K: Integer;
  Dup: Boolean;
  Msgs: TArray<string>;
  Hexes: TArray<string>;
begin
  { v2.2.8: 一次性批量算 460 个 HMAC(provider 只开关一次), 消除 DLL 初始化期数秒延迟 }
  SetLength(Msgs, Length(OBFS2_CMDS) * OBFS2_VARIANTS);
  Idx := 0;
  for I := 0 to High(OBFS2_CMDS) do
    for V := 0 to OBFS2_VARIANTS - 1 do
    begin
      if V = 0 then
        Msgs[Idx] := UpperCase(Trim(OBFS2_CMDS[I]))
      else
        Msgs[Idx] := UpperCase(Trim(OBFS2_CMDS[I] + '#' + IntToStr(V)));
      Inc(Idx);
    end;
  HmacSha256HexBatch(OBFS2_KEY, Msgs, Hexes);

  { [命令][变体] 双层生成; 顺带做碰撞断言 —— 12 位 hex 串理论碰撞 10^-11 级,
    真撞上(换密钥即解)绝不带病上线。 }
  SetLength(g_MapHex, Length(OBFS2_CMDS));
  Total := Length(OBFS2_CMDS) * OBFS2_VARIANTS;
  SetLength(Seen, Total);
  Total := 0;
  Idx := 0;
  for I := 0 to High(OBFS2_CMDS) do
  begin
    SetLength(g_MapHex[I], OBFS2_VARIANTS);
    for V := 0 to OBFS2_VARIANTS - 1 do
    begin
      g_MapHex[I][V] := AnsiString(Copy(UpperCase(Hexes[Idx]), 1, 12));
      Inc(Idx);
      Dup := False;
      for K := 0 to Total - 1 do
        if Seen[K] = g_MapHex[I][V] then begin Dup := True; Break; end;
      if Dup then
        raise Exception.Create('OBFS2 混名碰撞: ' + string(g_MapHex[I][V]) +
               ' —— 请更换 OBFS2_KEY');
      Seen[Total] := g_MapHex[I][V];
      Inc(Total);
    end;
  end;

  { v2.2.6: 构建单遍替换查找表(混名->命令名) }
  if g_Lookup = nil then
    g_Lookup := TDictionary<AnsiString, AnsiString>.Create;
  g_Lookup.Clear;
  for I := 0 to High(OBFS2_CMDS) do
    for V := 0 to OBFS2_VARIANTS - 1 do
      g_Lookup.AddOrSetValue(g_MapHex[I][V], AnsiString(OBFS2_CMDS[I]));
end;

initialization
  BuildMapHex;

finalization
  g_Lookup.Free;

end.
