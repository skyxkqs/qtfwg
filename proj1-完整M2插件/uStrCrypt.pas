unit uStrCrypt;

{-------------------------------------------------------------------------------}
{  运行时字符串解密单元                                                          }
{  所有安全敏感字符串以加密字节数组形式存储, 调用 DecStr 解密后使用               }
{  防止静态分析工具直接搜索到 URL / 密钥 / QQ / 文件名等                         }
{-------------------------------------------------------------------------------}

interface

uses
  Windows, SysUtils;

function DecStr(const Data: array of Byte): AnsiString;
function DecStrGbk(const Data: array of Byte): string;

implementation

const
  // 与 AUTH_XOR_KEY 相同的 8 字节密钥, 循环 XOR
  STR_KEY: array[0..7] of Byte = ($12, $34, $56, $78, $9A, $BC, $DE, $F0);

function DecStr(const Data: array of Byte): AnsiString;
var
  i: Integer;
begin
  SetLength(Result, Length(Data));
  for i := 0 to High(Data) do
    Result[i + 1] := AnsiChar(Data[i] xor STR_KEY[i mod 8]);
end;

{ 解密并按GBK解码为UnicodeString。
  加密字节数组里的中文是GBK编码的, 直接 string(AnsiString) 转换
  依赖系统代码页, 在非中文系统或代码页不一致时会乱码。
  此函数显式按936(GBK)解码, 保证任何环境下中文都正确 }
function DecStrGbk(const Data: array of Byte): string;
var
  b: TBytes;
  i: Integer;
  Enc: TEncoding;
begin
  SetLength(b, Length(Data));
  for i := 0 to High(Data) do
    b[i] := Data[i] xor STR_KEY[i mod 8];
  Enc := TEncoding.GetEncoding(936);
  try
    Result := Enc.GetString(b);
  finally
    Enc.Free;
  end;
end;

end.
