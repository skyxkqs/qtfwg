unit uHmac;

{-------------------------------------------------------------------------------
  HMAC-SHA256 —— 纯 Pascal 实现 (RFC 2104 / FIPS 180-4), 零 external 依赖。

  ⚠️ 为什么不用 Windows CNG (bcrypt.dll):
  dcc32(Win32) 下 external stdcall 调用 bcrypt.dll 实测存在环境级怪癖 ——
  逐步调用全部 NTSTATUS=0 且结果正确, 但执行一段后随机 AV "Execution of
  address 0019FF58"(栈区地址, 崩点漂移: try/finally 展开时崩过、GetProperty
  后 Writeln 中途崩过、纯 Delphi 字符串拼接中途崩过)。逐参数核对声明与真实
  API 字节数全部匹配, 疑似本机安全软件 hook 层干扰, 无法根治。
  → 改为内嵌 SHA-256 纯 Pascal: 无 external、无栈玄学, 数学上与
    Python hmac/hashlib、PHP hash_hmac、CNG 输出完全一致。

  proj2 二代混淆模式专用 —— 与 proj1 uObfs2.pas 同密钥即产出同混名
  (proj1 走 Win64 CNG, x64 调用约定无此问题, 不动)。
-------------------------------------------------------------------------------}

interface

uses
  System.SysUtils;

function HmacSha256(const Key, Data: TBytes): TBytes;
function HmacSha256Hex(const KeyStr, MsgStr: string): string;

implementation

const
  SHA256_K: array[0..63] of Cardinal = (
    $428A2F98, $71374491, $B5C0FBCF, $E9B5DBA5, $3956C25B, $59F111F1,
    $923F82A4, $AB1C5ED5, $D807AA98, $12835B01, $243185BE, $550C7DC3,
    $72BE5D74, $80DEB1FE, $9BDC06A7, $C19BF174, $E49B69C1, $EFBE4786,
    $0FC19DC6, $240CA1CC, $2DE92C6F, $4A7484AA, $5CB0A9DC, $76F988DA,
    $983E5152, $A831C66D, $B00327C8, $BF597FC7, $C6E00BF3, $D5A79147,
    $06CA6351, $14292967, $27B70A85, $2E1B2138, $4D2C6DFC, $53380D13,
    $650A7354, $766A0ABB, $81C2C92E, $92722C85, $A2BFE8A1, $A81A664B,
    $C24B8B70, $C76C51A3, $D192E819, $D6990624, $F40E3585, $106AA070,
    $19A4C116, $1E376C08, $2748774C, $34B0BCB5, $391C0CB3, $4ED8AA4A,
    $5B9CCA4F, $682E6FF3, $748F82EE, $78A5636F, $84C87814, $8CC70208,
    $90BEFFFA, $A4506CEB, $BEF9A3F7, $C67178F2);

procedure Sha256Compress(var HV: array of Cardinal; const Block: array of Byte);
var
  W: array[0..63] of Cardinal;
  a, b, c, d, e, f, g, hh, t1, t2: Cardinal;
  I: Integer;
begin
  for I := 0 to 15 do
    W[I] := (Cardinal(Block[I * 4]) shl 24) or (Cardinal(Block[I * 4 + 1]) shl 16) or
            (Cardinal(Block[I * 4 + 2]) shl 8) or Cardinal(Block[I * 4 + 3]);
  for I := 16 to 63 do
  begin
    t1 := W[I - 15];
    t1 := ((t1 shr 7) or (t1 shl 25)) xor ((t1 shr 18) or (t1 shl 14)) xor (t1 shr 3);
    t2 := W[I - 2];
    t2 := ((t2 shr 17) or (t2 shl 15)) xor ((t2 shr 19) or (t2 shl 13)) xor (t2 shr 10);
    W[I] := W[I - 16] + t1 + W[I - 7] + t2;
  end;
  a := HV[0]; b := HV[1]; c := HV[2]; d := HV[3];
  e := HV[4]; f := HV[5]; g := HV[6]; hh := HV[7];
  for I := 0 to 63 do
  begin
    t1 := hh + (((e shr 6) or (e shl 26)) xor ((e shr 11) or (e shl 21)) xor
                ((e shr 25) or (e shl 7)))
             + ((e and f) xor ((not e) and g)) + SHA256_K[I] + W[I];
    t2 := (((a shr 2) or (a shl 30)) xor ((a shr 13) or (a shl 19)) xor
           ((a shr 22) or (a shl 10)))
          + ((a and b) xor (a and c) xor (b and c));
    hh := g; g := f; f := e; e := d + t1;
    d := c; c := b; b := a; a := t1 + t2;
  end;
  HV[0] := HV[0] + a; HV[1] := HV[1] + b; HV[2] := HV[2] + c; HV[3] := HV[3] + d;
  HV[4] := HV[4] + e; HV[5] := HV[5] + f; HV[6] := HV[6] + g; HV[7] := HV[7] + hh;
end;

procedure Sha256(const Data: TBytes; var Digest: TBytes);
var
  H: array[0..7] of Cardinal;
  Block: array[0..63] of Byte;
  MsgLen, PaddedLen, I: Integer;
  Padded: TBytes;
  BitLen: UInt64;
begin
  H[0] := $6A09E667; H[1] := $BB67AE85; H[2] := $3C6EF372; H[3] := $A54FF53A;
  H[4] := $510E527F; H[5] := $9B05688C; H[6] := $1F83D9AB; H[7] := $5BE0CD19;

  MsgLen := Length(Data);
  PaddedLen := ((MsgLen + 9 + 63) div 64) * 64;
  if PaddedLen = 0 then PaddedLen := 64;
  SetLength(Padded, PaddedLen);
  FillChar(Padded[0], PaddedLen, 0);
  if MsgLen > 0 then
    Move(Data[0], Padded[0], MsgLen);
  Padded[MsgLen] := $80;

  BitLen := UInt64(MsgLen) * 8;
  Padded[PaddedLen - 8] := Byte(BitLen shr 56);
  Padded[PaddedLen - 7] := Byte(BitLen shr 48);
  Padded[PaddedLen - 6] := Byte(BitLen shr 40);
  Padded[PaddedLen - 5] := Byte(BitLen shr 32);
  Padded[PaddedLen - 4] := Byte(BitLen shr 24);
  Padded[PaddedLen - 3] := Byte(BitLen shr 16);
  Padded[PaddedLen - 2] := Byte(BitLen shr 8);
  Padded[PaddedLen - 1] := Byte(BitLen);

  I := 0;
  while I < PaddedLen do
  begin
    Move(Padded[I], Block[0], 64);
    Sha256Compress(H, Block);
    Inc(I, 64);
  end;

  SetLength(Digest, 32);
  for I := 0 to 7 do
  begin
    Digest[I * 4]     := Byte(H[I] shr 24);
    Digest[I * 4 + 1] := Byte(H[I] shr 16);
    Digest[I * 4 + 2] := Byte(H[I] shr 8);
    Digest[I * 4 + 3] := Byte(H[I]);
  end;
end;

function HmacSha256(const Key, Data: TBytes): TBytes;
var
  K: array[0..63] of Byte;
  I: Integer;
  Msg, Digest: TBytes;
begin
  FillChar(K, SizeOf(K), 0);
  if Length(Key) > 64 then
  begin
    Sha256(Key, Digest);                 // 长 key 先哈希成 32 字节
    Move(Digest[0], K[0], 32);
  end
  else if Length(Key) > 0 then
    Move(Key[0], K[0], Length(Key));

  { inner = SHA256((K xor ipad) || M) }
  SetLength(Msg, 64 + Length(Data));
  for I := 0 to 63 do
    Msg[I] := K[I] xor $36;
  if Length(Data) > 0 then
    Move(Data[0], Msg[64], Length(Data));
  Sha256(Msg, Digest);

  { outer = SHA256((K xor opad) || inner) }
  SetLength(Msg, 96);
  for I := 0 to 63 do
    Msg[I] := K[I] xor $5C;
  Move(Digest[0], Msg[64], 32);
  Sha256(Msg, Digest);

  Result := Digest;
end;

function HmacSha256Hex(const KeyStr, MsgStr: string): string;
var
  Key, Data, Mac: TBytes;
  I: Integer;
begin
  Result := '';
  Key := TEncoding.UTF8.GetBytes(KeyStr);
  Data := TEncoding.UTF8.GetBytes(MsgStr);
  Mac := HmacSha256(Key, Data);
  for I := 0 to Length(Mac) - 1 do
    Result := Result + IntToHex(Mac[I], 2);
  Result := LowerCase(Result);
end;

end.
