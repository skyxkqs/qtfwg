object MainForm: TMainForm
  Left = 0
  Top = 0
  Caption = 'NPC 脚本命令混淆工具'
  ClientHeight = 440
  ClientWidth = 580
  Color = clBtnFace
  Font.Charset = GB2312_CHARSET
  Font.Color = clWindowText
  Font.Height = -11
  Font.Name = '微软雅黑'
  Font.Style = []
  OldCreateOrder = False
  OnCreate = FormCreate
  PixelsPerInch = 96
  TextHeight = 13
  object lblDir: TLabel
    Left = 16
    Top = 16
    Width = 56
    Height = 13
    Caption = '脚本目录:'
  end
  object edtDir: TEdit
    Left = 16
    Top = 36
    Width = 436
    Height = 21
    TabOrder = 0
  end
  object btnBrowse: TButton
    Left = 460
    Top = 34
    Width = 100
    Height = 25
    Caption = '浏览...'
    TabOrder = 1
    OnClick = btnBrowseClick
  end
  object rgMode: TRadioGroup
    Left = 16
    Top = 72
    Width = 220
    Height = 84
    Caption = '模式'
    ItemIndex = 0
    Items.Strings = (
      '反混淆 (混淆名 -> 真实命令)'
      '二代混淆 (HMAC密钥派生)')
    TabOrder = 2
  end
  object chkBackup: TCheckBox
    Left = 256
    Top = 84
    Width = 150
    Height = 17
    Caption = '生成 .bak 备份'
    Checked = True
    State = cbChecked
    TabOrder = 3
  end
  object btnStart: TButton
    Left = 256
    Top = 108
    Width = 120
    Height = 28
    Caption = '开始处理'
    TabOrder = 4
    OnClick = btnStartClick
  end
  object memoLog: TMemo
    Left = 16
    Top = 152
    Width = 548
    Height = 256
    Font.Charset = GB2312_CHARSET
    Font.Color = clWindowText
    Font.Height = -11
    Font.Name = 'Consolas'
    Font.Style = []
    ParentFont = False
    ReadOnly = True
    ScrollBars = ssVertical
    TabOrder = 5
    WordWrap = False
  end
  object lblStatus: TLabel
    Left = 16
    Top = 416
    Width = 40
    Height = 13
    Caption = '就绪'
  end
end
