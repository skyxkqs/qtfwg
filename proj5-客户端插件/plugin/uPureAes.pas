unit uPureAes;
{ 纯Pascal AES-256-CBC/PKCS7实现(FIPS-197)。
  背景: 客户端插件运行于登录器自定义加载器加载的游戏进程,
  bcrypt.dll静态导入thunk与kernel32的LoadLibrary thunk均可能未被解析
  (调用nil → AV@00000000), 故彻底去除CNG依赖改用纯Pascal实现。
  网关端仍用BCrypt, AES为标准算法, 双方位位一致(NIST SP800-38A向量已验证)。
  InvSBox由SBox反查初始化生成, 避免手抄256字节出错。 }

interface

uses
  SysUtils;

{ AES-256-CBC加密(PKCS7填充)。Key须32字节, Iv须16字节, 否则返回空 }
function PureAes256CbcEncrypt(const Key, Iv, Plain: TBytes): TBytes;

{ AES-256-CBC解密(去PKCS7填充)。长度/填充非法返回空 }
function PureAes256CbcDecrypt(const Key, Iv, Cipher: TBytes): TBytes;

implementation

const
  SBox: array[0..255] of Byte = (
    $63,$7c,$77,$7b,$f2,$6b,$6f,$c5,$30,$01,$67,$2b,$fe,$d7,$ab,$76,
    $ca,$82,$c9,$7d,$fa,$59,$47,$f0,$ad,$d4,$a2,$af,$9c,$a4,$72,$c0,
    $b7,$fd,$93,$26,$36,$3f,$f7,$cc,$34,$a5,$e5,$f1,$71,$d8,$31,$15,
    $04,$c7,$23,$c3,$18,$96,$05,$9a,$07,$12,$80,$e2,$eb,$27,$b2,$75,
    $09,$83,$2c,$1a,$1b,$6e,$5a,$a0,$52,$3b,$d6,$b3,$29,$e3,$2f,$84,
    $53,$d1,$00,$ed,$20,$fc,$b1,$5b,$6a,$cb,$be,$39,$4a,$4c,$58,$cf,
    $d0,$ef,$aa,$fb,$43,$4d,$33,$85,$45,$f9,$02,$7f,$50,$3c,$9f,$a8,
    $51,$a3,$40,$8f,$92,$9d,$38,$f5,$bc,$b6,$da,$21,$10,$ff,$f3,$d2,
    $cd,$0c,$13,$ec,$5f,$97,$44,$17,$c4,$a7,$7e,$3d,$64,$5d,$19,$73,
    $60,$81,$4f,$dc,$22,$2a,$90,$88,$46,$ee,$b8,$14,$de,$5e,$0b,$db,
    $e0,$32,$3a,$0a,$49,$06,$24,$5c,$c2,$d3,$ac,$62,$91,$95,$e4,$79,
    $e7,$c8,$37,$6d,$8d,$d5,$4e,$a9,$6c,$56,$f4,$ea,$65,$7a,$ae,$08,
    $ba,$78,$25,$2e,$1c,$a6,$b4,$c6,$e8,$dd,$74,$1f,$4b,$bd,$8b,$8a,
    $70,$3e,$b5,$66,$48,$03,$f6,$0e,$61,$35,$57,$b9,$86,$c1,$1d,$9e,
    $e1,$f8,$98,$11,$69,$d9,$8e,$94,$9b,$1e,$87,$e9,$ce,$55,$28,$df,
    $8c,$a1,$89,$0d,$bf,$e6,$42,$68,$41,$99,$2d,$0f,$b0,$54,$bb,$16);

var
  InvSBox: array[0..255] of Byte;
  I: Integer;

{ GF(2^8)乘2 }
function XTime(const B: Byte): Byte;
begin
  Result := (B shl 1) xor (((B shr 7) and 1) * $1B);
end;

{ GF(2^8)通用乘法 }
function GMul(const A, B: Byte): Byte;
var
  X, Y, P: Byte;
  I: Integer;
begin
  X := A;
  Y := B;
  P := 0;
  for I := 0 to 7 do
  begin
    if (Y and 1) <> 0 then
      P := P xor X;
    Y := Y shr 1;
    X := XTime(X);
  end;
  Result := P;
end;

type
  TRoundKeys = array[0..239] of Byte; { 15个轮密钥 * 16字节 (AES-256: Nr=14) }
  TBlock = array[0..15] of Byte;

{ AES-256密钥扩展: 60个字(240字节) }
procedure ExpandKey256(const Key: TBytes; var RK: TRoundKeys);
var
  I, J: Integer;
  T: array[0..3] of Byte;
  Tmp, Rc: Byte;
begin
  Move(Key[0], RK[0], 32);
  Rc := 1;
  for I := 8 to 59 do
  begin
    T[0] := RK[(I - 1) * 4];
    T[1] := RK[(I - 1) * 4 + 1];
    T[2] := RK[(I - 1) * 4 + 2];
    T[3] := RK[(I - 1) * 4 + 3];
    if (I mod 8) = 0 then
    begin
      { RotWord + SubWord + Rcon }
      Tmp := T[0];
      T[0] := SBox[T[1]];
      T[1] := SBox[T[2]];
      T[2] := SBox[T[3]];
      T[3] := SBox[Tmp];
      T[0] := T[0] xor Rc;
      Rc := XTime(Rc);
    end
    else if (I mod 8) = 4 then
    begin
      { SubWord }
      T[0] := SBox[T[0]];
      T[1] := SBox[T[1]];
      T[2] := SBox[T[2]];
      T[3] := SBox[T[3]];
    end;
    for J := 0 to 3 do
      RK[I * 4 + J] := RK[(I - 8) * 4 + J] xor T[J];
  end;
end;

procedure SubBytes(var B: TBlock);
var
  I: Integer;
begin
  for I := 0 to 15 do
    B[I] := SBox[B[I]];
end;

procedure InvSubBytes(var B: TBlock);
var
  I: Integer;
begin
  for I := 0 to 15 do
    B[I] := InvSBox[B[I]];
end;

procedure ShiftRows(var B: TBlock);
var
  Tmp: TBlock;
  R, C: Integer;
begin
  { 字节i: row = i mod 4, col = i div 4; 行r左移r }
  for R := 0 to 3 do
    for C := 0 to 3 do
      Tmp[R + 4 * C] := B[R + 4 * ((C + R) mod 4)];
  B := Tmp;
end;

procedure InvShiftRows(var B: TBlock);
var
  Tmp: TBlock;
  R, C: Integer;
begin
  for R := 0 to 3 do
    for C := 0 to 3 do
      Tmp[R + 4 * C] := B[R + 4 * ((C + 4 - R) mod 4)];
  B := Tmp;
end;

procedure MixColumns(var B: TBlock);
var
  C: Integer;
  A0, A1, A2, A3: Byte;
begin
  for C := 0 to 3 do
  begin
    A0 := B[4 * C];
    A1 := B[4 * C + 1];
    A2 := B[4 * C + 2];
    A3 := B[4 * C + 3];
    B[4 * C]     := XTime(A0) xor (XTime(A1) xor A1) xor A2 xor A3;
    B[4 * C + 1] := A0 xor XTime(A1) xor (XTime(A2) xor A2) xor A3;
    B[4 * C + 2] := A0 xor A1 xor XTime(A2) xor (XTime(A3) xor A3);
    B[4 * C + 3] := (XTime(A0) xor A0) xor A1 xor A2 xor XTime(A3);
  end;
end;

procedure InvMixColumns(var B: TBlock);
var
  C: Integer;
  A0, A1, A2, A3: Byte;
begin
  for C := 0 to 3 do
  begin
    A0 := B[4 * C];
    A1 := B[4 * C + 1];
    A2 := B[4 * C + 2];
    A3 := B[4 * C + 3];
    B[4 * C]     := GMul(A0, 14) xor GMul(A1, 11) xor GMul(A2, 13) xor GMul(A3, 9);
    B[4 * C + 1] := GMul(A0, 9)  xor GMul(A1, 14) xor GMul(A2, 11) xor GMul(A3, 13);
    B[4 * C + 2] := GMul(A0, 13) xor GMul(A1, 9)  xor GMul(A2, 14) xor GMul(A3, 11);
    B[4 * C + 3] := GMul(A0, 11) xor GMul(A1, 13) xor GMul(A2, 9)  xor GMul(A3, 14);
  end;
end;

procedure AddRoundKey(var B: TBlock; const RK: TRoundKeys; const Round: Integer);
var
  I: Integer;
begin
  for I := 0 to 15 do
    B[I] := B[I] xor RK[Round * 16 + I];
end;

procedure EncryptBlock(var B: TBlock; const RK: TRoundKeys);
var
  Round: Integer;
begin
  AddRoundKey(B, RK, 0);
  for Round := 1 to 13 do
  begin
    SubBytes(B);
    ShiftRows(B);
    MixColumns(B);
    AddRoundKey(B, RK, Round);
  end;
  SubBytes(B);
  ShiftRows(B);
  AddRoundKey(B, RK, 14);
end;

procedure DecryptBlock(var B: TBlock; const RK: TRoundKeys);
var
  Round: Integer;
begin
  AddRoundKey(B, RK, 14);
  for Round := 13 downto 1 do
  begin
    InvShiftRows(B);
    InvSubBytes(B);
    AddRoundKey(B, RK, Round);
    InvMixColumns(B);
  end;
  InvShiftRows(B);
  InvSubBytes(B);
  AddRoundKey(B, RK, 0);
end;

function PureAes256CbcEncrypt(const Key, Iv, Plain: TBytes): TBytes;
var
  RK: TRoundKeys;
  Prev, Block: TBlock;
  I, PadLen, Total, N: Integer;
begin
  SetLength(Result, 0);
  if (Length(Key) <> 32) or (Length(Iv) <> 16) then Exit;
  ExpandKey256(Key, RK);

  { PKCS7填充 }
  PadLen := 16 - (Length(Plain) mod 16); { 1..16 }
  Total := Length(Plain) + PadLen;
  SetLength(Result, Total);
  if Length(Plain) > 0 then
    Move(Plain[0], Result[0], Length(Plain));
  for I := Length(Plain) to Total - 1 do
    Result[I] := Byte(PadLen);

  Move(Iv[0], Prev[0], 16);
  N := 0;
  while N < Total do
  begin
    Move(Result[N], Block[0], 16);
    for I := 0 to 15 do
      Block[I] := Block[I] xor Prev[I];
    EncryptBlock(Block, RK);
    Move(Block[0], Result[N], 16);
    Prev := Block;
    Inc(N, 16);
  end;
end;

function PureAes256CbcDecrypt(const Key, Iv, Cipher: TBytes): TBytes;
var
  RK: TRoundKeys;
  Prev, Block, Saved: TBlock;
  I, N, PadLen: Integer;
  Bad: Boolean;
begin
  SetLength(Result, 0);
  if (Length(Key) <> 32) or (Length(Iv) <> 16) then Exit;
  if (Length(Cipher) = 0) or (Length(Cipher) mod 16 <> 0) then Exit;

  SetLength(Result, Length(Cipher));
  ExpandKey256(Key, RK);
  Move(Iv[0], Prev[0], 16);
  N := 0;
  while N < Length(Cipher) do
  begin
    Move(Cipher[N], Saved[0], 16);
    Move(Saved[0], Block[0], 16);
    DecryptBlock(Block, RK);
    for I := 0 to 15 do
      Result[N + I] := Block[I] xor Prev[I];
    Prev := Saved;
    Inc(N, 16);
  end;

  { 去PKCS7填充(恒定时间风格: 先整体校验再裁剪) }
  PadLen := Result[Length(Result) - 1];
  Bad := (PadLen < 1) or (PadLen > 16);
  if not Bad then
    for I := Length(Result) - PadLen to Length(Result) - 1 do
      if Result[I] <> Byte(PadLen) then
        Bad := True;
  if Bad then
  begin
    SetLength(Result, 0);
    Exit;
  end;
  SetLength(Result, Length(Result) - PadLen);
end;

initialization
  FillChar(InvSBox, SizeOf(InvSBox), 0);
  for I := 0 to 255 do
    InvSBox[SBox[I]] := Byte(I);

end.
