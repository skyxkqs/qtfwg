unit uCmdHandler;

{-------------------------------------------------------------------------------}
{  NPC 命令处理单元 v1.1                                                         }
{  8 个动作命令 + 3 个条件 CHECK 命令                                           }
{-------------------------------------------------------------------------------}

interface

uses
  Windows, SysUtils, Classes,
  PluginTypeDef, PluginInterface, PluginDelphiUtils,
  uUtils, uAuthCore, uCmdObfuscate;

function HookNpcLoadConditionCmd(pCmd: PAnsiChar): Integer; stdcall;
function HookNpcConditionProcess(ScriptParam: PScriptCmdParam): BOOL; stdcall;
function HookNpcLoadActionCmd(pCmd: PAnsiChar): Integer; stdcall;
procedure HookNpcActionProcess(ScriptParam: PScriptCmdParam;
  var boSendMerChantSay, boBreak: BOOL); stdcall;

implementation

  { 混淆命令表定义在 uCmdObfuscate.pas 中 }

{-------------------------------------------------------------------------------}
{  通用数值比较: 支持 > < = ? >= <= <> 等符号                                    }
{-------------------------------------------------------------------------------}
function CompareValue(CurVal, TargetVal: Int64; Op: AnsiString): Boolean;
begin
  Result := False;
  if Op = '>' then
    Result := CurVal > TargetVal
  else if Op = '<' then
    Result := CurVal < TargetVal
  else if (Op = '=') or (Op = '?') then
    Result := CurVal = TargetVal
  else if Op = '>=' then
    Result := CurVal >= TargetVal
  else if Op = '<=' then
    Result := CurVal <= TargetVal
  else if Op = '<>' then
    Result := CurVal <> TargetVal
  else if TargetVal > 0 then
    Result := CurVal >= TargetVal; { 未知符号默认大于等于 }
end;

{-------------------------------------------------------------------------------}
{  通用 CHECK 条件处理: 读取当前值/目标值(含变量), 调用 CompareValue              }
{-------------------------------------------------------------------------------}
function ProcessCheckCondition(ScriptParam: PScriptCmdParam;
  CurVal: Int64; const CmdName: string): Boolean;
var
  Op: AnsiString;
  TargetVal: Int64;
  VarBuf: array[0..2047] of AnsiChar;
  VarLen: DWORD;
  ResolvedAnsi: AnsiString;
begin
  Result := False;
  Op := AnsiString(ScriptParam.sParam01);
  TargetVal := ScriptParam.nParam01;

  { 如果 sParam01 是变量表达式 (<$STR(...)>), 先解析变量 }
  if (Pos('<$', string(Op)) > 0) and Assigned(ScriptParam.Npc) and
     Assigned(g_AppFunc.Npc.GetLineVariableText) then
  begin
    VarLen := SizeOf(VarBuf);
    if g_AppFunc.Npc.GetLineVariableText(ScriptParam.Npc, ScriptParam.PlayObject,
         PAnsiChar(Op), @VarBuf, VarLen) then
    begin
      { VarBuf 是 AnsiChar 字节缓冲, 必须经 AnsiString 中转后再转 Unicode;
        直接 Move 到 UnicodeString 会把两个 Ansi 字节拼成一个乱码 WideChar, 导致解析恒为 0 }
      SetString(ResolvedAnsi, PAnsiChar(@VarBuf[0]), VarLen);
      TargetVal := StrToInt64Def(Trim(string(ResolvedAnsi)), 0);
      Op := '?'; { 变量比较按相等处理 }
    end;
  end;

  { 目标值回退: sParam02 -> nParam02 }
  if (TargetVal = 0) and (ScriptParam.sParam02 <> nil) then
    TargetVal := StrToInt64Def(Trim(string(ScriptParam.sParam02)), 0);
  if (TargetVal = 0) and (ScriptParam.nParam02 > 0) then
    TargetVal := ScriptParam.nParam02;

  Result := CompareValue(CurVal, TargetVal, Op);
end;

{-------------------------------------------------------------------------------}
{  参数槽位访问: 通用解析把脚本参数按空格分词填入 sParam02..sParam10 /         }
{  nParam02..nParam10 (数字词两个视图都填, 字符串词只填s视图)                  }
{-------------------------------------------------------------------------------}
function GetSlotStr(SP: PScriptCmdParam; Idx: Integer): AnsiString;
begin
  Result := '';
  case Idx of
    2:  if SP.sParam02 <> nil then Result := AnsiString(SP.sParam02);
    3:  if SP.sParam03 <> nil then Result := AnsiString(SP.sParam03);
    4:  if SP.sParam04 <> nil then Result := AnsiString(SP.sParam04);
    5:  if SP.sParam05 <> nil then Result := AnsiString(SP.sParam05);
    6:  if SP.sParam06 <> nil then Result := AnsiString(SP.sParam06);
    7:  if SP.sParam07 <> nil then Result := AnsiString(SP.sParam07);
    8:  if SP.sParam08 <> nil then Result := AnsiString(SP.sParam08);
    9:  if SP.sParam09 <> nil then Result := AnsiString(SP.sParam09);
    10: if SP.sParam10 <> nil then Result := AnsiString(SP.sParam10);
  end;
end;

function GetSlotInt(SP: PScriptCmdParam; Idx: Integer): Integer;
begin
  Result := 0;
  case Idx of
    2:  Result := SP.nParam02;
    3:  Result := SP.nParam03;
    4:  Result := SP.nParam04;
    5:  Result := SP.nParam05;
    6:  Result := SP.nParam06;
    7:  Result := SP.nParam07;
    8:  Result := SP.nParam08;
    9:  Result := SP.nParam09;
    10: Result := SP.nParam10;
  end;
end;

{ 纯数字且数值0-255, 视为颜色词 }
function IsColorWord(const S: AnsiString): Boolean;
var
  i: Integer;
begin
  Result := (S <> '');
  if not Result then Exit;
  for i := 1 to Length(S) do
    if not (S[i] in ['0'..'9']) then Exit(False);
  Result := StrToIntDef(string(S), 256) <= 255;
end;

function HookNpcLoadConditionCmd(pCmd: PAnsiChar): Integer; stdcall;
var
  ObfCmd: string;
  CmdCode, CmdType: Integer;
begin
  Result := 0;
  ObfCmd := string(pCmd);
  if DecodeObfuscatedCommand(ObfCmd, CmdCode, CmdType) then
    if CmdType = 2 then  { 条件命令 }
      Result := CmdCode;
end;

function HookNpcConditionProcess(ScriptParam: PScriptCmdParam): BOOL; stdcall;
var
  PlayObj: _TPlayObject;
begin
  Result := False;
  if not g_IsAuthOK then Exit;
  if not Assigned(ScriptParam) then Exit;
  PlayObj := ScriptParam.PlayObject;
  if not Assigned(PlayObj) then Exit;

  case ScriptParam.nCMDCode of
    CMD_COND_CHECKGAMEGOLD:
      Result := ProcessCheckCondition(ScriptParam,
        Int64(g_AppFunc.Player.GetGameGold(PlayObj)), 'CHECKGAMEGOLD');
    CMD_COND_CHECKGAMEGIRD:
      Result := ProcessCheckCondition(ScriptParam,
        Int64(g_AppFunc.Player.GetGameGird(PlayObj)), 'CHECKGAMEGIRD');
    CMD_COND_CHECKGAMEDIAMOND:
      Result := ProcessCheckCondition(ScriptParam,
        Int64(g_AppFunc.Player.GetGameDiamond(PlayObj)), 'CHECKGAMEDIAMOND');
  end;
end;

function HookNpcLoadActionCmd(pCmd: PAnsiChar): Integer; stdcall;
var
  ObfCmd: string;
  CmdCode, CmdType: Integer;
begin
  Result := 0;
  ObfCmd := string(pCmd);
  if DecodeObfuscatedCommand(ObfCmd, CmdCode, CmdType) then
    if CmdType = 1 then
      Result := CmdCode;
end;

procedure HookNpcActionProcess(ScriptParam: PScriptCmdParam;
  var boSendMerChantSay, boBreak: BOOL); stdcall;
var
  PlayObj: _TPlayObject;
  sParam01, sParam06: AnsiString;
  nParam01, nParam02, nCount, CurrentVal: Integer;
  nRange: Integer;   { v1.2.0: MAPMOVE第4参数=随机范围 }
  MapName: AnsiString;
  MsgText: AnsiString;
  nMsgType, nFColor, nBColor, nY, nMoveCount, nFontSize, nMarqueeTime: Integer;
  MoveMsg: AnsiString;
  VarBuf: array[0..2047] of AnsiChar;
  VarLen: DWORD;
  SlotIdx, LastSlot: Integer;
  bColorPassed: Boolean;
begin
  if not g_IsAuthOK then
  begin
    Exit;
  end;
  if not Assigned(ScriptParam) then
  begin
    Exit;
  end;
  PlayObj := ScriptParam.PlayObject;
  if not Assigned(PlayObj) then
  begin
    Exit;
  end;

  sParam01 := AnsiString(ScriptParam.sParam01);
  sParam06 := AnsiString(ScriptParam.sParam06);
  nParam01 := ScriptParam.nParam01;
  nParam02 := ScriptParam.nParam02;

  try
    case ScriptParam.nCMDCode of

      CMD_ACT_GAMEGOLD:
      begin
        nCount := ParseSignedCount(sParam01, nParam01, nParam02);
        if nCount > 0 then
        begin
          g_AppFunc.Player.IncGameGold(PlayObj, DWORD(nCount));
          g_AppFunc.Player.GameGoldChanged(PlayObj);
        end
        else if nCount < 0 then
        begin
          try
            CurrentVal := g_AppFunc.Player.GetGameGold(PlayObj);
            CurrentVal := CurrentVal + nCount;
            if CurrentVal < 0 then CurrentVal := 0;
            g_AppFunc.Player.SetGameGold(PlayObj, CurrentVal);
            g_AppFunc.Player.GameGoldChanged(PlayObj);
          except
            on E: Exception do
            begin
              M2LogDebug('GAMEGOLD扣除异常: ' + E.Message, True);
            end;
          end;
        end;
      end;

      CMD_ACT_GAMEGIRD:
      begin
        nCount := ParseSignedCount(sParam01, nParam01, nParam02);
        if nCount > 0 then
        begin
          g_AppFunc.Player.IncGameGird(PlayObj, DWORD(nCount));
          g_AppFunc.Player.NewGamePointChanged(PlayObj);
        end
        else if nCount < 0 then
        begin
          try
            CurrentVal := g_AppFunc.Player.GetGameGird(PlayObj);
            CurrentVal := CurrentVal + nCount;
            if CurrentVal < 0 then CurrentVal := 0;
            g_AppFunc.Player.SetGameGird(PlayObj, CurrentVal);
            g_AppFunc.Player.NewGamePointChanged(PlayObj);
          except
            on E: Exception do
            begin
              M2LogDebug('GameGird扣除异常: ' + E.Message, True);
            end;
          end;
        end;
      end;

      CMD_ACT_GAMEDIAMOND:
      begin
        nCount := ParseSignedCount(sParam01, nParam01, nParam02);
        if nCount > 0 then
        begin
          g_AppFunc.Player.IncGameDiamond(PlayObj, DWORD(nCount));
          g_AppFunc.Player.NewGamePointChanged(PlayObj);
        end
        else if nCount < 0 then
        begin
          try
            CurrentVal := g_AppFunc.Player.GetGameDiamond(PlayObj);
            CurrentVal := CurrentVal + nCount;
            if CurrentVal < 0 then CurrentVal := 0;
            g_AppFunc.Player.SetGameDiamond(PlayObj, CurrentVal);
            g_AppFunc.Player.NewGamePointChanged(PlayObj);
          except
            on E: Exception do
            begin
              M2LogDebug('GameDiamond扣除异常: ' + E.Message, True);
            end;
          end;
        end;
      end;

      CMD_ACT_MAPMOVE:
      begin
        { 第1参数=地图名; 第2/3参数=坐标(可省略, 省略则随机传送, 与原生一致) }
        { v1.1.0 根因修复: 地图名优先取raw原文(sRawParam01)。
          实测(GEE引擎): 通用解析器会把"D022"这类[字母D+纯数字]的词当作自定义
          变量替换成变量值(实测替换为"0"), sParam01是被污染后的值; 而
          引擎原生MAPMOVE不做此替换, 故原生命令正常、混淆命令落0地图。
          raw01是脚本原文, 免疫变量替换。raw为空(老引擎未填)时回退sParam01。
          raw含变量语法(<$...>)时, 由下方GetLineVariableText正常解析。 }
        if (ScriptParam.sRawParam01 <> nil) and (ScriptParam.sRawParam01^ <> #0) then
          MapName := AnsiString(ScriptParam.sRawParam01)
        else
          MapName := sParam01;

        { 地图名含变量表达式: 先调Npc变量解析得到真实地图名 }
        if (Pos('<', string(MapName)) > 0) and Assigned(ScriptParam.Npc) and
           Assigned(g_AppFunc.Npc.GetLineVariableText) then
        begin
          VarLen := SizeOf(VarBuf);
          if g_AppFunc.Npc.GetLineVariableText(ScriptParam.Npc, PlayObj,
               PAnsiChar(MapName), @VarBuf, VarLen) and (VarLen > 0) then
          begin
            SetString(MsgText, PAnsiChar(@VarBuf[0]), VarLen);
            if Trim(string(MsgText)) <> '' then
              MapName := MsgText;
          end;
        end;
        MapName := AnsiString(Trim(string(MapName)));

        if MapName = '' then
          Exit;

        { 坐标: 优先用引擎通用解析的数字视图; 若坐标词是变量表达式则解析后取值 }
        nParam01 := ScriptParam.nParam02;  { 复用局部变量作X }
        nParam02 := ScriptParam.nParam03;  { 复用局部变量作Y }
        if (ScriptParam.sParam02 <> nil) and (Pos('<', string(AnsiString(ScriptParam.sParam02))) > 0) and
           Assigned(ScriptParam.Npc) and Assigned(g_AppFunc.Npc.GetLineVariableText) then
        begin
          VarLen := SizeOf(VarBuf);
          if g_AppFunc.Npc.GetLineVariableText(ScriptParam.Npc, PlayObj,
               ScriptParam.sParam02, @VarBuf, VarLen) and (VarLen > 0) then
          begin
            SetString(MsgText, PAnsiChar(@VarBuf[0]), VarLen);
            nParam01 := StrToIntDef(Trim(string(MsgText)), 0);
          end;
        end;
        if (ScriptParam.sParam03 <> nil) and (Pos('<', string(AnsiString(ScriptParam.sParam03))) > 0) and
           Assigned(ScriptParam.Npc) and Assigned(g_AppFunc.Npc.GetLineVariableText) then
        begin
          VarLen := SizeOf(VarBuf);
          if g_AppFunc.Npc.GetLineVariableText(ScriptParam.Npc, PlayObj,
               ScriptParam.sParam03, @VarBuf, VarLen) and (VarLen > 0) then
          begin
            SetString(MsgText, PAnsiChar(@VarBuf[0]), VarLen);
            nParam02 := StrToIntDef(Trim(string(MsgText)), 0);
          end;
        end;

        { v1.2.0+/v1.2.1: 第4参数=随机范围(原生MAPMOVE语法: 地图 X Y 范围)。
          混淆通道原实现硬编码0丢弃范围, mapmove <$MAP> <$X> <$Y> 100
          退化成精确原地传送(实测)。
          兜底策略: 引擎通用解析器不一定填 nParam04(实测部分引擎只给前3个数字槽
          填n值, 第4个只填sParam04字符串) —— 因此范围优先从 sParam04 字符串解析
          (纯数字直接转, 变量表达式走GetLineVariableText), 失败回退 nParam04。 }
        nRange := 0;
        { v1.2.2: 范围优先读 sRawParam04(原始行文本, 免疫引擎通用解析缺失)。
          实测(混淆命令路径) sParam04/nParam04 可能为空, 而 sRawParam04 一定在;
          纯数字直接转, 含变量表达式走Npc变量解析, 失败回退 sParam04/nParam04。 }
        if (ScriptParam.sRawParam04 <> nil) and (ScriptParam.sRawParam04^ <> #0) then
        begin
          if Pos('<', string(AnsiString(ScriptParam.sRawParam04))) > 0 then
          begin
            { 变量表达式: 经Npc变量解析得到真实数字 }
            if Assigned(ScriptParam.Npc) and Assigned(g_AppFunc.Npc.GetLineVariableText) then
            begin
              VarLen := SizeOf(VarBuf);
              if g_AppFunc.Npc.GetLineVariableText(ScriptParam.Npc, PlayObj,
                   ScriptParam.sRawParam04, @VarBuf, VarLen) and (VarLen > 0) then
              begin
                SetString(MsgText, PAnsiChar(@VarBuf[0]), VarLen);
                nRange := StrToIntDef(Trim(string(MsgText)), 0);
              end;
            end;
          end
          else
            nRange := StrToIntDef(Trim(string(AnsiString(ScriptParam.sRawParam04))), 0);
        end
        else if (ScriptParam.sParam04 <> nil) and (ScriptParam.sParam04^ <> #0) then
        begin
          if Pos('<', string(AnsiString(ScriptParam.sParam04))) > 0 then
          begin
            if Assigned(ScriptParam.Npc) and Assigned(g_AppFunc.Npc.GetLineVariableText) then
            begin
              VarLen := SizeOf(VarBuf);
              if g_AppFunc.Npc.GetLineVariableText(ScriptParam.Npc, PlayObj,
                   ScriptParam.sParam04, @VarBuf, VarLen) and (VarLen > 0) then
              begin
                SetString(MsgText, PAnsiChar(@VarBuf[0]), VarLen);
                nRange := StrToIntDef(Trim(string(MsgText)), 0);
              end;
            end;
          end
          else
            nRange := StrToIntDef(Trim(string(AnsiString(ScriptParam.sParam04))), ScriptParam.nParam04);
        end
        else
          nRange := ScriptParam.nParam04;
        if nRange < 0 then nRange := 0;
        { 地图存在性校验: 找不到不传送(引擎对非法地图名会落默认0地图) }
        if Assigned(g_AppFunc.MapManager.FindMap) and
           (g_AppFunc.MapManager.FindMap(PAnsiChar(MapName)) = nil) then
          Exit;

        if (nParam01 > 0) and (nParam02 > 0) then
        begin
          { v1.2.3: SDK的SpaceMove第5参不是"范围", 原生范围随机落点在引擎内部实现;
            插件回调只能用SpaceMove精确传点, 因此"范围"须在插件侧处理: 用 nRange 对
            X/Y 做 ±nRange 随机偏移后再落点, 否则明明带了范围仍是固定坐标。 }
          if nRange > 0 then
          begin
            nParam01 := nParam01 + Random(nRange * 2 + 1) - nRange;
            nParam02 := nParam02 + Random(nRange * 2 + 1) - nRange;
          end;
          g_AppFunc.BaseObject.SpaceMove(PlayObj, PAnsiChar(MapName),
            nParam01, nParam02, 0);
        end
        else
        begin
          { 不带坐标: 随机传送(原生MAPMOVE省略坐标走MapRandomMove) }
          g_AppFunc.BaseObject.MapRandomMove(PlayObj, PAnsiChar(MapName), 0);
        end;
      end;

      {=======================================================================}
      {  SENDMSG - 仅类型6(绿色信息)走混淆通道                                  }
      {  混淆工具只替换"SENDMSG 6"; 类型1-5/7-8保留原命令名, 由引擎原生处理    }
      {  脚本格式: SENDMSG 6 信息内容 [字体颜色] [背景颜色]                     }
      {  引擎通用解析按空格分词, 多词内容会分散在 sParam02..sParam10 槽位:       }
      {    - 末尾两个纯数字词(0-255) -> 字体色+背景色                           }
      {    - 仅末尾一个纯数字词 -> 字体色(背景色0)                              }
      {    - 其余词以单空格连接为内容(连续空格会被压缩, 需对齐请用全角空格)      }
      {  颜色未传时默认绿色250                                                  }
      {=======================================================================}
      CMD_ACT_SENDMSG:
      begin
        { 信息类型: 混淆通道仅承载类型6, 其他类型已由引擎原生SENDMSG处理 }
        if nParam01 <> 6 then
        begin
          M2LogDebug(Format('SENDMSG混淆通道仅支持类型6(当前%d), 已跳过', [nParam01]), True);
          Exit;
        end;

        { 定位最后一个非空参数槽(2..10) }
        LastSlot := 0;
        for SlotIdx := 10 downto 2 do
          if GetSlotStr(ScriptParam, SlotIdx) <> '' then
          begin
            LastSlot := SlotIdx;
            Break;
          end;
        if LastSlot = 0 then
        begin
          M2LogDebug('SENDMSG内容为空, 跳过', True);
          Exit;
        end;

        { 从末尾剥离颜色词(纯数字且0-255) }
        nFColor := 0;
        nBColor := 0;
        bColorPassed := False;
        if (LastSlot >= 4) and IsColorWord(GetSlotStr(ScriptParam, LastSlot)) and
           IsColorWord(GetSlotStr(ScriptParam, LastSlot - 1)) then
        begin
          nBColor := GetSlotInt(ScriptParam, LastSlot);       { 末词=背景色 }
          nFColor := GetSlotInt(ScriptParam, LastSlot - 1);   { 倒数第二词=字体色 }
          Dec(LastSlot, 2);
          bColorPassed := True;
        end
        else if (LastSlot >= 3) and IsColorWord(GetSlotStr(ScriptParam, LastSlot)) then
        begin
          nFColor := GetSlotInt(ScriptParam, LastSlot);       { 仅末词=字体色 }
          Dec(LastSlot);
          bColorPassed := True;
        end;

        { 剩余词(第2..LastSlot槽)连接为内容 }
        MsgText := '';
        for SlotIdx := 2 to LastSlot do
        begin
          if MsgText <> '' then MsgText := MsgText + ' ';
          MsgText := MsgText + GetSlotStr(ScriptParam, SlotIdx);
        end;
        if Trim(MsgText) = '' then
        begin
          M2LogDebug('SENDMSG内容为空, 跳过', True);
          Exit;
        end;

        { 颜色未传时默认绿色250(类型6标准色, 显式传0则尊重0) }
        if not bColorPassed then
          nFColor := 250;

        M2LogDebug(Format('SENDMSG: type=%d fcolor=%d bcolor=%d 内容=%s',
          [nParam01, nFColor, nBColor, Copy(string(MsgText), 1, 40)]), False);

        { 调用顺序(经GEE引擎SDK验证): SysMsg(PlayObj, 内容, 字体色, 背景色, 信息类型) }
        g_AppFunc.BaseObject.SysMsg(PlayObj, PAnsiChar(MsgText),
          Byte(nFColor), Byte(nBColor), Byte(nParam01));
      end;

      CMD_ACT_SENDMOVEMSG:
      begin
        nMsgType     := ScriptParam.nParam01;
        nFColor      := ScriptParam.nParam02;
        nBColor      := ScriptParam.nParam03;
        nY           := ScriptParam.nParam04;
        nMoveCount   := ScriptParam.nParam05;
        nFontSize    := ScriptParam.nParam07;
        nMarqueeTime := ScriptParam.nParam08;

        MoveMsg := sParam06;
        if (MoveMsg <> '') and Assigned(ScriptParam.Npc) and
           Assigned(g_AppFunc.Npc.GetLineVariableText) then
        begin
          VarLen := SizeOf(VarBuf);
          if g_AppFunc.Npc.GetLineVariableText(ScriptParam.Npc, PlayObj,
               PAnsiChar(MoveMsg), @VarBuf, VarLen) then
          begin
            SetLength(MoveMsg, VarLen);
            if VarLen > 0 then
              Move(VarBuf[0], MoveMsg[1], VarLen);
          end;
        end;

        if MoveMsg = '' then
        begin
          Exit;
        end;

        if nMsgType = 0 then
        begin
          if Assigned(g_AppFunc.UserEngine.SendMoveMsg) then
            g_AppFunc.UserEngine.SendMoveMsg(PAnsiChar(MoveMsg),
              Byte(nFColor), Byte(nBColor), nY, nMoveCount, nFontSize, nMarqueeTime);
        end
        else
        begin
          if Assigned(g_AppFunc.Player.SendMoveMsg) then
            g_AppFunc.Player.SendMoveMsg(PlayObj, PAnsiChar(MoveMsg),
              Byte(nFColor), Byte(nBColor), Word(nY), nMoveCount, nFontSize, nMarqueeTime);
        end;
      end;

      CMD_ACT_MESSAGEBOX:
      begin
        { s01=信息内容(含变量替换), s02-s06=@按钮文字; sRaw01为未替换原文 }
        MsgText := sParam01;
        if (ScriptParam.sParam02 <> nil) and (ScriptParam.sParam02^ <> #0) then
          MsgText := MsgText + ' ' + AnsiString(ScriptParam.sParam02);
        if (ScriptParam.sParam03 <> nil) and (ScriptParam.sParam03^ <> #0) then
          MsgText := MsgText + ' ' + AnsiString(ScriptParam.sParam03);
        if (ScriptParam.sParam04 <> nil) and (ScriptParam.sParam04^ <> #0) then
          MsgText := MsgText + ' ' + AnsiString(ScriptParam.sParam04);
        if (ScriptParam.sParam05 <> nil) and (ScriptParam.sParam05^ <> #0) then
          MsgText := MsgText + ' ' + AnsiString(ScriptParam.sParam05);
        if (ScriptParam.sParam06 <> nil) and (ScriptParam.sParam06^ <> #0) then
          MsgText := MsgText + ' ' + AnsiString(ScriptParam.sParam06);

        if MsgText <> '' then
        begin
          if Assigned(ScriptParam.Npc) and Assigned(g_AppFunc.Npc.MessageBox) then
            g_AppFunc.Npc.MessageBox(ScriptParam.Npc, PlayObj, PAnsiChar(MsgText))
          else
          begin
            M2LogDebug('MESSAGEBOX接口为空(Npc=' + BoolToStr(Assigned(ScriptParam.Npc), True) +
              ' MessageBox=' + BoolToStr(Assigned(g_AppFunc.Npc.MessageBox), True) + ')', True);
          end;
        end
        else
        begin
          M2LogDebug('MESSAGEBOX内容为空', True);
        end;
      end;

    end;
  except
    on E: Exception do
    begin
      M2LogDebug('NPC动作异常: ' + E.Message + ' Code=' + IntToStr(ScriptParam.nCMDCode), True);
    end;
  end;
end;

end.
