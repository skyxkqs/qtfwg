{ ==============================================================================
  uSdkShare.pas — 跨单元共享 GEE 引擎 SDK 原始 pTClientAPI 指针
  目的: 给 uMemScan 等单元读 TClientAPI.PointDropItemList / DropItemsMgr
        (这俩 2019-12-23 追加字段 不在ClientAPI.pas原有全局镜像里)
  用法:
    · ZhiYuanBot.dpr 的 CInit 里写: SdkShare.g_pClientApi := ClientAPI;
    · 其他单元: uses uSdkShare; 然后 g_pClientApi.PointDropItemList.X(...)
  ============================================================================== }
unit uSdkShare;

interface

uses
  ClientAPI;  { pTClientAPI / TPointDropItemListAPI / TDropItemsMgrAPI }

var
  g_pClientApi: pTClientAPI = nil;   { CInit时写入, 卸载时nil }

implementation

end.
