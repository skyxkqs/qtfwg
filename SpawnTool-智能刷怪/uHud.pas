unit uHud;

{ 擎天 HUD 风格的日志浮窗（无边框、深色、可拖动）。
   点击「开始处理」/「取消智能刷怪」时弹出，实时输出日志（彩色分级）。
   本窗体 StyleElements=[]，不套用 VCL 皮肤，自绘深色 HUD 外观。 }

interface

uses
  System.SysUtils, System.Classes, Winapi.Windows, Winapi.Messages,
  Vcl.Forms, Vcl.Controls, Vcl.StdCtrls, Vcl.ComCtrls, Vcl.Graphics, Vcl.ExtCtrls;

const
  HUD_BG      = $00F2F2F2;   // 窗体底：浅灰白
  HUD_BAR     = $00563018;   // 标题条：深蓝黑  RGB(24,48,86)
  HUD_BORDER  = $00563018;   // 描边：深蓝黑
  HUD_TITLE   = $00FFE678;   // 标题字：亮青  RGB(120,230,255)
  HUD_LOG_BG  = $00FFFFFF;   // 日志底：纯白（高对比，避免黑底看不清）
  HUD_TEXT    = $00202020;   // 普通日志：近黑
  HUD_OK      = $00006E00;   // 成功：深绿  RGB(0,110,0)
  HUD_ERR     = $000000BE;   // 失败：红    RGB(190,0,0)
  HUD_STATUS  = $00563018;   // 状态栏字：深蓝黑（浅底上更清楚）
  HUD_TICK    = 70;          // 逐行播放间隔(ms)

type
  THudForm = class(TForm)
  private
    FBar: TShape;
    FTitle: TLabel;
    FBtnClose: TButton;
    FLog: TRichEdit;
    FStatus: TLabel;
    FDragging: Boolean;
    FLastPt: TPoint;
    FTimer: TTimer;          // 逐行播放定时器
    FQLine: TStringList;     // 待播放的日志行
    FQKind: TStringList;     // 每行的类型(0普通/1成功/2失败)
    procedure TimerTick(Sender: TObject);
    procedure BuildUI;
    procedure BarMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure BarMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure BarMouseUp(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure DoCloseClick(Sender: TObject);
  public
    constructor CreateNew(AOwner: TComponent; Dummy: Integer = 0); override;
    destructor Destroy; override;
    procedure ClearLog;
    procedure AddLog(const S: string; Kind: Integer = 0);   // 0=普通 1=成功 2=失败（入队，逐行播放）
    procedure Flush;                                        // 立即播完剩余行
    procedure SetStatus(const S: string);
  end;

implementation

constructor THudForm.CreateNew(AOwner: TComponent; Dummy: Integer);
begin
  inherited CreateNew(AOwner, Dummy);
  FQLine := TStringList.Create;
  FQKind := TStringList.Create;
  BuildUI;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := HUD_TICK;
  FTimer.Enabled := False;
  FTimer.OnTimer := TimerTick;
end;

destructor THudForm.Destroy;
begin
  FreeAndNil(FTimer);
  FreeAndNil(FQLine);
  FreeAndNil(FQKind);
  inherited;
end;

procedure THudForm.BuildUI;
begin
  StyleElements := [];              // 不套用 VCL 皮肤, 自绘
  BorderStyle := bsNone;
  Caption := '擎天智能 · 处理日志';
  ClientWidth := 620;
  ClientHeight := 440;
  Color := HUD_BG;
  KeyPreview := True;

  FBar := TShape.Create(Self);
  FBar.Parent := Self;
  FBar.SetBounds(1, 1, ClientWidth - 2, 34);
  FBar.Shape := stRectangle;
  FBar.Brush.Color := HUD_BAR;
  FBar.Brush.Style := bsSolid;
  FBar.Pen.Color := HUD_BAR;
  FBar.OnMouseDown := BarMouseDown;
  FBar.OnMouseMove := BarMouseMove;
  FBar.OnMouseUp := BarMouseUp;

  FTitle := TLabel.Create(Self);
  FTitle.Parent := Self;
  FTitle.AutoSize := False;
  FTitle.Transparent := True;
  FTitle.SetBounds(14, 8, 420, 20);
  FTitle.Font.Style := [fsBold];
  FTitle.Font.Size := 11;
  FTitle.Font.Color := HUD_TITLE;
  FTitle.Caption := '擎天智能 · 智能刷怪 —— 处理日志';
  FTitle.OnMouseDown := BarMouseDown;
  FTitle.OnMouseMove := BarMouseMove;
  FTitle.OnMouseUp := BarMouseUp;

  FBtnClose := TButton.Create(Self);
  FBtnClose.Parent := Self;
  FBtnClose.SetBounds(ClientWidth - 74, 5, 66, 26);
  FBtnClose.Caption := '关闭';
  FBtnClose.OnClick := DoCloseClick;

  FLog := TRichEdit.Create(Self);
  FLog.Parent := Self;
  FLog.StyleElements := [];
  FLog.SetBounds(10, 44, ClientWidth - 20, ClientHeight - 82);
  FLog.Color := HUD_LOG_BG;
  FLog.Font.Name := 'Consolas';
  FLog.Font.Size := 9;
  FLog.Font.Color := HUD_TEXT;
  FLog.ReadOnly := True;
  FLog.ScrollBars := ssBoth;
  FLog.WantReturns := False;
  FLog.WordWrap := False;

  FStatus := TLabel.Create(Self);
  FStatus.Parent := Self;
  FStatus.AutoSize := False;
  FStatus.Transparent := True;
  FStatus.SetBounds(14, ClientHeight - 30, ClientWidth - 28, 20);
  FStatus.Font.Color := HUD_STATUS;
  FStatus.Caption := '就绪';
end;

procedure THudForm.BarMouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  if Button <> mbLeft then Exit;
  FDragging := True;
  if Sender = FBar then
    FLastPt := Point(X, Y)
  else
    FLastPt := Point(X + FTitle.Left, Y + FTitle.Top);
end;

procedure THudForm.BarMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
var
  P: TPoint;
begin
  if not FDragging then Exit;
  P := Point(0, 0);
  if Sender = FBar then
    P := Point(X, Y)
  else
    P := Point(X + FTitle.Left, Y + FTitle.Top);
  Left := Left + (P.X - FLastPt.X);
  Top := Top + (P.Y - FLastPt.Y);
end;

procedure THudForm.BarMouseUp(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  FDragging := False;
end;

procedure THudForm.DoCloseClick(Sender: TObject);
begin
  Hide;
end;

procedure THudForm.ClearLog;
begin
  if FTimer <> nil then FTimer.Enabled := False;
  FQLine.Clear;
  FQKind.Clear;
  FLog.Clear;
end;

// 入队，由定时器逐行播放（避免一次灌入造成“卡住后全出来”的观感）
procedure THudForm.AddLog(const S: string; Kind: Integer);
begin
  FQLine.Add(S);
  FQKind.Add(IntToStr(Kind));
  FTimer.Enabled := True;
end;

procedure THudForm.TimerTick(Sender: TObject);
var
  S: string;
  Kind: Integer;
begin
  if FQLine.Count = 0 then
  begin
    FTimer.Enabled := False;
    Exit;
  end;
  S := FQLine[0];
  Kind := StrToIntDef(FQKind[0], 0);
  FQLine.Delete(0);
  FQKind.Delete(0);

  FLog.SelStart := FLog.GetTextLen;
  FLog.SelLength := 0;
  case Kind of
    1: FLog.SelAttributes.Color := HUD_OK;
    2: FLog.SelAttributes.Color := HUD_ERR;
  else
    FLog.SelAttributes.Color := HUD_TEXT;
  end;
  FLog.SelText := S;
  FLog.Perform(EM_SCROLLCARET, 0, 0);
end;

// 立即播完剩余行（关闭/收尾时用）
procedure THudForm.Flush;
begin
  if FTimer <> nil then FTimer.Enabled := False;
  while FQLine.Count > 0 do
    TimerTick(nil);
end;

procedure THudForm.SetStatus(const S: string);
begin
  FStatus.Caption := S;
end;

end.
