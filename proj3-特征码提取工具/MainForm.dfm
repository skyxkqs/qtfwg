object Form1: TForm1
  Left = 0
  Top = 0
  Caption = '特征码提取工具-擎天反挂'
  ClientHeight = 560
  ClientWidth = 960
  Color = clBtnFace
  Font.Charset = DEFAULT_CHARSET
  Font.Color = clWindowText
  Font.Height = -11
  Font.Name = 'Tahoma'
  Font.Style = []
  OldCreateOrder = False
  OnCreate = FormCreate
  OnShow = FormShow
  PixelsPerInch = 96
  TextHeight = 13
  object pnlTop: TPanel
    Left = 0
    Top = 0
    Width = 960
    Height = 49
    Align = alTop
    BevelOuter = bvNone
    TabOrder = 0
    object btnAddFile: TButton
      Left = 8
      Top = 8
      Width = 88
      Height = 33
      Caption = '添加文件'
      TabOrder = 0
      OnClick = btnAddFileClick
    end
    object btnAddFolder: TButton
      Left = 104
      Top = 8
      Width = 88
      Height = 33
      Caption = '添加文件夹'
      TabOrder = 1
      OnClick = btnAddFolderClick
    end
    object btnDelete: TButton
      Left = 200
      Top = 8
      Width = 72
      Height = 33
      Caption = '删除选中'
      TabOrder = 2
      OnClick = btnDeleteClick
    end
    object btnClear: TButton
      Left = 280
      Top = 8
      Width = 72
      Height = 33
      Caption = '清空'
      TabOrder = 3
      OnClick = btnClearClick
    end
    object lblTypeInfo: TLabel
      Left = 376
      Top = 18
      Width = 580
      Height = 13
      Caption = '自动生成4种类型: processName(进程名) / fileMd5(MD5) / blacklist(黑名单) / controlTitle(窗口标题)'
      Font.Color = clBlue
    end
  end
  object lvFiles: TListView
    Left = 0
    Top = 49
    Width = 960
    Height = 455
    Align = alClient
    OnResize = ListViewResize
    Columns = <>
    FullDrag = True
    GridLines = True
    HideSelection = False
    MultiSelect = True
    ReadOnly = True
    RowSelect = True
    TabOrder = 1
    ViewStyle = vsReport
    OnDblClick = lvFilesDblClick
  end
  object pnlBottom: TPanel
    Left = 0
    Top = 504
    Width = 960
    Height = 56
    Align = alBottom
    BevelOuter = bvNone
    TabOrder = 2
    object btnExport: TButton
      Left = 8
      Top = 12
      Width = 120
      Height = 33
      Caption = '导出XML文件'
      TabOrder = 0
      OnClick = btnExportClick
    end
    object btnCopy: TButton
      Left = 136
      Top = 12
      Width = 140
      Height = 33
      Caption = '复制XML到剪贴板'
      TabOrder = 1
      OnClick = btnCopyClick
    end
  end
  object dlgOpen: TOpenDialog
    Left = 760
    Top = 16
  end
  object dlgSave: TSaveDialog
    Left = 808
    Top = 16
  end
end
