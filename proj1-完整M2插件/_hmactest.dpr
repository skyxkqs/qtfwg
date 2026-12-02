program _hmactest;
{ HMAC 一致性测试: 批量(HmacSha256HexBatch) vs 单条(HmacSha256Hex) 必须逐条一致;
  顺带输出各命令的二代混名(供与 Python hashlib 比对)。 }
{$APPTYPE CONSOLE}
uses
  System.SysUtils,
  uCrypto in 'uCrypto.pas',
  uObfs2 in 'uObfs2.pas';
var
  I, V, Idx, Bad: Integer;
  Msgs, Batch: TArray<string>;
  S: string;
begin
  try
    Writeln('KEY=', OBFS2_KEY);
    for I := 0 to High(OBFS2_CMDS) do
      Writeln(OBFS2_CMDS[I], '=', Obfs2HexName(OBFS2_CMDS[I]));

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
    HmacSha256HexBatch(OBFS2_KEY, Msgs, Batch);

    Bad := 0;
    for I := 0 to High(Msgs) do
    begin
      S := HmacSha256Hex(OBFS2_KEY, Msgs[I]);
      if S <> Batch[I] then
      begin
        Inc(Bad);
        if Bad <= 5 then
          Writeln('MISMATCH #', I, ' msg=', Msgs[I], ' single=', S, ' batch=', Batch[I]);
      end;
    end;
    Writeln('batch-vs-single total=', Length(Msgs), ' mismatch=', Bad);
    if Bad = 0 then Writeln('RESULT=ALL_OK') else Writeln('RESULT=FAILED');
  except
    on E: Exception do Writeln('ERR: ', E.ClassName, ' ', E.Message);
  end;
end.
