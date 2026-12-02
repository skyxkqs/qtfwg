unit uAntiCheatSpeed;

{-------------------------------------------------------------------------------}
{  Server-side Speed/Hack detection core unit.                                  }
{  - 7 engine Hooks for sampling (login/logout/move/msg/attack/magic attack)    }
{  - recursive_mean triple-stat judge (mean/median/trimmed + fast_ratio%)       }
{  - on violation POST /v1/m2/speed_detect to gateway (kick/ban/machine_ban)    }
{  - config I/O via qsqtfg.ini [AntiCheat] section, ACMC header + XOR cipher  }
{-------------------------------------------------------------------------------}
{  v1.4.4: 分技能窗口改为"判定环 + 学习环"双环结构, 修复恒定加速静默:            }
{  - 判定环(Judge*)收全部样本, 恒定加速的批次证据不再被学习守卫过滤掉          }
{  - 学习环(Magic*/Attack*)只收间隔>=锚点50%的干净样本, 基线不再被加速样本污染  }
{  - 锚点优先取 Magic.DB 每技能 dwMagicDelayTime(FindMagicByIndex),            }
{    否则退回引擎全局基准; 学习环饿死且判定环稳定(>=64样本)时采用实测中位数    }
{    作为合法快技能基线(半月/短CD技能不误判), 同时上报软嫌疑供网关聚类          }
{  v1.4.6: 修复"魔法链路永不触发"(普攻正常):                                   }
{  - DB延迟=权威锚点时批次满即判(旧门槛要求学习环>=10/判定环>=64, 加速施法      }
{    饿死学习环 -> 64次施法前完全不判定);                                      }
{  - DB锚点技能的实测中位数只允许上调基线(恒定2x加速间隔=锚点50%恰好通过学习环  }
{    50%守卫, 旧代码基线跟随加速节奏下移 -> 判定线失效);                        }
{  - 三链路一次性诊断日志([SpeedDiag]): 首采样/首判定/钩子连通性, 用于定位      }
{    移速、魔法不触发时的数据问题(日志文件: auth_debug.log)                     }
{  v1.4.7: 魔法CD锚点收紧 + 移动吞吐校验:                                       }
{  - DB锚点技能实测基线彻底停用(CD由引擎服务端强制, 实测值上调会让判定线越过    }
{    100%CD导致恢复节奏误判, 下调会被恒定加速拖入加速区);                       }
{  - DB锚点技能判定线从通用地板(40%)收紧到70%CD(宽容度映射50..80),             }
{    可稳定检出1.43倍以上施法加速(旧40%地板对2倍速免疫);                        }
{  - 移动吞吐软嫌疑(格/墙钟时间 vs 跑步2格/预期间隔, 25%余量): 补节奏判定的    }
{    步幅夸大与混流稀释两类盲区, 只报软嫌疑交网关聚类                          }
{  v1.4.9: 移动检测灵敏度修复("跑半天不触发"):                                   }
{  - 移动判定线从通用地板40%收紧到70%(宽容度映射50..70): 旧线168ms对恒定2x      }
{    加速(175ms)免疫, 新线245ms可稳定检出1.43x以上, 且低于实测合法跑速262ms;   }
{  - 吞吐检测分级: <0.675倍合法下限且间隔均匀(>=150ms, 冲刷守卫排除卡顿排队)   }
{    的30格窗口记strike, 5分钟内2个独立窗口 -> 直接走惩罚路径(温和恒定加速      }
{    1.2~1.5x节奏判定看不见, 位移吞吐是唯一可靠证据); 0.675..0.75仍为软嫌疑;    }
{  - 违规处置路径(日志/推送/动作/安全网)提取为 ExecuteSpeedPunishment 公共过程;  }
{  - A方案: 恒定加速快判通道(6间隔全过快即判, 不等攒满批次);                     }
{    B方案: 洪流型爆发路径降为1批即判(原需连续2批)                              }
{  v1.4.10: 施法污染修复 + 吞吐守卫修正:                                       }
{  - 施法期间引擎的自动走位walk消息以施法节奏混入移动环, "站着放技能"被误报      }
{    为移动加速(实测3倍速施法D=215,230,247ms全是施法间隔) —— 现施法后2秒内      }
{    屏蔽移动采样, 施法节奏归魔法窗口管;                                       }
{  - 吞吐冲刷守卫150ms->50ms: 原阈值把3倍速移动(间隔~117ms)整体误判为排队      }
{    冲刷, 吞吐窗口攒不起来, 高倍速移动跑很久不报(实测) —— 现只拦同tick洪流     }
{    (<50ms, 与回声清洗同口径), 均匀快节奏正常累计吞吐                          }
{  v1.4.11: 测试模式实时触发 + 日志BOM补写:                                    }
{  - 违规后报告冻结15s->1.5s, 同窗口风暴守卫5s->1.5s: 持续加速可实时重复触发    }
{    (1.5s仅防同一批引擎tick在KickPlayer生效前的重复判定);                     }
{  - auth_debug.log 旧文件无BOM时一次性补写(带BOM重建), GBK查看器不再乱码       }
{  v2.0: 移动/魔法检测重构(攻击链路自始稳定, 保持不变):                         }
{  - 移动: 消息层采样(ID_WALK/ID_RUN+位移过滤)整体退役, 改为HookPlayerRun     }
{    位置差分 —— 每引擎tick比对坐标, 坐标变化=真实一步。绕开消息语义的全部     }
{    病理(转身污染/洪流冲刷/加速消息被预同步后坐标差归零被拒收/施法走位混流);  }
{    站立零样本, 传送>4格跳变不采样;                                          }
{  - 魔法: 修复锚点错位 —— v1.4.7取min(DB,引擎)为锚点, 实测DB=60ms远低于真实  }
{    节奏~300ms, 判定线42ms对一切加速免疫。改为ExpUs=max(DB锚点,学习环实测     }
{    中位数): 学习环守卫自适应(基线50%), 基线建立后2x加速样本被拒于学习环外,  }
{    判定线=70%实测节奏, 2x/3x施法稳定检出, 正常施法(~300ms)不误判            }

interface

uses
  Windows, SysUtils, Classes, System.DateUtils, System.StrUtils,
  System.Net.HttpClient, System.JSON, System.Generics.Collections,
  PluginTypeDef, PluginInterface, PluginDelphiUtils,
  uUtils, uAuthCore;

// ====== Global config variables (read/written by the settings form) ======
var
  g_SpeedEnabled:           Boolean;  // master enable switch
  g_SpeedTolerance:         Integer;  // tolerance: 1..10, higher = more lenient (default 5)
  g_SpeedThreshold:         Integer;  // punish threshold: 5-min anomaly count (default 1)
  g_SpeedAction:            Integer;  // 0=warn 1=kick 2=ban 3=ban+machine 4=disabled
  g_SpeedNotifyMode:        Integer;  // 0=local log only  1=push to gateway
  g_SpeedBatchMove:         Integer;  // batch size for movement stats (default 6)
  g_SpeedBatchAttack:       Integer;  // batch size for attack stats (default 10)
  g_SpeedBatchSpell:        Integer;  // batch size for spell stats (default 8)
  g_SpeedReqFastRatioPct:   Integer;  // v1.4.1: batch内低于判定线的间隔占比达到此%%才判违规 (default 40)
  g_SpeedWgcKnife:          Boolean;  { 无限刀: 只检移速, 跳过攻速/施法检测 }
  g_SpeedWhitelist:         TDictionary<string, Boolean>;  // account whitelist
  { v2.0.9: client-release whitelist sync state (only push when the online char set changed) }
  g_WlSyncTick: Int64 = 0;   { last reconcile tick (throttle) }
  g_LastWlPush: string = '';  { fingerprint of last pushed online whitelisted char set }

  // ====== Engine speed config (read from !Setup.txt [Speed] section) ======
  g_EngineMoveMs:    Integer;  // 移动间隔 (ms), default 500
  g_EngineAttackMs:  Integer;  // 攻击间隔 (ms), default 800
  g_EngineSpellMs:   Integer;  // 魔法间隔 (ms), default 1200
  g_EngineMoveStep:  Integer;  // 移动速度加成 (ms/级), default 20
  g_EngineAttackStep: Integer; // 攻击速度加成 (ms/级), default 40
  g_EngineSpellStep: Integer;  // 魔法速度加成 (ms/级), default 50
  g_EngineSpeedLoaded: Boolean; // 引擎速度配置是否已加载
// ====== Public functions ======
// Load Speed* fields from the encrypted qsqtfg.ini [AntiCheat] section.
procedure LoadSpeedConfig;

// Merge Speed* fields (+ whitelist) back into encrypted qsqtfg.ini.
// Existing Gateway/Enabled/Token entries are preserved untouched.
procedure SaveSpeedConfig(const AEnabled: Boolean; ATolerance, AThreshold,
  AAction, ANotify: Integer; const AWhitelist: string);

// Gateway connectivity test: send a settings_test dummy packet to speed_detect.
// Uses a movement-window settings_test mock payload for end-to-end link testing.
// Returns True when the gateway responds ok=False otherwise. Error text fills ErrMsg.
function TestSpeedGatewayPost(out ErrMsg: string): Boolean;

// String helper: parse a comma-separated whitelist into g_SpeedWhitelist.
procedure ParseWhitelist(const List: string);
// Push the online whitelisted character set to the gateway EXE once (only when it changed).
procedure SyncClientWhitelistToGateway(const AForce: Boolean);

// Load speed config from engine's !Setup.txt [Speed] section.
// Falls back to hardcoded defaults if engine values not found.
procedure LoadEngineSpeedConfig;

// ====== M2 engine Hook exports (MUST be stdcall, sigs must match PluginInterface) ======
procedure HookEngineStartComplete(); stdcall;
procedure HookPlayerLogin4(PlayObject: _TPlayObject); stdcall;
procedure HookPlayerFree(PlayObject: _TPlayObject); stdcall;
procedure HookPlayerRun(PlayObject: _TPlayObject); stdcall;
procedure HookPlayerProcessMsgBegin(PlayObject: _TPlayObject;
    wIdent: Word; wParam: Integer; nParam1, nParam2, nParam3: NativeInt;
    MsgObject: _TObject; dwDeliveryTime: LongWord;
    pMsg: PAnsiChar; var boReturn: BOOL); stdcall;
procedure HookBaseObjectAttack(BaseObject: _TBaseObject;
    Target: _TBaseObject; MagicIdx: Integer; var nPower: Integer); stdcall;
procedure HookBaseObjectMagicAttack(BaseObject: _TBaseObject;
    Target: _TBaseObject; MagicIdx: Integer; var nPower: Integer); stdcall;

implementation

// ===========================================================================
// v2.0 违规上报异步队列: 引擎Hook线程只入队(微秒级), 后台线程出队发HTTP。
// 旧版在引擎tick线程里同步HTTP(超时5秒)+Sleep(300) —— 网关一次抖动=
// 全区所有玩家当tick冻结, 恶意伪造不可达响应即可放大成全区DoS。
// ===========================================================================
{ PostSpeedDetect 实现在下方, 此处前置声明供上报线程使用 }
procedure PostSpeedDetect(const Chr, WinStr, Detail: string; const Account,
  MachineCode, IP: string; const AEvent: string = 'speed_illegal_candidate'); forward;

type
  TSpeedReportItem = record
    Chr, WinStr, Detail, Account, MachineCode, IP, Event: string;
  end;

  TSpeedReportThread = class(TThread)
  protected
    procedure Execute; override;
  end;

var
  g_SpeedQueueLock: TRTLCriticalSection;
  g_SpeedQueue: TQueue<TSpeedReportItem>;
  g_SpeedReportThread: TThread = nil;
  g_SpeedReporterStopped: Boolean = False;

procedure QueueSpeedReport(const Chr, WinStr, Detail, Account,
  MachineCode, IP: string; const AEvent: string = 'speed_illegal_candidate');
var
  Item: TSpeedReportItem;
  NeedStart: Boolean;
begin
  if g_SpeedNotifyMode <> 1 then Exit;
  NeedStart := False;
  EnterCriticalSection(g_SpeedQueueLock);
  try
    if g_SpeedReporterStopped then Exit;   { 卸载中: 不再入队 }
    { 队列上限: 防网关长时间不可达时无界增长(每项<1KB, 2000项约2MB) }
    if g_SpeedQueue.Count >= 2000 then Exit;
    Item.Chr := Chr; Item.WinStr := WinStr; Item.Detail := Detail;
    Item.Account := Account; Item.MachineCode := MachineCode;
    Item.IP := IP; Item.Event := AEvent;
    g_SpeedQueue.Enqueue(Item);
    NeedStart := (g_SpeedReportThread = nil);
  finally
    LeaveCriticalSection(g_SpeedQueueLock);
  end;
  if NeedStart then
  begin
    g_SpeedReportThread := TSpeedReportThread.Create(False);
    g_SpeedReportThread.FreeOnTerminate := False;
  end;
end;

procedure TSpeedReportThread.Execute;
var
  Item: TSpeedReportItem;
  HasItem: Boolean;
begin
  while not Terminated do
  begin
    HasItem := False;
    EnterCriticalSection(g_SpeedQueueLock);
    try
      if g_SpeedQueue.Count > 0 then
      begin
        Item := g_SpeedQueue.Dequeue;
        HasItem := True;
      end;
    finally
      LeaveCriticalSection(g_SpeedQueueLock);
    end;
    if HasItem then
    begin
      try
        PostSpeedDetect(Item.Chr, Item.WinStr, Item.Detail,
          Item.Account, Item.MachineCode, Item.IP, Item.Event);
      except
      end;
    end
    else
      Sleep(1000);   { 队列空: 后台轮询, 不占CPU }
  end;
end;

// ===========================================================================
//                               Constants & types
// ===========================================================================

const
  // Ring buffer maximum capacity
  RING_MAX  = 256;
  // 5-minute anomaly sliding window (milliseconds)
  ANOMALY_WINDOW_MS = 5 * 60 * 1000;
  // Warm-up samples: the first N samples are never judged
  WARMUP_COUNT = 3;
  // 分技能施法延迟: 每个技能至少N个样本后才启用实测中位数基准 (CQQQ magic_delay_cache 思路)
  SKILL_LEARN_MIN = 6;  // v2.0.5d: 10->6, 8间隔批次判定前就能启25分位基线(防等风来技能37冷启动误报)
  // 学习环饿死(技能合法节奏<锚点50%)时, 判定环积累到N个样本且节奏稳定,
  // 才把实测中位数当作该技能的合法基线(区分"合法快技能"与"加速", 二者在
  // 节奏上不可分, 只能靠"锚点+DB延迟"或"长时间稳定"两种证据之一裁决)
  SKILL_FALLBACK_EVIDENCE = 64;
  // HTTP timeout in milliseconds (matches reverse-check)
  HTTP_TIMEOUT_MS = 5000;
  MAGIC_DEDUP_US = 100000;  // 100ms: AoE per-target hits are 5-15ms apart
  // v1.4.8 A方案: 恒定加速快判通道最小间隔数(全过快即提前判, 不等攒满批次)
  FASTJUDGE_MIN = 6;

  // 一次性诊断日志位(TPlayerTracker.DiagFlags): 每会话每链路仅输出首条,
  // 用于定位"链路是否活着/锚点数值是否合理/判定为何不成立"
  DIAG_FIRST_MOVE  = $01;  // 移动链路首个有效采样
  DIAG_FIRST_ATK   = $02;  // 攻击链路首个有效采样(普攻/技能攻击)
  DIAG_FIRST_MAGIC = $04;  // 魔法链路首个有效采样(含锚点来源)
  DIAG_JUDGE_MOVE  = $10;  // 移动链路首次批次判定
  DIAG_JUDGE_ATK   = $20;  // 攻击链路首次批次判定
  DIAG_JUDGE_MAGIC = $40;  // 魔法链路首次批次判定
  DIAG_ATK_SPLASH  = $80;  // AOE溅射子打击首次抑制(挥砍级去重生效确认)
  DIAG_ATK_LEARN   = $100; // 普攻学习基线首次启用(判定线自适应确认)

  // Default parameters (correspond to the "Balanced" preset in the settings UI)
  DEF_TOLERANCE  = 5;
  DEF_THRESHOLD  = 1;
  DEF_ACTION     = 0;   // warn / notify (推送通知, 不本地封禁)
  DEF_NOTIFY     = 1;   // push to gateway

  // Default intervals (ms) -- compatible with most 1.76 ~ 1.85 server versions
  // 直接使用引擎配置值, 不考虑等级加成(游戏内等级加速, 检测时忽略)
  DEF_MOVE_MS    = 500;   DEF_MOVE_STEP    = 0;
  DEF_ATTACK_MS  = 800;   DEF_ATTACK_STEP  = 0;
  DEF_SPELL_MS   = 1200;  DEF_SPELL_STEP   = 0;

  // v2.4.1: 吞吐窗口诊断日志开关。
  //   生产环境务必保持 False —— 否则每个 30 格移动窗口都写一行,
  //   auth_debug.log 会被 [SpeedDiag][吞吐窗口] 刷屏(实测占整个日志约 87%)。
  //   需要排查"移动加速误判/漏判"时改 True 重编即可。
  SPEED_DIAG_THROUGHPUT = False;

  // wIdent constants - Legend message ids per TDefaultMessage convention
  ID_WALK        = 20002;  // GEE 引擎走路消息 (实测: 每步1格, wp为步数计数)
  ID_RUN         = 20004;  // GEE 引擎跑步消息 (实测: 每步2格)
  ID_HIT         = 24;   // physical attack request
  ID_SPELL_START = 97;   // spell cast start request
  ID_SPELL_END   = 98;   // spell cast end
  ID_SPELL_AREA  = 99;   // area-of-effect spell request

type
  { swSpell/swWalk/swRun 保留兼容: 当前无独立采样路径(施法走START/END软检测,
    走/跑并入swMovement), 仅在集合判断中引用 }
  TSpeedWindow = (swMovement, swAttack, swSpell, swMagicAttack, swWalk, swRun);

  TRingBuf = record
    Items: array[0..RING_MAX - 1] of Int64;   // QPC microsecond timestamps
    Head:  Integer;   // next write position
    Count: Integer;   // current valid entry count
  end;

  TAnomalyStamp = record
    TickMs: Int64;          // GetTickCount64 at anomaly time
    Window: TSpeedWindow;   // window in which the anomaly was detected
  end;

  TPlayerTracker = record
    ChrName:     string;
    Account:     string;
    MachineCode: string;
    IP:          string;
    LogonMs:     Int64;     // login tick (GetTickCount64) for 30s grace period
    SessionID:   Integer;   // current login session id (GetTickCount64 mod MAXINT)
    Rings:       array[TSpeedWindow] of TRingBuf;
    Anomalies:   array of TAnomalyStamp;  // 5-min sliding window
    // Storm cooling after last report: same window within 5s is not reported twice
    LastReportTick: Int64;
    LastReportWin:  TSpeedWindow;
    // 速度属性追踪: 属性一变(升级/换装/吃药)清空窗口重新采样, 防止旧基准误判
    LastSpeedPoint: Integer;  // 上次采样的敏捷值 (-1=未读取)
    LastHitSpeed:   Integer;  // 上次采样的攻速值 (-999=未读取)
    LastSpellSpeed: Integer;    // last sampled spell-speed attribute (-999 = not read)
    // --- extension: message delivery compression detector (P1-3) ---
    LastSpellResetTick: Int64;  // v2.0.5f: 上次施法学习环重置时间(GetTickCount64, 0=从未)
    LastDelivery: LongWord;      // dwDeliveryTime of the previous movement message
    DeliveryStreak: Integer;     // consecutive movement msgs with a compressed delivery gap
    // --- extension: soft-suspect aggregation (P1 extensions) ---
    LastSoftReportTick: Int64;   // last soft-suspect gateway report tick
    SoftSuspectCount: Integer;   // soft suspects accumulated in the current window
    SoftWindowTick: Int64;       // start tick of the current soft-suspect window
    // --- extension: attack spatial-consistency detector (P1-1) ---
    AtkDistViol: Integer;        // consecutive out-of-range attacks
    // --- extension: spell start/end pairing (P1-2) ---
    SpellStartUs: Int64;          // QPC us of the pending SPELL_START (0 = none)
    SpellStartIdx: Integer;       // MagicIdx of the pending SPELL_START (-1 = none)
    CastGapRings: TDictionary<Integer, TRingBuf>;  // per-skill historical cast gaps (raw us values)
    MagicRings: TDictionary<Integer, TRingBuf>;  // 分技能施法学习环 (MagicIdx -> 干净施法时间戳)
    LastMagicSampleUs: Int64;   // dedup: last magic sample timestamp (0=none)
    BurstStreak: Integer;      // consecutive fully-dense movement batches (echo/hack)
    AttackRings: TDictionary<Integer, TRingBuf>;  // 分技能物理攻击学习环 (MagicIdx -> 挥砍时间戳, 0=普攻)
    JudgeMagicRings: TDictionary<Integer, TRingBuf>;  // 分技能施法判定环 (收全部样本, 判定批次来源)
    JudgeAttackRings: TDictionary<Integer, TRingBuf>;  // 分技能物理攻击判定环 (收全部样本)
    FastSkillFlagged: Boolean;  // 本会话已对"节奏低于锚点"的技能上报过软嫌疑 (去重用)
    DiagFlags: Integer;         // 一次性诊断日志位(DIAG_XXX), 每会话每链路仅首条输出
    // --- extension: movement throughput detector (v1.4.7) ---
    LastMsgX: Integer;          // 上条移动消息的目标坐标 X (-1=无)
    LastMsgY: Integer;          // 上条移动消息的目标坐标 Y
    HaveLastMsg: Boolean;       // 是否已有上条移动消息
    MoveCellsAccum: Integer;    // 当前吞吐窗口累计位移格数
    MoveCellsStartUs: Int64;    // 当前吞吐窗口起始时间戳(QPC us)
    // --- extension: throughput hard escalation (v1.4.9) ---
    LastMoveMsgUs: Int64;        // 上条有效移动消息时间戳(冲刷守卫: <150ms=排队冲刷,窗口作废)
    ThroughputStrikes: Integer;  // 吞吐硬违规strike计数(5分钟窗口)
    LastThroughputTick: Int64;    // 上次吞吐strike时间(5分钟窗口重置用)
    // --- extension: cast-state movement suppression (v1.4.10) ---
    LastCastTick: Int64;          // 最近一次施法(SPELL消息/魔法攻击采样)的GetTickCount64
    // --- extension: position-delta movement sampling (v2.0) ---
    LastPosX: Integer;            // 上引擎tick的玩家坐标 X (位置差分采样)
    LastPosY: Integer;            // 上引擎tick的玩家坐标 Y
    HaveLastPos: Boolean;         // 是否已有上tick坐标
    // --- extension: swing-level AOE attack dedupe (v2.0.5) ---
    AtkTgts: array[0..15] of NativeUInt;  // 当前挥砍窗口内已见目标(溅射子打击识别)
    AtkTgtCnt: Integer;                    // 窗口内目标数
    AtkWinStartUs: Int64;                  // 当前挥砍窗口起始时间戳(QPC us)
    AtkSplashSuppressed: Integer;          // 本会话累计抑制的溅射子打击数(诊断用)
  end;
  PPlayerTracker = ^TPlayerTracker;

var
  g_Trackers:   TObjectDictionary<string, PPlayerTracker>;
  g_TrackerLock: TRTLCriticalSection;
  g_QpcFreq:    Int64;
  // Magic.DB 每技能施法延迟缓存 (MagicIdx -> dwMagicDelayTime ms, 0=无延迟/查询失败).
  // 技能列表在引擎启动后不变, 惰性填充一次即可; 仅引擎钩子线程访问.
  g_MagicDelayMs: TDictionary<Integer, Integer>;
  // 一次性链路诊断开关(进程级, 每个只输出首条; 区分"钩子没触发/过滤拒收/采样进来了")
  g_SpeedDiagAnyMsg:   Boolean;  // 消息钩子收到首条任意消息
  g_SpeedDiagWalkMsg:  Boolean;  // 消息钩子收到首条走/跑消息(20002/20004)
  g_SpeedDiagMagicHook: Boolean; // 魔法攻击钩子首次触发

// ===========================================================================
//                        QPC high-precision timestamp helper
// ===========================================================================

function QpcNowUs: Int64;
var
  Counter: Int64;
begin
  QueryPerformanceCounter(Counter);
  Result := Round((Counter / g_QpcFreq) * 1000000);
end;

procedure RingAppend(var R: TRingBuf; const V: Int64);
begin
  R.Items[R.Head] := V;
  R.Head := (R.Head + 1) mod RING_MAX;
  if R.Count < RING_MAX then Inc(R.Count);
end;

function RingCount(const R: TRingBuf): Integer;
begin
  Result := R.Count;
end;

// Returns the latest N entries from the ring buffer, chronological (old -> new).
function RingRecent(const R: TRingBuf; N: Integer): TArray<Int64>;
var
  Idx, I: Integer;
begin
  if N <= 0 then Exit(nil);
  if N > R.Count then N := R.Count;
  SetLength(Result, N);
  // Most recent entry is at Head - 1; walk backwards N entries
  for I := 0 to N - 1 do
  begin
    Idx := (R.Head - 1 - I + RING_MAX) mod RING_MAX;
    Result[N - 1 - I] := R.Items[Idx];
  end;
end;

{ =========================================================================== }
{                        获取CDK配置, 全部 try/except 保护             }
{ =========================================================================== }

function SafeGetName(Obj: _TBaseObject): string;
var
  Buf: array[0..255] of AnsiChar;
  Len: DWORD;
begin
  Result := '';
  if (Obj = nil) or (not Assigned(g_AppFunc.BaseObject.GetChrName)) then Exit;
  FillChar(Buf, SizeOf(Buf), 0);
  Len := SizeOf(Buf) - 1;
  try
    if g_AppFunc.BaseObject.GetChrName(Obj, Buf, Len) then
      Result := Trim(GbkDecodeStr(AnsiString(Buf)));
  except
  end;
end;

function SafeGetAccount(PlayObj: _TPlayObject): string;
var
  Buf: array[0..255] of AnsiChar;
  Len: DWORD;
begin
  Result := '';
  if (PlayObj = nil) or (not Assigned(g_AppFunc.Player.GetUserID)) then Exit;
  FillChar(Buf, SizeOf(Buf), 0);
  Len := SizeOf(Buf) - 1;
  try
    if g_AppFunc.Player.GetUserID(PlayObj, Buf, Len) then
      Result := Trim(string(AnsiString(Buf)));
  except
  end;
end;

function SafeGetIP(PlayObj: _TPlayObject): string;
var
  Buf: array[0..63] of AnsiChar;
  Len: DWORD;
begin
  Result := '';
  if (PlayObj = nil) or (not Assigned(g_AppFunc.Player.GetIPAddr)) then Exit;
  FillChar(Buf, SizeOf(Buf), 0);
  Len := SizeOf(Buf) - 1;
  try
    if g_AppFunc.Player.GetIPAddr(PlayObj, Buf, Len) then
      Result := Trim(string(AnsiString(Buf)));
  except
  end;
end;

function SafeGetMachineID(PlayObj: _TPlayObject): string;
var
  Buf: array[0..63] of AnsiChar;
  Len: DWORD;
begin
  Result := '';
  if (PlayObj = nil) or (not Assigned(g_AppFunc.Player.GetMachineID)) then Exit;
  FillChar(Buf, SizeOf(Buf), 0);
  Len := SizeOf(Buf) - 1;
  try
    if g_AppFunc.Player.GetMachineID(PlayObj, Buf, Len) then
      Result := Trim(string(AnsiString(Buf)));
  except
  end;
end;

function SafeGetPermission(Obj: _TBaseObject): Integer;
begin
  Result := 0;
  if (Obj = nil) or (not Assigned(g_AppFunc.BaseObject.GetPermission)) then Exit;
  try
    Result := g_AppFunc.BaseObject.GetPermission(Obj);
  except
    Result := 0;
  end;
end;

function SafeIsDummy(Obj: _TBaseObject): Boolean;
begin
  Result := False;
  if (Obj = nil) or (not Assigned(g_AppFunc.BaseObject.IsDummyObject)) then Exit;
  try
    Result := g_AppFunc.BaseObject.IsDummyObject(Obj);
  except
  end;
end;

function SafeGetRace(Obj: _TBaseObject): Byte;
begin
  Result := 255;  // 默认非玩家
  if (Obj = nil) or (not Assigned(g_AppFunc.BaseObject.GetRaceServer)) then Exit;
  try
    Result := g_AppFunc.BaseObject.GetRaceServer(Obj);
  except
    Result := 255;
  end;
end;

function SafeGetSpeedPoint(Obj: _TBaseObject): Integer;
begin
  Result := -1;  // -1 = 读取失败
  if (Obj = nil) or (not Assigned(g_AppFunc.BaseObject.GetSpeedPoint)) then Exit;
  try
    Result := Integer(g_AppFunc.BaseObject.GetSpeedPoint(Obj));
  except
    Result := -1;
  end;
end;

function SafeGetCurrX(Obj: _TBaseObject): Integer;
begin
  Result := -1;
  if (Obj = nil) or (not Assigned(g_AppFunc.BaseObject.GetCurrX)) then Exit;
  try
    Result := g_AppFunc.BaseObject.GetCurrX(Obj);
  except
    Result := -1;
  end;
end;

function SafeGetCurrY(Obj: _TBaseObject): Integer;
begin
  Result := -1;
  if (Obj = nil) or (not Assigned(g_AppFunc.BaseObject.GetCurrY)) then Exit;
  try
    Result := g_AppFunc.BaseObject.GetCurrY(Obj);
  except
    Result := -1;
  end;
end;

function SafeGetSpellSpeed(Obj: _TBaseObject): Integer;
begin
  Result := -999;  // -999 = read failed (spell-speed attr not exposed by this engine)
  if (Obj = nil) or (not Assigned(g_AppFunc.Smarter.GetSpellSpeed)) then Exit;
  try
    Result := Integer(g_AppFunc.Smarter.GetSpellSpeed(_TSmartObject(Obj)));
  except
    Result := -999;
  end;
end;
function SafeGetHitSpeed(Obj: _TBaseObject): Integer;
begin
  Result := -999;  // -999 = 读取失败 (HitSpeed 本身可正可负)
  if (Obj = nil) or (not Assigned(g_AppFunc.BaseObject.GetHitSpeed)) then Exit;
  try
    Result := Integer(g_AppFunc.BaseObject.GetHitSpeed(Obj));
  except
    Result := -999;
  end;
end;

// 按玩家当前速度属性计算预期间隔(参考 CQQQ 反作弊 normalized_interval 设计):
//   移动 = 引擎移动基准 - 敏捷 * 引擎移动步进
//   攻击 = 引擎攻击基准 - 攻速 * 引擎攻击步进 (攻速可负=变慢)
//   施法 = 引擎施法基准 - 施法速度属性 * 引擎施法步进 (施法速度>0才有减成)
// 属性读取失败或步进=0 时退回引擎基准; 下限为基准的 40%。
function PlayerExpectedUs(const Window: TSpeedWindow;
  const Obj: _TBaseObject): Int64;
var
  Base, OrigBase, Step, Attr: Integer;
begin
  Base := 0; Step := 0; Attr := 0;
  case Window of
    swMovement, swWalk, swRun:
      begin
        Base := g_EngineMoveMs;   Step := g_EngineMoveStep;
        Attr := SafeGetSpeedPoint(Obj);
      end;
    swAttack:
      begin
        Base := g_EngineAttackMs; Step := g_EngineAttackStep;
        Attr := SafeGetHitSpeed(Obj);
      end;
    swSpell, swMagicAttack:
      begin
        Base := g_EngineSpellMs;  Step := g_EngineSpellStep;
        Attr := SafeGetSpellSpeed(Obj);  // spell-speed attribute (engine SmartObject group)
      end;
  else
    Base := DEF_MOVE_MS;
  end;
  if Base <= 0 then Base := DEF_MOVE_MS;
  OrigBase := Base;
  // 攻击: HitSpeed 合法范围 -128..127; 移动: 敏捷 > 0 才有加成
  if (Step > 0) and (Window = swAttack) and (Attr >= -128) and (Attr <= 127) then
    Base := Base - Attr * Step
  else if (Step > 0) and (Window = swMovement) and (Attr > 0) then
    Base := Base - Attr * Step
  // spell-speed gear: positive spell speed shortens the cast interval
  // (IncSpellSpeedDecInterval per +1); floor protection below still applies
  else if (Step > 0) and (Window in [swSpell, swMagicAttack]) and (Attr > 0) then
    Base := Base - Attr * Step;
  // 下限保护: 属性堆得再高也不允许低于引擎基准的 40%
  if Base < (OrigBase * 2) div 5 then Base := (OrigBase * 2) div 5;
  if Base < 50 then Base := 50;
  Result := Int64(Base) * 1000;
end;

// ===========================================================================
//                      Stage3: recursive_mean judging engine
// ===========================================================================

// Sort TArray<Int64> in ascending order (simple insertion sort, N is small)
procedure SortIA(var A: TArray<Int64>);
var
  I, J: Integer; Tmp: Int64;
begin
  for I := 1 to High(A) do
  begin
    Tmp := A[I];
    J := I - 1;
    while (J >= 0) and (A[J] > Tmp) do
    begin
      A[J + 1] := A[J];
      Dec(J);
    end;

    A[J + 1] := Tmp;
  end;
end;

// 分技能延迟: 取采样环全部时间戳差值的中位数(ms), 作为该技能的实测基准
// 中位数天然抗离群值: 网络卡顿产生的一次巨大间隔不会污染基准
function RingMedianMs(const R: TRingBuf): Integer;
var
  Ts: TArray<Int64>;
  Deltas: TArray<Int64>;
  I, M: Integer;
begin
  Result := 0;
  if R.Count < 2 then Exit;
  Ts := RingRecent(R, R.Count);
  M := Length(Ts);
  if M < 2 then Exit;
  SetLength(Deltas, M - 1);
  for I := 1 to M - 1 do Deltas[I - 1] := Ts[I] - Ts[I - 1];
  SortIA(Deltas);
  M := Length(Deltas);
  if M = 0 then Exit;
  if Odd(M) then
    Result := Integer(Deltas[M div 2] div 1000)
  else
    Result := Integer(((Deltas[M div 2 - 1] + Deltas[M div 2]) div 2) div 1000);
end;

{ v2.0.5c: 25分位节奏 —— 学习基线用"典型快值"而非中位数。
  实测法神案例: 中位数被施法间隙/换装慢样本拉到1581ms, 而真实施法节奏780ms,
  判定线随之虚高误报正常玩家; 25分位锚定快节奏簇, 慢样本不再污染基线。 }
function RingP25Ms(const R: TRingBuf): Integer;
var
  Ts: TArray<Int64>;
  Deltas: TArray<Int64>;
  I, M: Integer;
begin
  Result := 0;
  if R.Count < 4 then Exit;
  Ts := RingRecent(R, R.Count);
  M := Length(Ts);
  if M < 4 then Exit;
  SetLength(Deltas, M - 1);
  for I := 1 to M - 1 do Deltas[I - 1] := Ts[I] - Ts[I - 1];
  SortIA(Deltas);
  M := Length(Deltas);
  if M = 0 then Exit;
  Result := Integer(Deltas[(M - 1) div 4] div 1000);
end;

// 查询 Magic.DB 中该技能自身的施法延迟(dwMagicDelayTime, ms).
// 引擎技能列表启动后不变, 查询结果(含"无延迟")全局缓存; 查询失败返回0.
// 全部 try/except 保护: 引擎版本不实现该接口时静默退回全局基准.
function MagicDelayMsLookup(const MagicIdx: Integer): Integer;
var
  Magic: TMagic;
  Delay: Integer;
begin
  Result := 0;
  if MagicIdx <= 0 then Exit;
  if g_MagicDelayMs.TryGetValue(MagicIdx, Delay) then
    Exit(Delay);
  Delay := 0;
  if Assigned(g_AppFunc.UserEngine.FindMagicByIndex) then
  begin
    try
      FillChar(Magic, SizeOf(Magic), 0);
      if g_AppFunc.UserEngine.FindMagicByIndex(MagicIdx, @Magic) then
        Delay := Integer(Magic.dwMagicDelayTime);
    except
      Delay := 0;
    end;
  end;
  if Delay < 0 then Delay := 0;
  g_MagicDelayMs.AddOrSetValue(MagicIdx, Delay);
  Result := Delay;
end;

// ===========================================================================
//                      Anomaly sliding window + gateway reporter
// ===========================================================================

function ActionToStr: string;
begin
  case g_SpeedAction of
    0: Result := 'warn';
    1: Result := 'kick';
    2: Result := 'ban';
    3: Result := 'ban_machine';
  else Result := 'none';
  end;
end;

function WindowToStr(const W: TSpeedWindow): string;
begin
  case W of
    swMovement:    Result := 'movement';
    swWalk: Result := 'walk';
    swRun:  Result := 'run';
    swAttack:      Result := 'attack';
    swSpell:       Result := 'spell';
    swMagicAttack: Result := 'spell';
  else             Result := 'unknown';
  end;
end;

{ 窗口中文名(日志显示用): 推送网关走英文 WindowToStr/ActionToStr }
function WindowToChinese(const W: TSpeedWindow): string;
begin
  case W of
    swMovement:    Result := '移动';
    swWalk: Result := '走';
    swRun:  Result := '跑';
    swAttack:      Result := '攻击';
    swSpell:       Result := '施法';
    swMagicAttack: Result := '魔法攻击';
  else             Result := '未知';
  end;
end;

function ActionToChinese: string;
begin
  case g_SpeedAction of
    0: Result := '警告';
    1: Result := '踢下线';
    2: Result := '封号';
    3: Result := '封号+机器码';
  else Result := '无';
  end;
end;

{ v1.0.9 面向玩家的友好文案: 按窗口类型翻译成人话, 用户能看懂触发了什么 }
function FriendlyReason(const W: TSpeedWindow): string;
begin
  case W of
    swMovement, swWalk, swRun:
      Result := '移动速度异常(跑图速度超过物理上限)';
    swAttack:
      Result := '攻击速度异常(出刀频率超过正常范围)';
    swSpell, swMagicAttack:
      Result := '施法速度异常(技能释放频率超过正常范围)';
  else
    Result := '操作速度异常';
  end;
end;

// Read full decrypted INI text from qsqtfg.ini [AntiCheat]. False on read error.
function ReadIniText(out Lines: TStringList): Boolean;
var
  Path: string;
  fs: TFileStream;
  data, body: TBytes;
  IsEnc: Boolean;
  text: string;
begin
  Result := False;
  Lines := TStringList.Create;
  Path := ExtractFilePath(GetModuleName(HInstance)) + 'qsqtfg.ini';
  if not FileExists(Path) then Exit(True);  { 文件不存在 = 通过 }
  try
    fs := TFileStream.Create(Path, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(data, fs.Size);
      if fs.Size > 0 then fs.ReadBuffer(data[0], fs.Size);
    finally
      fs.Free;
    end;
    IsEnc := (Length(data) >= 4) and (data[0] = $41) and (data[1] = $43)
      and (data[2] = $4D) and (data[3] = $43);
    if IsEnc then
    begin
      SetLength(body, Length(data) - 4);
      if Length(body) > 0 then Move(data[4], body[0], Length(body));
      text := DecryptBufToStr(body);
    end
    else
      text := TEncoding.UTF8.GetString(data);
    Lines.Text := text;
    Result := True;
  except
  end;
end;

// Write INI text -> ACMC encrypted format (ACMC header + XOR cipher)
procedure WriteIniText(const Lines: TStringList);
var
  Path: string;
  fs: TFileStream;
  enc: TBytes;
  magic: array[0..3] of Byte;
begin
  Path := ExtractFilePath(GetModuleName(HInstance)) + 'qsqtfg.ini';
  enc := StrToEncryptBuf(Lines.Text);
  magic[0] := $41; magic[1] := $43; magic[2] := $4D; magic[3] := $43;
  fs := TFileStream.Create(Path, fmCreate);
  try
    fs.WriteBuffer(magic, 4);
    if Length(enc) > 0 then fs.WriteBuffer(enc[0], Length(enc));
  finally
    fs.Free;
  end;
end;

procedure ParseWhitelist(const List: string);
var
  sl: TStringList; I: Integer; Nm: string;
begin
  if g_SpeedWhitelist = nil then
    g_SpeedWhitelist := TDictionary<string, Boolean>.Create;
  g_SpeedWhitelist.Clear;
  sl := TStringList.Create;
  try
    sl.CommaText := List;
    for I := 0 to sl.Count - 1 do
    begin
      Nm := Trim(sl[I]);
      if Nm <> '' then
        g_SpeedWhitelist.AddOrSetValue(LowerCase(Nm), True);
    end;
  finally
    sl.Free;
  end;
  SyncClientWhitelistToGateway(True);
end;

function CollectOnlineWhitelistedChars: string;
var
  List: _TStringList; I, N: Integer;
  Chr, Acc: string; Obj: _TPlayObject;
  Buf: array[0..255] of AnsiChar; BufLen: DWORD;
begin
  Result := '';
  if (g_SpeedWhitelist = nil) or (g_SpeedWhitelist.Count = 0) then Exit;
  if not Assigned(g_AppFunc.UserEngine.GetPlayerList) then Exit;
  if not Assigned(g_AppFunc.UserEngine.GetPlayerByName) then Exit;
  if not Assigned(g_AppFunc.StringList.Count) then Exit;
  try
    List := g_AppFunc.UserEngine.GetPlayerList();
    if List = nil then Exit;
    N := g_AppFunc.StringList.Count(List);
    for I := 0 to N - 1 do
    begin
      FillChar(Buf, SizeOf(Buf), 0); BufLen := SizeOf(Buf) - 1;
      if (Assigned(g_AppFunc.StringList.GetItem)) and
         g_AppFunc.StringList.GetItem(List, I, Buf, BufLen) and (BufLen > 0) then
        Chr := Trim(GbkDecodeStr(AnsiString(Buf)))
      else
        Continue;
      if Chr = '' then Continue;
      Obj := nil;
      try
        Obj := g_AppFunc.UserEngine.GetPlayerByName(PAnsiChar(AnsiString(Chr)));
      except
        Obj := nil;
      end;
      Acc := SafeGetAccount(Obj);
      if (Acc <> '') and g_SpeedWhitelist.ContainsKey(LowerCase(Acc)) then
      begin
        if Result <> '' then Result := Result + '|';
        Result := Result + Chr;
      end;
    end;
  except
  end;
end;

procedure SyncClientWhitelistToGateway(const AForce: Boolean);
const
  WL_SYNC_INTERVAL_MS = 30000;
var
  Names, URL, Body, Resp, Token, Svr, Nm, CharsJson: string;
  HTTP: THTTPClient; RResp: IHTTPResponse; SS: TStringStream;
  JO: TJSONObject; L: TStringList; FCnt: Integer;
begin
  if not AForce then
  begin
    if (GetTickCount64 - g_WlSyncTick) < WL_SYNC_INTERVAL_MS then Exit;
    g_WlSyncTick := GetTickCount64;
  end;
  if Trim(g_AcGateway) = '' then Exit;
  if Trim(g_AcToken) = '' then Exit;
  Token := Trim(g_AcToken);
  Names := CollectOnlineWhitelistedChars;
  if Names = g_LastWlPush then Exit;   { only push when the online char set changed }
  g_LastWlPush := Names;
  FCnt := 0;
  L := TStringList.Create;
  CharsJson := '[]';
  try
    L.Delimiter := '|'; L.StrictDelimiter := True; L.DelimitedText := Names;
    FCnt := L.Count;
    if FCnt > 0 then
    begin
      CharsJson := '';
      for Nm in L do CharsJson := CharsJson + ',"' + Nm + '"';
      CharsJson := '[' + Copy(CharsJson, 2, MaxInt) + ']';
    end;
  finally
    L.Free;
  end;
  JO := TJSONObject.Create;
  try
    JO.AddPair('token', Token);
    Svr := Trim(g_ServerName); if Svr = '' then Svr := '<unavailable>';
    JO.AddPair('server', Svr);
    Body := JO.ToJSON;
    Delete(Body, Length(Body), 1);
    Body := Body + ',"chars":' + CharsJson + '}';
  finally
    JO.Free;
  end;
  HTTP := THTTPClient.Create;
  SS := TStringStream.Create(Body, TEncoding.UTF8);
  try
    HTTP.ConnectionTimeout := HTTP_TIMEOUT_MS;
    HTTP.ResponseTimeout   := HTTP_TIMEOUT_MS;
    HTTP.ContentType       := 'application/json';
    URL := 'http://' + Trim(g_AcGateway) + '/v1/m2/client_whitelist';
    try
      RResp := HTTP.Post(URL, SS);
      if RResp <> nil then Resp := Trim(RResp.ContentAsString(TEncoding.UTF8));
    except
      on E: Exception do WriteDebugLog('[WL] client_whitelist push exception: ' + E.Message);
    end;
  finally
    SS.Free;
    HTTP.Free;
  end;
  WriteDebugLog('[WL] client-whitelist push: server=' + Svr + ' chars=' + IntToStr(FCnt) + ' resp=' + Resp);
end;

procedure LoadSpeedConfig;
var
  sl: TStringList; I: Integer; line, key, value, Sec: string; eq: Integer;
  WhitelistStr: string;
begin
  // Defaults (fallback when INI missing or keys absent)
  g_SpeedEnabled         := False;  { v2.5: 默认关闭, 由界面"启用封速"勾选框开启 }
  g_SpeedTolerance       := DEF_TOLERANCE;
  g_SpeedThreshold       := DEF_THRESHOLD;
  g_SpeedAction          := DEF_ACTION;
  g_SpeedNotifyMode      := DEF_NOTIFY;
  g_SpeedBatchMove       := 6;
  g_SpeedBatchAttack     := 10;
  g_SpeedBatchSpell      := 8;
  g_SpeedReqFastRatioPct := 40;
  g_SpeedWgcKnife          := False;
  WhitelistStr           := '';

  sl := nil;
  if not ReadIniText(sl) then
  begin
    sl.Free;
    if g_SpeedWhitelist = nil then g_SpeedWhitelist := TDictionary<string, Boolean>.Create;
    Exit;
  end;
  try
    Sec := '';
    for I := 0 to sl.Count - 1 do
    begin
      line := Trim(sl[I]);
      if line = '' then Continue;
      if (line[1] = '[') and (line[Length(line)] = ']') then
      begin Sec := Copy(line, 2, Length(line) - 2); Continue; end;
      if (line[1] = ';') or (line[1] = '#') then Continue;
      eq := Pos('=', line);
      if (eq > 0) and (SameText(Sec, 'AntiCheat') or SameText(Sec, 'Speed')) then  { v2.0.38: 兼容独立[Speed]节 }
      begin
        key   := Trim(Copy(line, 1, eq - 1));
        value := Copy(line, eq + 1, MaxInt);
        if SameText(key, 'SpeedEnabled') then
          g_SpeedEnabled := SameText(Trim(value), '1') or SameText(Trim(value), 'True')
        else if SameText(key, 'SpeedTolerance') then
          g_SpeedTolerance := StrToIntDef(Trim(value), DEF_TOLERANCE)
        else if SameText(key, 'SpeedThreshold') then
          g_SpeedThreshold := StrToIntDef(Trim(value), DEF_THRESHOLD)
        else if SameText(key, 'SpeedAction') then
          g_SpeedAction := StrToIntDef(Trim(value), DEF_ACTION)
        else if SameText(key, 'SpeedWgcKnife') then
          g_SpeedWgcKnife := SameText(Trim(value), '1') or SameText(Trim(value), 'True')
        else if SameText(key, 'SpeedNotifyMode') then
          g_SpeedNotifyMode := StrToIntDef(Trim(value), DEF_NOTIFY)
        else if SameText(key, 'SpeedBatchMove') then
          g_SpeedBatchMove := StrToIntDef(Trim(value), 6)
        else if SameText(key, 'SpeedBatchAttack') then
          g_SpeedBatchAttack := StrToIntDef(Trim(value), 10)
        else if SameText(key, 'SpeedBatchSpell') then
          g_SpeedBatchSpell := StrToIntDef(Trim(value), 8)
        else if SameText(key, 'SpeedReqFastRatio') then
          g_SpeedReqFastRatioPct := StrToIntDef(Trim(value), 40)
        else if SameText(key, 'SpeedWhitelist') then
          WhitelistStr := Trim(value);
      end;
    end;
  finally
    sl.Free;
  end;
  ParseWhitelist(WhitelistStr);
  WriteDebugLog('[Speed] config loaded: Enabled=' + BoolToStr(g_SpeedEnabled, True)
    + ' tol=' + IntToStr(g_SpeedTolerance)
    + ' thr=' + IntToStr(g_SpeedThreshold)
    + ' act=' + IntToStr(g_SpeedAction)
    + ' notify=' + IntToStr(g_SpeedNotifyMode));
  WriteDebugLog('[SpeedD] LOAD wgc=' + IntToStr(Ord(g_SpeedWgcKnife)));
end;

{ Load speed config from engine's !Setup.txt [Speed] section.
  This ensures detection thresholds match the actual engine speed settings.
  Falls back to hardcoded defaults when engine values are not found.
  Tries multiple common key name patterns for different engine versions. }
procedure LoadEngineSpeedConfig;
var
  Ini: _TIniFile;
  M, A, S: Integer;
  SectNames: array[0..3] of AnsiString;
  KeyNames: array[0..4] of AnsiString;
  FoundM, FoundA, FoundS: Boolean;
  FoundMStep, FoundAStep, FoundSStep: Boolean;
  SectIdx, KeyIdx: Integer;
begin
  // Default values (same as DEF_* constants)
  g_EngineMoveMs     := DEF_MOVE_MS;
  g_EngineAttackMs   := DEF_ATTACK_MS;
  g_EngineSpellMs    := DEF_SPELL_MS;
  g_EngineMoveStep   := DEF_MOVE_STEP;
  g_EngineAttackStep := DEF_ATTACK_STEP;
  g_EngineSpellStep  := DEF_SPELL_STEP;
  g_EngineSpeedLoaded := False;

  if not Assigned(g_AppFunc.M2Engine.GetGlobalIniFile) then
  begin
    WriteDebugLog('[Speed] engine INI not available, using defaults');
    Exit;
  end;

  try
    Ini := g_AppFunc.M2Engine.GetGlobalIniFile(0);  // 0 = !Setup.txt
  except
    Exit;
  end;
  if Ini = nil then Exit;

  // Multiple section names for different engine versions
  SectNames[0] := 'Speed';
  SectNames[1] := 'Setup';
  SectNames[2] := 'Control';
  SectNames[3] := 'Engine';

  // === Movement interval ===
  // GEE: MoveFrameTime=480 (primary), MoveSpeed (fallback)
  KeyNames[0] := 'MoveFrameTime';       // GEE engine primary key
  KeyNames[1] := 'MoveCountIntervalTime'; // GEE fallback
  KeyNames[2] := 'MoveSpeed';            // generic fallback
  KeyNames[3] := 'MoveInterval';         // generic fallback
  KeyNames[4] := '';
  FoundM := False;
  for SectIdx := 0 to High(SectNames) do
  begin
    for KeyIdx := 0 to High(KeyNames) - 1 do
    begin
      if KeyNames[KeyIdx] = '' then Continue;
      M := IniFile_ReadInteger(Ini, SectNames[SectIdx], KeyNames[KeyIdx], -1);
      if M > 0 then
      begin
        g_EngineMoveMs := M;
        FoundM := True;
        Break;
      end;
    end;
    if FoundM then Break;
  end;

  // === Attack interval ===
  // GEE: HitFrameTime=420 (primary), HitCountIntervalTime=800 (fallback)
  KeyNames[0] := 'HitFrameTime';         // GEE engine primary key
  KeyNames[1] := 'HitCountIntervalTime'; // GEE fallback
  KeyNames[2] := 'AttackFrameTime';      // generic fallback
  KeyNames[3] := 'AttackInterval';       // generic fallback
  KeyNames[4] := '';
  FoundA := False;
  for SectIdx := 0 to High(SectNames) do
  begin
    for KeyIdx := 0 to High(KeyNames) - 1 do
    begin
      if KeyNames[KeyIdx] = '' then Continue;
      A := IniFile_ReadInteger(Ini, SectNames[SectIdx], KeyNames[KeyIdx], -1);
      if A > 0 then
      begin
        g_EngineAttackMs := A;
        FoundA := True;
        Break;
      end;
    end;
    if FoundA then Break;
  end;

  // === Magic interval ===
  // GEE: MagicHitFrameTime2=1000 (primary), SpellSpeed=800, MagicHitFrameTime=420
  KeyNames[0] := 'MagicHitFrameTime2';    // GEE engine primary key (matches client panel)
  KeyNames[1] := 'SpellSpeed';            // GEE fallback
  KeyNames[2] := 'MagicHitFrameTime';    // GEE fallback
  KeyNames[3] := 'MagicHitCountIntervalTime'; // GEE fallback
  KeyNames[4] := '';
  FoundS := False;
  for SectIdx := 0 to High(SectNames) do
  begin
    for KeyIdx := 0 to High(KeyNames) - 1 do
    begin
      if KeyNames[KeyIdx] = '' then Continue;
      S := IniFile_ReadInteger(Ini, SectNames[SectIdx], KeyNames[KeyIdx], -1);
      if S > 0 then
      begin
        g_EngineSpellMs := S;
        FoundS := True;
        Break;
      end;
    end;
    if FoundS then Break;
  end;

  // === Equipment speed step values (reduction per +1 speed) ===
  // Move speed step: IncMoveSpeedDecInterval=5
  FoundMStep := False;
  for SectIdx := 0 to High(SectNames) do
  begin
    M := IniFile_ReadInteger(Ini, SectNames[SectIdx], 'IncMoveSpeedDecInterval', -1);
    if M <= 0 then M := IniFile_ReadInteger(Ini, SectNames[SectIdx], 'MoveSpeedStep', -1);
    if M <= 0 then M := IniFile_ReadInteger(Ini, SectNames[SectIdx], 'MoveStep', -1);
    if M > 0 then
    begin
      g_EngineMoveStep := M;
      FoundMStep := True;
      Break;
    end;
  end;

  // Attack speed step: IncSpeedDecInterval=5
  FoundAStep := False;
  for SectIdx := 0 to High(SectNames) do
  begin
    A := IniFile_ReadInteger(Ini, SectNames[SectIdx], 'IncSpeedDecInterval', -1);
    if A <= 0 then A := IniFile_ReadInteger(Ini, SectNames[SectIdx], 'AttackSpeedStep', -1);
    if A <= 0 then A := IniFile_ReadInteger(Ini, SectNames[SectIdx], 'AttackStep', -1);
    if A > 0 then
    begin
      g_EngineAttackStep := A;
      FoundAStep := True;
      Break;
    end;
  end;

  // Magic speed step: IncSpellSpeedDecInterval=5
  FoundSStep := False;
  for SectIdx := 0 to High(SectNames) do
  begin
    S := IniFile_ReadInteger(Ini, SectNames[SectIdx], 'IncSpellSpeedDecInterval', -1);
    if S <= 0 then S := IniFile_ReadInteger(Ini, SectNames[SectIdx], 'MagicSpeedStep', -1);
    if S <= 0 then S := IniFile_ReadInteger(Ini, SectNames[SectIdx], 'SpellStep', -1);
    if S > 0 then
    begin
      g_EngineSpellStep := S;
      FoundSStep := True;
      Break;
    end;
  end;

  g_EngineSpeedLoaded := True;

  WriteDebugLog(Format('[Speed] engine config: move=%dms attack=%dms spell=%dms' +
    ' | step: move=%dms attack=%dms spell=%dms' +
    ' | found: move=%s attack=%s spell=%s',
    [g_EngineMoveMs, g_EngineAttackMs, g_EngineSpellMs,
     g_EngineMoveStep, g_EngineAttackStep, g_EngineSpellStep,
     BoolToStr(FoundM, True), BoolToStr(FoundA, True), BoolToStr(FoundS, True)]));
end;

procedure SaveSpeedConfig(const AEnabled: Boolean; ATolerance, AThreshold,
  AAction, ANotify: Integer; const AWhitelist: string);
var
  sl: TStringList; I: Integer; line, key, Sec: string; eq: Integer;
  SpeedIdx: Integer;
  Written: TDictionary<string, Boolean>;
begin
  // v2.0.38: 不再触碰 Gateway/Enabled/Token(由SaveAcConfig独占), 只重写 Speed* 键,
  // 避免用内存 g_AcToken 覆盖磁盘值导致保存挂机后网关键被清空。

  sl := nil;
  ReadIniText(sl);
  Written := TDictionary<string, Boolean>.Create;
  try
    Written.AddOrSetValue('SpeedEnabled', True);
    Written.AddOrSetValue('SpeedTolerance', True);
    Written.AddOrSetValue('SpeedThreshold', True);
    Written.AddOrSetValue('SpeedAction', True);
    Written.AddOrSetValue('SpeedNotifyMode', True);
    Written.AddOrSetValue('SpeedBatchMove', True);
    Written.AddOrSetValue('SpeedBatchAttack', True);
    Written.AddOrSetValue('SpeedBatchSpell', True);
    Written.AddOrSetValue('SpeedReqFastRatio', True);
    Written.AddOrSetValue('SpeedTrimmedPct', True);
    Written.AddOrSetValue('SpeedWhitelist', True);
    Written.AddOrSetValue('SpeedWgcKnife', True);

    // v2.0.38: 独立 [Speed] 节维护 Speed* 键 — 删除旧节内 Speed* 键(不碰其它节)
    Sec := '';
    for I := sl.Count - 1 downto 0 do
    begin
      line := Trim(sl[I]);
      if line = '' then Continue;
      if (line[1] = '[') and (line[Length(line)] = ']') then
      begin Sec := Copy(line, 2, Length(line) - 2); Continue; end;
      if SameText(Sec, 'Speed') then
      begin
        eq := Pos('=', line);
        if eq > 0 then
        begin
          key := Trim(Copy(line, 1, eq - 1));
          if Written.ContainsKey(key) then sl.Delete(I);
        end;
      end;
    end;

    // 定位/创建 [Speed] 节头, Speed* 键插到节头之后
    SpeedIdx := -1;
    Sec := '';
    for I := 0 to sl.Count - 1 do
    begin
      line := Trim(sl[I]);
      if (line <> '') and (line[1] = '[') and (line[Length(line)] = ']') then
      begin
        Sec := Copy(line, 2, Length(line) - 2);
        if SameText(Sec, 'Speed') then begin SpeedIdx := I; Break; end;
      end;
    end;
    if SpeedIdx < 0 then
    begin
      sl.Add('');
      sl.Add('[Speed]');
      SpeedIdx := sl.Count - 1;
    end;
    Inc(SpeedIdx);
    sl.Insert(SpeedIdx, 'SpeedEnabled=' + IntToStr(Ord(AEnabled))); Inc(SpeedIdx);
    sl.Insert(SpeedIdx, 'SpeedTolerance=' + IntToStr(ATolerance)); Inc(SpeedIdx);
    sl.Insert(SpeedIdx, 'SpeedThreshold=' + IntToStr(AThreshold)); Inc(SpeedIdx);
    sl.Insert(SpeedIdx, 'SpeedAction=' + IntToStr(AAction)); Inc(SpeedIdx);
    sl.Insert(SpeedIdx, 'SpeedNotifyMode=' + IntToStr(ANotify)); Inc(SpeedIdx);
    sl.Insert(SpeedIdx, 'SpeedBatchMove=6'); Inc(SpeedIdx);
    sl.Insert(SpeedIdx, 'SpeedBatchAttack=10'); Inc(SpeedIdx);
    sl.Insert(SpeedIdx, 'SpeedBatchSpell=8'); Inc(SpeedIdx);
    sl.Insert(SpeedIdx, 'SpeedReqFastRatio=' + IntToStr(g_SpeedReqFastRatioPct)); Inc(SpeedIdx);
    sl.Insert(SpeedIdx, 'SpeedWhitelist=' + AWhitelist); Inc(SpeedIdx);
    sl.Insert(SpeedIdx, 'SpeedWgcKnife=' + IntToStr(Ord(g_SpeedWgcKnife)));
    WriteDebugLog('[SpeedD] SAVE wgc=' + IntToStr(Ord(g_SpeedWgcKnife)));

    WriteIniText(sl);
  finally
    sl.Free;
    Written.Free;
  end;

  // Apply the new values to the in-memory globals used by the sampler.
  g_SpeedEnabled    := AEnabled;
  g_SpeedTolerance  := ATolerance;
  g_SpeedThreshold  := AThreshold;
  g_SpeedAction     := AAction;
  g_SpeedNotifyMode := ANotify;
  ParseWhitelist(AWhitelist);
end;

// Report a violation to the gateway POST endpoint /v1/m2/speed_detect.
// v2.0: 仅由后台上报线程调用(引擎线程走QueueSpeedReport异步入队);
// 默认参数在上方forward声明处。
procedure PostSpeedDetect(const Chr, WinStr, Detail: string; const Account,
  MachineCode, IP: string; const AEvent: string);
var
  HTTP: THTTPClient; Resp: IHTTPResponse;
  URL, Body, RespText, Svr, Token: string;
  SS: TStringStream; JO: TJSONObject; Code: Integer;
  LogLine: string;
begin
  if g_SpeedNotifyMode <> 1 then Exit;

  Svr   := Trim(g_ServerName);
  Token := Trim(g_AcToken);
  if Svr = '' then Svr := '<unavailable>';
  if Trim(g_AcGateway) = '' then Exit;  { v2.5: 推送不再要求 token }

  URL := 'http://' + Trim(g_AcGateway) + '/v1/m2/speed_detect';

  JO := TJSONObject.Create;
  try
    JO.AddPair('event',        AEvent); // protocol: runtime violation event
    { AddPair 自带JSON转义, 不能再包 EscapeJSON —— 双重转义会让含引号的
      值到网关解析后多出反斜杠 }
    JO.AddPair('server',       Svr);
    JO.AddPair('character',    Chr);
    JO.AddPair('account',      Account);
    JO.AddPair('machine_code', MachineCode);
    JO.AddPair('ip',           IP);
    JO.AddPair('token',        Token);
    JO.AddPair('window',       WinStr);
    JO.AddPair('action',       ActionToStr);
    JO.AddPair('detail',       Detail);
    JO.AddPair('sequence',     IntToStr(DateTimeToUnix(Now, False) * 1000 + GetCurrentThreadId mod 1000));
    Body := JO.ToJSON;
  finally
    JO.Free;
  end;

  HTTP := THTTPClient.Create;
  SS   := TStringStream.Create(Body, TEncoding.UTF8);
  try
    HTTP.ConnectionTimeout := HTTP_TIMEOUT_MS;
    HTTP.ResponseTimeout   := HTTP_TIMEOUT_MS;
    HTTP.ContentType       := 'application/json';
    try
      Resp := HTTP.Post(URL, SS);
    except
      on E: Exception do
      begin
        WriteDebugLog('[封速] 推送失败 HTTP异常: ' + E.Message + ' 角色=' + Chr);
        Exit;
      end;
    end;
    if Resp = nil then Exit;
    if (Resp.StatusCode < 200) or (Resp.StatusCode >= 300) then
    begin
      WriteDebugLog('[封速] 推送失败 HTTP' + IntToStr(Resp.StatusCode) + ' 角色=' + Chr);
      Exit;
    end;
    RespText := Trim(Resp.ContentAsString(TEncoding.UTF8));
    JO := TJSONObject.ParseJSONValue(RespText) as TJSONObject;
    if JO = nil then Exit;
    try
      Code := JO.GetValue<Integer>('code', -1);
      if Code = 0 then
      begin
        LogLine := Format('[封速] 推送成功: 角色=%s 窗口=%s 动作=%s',
          [Chr, WinStr, ActionToChinese]);
        M2Log(LogLine, False);
        WriteDebugLog(LogLine + ' 详情=' + Detail);
      end
      else
      begin
        WriteDebugLog('[封速] 网关拒绝: code=' + IntToStr(Code) +
          ' msg=' + JO.GetValue<string>('msg', '') + ' 角色=' + Chr);
      end;
    finally
      JO.Free;
    end;
  finally
    SS.Free;
    HTTP.Free;
  end;
end;

// Connectivity test: send a dummy report packet. True = gateway returned code 0.
function TestSpeedGatewayPost(out ErrMsg: string): Boolean;
var
  HTTP: THTTPClient; Resp: IHTTPResponse;
  URL, Body, RespText, Svr, Token: string;
  SS: TStringStream; JO: TJSONObject; Code: Integer;
begin
  Result := False;
  ErrMsg := '';
  Svr   := Trim(g_ServerName); if Svr = '' then Svr := '<unavailable>';
  Token := Trim(g_AcToken);
  if Trim(g_AcGateway) = '' then begin ErrMsg := 'Gateway address not configured'; Exit; end;  { v2.5: 不再要求 token }

  URL := 'http://' + Trim(g_AcGateway) + '/v1/m2/speed_detect';
  JO := TJSONObject.Create;
  try
    JO.AddPair('event',        'settings_test');          // protocol: settings test event
    JO.AddPair('server',       Svr);                      { AddPair自带转义, 见上方说明 }
    JO.AddPair('character',    '__M2SpeedSettingsTest__');
    JO.AddPair('account',      '__M2SpeedSettingsTest__');
    JO.AddPair('machine_code', '00000000000000000000000000000000');
    JO.AddPair('ip',           '127.0.0.1');
    JO.AddPair('token',        Token);
    JO.AddPair('window',       'movement');
    JO.AddPair('action',       'none');
    JO.AddPair('detail',       'settings_test');
    JO.AddPair('sequence',     IntToStr(DateTimeToUnix(Now, False) * 1000));
    Body := JO.ToJSON;
  finally
    JO.Free;
  end;

  HTTP := THTTPClient.Create;
  SS   := TStringStream.Create(Body, TEncoding.UTF8);
  try
    HTTP.ConnectionTimeout := HTTP_TIMEOUT_MS;
    HTTP.ResponseTimeout   := HTTP_TIMEOUT_MS;
    HTTP.ContentType       := 'application/json';
    try
      Resp := HTTP.Post(URL, SS);
    except
      on E: Exception do begin ErrMsg := 'HTTP error: ' + E.Message; Exit; end;
    end;
    if Resp = nil then begin ErrMsg := 'No response'; Exit; end;
    if (Resp.StatusCode < 200) or (Resp.StatusCode >= 300) then
    begin ErrMsg := 'HTTP ' + IntToStr(Resp.StatusCode); Exit; end;
    RespText := Trim(Resp.ContentAsString(TEncoding.UTF8));
    JO := TJSONObject.ParseJSONValue(RespText) as TJSONObject;
    if JO = nil then begin ErrMsg := 'JSON parse failed'; Exit; end;
    try
      Code := JO.GetValue<Integer>('code', -1);
      Result := (Code = 0);
      if not Result then
        ErrMsg := '网关返回code=' + IntToStr(Code) + ' msg=' +
          JO.GetValue<string>('msg', '');
    finally
      JO.Free;
    end;
  finally
    SS.Free;
    HTTP.Free;
  end;
end;

{ v1.4.9 违规处置公共路径: 控制台/文件日志 + 网关推送 + 本地动作(警告/踢/封)
  + 安全网(清全部环+15s报告冻结)。PushSample 的统计违规与 MoveThroughputSample
  的吞吐硬违规共用; 必须在 g_TrackerLock 之外调用(内部自行加锁)。
  角色名经 AnsiEncodeGbk 编码回 GBK —— KickPlayer 按引擎字节流找名字。 }
procedure ExecuteSpeedPunishment(const ChrName: string; PlayObj: _TPlayObject;
  const Win: TSpeedWindow; const Detail, Account, Machine, IP: string);
var
  LogLine: string;
  P: PPlayerTracker;
  Key: string;
  w: TSpeedWindow;
begin
  LogLine := Format('[封速] 违规 角色=%s 账号=%s 【%s】 %s',
    [ChrName, Account, FriendlyReason(Win), Detail]);
  M2Log(LogLine, True);
  WriteDebugLog('[封速] ' + LogLine);

  // Action mode 4 = disabled: log only, no push & no kick
  // Notify gateway (if push mode is enabled) 封挂关=只本地踢, 不推送
  // v2.0: 异步入队 —— 引擎线程不再同步HTTP(网关抖动不再冻结全区tick)
  if (g_SpeedAction <> 4) and g_SpeedEnabled then
    QueueSpeedReport(ChrName, WindowToStr(Win), Detail, Account, Machine, IP);

  { v2.5: 封速不再对游戏内发送提示(踢人前不再发 SysMsg) }

  // Actions 1..3: M2 executes kick/ban immediately.
  // (Even if push is enabled, act locally to avoid waiting for the next heartbeat.)
  try
    case g_SpeedAction of
      1: begin
           // Kick the player offline
           if Assigned(g_AppFunc.UserEngine.KickPlayer) then
             g_AppFunc.UserEngine.KickPlayer(PAnsiChar(AnsiEncodeGbk(ChrName)));
         end;
      2: begin
           // Ban: kick + account blacklist (gateway already bans via action=ban)
           if Assigned(g_AppFunc.UserEngine.KickPlayer) then
             g_AppFunc.UserEngine.KickPlayer(PAnsiChar(AnsiEncodeGbk(ChrName)));
         end;
      3: begin
           // Ban + machine: kick now, gateway adds the machine-code ban list
           if Assigned(g_AppFunc.UserEngine.KickPlayer) then
             g_AppFunc.UserEngine.KickPlayer(PAnsiChar(AnsiEncodeGbk(ChrName)));
         end;
      0: begin
           { v2.5: 警告=仅日志(M2Log), 不再发游戏内提示 }
         end;
    end;
  except
    on E: Exception do
      WriteDebugLog('[封速] 执行惩罚失败: ' + ChrName + ' ' + E.Message);
  end;

  // 违规后安全网: 清空采样缓存 + 重置异常 + 短暂报告冷却。
  // v1.4.11: 测试模式 —— 原15s冻结改为1.5s(仅防同一批引擎tick在KickPlayer
  // 生效前重复触发第二次判定), 持续加速可持续实时触发。
  // 判定环一并清空(重判需重新攒批次证据); 学习环保留干净基线。
  EnterCriticalSection(g_TrackerLock);
  try
    Key := LowerCase(ChrName);
    if g_Trackers.TryGetValue(Key, P) then
    begin
      for w := Low(TSpeedWindow) to High(TSpeedWindow) do
          FillChar(P^.Rings[w], SizeOf(TRingBuf), 0);
      Finalize(P^.Anomalies);
      P^.Anomalies := nil;
      FreeAndNil(P^.JudgeMagicRings);
      P^.JudgeMagicRings := TDictionary<Integer, TRingBuf>.Create;
      FreeAndNil(P^.JudgeAttackRings);
      P^.JudgeAttackRings := TDictionary<Integer, TRingBuf>.Create;
      P^.LastReportTick := GetTickCount64 + 1500;
      P^.LastReportWin  := Win;
    end;
  finally
    LeaveCriticalSection(g_TrackerLock);
  end;
end;

// ===========================================================================
//                   Tracker lifecycle + sampling entry points
// ===========================================================================

function NewTracker(const ChrName: string): PPlayerTracker;
var
  P: PPlayerTracker;
begin
  New(P);
  FillChar(P^, SizeOf(TPlayerTracker), 0);
  P^.ChrName := ChrName;
  P^.LogonMs := GetTickCount64;
  P^.SessionID := Integer(P^.LogonMs mod MAXINT);
  P^.LastReportTick := 0;
  P^.LastReportWin := swMovement;
  P^.LastSpeedPoint := -1;   // 敏捷未读取
  P^.LastHitSpeed   := -999; // 攻速未读取
  P^.LastSpellSpeed := -999;
  P^.LastSpellResetTick := 0;  // v2.0.5f
  P^.LastDelivery := 0;
  P^.DeliveryStreak := 0;
  P^.AtkDistViol := 0;
  P^.SpellStartUs := 0;
  P^.SpellStartIdx := -1;
  P^.SoftSuspectCount := 0;
  P^.SoftWindowTick := 0;
  P^.LastSoftReportTick := 0;
  P^.MagicRings := TDictionary<Integer, TRingBuf>.Create;  // 分技能施法延迟缓存
  P^.CastGapRings := TDictionary<Integer, TRingBuf>.Create;
  P^.AttackRings := TDictionary<Integer, TRingBuf>.Create;  // 分技能攻击缓存
  P^.JudgeMagicRings := TDictionary<Integer, TRingBuf>.Create;  // 分技能施法判定环
  P^.JudgeAttackRings := TDictionary<Integer, TRingBuf>.Create;  // 分技能攻击判定环
  P^.FastSkillFlagged := False;
  P^.DiagFlags := 0;
  P^.LastMsgX := -1;
  P^.LastMsgY := -1;
  P^.HaveLastMsg := False;
  P^.MoveCellsAccum := 0;
  P^.MoveCellsStartUs := 0;
  P^.LastMoveMsgUs := 0;
  P^.ThroughputStrikes := 0;
  P^.LastThroughputTick := 0;
  P^.LastCastTick := 0;
  P^.LastPosX := -1;
  P^.LastPosY := -1;
  P^.HaveLastPos := False;
  Result := P;
end;

procedure FreeTracker(P: PPlayerTracker);
begin
  if P = nil then Exit;
  Finalize(P^.Anomalies);
  FreeAndNil(P^.MagicRings);  // 分技能缓存
  FreeAndNil(P^.CastGapRings);
  FreeAndNil(P^.AttackRings);
  FreeAndNil(P^.JudgeMagicRings);
  FreeAndNil(P^.JudgeAttackRings);
  Dispose(P);
end;

procedure TrackerCleanupExpired(const P: PPlayerTracker);
var
  Cutoff, I, J: Int64;
begin
  Cutoff := GetTickCount64 - ANOMALY_WINDOW_MS;
  J := 0;
  for I := 0 to Length(P^.Anomalies) - 1 do
    if P^.Anomalies[I].TickMs >= Cutoff then
    begin
      if I <> J then P^.Anomalies[J] := P^.Anomalies[I];
      Inc(J);
    end;
  SetLength(P^.Anomalies, J);
end;

function TrackerCountAnomalies(const P: PPlayerTracker): Integer;
begin
  Result := Length(P^.Anomalies);
end;

{ P1 extensions: soft-suspect aggregation -----------------------------------

  Aggregates weak hack fingerprints (delivery storm, out-of-range attack,
  too-fast cast, illegal magic index). Three hits inside the 5-minute window
  push one speed_soft_suspect event to the gateway; the gateway decides what
  to do with the soft evidence (clustering / observation). }
{ Core of SoftSuspectHit assuming g_TrackerLock is already held and P is a
  valid tracker. Lets PushSample count soft fingerprints under its own lock
  without re-entering the critical section (deadlock-safe). }
procedure SoftSuspectHitLocked(P: PPlayerTracker; const ChrName, Reason: string;
  PlayObj: _TPlayObject; out DoReport: Boolean;
  out RAccount, RMachine, RIP: string);
var
  NowTick: Int64;
begin
  DoReport := False;
  RAccount := ''; RMachine := ''; RIP := '';
  if P = nil then Exit;
  NowTick := GetTickCount64;
  if P^.SoftWindowTick = 0 then P^.SoftWindowTick := NowTick;
  if (NowTick - P^.SoftWindowTick) > ANOMALY_WINDOW_MS then
  begin
    P^.SoftWindowTick := NowTick;
    P^.SoftSuspectCount := 0;
  end;
  Inc(P^.SoftSuspectCount);
  if (P^.SoftSuspectCount >= 3) and
     ((P^.LastSoftReportTick = 0) or
      (NowTick - P^.LastSoftReportTick > 60000)) then
  begin
    P^.LastSoftReportTick := NowTick;
    P^.SoftSuspectCount := 0;
    P^.SoftWindowTick := NowTick;
    DoReport := True;
    if P^.Account     = '' then P^.Account     := SafeGetAccount(PlayObj);
    if P^.MachineCode = '' then P^.MachineCode := SafeGetMachineID(PlayObj);
    if P^.IP          = '' then P^.IP          := SafeGetIP(PlayObj);
    RAccount := P^.Account;
    RMachine := P^.MachineCode;
    RIP      := P^.IP;
  end;
end;
procedure SoftSuspectHit(const ChrName: string; const Reason: string;
  PlayObj: _TPlayObject);
var
  P: PPlayerTracker;
  Key: string;
  AccSoft: string;
  DoReport: Boolean;
  Account, Machine, IP: string;
begin
  if (not g_IsAuthOK) or (not g_SpeedEnabled) then Exit;
  if ChrName = '' then Exit;
  DoReport := False;
  Account := ''; Machine := ''; IP := '';
  EnterCriticalSection(g_TrackerLock);
  try
    Key := LowerCase(ChrName);
    if not g_Trackers.TryGetValue(Key, P) then
    begin
      AccSoft := SafeGetAccount(PlayObj);
      if (AccSoft <> '') and (g_SpeedWhitelist.Count > 0) and
         g_SpeedWhitelist.ContainsKey(LowerCase(AccSoft)) then Exit;
      P := NewTracker(ChrName);
      P^.Account     := AccSoft;
      P^.MachineCode := SafeGetMachineID(PlayObj);
      P^.IP          := SafeGetIP(PlayObj);
      g_Trackers.Add(Key, P);
    end
    else if (P^.Account <> '') and (g_SpeedWhitelist.Count > 0) and
      g_SpeedWhitelist.ContainsKey(LowerCase(P^.Account)) then
      Exit;
    SoftSuspectHitLocked(P, ChrName, Reason, PlayObj,
      DoReport, Account, Machine, IP);
  finally
    LeaveCriticalSection(g_TrackerLock);
  end;
  if not DoReport then Exit;
  WriteDebugLog('[Speed] soft suspect: character=' + ChrName + ' reason=' + Reason);
  if (g_SpeedNotifyMode = 1) and g_SpeedEnabled then
    QueueSpeedReport(ChrName, 'suspect', 'soft=' + Reason,
      Account, Machine, IP, 'speed_soft_suspect');
end;

{ P1-1: attack spatial consistency. Melee reach is ~2 cells; three
  consecutive attacks against a target farther than 3 cells are a
  teleport-attack / stand-still-swing fingerprint (soft suspect). }
function AttackRangeViolated(const ChrName: string;
  BaseObject, Target: _TBaseObject): Boolean;
var
  P: PPlayerTracker;
  Key: string;
  MyX, MyY, TgtX, TgtY, Dist: Integer;
begin
  Result := False;
  if (BaseObject = nil) or (Target = nil) then Exit;
  TgtX := SafeGetCurrX(Target);
  TgtY := SafeGetCurrY(Target);
  MyX := SafeGetCurrX(BaseObject);
  MyY := SafeGetCurrY(BaseObject);
  if (TgtX < 0) or (TgtY < 0) or (MyX < 0) or (MyY < 0) then Exit;
  Dist := Abs(MyX - TgtX);
  if Abs(MyY - TgtY) > Dist then Dist := Abs(MyY - TgtY);
  EnterCriticalSection(g_TrackerLock);
  try
    Key := LowerCase(ChrName);
    if g_Trackers.TryGetValue(Key, P) then
    begin
      if Dist > 3 then
      begin
        Inc(P^.AtkDistViol);
        if P^.AtkDistViol >= 3 then
        begin
          P^.AtkDistViol := 0;
          Result := True;
        end;
      end
      else
        P^.AtkDistViol := 0;
    end;
  finally
    LeaveCriticalSection(g_TrackerLock);
  end;
end;

{ v1.4.7 移动吞吐校验: 统计移动消息的实际位移吞吐(格/墙钟时间), 与按玩家
  预期间隔推算的合法上限(跑步每预期间隔2格)比对。间隔判定只看消息节奏,
  吞吐校验补上两类盲区: 1)步幅被夸大(每步>2格, 间隔却正常); 2)消息流中
  混入正常间隔稀释批次统计。
  v1.4.9 分两级(后经v2.3调整): 软嫌疑(0.75..0.85倍合法下限, 推网关聚类) 与
  硬违规(<0.75倍=1.5倍速可检, 5分钟内4个独立窗口 -> 直接走惩罚路径) ——
  温和恒定加速节奏判定看不见, 位移吞吐是唯一可靠证据; 独立窗口数提到4
  是误报防线: 网络抖动无法连续4个30格窗口都持续压缩25%。
  防误报: 单步>4格=传送重开; 25%软余量/10%硬余量; 冲刷守卫(相邻消息
  <50ms=同tick洪流, 墙钟不可信, 窗口作废; 均匀快节奏不受影响);
  敏捷/换装通过 PlayerExpectedUs 反映在合法上限里。 }
procedure MoveThroughputSample(const ChrName: string; PlayObj: _TPlayObject;
  const MsgX, MsgY: Integer; const NowUs: Int64);
var
  P: PPlayerTracker;
  Key: string;
  Dist, Cells: Integer;
  ElapsedUs, ReqUs, ExpectedUs, HardReqUs: Int64;
  DoSuspect, DoHard: Boolean;
  Account, Machine, IP, Detail: string;
begin
  DoSuspect := False;
  DoHard := False;
  Cells := 0;
  ReqUs := 0;
  HardReqUs := 0;
  ElapsedUs := 0;
  Account := ''; Machine := ''; IP := '';
  EnterCriticalSection(g_TrackerLock);
  try
    Key := LowerCase(ChrName);
    if not g_Trackers.TryGetValue(Key, P) then Exit;
    if P^.HaveLastMsg then
    begin
      { v1.4.10 冲刷守卫修正: 原阈值150ms把3倍速移动(间隔~117ms)整体误判为
        "排队冲刷", 吞吐窗口永远攒不起来 -> 高倍速移动跑很久不报(实测)。
        现只拦"同tick洪流"(<50ms, 与回声清洗同一口径): 那才是排队冲刷;
        均匀的117ms节奏是真实的高倍速移动, 墙钟可信, 正常累计吞吐。 }
      if (P^.LastMoveMsgUs > 0) and (NowUs - P^.LastMoveMsgUs < 50000) then
        P^.MoveCellsAccum := 0
      else
      begin
        Dist := Abs(MsgX - P^.LastMsgX);
        if Abs(MsgY - P^.LastMsgY) > Dist then Dist := Abs(MsgY - P^.LastMsgY);
        if Dist > 4 then
        begin
          // 单步>4格: 坐标纠正/跨图传送, 本窗口作废重开
          P^.MoveCellsAccum := 0;
          P^.MoveCellsStartUs := NowUs;
        end
        else if Dist > 0 then
        begin
          if P^.MoveCellsAccum = 0 then P^.MoveCellsStartUs := NowUs;
          Inc(P^.MoveCellsAccum, Dist);
          { v2.4 吞吐窗口增加固定时长结算: 原纯 30 格结算下, 窗口内任何停顿
            都把墙钟拉长 -> 压缩比被稀释, "加速+偶尔停下"的玩家每个窗口都
            测不出来(整窗证据被停顿扔掉)。现满 30 格照旧即判; 未满 30 格但
            窗口已满 15 秒(且至少 6 格)也结算 —— 停顿只稀释当前窗口, 下一
            窗口立刻独立取证, 证据不再被一次停顿扔掉。 }
          if (P^.MoveCellsAccum >= 30) or
             ((P^.MoveCellsAccum >= 6) and
              (NowUs - P^.MoveCellsStartUs >= 15000000)) then
          begin
            Cells := P^.MoveCellsAccum;
            ElapsedUs := NowUs - P^.MoveCellsStartUs;
            ExpectedUs := PlayerExpectedUs(swMovement, _TBaseObject(PlayObj));
            // v2.3 调线(用户要求1.5倍速可检):
            //   硬线: 0.675→0.75倍合法下限 (1.5倍速=0.667倍耗时, 落入硬区)
            //   误报防线: 独立窗口strike数 2→4 (5分钟内4个30格独立窗口
            //   ≈120格持续超速; 网络抖动最多压快单个窗口, 不可能连续4个)
            //   软线: 0.75→0.85 (轻微超速推网关跨会话聚类画像)
            ReqUs := (Int64(P^.MoveCellsAccum) * ExpectedUs div 2) * 85 div 100;
            HardReqUs := (Int64(P^.MoveCellsAccum) * ExpectedUs div 2) * 3 div 4;
            if (ElapsedUs > 0) and (ElapsedUs < HardReqUs) then
            begin
              { 硬违规strike: 5分钟内4个独立30格窗口(共约120格)均匀节奏超速
                -> 惩罚。冲刷守卫已排除卡顿排队; 网络抖动只能压快单个窗口,
                连续4个独立窗口持续超速只可能是真加速。 }
              if (P^.LastThroughputTick = 0) or
                 (GetTickCount64 - P^.LastThroughputTick > ANOMALY_WINDOW_MS) then
                P^.ThroughputStrikes := 0;
              P^.LastThroughputTick := GetTickCount64;
              Inc(P^.ThroughputStrikes);
              if P^.ThroughputStrikes >= 4 then
              begin
                P^.ThroughputStrikes := 0;
                DoHard := True;
                if P^.Account     = '' then P^.Account     := SafeGetAccount(PlayObj);
                if P^.MachineCode = '' then P^.MachineCode := SafeGetMachineID(PlayObj);
                if P^.IP          = '' then P^.IP          := SafeGetIP(PlayObj);
                Account := P^.Account;
                Machine := P^.MachineCode;
                IP      := P^.IP;
              end;
            end
            else if (ElapsedUs > 0) and (ElapsedUs < ReqUs) then
              DoSuspect := True;
            { v1.0.9 窗口结算诊断: 每个30格窗口都留档(校线用), 看实际压缩比
              LegalFull = 格数/2×预期; 软线=85%; 硬线=75% }
            if SPEED_DIAG_THROUGHPUT and (ElapsedUs > 0) then
              WriteDebugLog(Format('[SpeedDiag][吞吐窗口] %s %d格/%dms 合法全程=%dms ' +
                '软线=%dms 硬线=%dms 压缩比=%.0f%% strike=%d',
                [ChrName, Cells, Integer(ElapsedUs div 1000),
                 Integer((Int64(Cells) * ExpectedUs div 2) div 1000),
                 Integer(ReqUs div 1000), Integer(HardReqUs div 1000),
                 (ElapsedUs / ((Int64(Cells) * ExpectedUs div 2)) ) * 100,
                 P^.ThroughputStrikes]));
            P^.MoveCellsAccum := 0;  // 窗口结算完毕, 无论是否嫌疑都重开
          end;
        end;
      end;
      // Dist=0(连续同格): 不累计也不重置, 站立/微调不污染窗口
    end;
    P^.LastMsgX := MsgX;
    P^.LastMsgY := MsgY;
    P^.HaveLastMsg := True;
    P^.LastMoveMsgUs := NowUs;
  finally
    LeaveCriticalSection(g_TrackerLock);
  end;
  if DoSuspect then
  begin
    WriteDebugLog(Format('[Speed] 移动吞吐嫌疑 角色=%s %d格/%dms ' +
      '(合法下限%dms, 引擎基准%dms/步)',
      [ChrName, Cells, Integer(ElapsedUs div 1000),
       Integer(ReqUs div 1000), g_EngineMoveMs]));
    SoftSuspectHit(ChrName, 'move_throughput', PlayObj);
  end;
  if DoHard then
  begin
    Detail := Format('窗口=移动[吞吐] %d格/%dms 硬性下限=%dms(格数/2×预期×0.75) ' +
      '引擎基准=%dms/步 5分钟内第4个独立窗口',
      [Cells, Integer(ElapsedUs div 1000), Integer(HardReqUs div 1000),
       g_EngineMoveMs]);
    ExecuteSpeedPunishment(ChrName, PlayObj, swMovement, Detail, Account, Machine, IP);
  end;
end;

{ Median of the raw values stored in a ring (values, NOT timestamp deltas).
  Used by the per-skill cast-gap self-calibration. Returns milliseconds. }
function RingMedianValueMs(const R: TRingBuf): Integer;
var
  Ts: TArray<Int64>;
  M: Integer;
begin
  Result := 0;
  if R.Count < 1 then Exit;
  Ts := RingRecent(R, R.Count);
  M := Length(Ts);
  if M < 1 then Exit;
  SortIA(Ts);
  if Odd(M) then
    Result := Integer(Ts[M div 2] div 1000)
  else
    Result := Integer(((Ts[M div 2 - 1] + Ts[M div 2]) div 2) div 1000);
end;

{ P1-2: pair SPELL_START / SPELL_END messages. The cast gap is judged against
  the skill's own learned gap baseline (self-calibrating), never against a
  global engine interval, so short-cast skills never false-positive. }
procedure SpellMsgSample(const ChrName: string; PlayObj: _TPlayObject;
  wIdent: Word; MagicIdxParam: NativeInt; const NowUs: Int64);
var
  P: PPlayerTracker;
  Key: string;
  GapUs, FloorUs: Int64;  GR: TRingBuf;  MedMs, CastIdx: Integer;
  Reason: string;
begin
  Reason := '';
  GapUs := 0;
  { 无限刀: 只检移速, 施法不检测 }
  if g_SpeedWgcKnife then Exit;
  EnterCriticalSection(g_TrackerLock);
  try
    Key := LowerCase(ChrName);
    if not g_Trackers.TryGetValue(Key, P) then Exit;
    P^.LastCastTick := GetTickCount64;  // v1.4.10: 施法状态标记(移动采样屏蔽用)
    case wIdent of
      ID_SPELL_START:
        begin
          P^.SpellStartUs := NowUs;
          P^.SpellStartIdx := Integer(MagicIdxParam);
        end;
      ID_SPELL_END:
        begin
          if P^.SpellStartUs > 0 then
          begin
            GapUs := NowUs - P^.SpellStartUs;
            CastIdx := P^.SpellStartIdx;
            P^.SpellStartUs := 0;
            P^.SpellStartIdx := -1;
            // Self-calibrating cast-gap floor: the skill's own historical
            // start->end gaps define what is normal for it, so skills with
            // legitimately short cast times never trip the detector.
            if (GapUs > 0) and (CastIdx > 0) then
            begin
              if not P^.CastGapRings.TryGetValue(CastIdx, GR) then
                FillChar(GR, SizeOf(GR), 0);
              RingAppend(GR, GapUs);
              P^.CastGapRings.AddOrSetValue(CastIdx, GR);
              // judge only after the skill's own baseline exists (>= 5 casts)
              if GR.Count >= 5 then
              begin
                MedMs := RingMedianValueMs(GR);
                if MedMs > 0 then
                begin
                  FloorUs := (Int64(MedMs) * 1000) div 2;
                  if GapUs < FloorUs then
                    Reason := 'cast_too_fast';
                end;
              end;
            end;
          end;
        end;
    end;
  finally
    LeaveCriticalSection(g_TrackerLock);
  end;
  if Reason <> '' then
    SoftSuspectHit(ChrName, Reason, PlayObj);
end;

procedure PushSample(const ChrName: string; const Win: TSpeedWindow;
  const NowUs, ExpectedUs: Int64; PlayObj: _TPlayObject;
  AbilityLevel: Integer = 5; MagicIdx: Integer = 0;
  DeliveryTime: LongWord = 0; TargetObj: Pointer = nil);
var
  P: PPlayerTracker;
  Key: string;
  Batch: Integer;
  Recent: TArray<Int64>;
  Deltas: TArray<Int64>;
  I, N, FastCnt, FastRatioPct, TrimmedMeanMs, FloorPct: Integer;
  Viol: Boolean;
  Account, Machine, IP: string;
  Detail: string;
  NowTick, CoolEnd, ElapsedMs: Int64;
  CurSP, CurHS, CurSS: Integer;
  ExpUs, AnchorUs, DelayUs: Int64;  GuardUs: Int64;  MR, JR: TRingBuf;  LearnedMs, FloorMs: Integer;
  HasSkillDelay: Boolean;
  SpanAvgUs, MinDeltaUs, LastUs, MinDUs, MaxDUs, GapUs, MedUs: Int64;
  LearnTs, LearnVals, GapVals: TArray<Int64>; LearnCnt: Integer;
  Accepted: TArray<Int64>;
  SoftReason: string;  EffTol: Integer;  AccTmp: string;
  HardReport, SoftPending: Boolean;  SoftAcc, SoftMac, SoftIP: string;
  BatchReady: Boolean;
  LearnActive: Boolean;  // 移动学习基线是否实际参与本次判定线(诊断用)
  TId: NativeUInt; TInList: Boolean;  // 挥砍级AOE去重(v2.0.5)
begin
  if not g_IsAuthOK or not g_SpeedEnabled then Exit;
  if ChrName = '' then Exit;
  { 无限刀: 只检移速, 攻击/施法样本直接跳过 }
  if g_SpeedWgcKnife and (Win in [swAttack, swSpell, swMagicAttack]) then Exit;

  Account := ''; Machine := ''; IP := '';
  Detail  := '';
  HardReport := False;
  SoftPending := False;
  BatchReady := False;
  LearnActive := False;
  CurSS := -999;  // 施法速度属性默认"未读取"(仅swSpell/swMagicAttack分支会刷新)
  SoftAcc := ''; SoftMac := ''; SoftIP := '';

  EnterCriticalSection(g_TrackerLock);
  try
    Key := LowerCase(ChrName);
    if not g_Trackers.TryGetValue(Key, P) then
    begin
      // P0-2: whitelist guard for sampling entry points that bypass
      // HookPlayerLogin4 (attack / magic / message hooks). Hot-reload safe.
      AccTmp := SafeGetAccount(PlayObj);
      if (AccTmp <> '') and (g_SpeedWhitelist.Count > 0) and
         g_SpeedWhitelist.ContainsKey(LowerCase(AccTmp)) then Exit;
      P := NewTracker(ChrName);
      P^.Account     := AccTmp;
      P^.MachineCode := SafeGetMachineID(PlayObj);
      P^.IP          := SafeGetIP(PlayObj);
      g_Trackers.Add(Key, P);
    end
    else if (P^.Account <> '') and (g_SpeedWhitelist.Count > 0) and
      g_SpeedWhitelist.ContainsKey(LowerCase(P^.Account)) then
      Exit;

    // ------------------------------------------------------------
    // First 30s after login: skip ALL sampling.
    // Freshly-logged players load the map / auto-run and produce
    // unstable samples that would otherwise cause false positives.
    // NewTracker already sets LogonMs = GetTickCount64. If LogonMs=0
    // (legacy residue) we consider the grace period already expired.
    // ------------------------------------------------------------
    NowTick := GetTickCount64;
    if P^.LogonMs = 0 then
      ElapsedMs := MAXINT          // unknown login time -> grace treated as expired
    else
      ElapsedMs := NowTick - P^.LogonMs;
    if ElapsedMs < 30000 then Exit;
    { v2.0.5 挥砍/施法级AOE去重: GEE群攻技能对每个受击目标各触发一次钩子
      (战士半月/烈火/攻杀走Attack钩子, 法师冰咆哮/地狱雷光/火墙走MagicAttack钩子), 同tick的已被下方100ms去重挡掉, 但引擎的延迟消息把子打击
      拉开到100~300ms间隔 —— 一次挥砍被记成N次"攻击", 节奏被稀释成1/N,
      全局攻击环按引擎基准判定 → 群攻玩家必误报(v2.0.4实测: 挥砍500ms×4目标
      ≈130ms节奏, 判定线350ms, 持续40分钟误报)。
      判据: 同一挥砍窗口(预期间隔×80%)内出现的"新目标"=溅射子打击(不采样);
      同一目标在窗口内重复出现=新挥砍(正常采样)。真实出刀节奏差异由
      下方普攻学习基线(25分位)自适应, 不依赖引擎名义基准。 }
    { v2.0.7: 刺杀/溅射无目标回调去重 — 实测刺杀打主目标+背后目标时,
      穿透伤害以 TargetObj=nil 回调(主目标带指针被AOE去重管住, nil回调绕过),
      被当独立出刀采样 -> 真实624ms出刀折半成312ms节奏, 450次误报(志远2实测)。
      挥砍窗口(预期80%)内的nil回调=同刀溅射, 抑制; 窗口外nil=独立事件, 采样。 }
    if (Win = swAttack) and (TargetObj = nil) and
       (P^.AtkWinStartUs > 0) and
       (NowUs - P^.AtkWinStartUs < (ExpectedUs * 8) div 10) then
      Exit;

    if (Win in [swAttack, swMagicAttack]) and (TargetObj <> nil) then
    begin
      TId := NativeUInt(TargetObj);
      if (P^.AtkWinStartUs = 0) or (NowUs - P^.AtkWinStartUs > (ExpectedUs * 8) div 10) then
      begin
        P^.AtkTgts[0] := TId;  P^.AtkTgtCnt := 1;  P^.AtkWinStartUs := NowUs;
      end
      else
      begin
        TInList := False;
        for I := 0 to P^.AtkTgtCnt - 1 do
          if P^.AtkTgts[I] = TId then
          begin
            TInList := True;
            Break;
          end;
        if TInList then
        begin
          { v2.0.6: 魔法同目标窗口内重复命中 = 火墙/持续伤害跳伤, 不是新施法 —
            实测火墙(技能37/22/1012)每跳~260ms回调带目标指针, 旧行为当新施法采样,
            挂机法师全员误报(单日350条违规). 魔法施法节奏受引擎间隔约束, 同一目标
            在预期间隔80%窗口内的重复命中物理上不可能是两次施法, 直接抑制;
            近战保持旧行为(快速重复攻击同一目标=真实连击, 攻速装备合法高频) }
          if Win = swMagicAttack then
          begin
            Inc(P^.AtkSplashSuppressed);
            Exit;
          end;
          P^.AtkTgts[0] := TId;  P^.AtkTgtCnt := 1;  P^.AtkWinStartUs := NowUs;
        end
        else
        begin
          if P^.AtkTgtCnt < 16 then
          begin
            P^.AtkTgts[P^.AtkTgtCnt] := TId;  Inc(P^.AtkTgtCnt);
          end;
          Inc(P^.AtkSplashSuppressed);
          if (P^.DiagFlags and DIAG_ATK_SPLASH) = 0 then
          begin
            P^.DiagFlags := P^.DiagFlags or DIAG_ATK_SPLASH;
            WriteDebugLog(Format('[SpeedDiag][攻击] 首次AOE溅射抑制 角色=%s 窗口内目标数=%d 挥砍窗口=%dms',
              [ChrName, P^.AtkTgtCnt, Integer(((ExpectedUs * 8) div 10) div 1000)]));
          end;
          Exit;
        end;
      end;
    end;
    { v2.0.5f: 火墙型持续伤害/区域AoE回调无具体TargetObj(区域伤害, 非针对特定怪物),
      按预期间隔x80%窗口去重, 防止火墙每跳(260ms)被当施法间隔采样(祖龙技能1012实测:
      火墙每跳260ms回调被当施法间隔->截尾均值386ms->误报)。只有窗口外的回调才视为
      新施法, 正常采样。 }
    if (Win = swMagicAttack) and (TargetObj = nil) and (P^.LastMagicSampleUs > 0) then
    begin
      if NowUs - P^.LastMagicSampleUs < (ExpectedUs * 8) div 10 then
      begin
        Inc(P^.AtkSplashSuppressed);
        if (P^.DiagFlags and DIAG_ATK_SPLASH) = 0 then
        begin
          P^.DiagFlags := P^.DiagFlags or DIAG_ATK_SPLASH;
          WriteDebugLog(Format('[SpeedDiag][魔法] 首次持续伤害抑制 角色=%s 窗口=%dms (火墙/区域AoE无目标回调去重)',
            [ChrName, Integer(((ExpectedUs * 8) div 10) div 1000)]));
        end;
        Exit;
      end;
    end;
    // P1-4: dedup - GEE fires per-target for AoE (magic AND melee skills
    // like HalfMoon/FireSword), same-tick hits = 5-15ms apart. One swing
    // must count as ONE sample, not N samples.
    if (Win in [swMagicAttack, swAttack]) and (P^.LastMagicSampleUs > 0) and
       (NowUs - P^.LastMagicSampleUs < MAGIC_DEDUP_US) then
      Exit;
    if Win in [swMagicAttack, swAttack] then
      P^.LastMagicSampleUs := NowUs;

    // 速度属性变化追踪: 敏捷/攻速一变(升级/换装/吃药/外挂改属性),
    // 该窗口的预期间隔随 PlayerExpectedUs 改变, 旧样本立即作废重采样
    CurSP := SafeGetSpeedPoint(_TBaseObject(PlayObj));
    CurHS := SafeGetHitSpeed(_TBaseObject(PlayObj));
    if (Win in [swMovement, swWalk, swRun]) and (CurSP >= 0) then
    begin
      if (P^.LastSpeedPoint >= 0) and (P^.LastSpeedPoint <> CurSP) then
      begin
        FillChar(P^.Rings[swMovement], SizeOf(TRingBuf), 0);
        FillChar(P^.Rings[swWalk],     SizeOf(TRingBuf), 0);
        FillChar(P^.Rings[swRun],      SizeOf(TRingBuf), 0);
        WriteDebugLog(Format('[封速] 速度属性变化 角色=%s 敏捷 %d -> %d, 移动窗口重采样',
          [ChrName, P^.LastSpeedPoint, CurSP]));
      end;
      P^.LastSpeedPoint := CurSP;
    end;
    if (Win = swAttack) and (CurHS >= -128) then
    begin
      if (P^.LastHitSpeed >= -128) and (P^.LastHitSpeed <> CurHS) then
      begin
        FillChar(P^.Rings[swAttack], SizeOf(TRingBuf), 0);
        // 攻速属性变化: 分技能攻击基线一并作废 (换装后半月节奏可能不同)
        FreeAndNil(P^.AttackRings);
        P^.AttackRings := TDictionary<Integer, TRingBuf>.Create;
        FreeAndNil(P^.JudgeAttackRings);
        P^.JudgeAttackRings := TDictionary<Integer, TRingBuf>.Create;
        P^.FastSkillFlagged := False;
        WriteDebugLog(Format('[封速] 速度属性变化 角色=%s 攻速 %d -> %d, 攻击窗口重采样',
          [ChrName, P^.LastHitSpeed, CurHS]));
      end;
      P^.LastHitSpeed := CurHS;
    end;
    // spell-speed attribute change tracking: swapping spell-speed gear
    // changes the expected interval, so the spell ring AND every
    // per-skill learned baseline are discarded immediately.
    if (Win in [swSpell, swMagicAttack]) then
    begin
      CurSS := SafeGetSpellSpeed(_TBaseObject(PlayObj));
      if (CurSS >= -128) then
      begin
        if (P^.LastSpellSpeed >= -128) and (Abs(P^.LastSpellSpeed - CurSS) >= 3) and
           ((GetTickCount64 - P^.LastSpellResetTick > 300000) or (P^.LastSpellResetTick = 0)) then
        begin
          FillChar(P^.Rings[swSpell], SizeOf(TRingBuf), 0);
          FillChar(P^.Rings[swMagicAttack], SizeOf(TRingBuf), 0);
          FreeAndNil(P^.MagicRings);
          P^.MagicRings := TDictionary<Integer, TRingBuf>.Create;
          FreeAndNil(P^.CastGapRings);
          P^.CastGapRings := TDictionary<Integer, TRingBuf>.Create;
          FreeAndNil(P^.JudgeMagicRings);
          P^.JudgeMagicRings := TDictionary<Integer, TRingBuf>.Create;
          P^.FastSkillFlagged := False;
          P^.LastSpellResetTick := GetTickCount64;  // v2.0.5f: 记录重置时间
          WriteDebugLog('[Speed] spell-speed attribute changed, spell baselines re-learned');
        end;
        P^.LastSpellSpeed := CurSS;
      end;
    end;

    // P1-3: message delivery-time compression detector. Eight consecutive
    // movement messages whose engine delivery stamps advance less than
    // 80ms are a packet-storm (speed accelerator) fingerprint. Reported
    // as a soft suspect only, so a lag burst of queued messages produced
    // by an overloaded client never punishes the player directly.
    if DeliveryTime > 0 then
    begin
      if (P^.LastDelivery > 0) and (DeliveryTime >= P^.LastDelivery) and
         (DeliveryTime - P^.LastDelivery < 80) then
      begin
        Inc(P^.DeliveryStreak);
        if P^.DeliveryStreak >= 8 then
        begin
          P^.DeliveryStreak := 0;
          SoftReason := 'delivery_storm';
        end;
      end
      else
        P^.DeliveryStreak := 0;
      P^.LastDelivery := DeliveryTime;
    end;
    // count the soft fingerprint immediately (still under the lock); the
    // gateway dispatch happens after the lock is released below.
    if SoftReason <> '' then
      SoftSuspectHitLocked(P, ChrName, SoftReason, PlayObj,
        SoftPending, SoftAcc, SoftMac, SoftIP);

    // v1.4.5 每技能锚点: 魔法窗口用 Magic.DB 每技能延迟(dwMagicDelayTime)。
    // 只要 DB 里有延迟(不论大小), 该技能就有权威锚点。
    //
    // v2.1 ExpUs/GuardUs 解耦 + v2.2 冷启动公式收敛:
    //   核心矛盾(用户实测): DB=60ms, 引擎预期=580ms, 正常节奏=291ms,
    //   1.5倍速=194ms, 2倍速=145ms, 3倍速=97ms。
    //   AnchorUs=min(引擎,DB)=60ms → 判定线42ms → 加速全逃脱。
    //   AnchorUs=max(引擎,DB)=580ms → 判定线406ms → 正常291ms被误判!
    //   两个极端都不行——必须把"判定线高度"和"学习环守卫"解耦:
    //
    //   ExpUs(冷启动判定锚点): 控制判定线=70%×ExpUs
    //     需满足: 判定线 > 1.5倍速间隔(194ms), 判定线 < 正常节奏(291ms)
    //     → ExpUs ∈ [277ms, 415ms], 安全点选 290ms
    //     公式: ExpUs = max(DB×4.5, 引擎预期×50%) × 1000
    //     用户场景: max(270, 290) = 290ms → 判定线203ms
    //     正常291>203?  1.5倍194<203?  2倍145<203?  3倍97<203?
    //
    //   GuardUs(学习环守卫锚点): 守卫门槛=GuardUs/2, 控制谁能进学习环
    //     需满足: 守卫门槛 ∈ [加速间隔, 正常间隔] = [194, 291]
    //     公式: GuardUs = 引擎预期 × 95% × 1000 (略低于引擎预期, 给正常边距)
    //     用户场景: GuardUs=551ms → 守卫门槛=276ms
    //     正常291>=276?  1.5倍194<276(被挡)?  2倍145<276(被挡)?
    AnchorUs := ExpectedUs;
    ExpUs := ExpectedUs;       // 默认: 非魔法窗口, ExpUs=引擎预期
    GuardUs := ExpectedUs;     // 默认: 学习环守卫=引擎预期
    HasSkillDelay := False;
    DelayUs := 0;
    if Win = swMagicAttack then
    begin
      P^.LastCastTick := GetTickCount64;  // v1.4.10: 施法状态标记(移动采样屏蔽用)
      DelayUs := Int64(MagicDelayMsLookup(MagicIdx)) * 1000;
      // v2.0.5d: DB延迟锚点按CurSS比例缩放 —— 原DBx4.5无视玩家施法速度加成装备,
      // 等风来CurSS把引擎预期从1200缩到700ms, DB锚点仍停1290ms虚高2倍,
      // 合法773ms节奏掉到904ms判定线下→误报。缩放: DB延迟 × 引擎Base'/Engine基准
      // (同ExpectedUs公式: Base = Engine - Attr*Step, 40%下限/50ms下限)。
      if (DelayUs > 0) and (CurSS <> -999) and (g_EngineSpellMs > 0) then
      begin
        var s_Orig, s_Base: Int64;
        var s_Step, s_Attr: Int64;
        s_Orig := g_EngineSpellMs;      // 引擎魔法基准 未缩放 (ms, 例1200)
        s_Step := g_EngineSpellStep;    // 50 ms/级
        s_Attr := CurSS;                // 当前施法速度属性(正=缩短)
        s_Base := s_Orig;
        if (s_Step > 0) and (s_Attr > 0) then
          s_Base := s_Base - s_Attr * s_Step;
        if s_Base < (s_Orig * 2) div 5 then s_Base := (s_Orig * 2) div 5;  // 下限40%
        if s_Base < 50 then s_Base := 50;
        if s_Orig > 0 then
          DelayUs := (DelayUs * s_Base) div s_Orig;  // 同比例缩放 (μs单位)
        if DelayUs < 50000 then DelayUs := 50000;    // 50ms μs下限, 防穿底判线失效
      end;
      if DelayUs > 0 then
      begin
        HasSkillDelay := True;
        // AnchorUs: 仅DB>引擎时抬高(长CD技能如半月), 否则保持引擎预期
        if DelayUs > AnchorUs then
          AnchorUs := DelayUs;
        // ExpUs冷启动锚点: max(DB×4.5, 引擎预期×50%)
        // 引擎预期×50%≈正常节奏下限, 保证判定线(=70%×ExpUs)恰好能卡1.5倍速
        // DB×4.5: 保证短CD技能(DB=60ms)锚点足够
        ExpUs := DelayUs * 45 div 10;           // DB×4.5 (DelayUs已是μs)
        if Int64(ExpectedUs) * 5 div 10 > ExpUs then
          ExpUs := Int64(ExpectedUs) * 3 div 10; // 引擎预期×50% (ExpectedUs已是μs)
        { v2.0.5修复: 删除多余的ExpUs×1000 —— DelayUs/ExpectedUs本已是μs,
          旧代码把判定锚点放大1000倍(400ms变400秒), 判定线随之变304秒,
          一切正常施法都被判过快, 正常玩家全员误封 }
        // GuardUs守卫锚点: 引擎预期×95%
        // 守卫门槛=GuardUs/2=引擎预期×47.5%≈正常节奏, 给正常玩家几ms边距
        GuardUs := ExpectedUs * 95 div 100;
      end;
    end;

    // ---- 一次性链路诊断: 首个有效采样(确认链路活着 + 锚点数值是否合理) ----
    case Win of
      swMovement, swWalk, swRun:
        if (P^.DiagFlags and DIAG_FIRST_MOVE) = 0 then
        begin
          P^.DiagFlags := P^.DiagFlags or DIAG_FIRST_MOVE;
          WriteDebugLog(Format('[SpeedDiag][移动] 首采样 角色=%s 预期=%dms ' +
            '引擎基准=%dms 步进=%dms/级 敏捷=%d(SP读取%s)',
            [ChrName, Integer(ExpectedUs div 1000), g_EngineMoveMs,
             g_EngineMoveStep, CurSP, IfThen(CurSP >= 0, '成功', '失败')]));
        end;
      swAttack:
        if (P^.DiagFlags and DIAG_FIRST_ATK) = 0 then
        begin
          P^.DiagFlags := P^.DiagFlags or DIAG_FIRST_ATK;
          WriteDebugLog(Format('[SpeedDiag][攻击] 首采样 角色=%s 技能=%d(0=普攻) ' +
            '预期=%dms 引擎基准=%dms 步进=%dms/级 攻速=%d',
            [ChrName, MagicIdx, Integer(ExpectedUs div 1000), g_EngineAttackMs,
             g_EngineAttackStep, CurHS]));
        end;
      swMagicAttack:
        if (P^.DiagFlags and DIAG_FIRST_MAGIC) = 0 then
        begin
          P^.DiagFlags := P^.DiagFlags or DIAG_FIRST_MAGIC;
          WriteDebugLog(Format('[SpeedDiag][魔法] 首采样 角色=%s 技能=%d ' +
            '预期=%dms DB延迟=%dms(%s) 引擎基准=%dms 施法速度属性=%d',
            [ChrName, MagicIdx, Integer(ExpectedUs div 1000),
             Integer(DelayUs div 1000), IfThen(HasSkillDelay, '权威锚点', '无,退回全局'),
             g_EngineSpellMs, CurSS]));
        end;
    end;

    if Win = swMagicAttack then
    begin
      // v2.0 学习环守卫改"自适应基线": v1.4.7 以DB延迟为守卫(锚点50%)——
      // 但DB延迟常远低于真实施法节奏(实测: DB=60ms, 引擎基准=580ms,
      // 实测正常节奏~300ms), 以DB为守卫形同虚设, 加速样本长驱直入污染基线。
      // v2.1 守卫锚点已在上方解耦计算(GuardUs=引擎预期),
      // 此处仅叠加学习中位数抬高守卫(基线建立后阻挡加速样本)。
      if not P^.MagicRings.TryGetValue(MagicIdx, MR) then
        FillChar(MR, SizeOf(MR), 0);
      LearnedMs := 0;
      if MR.Count >= 4 then LearnedMs := RingP25Ms(MR);  // v2.0.5d: 守卫抬高同步用25分位, 慢施法间隙(1290ms)不再拉高GuardUs/2门槛, 快簇(773ms)正常进学习环
      // GuardUs已在上方解耦块赋好初值(引擎预期=580ms), 无需再用AnchorUs覆盖
      if (LearnedMs > 0) and (Int64(LearnedMs) * 1000 > GuardUs) then
        GuardUs := Int64(LearnedMs) * 1000;
      if (MR.Count = 0) or
         (NowUs - MR.Items[(MR.Head + RING_MAX - 1) mod RING_MAX] >= (GuardUs div 2)) then
      begin
        RingAppend(MR, NowUs);
        P^.MagicRings.AddOrSetValue(MagicIdx, MR);
      end;
      // 判定环: 收全部样本。v1.4.2 单环结构的根本缺陷是"要判定的证据恰好
      // 被学习守卫过滤掉"——恒定加速样本进不了环, 批次永远不成立, 检测失明。
      if not P^.JudgeMagicRings.TryGetValue(MagicIdx, JR) then
        FillChar(JR, SizeOf(JR), 0);
      RingAppend(JR, NowUs);
      P^.JudgeMagicRings.AddOrSetValue(MagicIdx, JR);
      // 基线裁决 v2.0 —— 修复"魔法永不触发"的锚点错位:
      //  v1.4.7 取 ExpUs=min(DB,引擎)=60ms -> 判定线42ms, 3倍速施法(~100-250ms)
      //  永远在线上方, 检测失明。DB延迟不是真实节奏约束(它只是技能自身CD,
      //  实际放行节奏由引擎帧时间/施法动作共同决定, 实测~300ms)。
      //  新规则: ExpUs = max(DB锚点, 学习环实测中位数) ——
      //   a) 有干净学习史: 实测中位数(~300)为主导, DB做地板(防基线被拉穿DB);
      //   b) 无学习史(冷启动): DB锚点(有)或引擎基准(无), 与旧行为一致;
      //   c) 无DB且学习环饿死: 判定环稳定(>=64样本)后采用实测节奏(合法快技能),
      //      并报一次软嫌疑交网关聚类。
      if MR.Count >= SKILL_LEARN_MIN then
      begin
        { v2.0.5c: 25分位基线 —— 中位数会被施法间隙慢样本拉高(实测1581 vs 真实780), }
        { 判定线虚高误报; 25分位锚定快节奏簇。地板仍受下方ExpUs下限保护。 }
        LearnedMs := RingP25Ms(MR);
        if (LearnedMs > 0) then
        begin
          { v2.0.8: 学习基线上限=引擎预期x2 — 吸怪/嘲讽类AOE按目标散布回调,
            学习环P25随慢节奏漂移(实测技能1014: P25漂到18.7s判定线13.1s,
            正常混合节奏12.4s被误判66%)。学习只允许在引擎物理上限2倍内抬高
            锚点: 快于此=真实加速; 慢于此=节奏选择, 不判 }
          if Int64(LearnedMs) * 1000 > Int64(ExpectedUs) * 2 then
            LearnedMs := Integer((Int64(ExpectedUs) * 2) div 1000);
          if HasSkillDelay then
          begin
            if Int64(LearnedMs) * 1000 > ExpUs then
              ExpUs := Int64(LearnedMs) * 1000;  // 实测主导, DB地板
          end
          else
            ExpUs := Int64(LearnedMs) * 1000;    // 无DB: 完全信任学习基线
        end;
      end
      else if (not HasSkillDelay) and (JR.Count >= SKILL_FALLBACK_EVIDENCE) then
      begin
        LearnedMs := RingMedianMs(JR);
        if (LearnedMs >= 100) and (Int64(LearnedMs) * 4 >= (AnchorUs div 1000)) then
        begin
          if Int64(LearnedMs) * 1000 > Int64(ExpectedUs) * 2 then
            LearnedMs := Integer((Int64(ExpectedUs) * 2) div 1000);  { v2.0.8: 同学习基线上限 }
          ExpUs := Int64(LearnedMs) * 1000;
          if (Int64(LearnedMs) * 2000 < AnchorUs) and (not P^.FastSkillFlagged) then
          begin
            P^.FastSkillFlagged := True;
            SoftSuspectHitLocked(P, ChrName, 'skill_cadence_below_anchor',
              PlayObj, SoftPending, SoftAcc, SoftMac, SoftIP);
          end;
        end;
      end;
    end
    else if (Win = swAttack) and (MagicIdx > 0) then
    begin
      // 分技能物理攻击: 半月/烈火/攻杀等技能攻击走自己的环,
      // 普攻(MagicIdx=0)仍走全局 swAttack 环。
      // 技能挥砍节奏与普攻名义间隔是两码事(半月带攻速装备 ~130ms 合法),
      // 基线裁决同魔法环: 学习环(干净样本定基线) + 判定环(全部样本出证据)。
      if not P^.AttackRings.TryGetValue(MagicIdx, MR) then
        FillChar(MR, SizeOf(MR), 0);
      if (MR.Count = 0) or
         (NowUs - MR.Items[(MR.Head + RING_MAX - 1) mod RING_MAX] >= (GuardUs div 2)) then
      begin
        RingAppend(MR, NowUs);
        P^.AttackRings.AddOrSetValue(MagicIdx, MR);
      end;
      if not P^.JudgeAttackRings.TryGetValue(MagicIdx, JR) then
        FillChar(JR, SizeOf(JR), 0);
      RingAppend(JR, NowUs);
      P^.JudgeAttackRings.AddOrSetValue(MagicIdx, JR);
      if MR.Count >= SKILL_LEARN_MIN then
      begin
        LearnedMs := RingP25Ms(MR);  // v2.0.5e: 物理技能攻击MR基线升级到25分位, 攻速装备+彻地钉AOE群攻后慢簇(挥砍间隙)不再抬高中位基线判线, 快簇正常锚定
        FloorMs := (Integer(AnchorUs div 1000) * 1) div 4;
        if FloorMs < 100 then FloorMs := 100;
        if (LearnedMs > FloorMs) and (LearnedMs > 0) then
          ExpUs := Int64(LearnedMs) * 1000;
      end
      else if (not HasSkillDelay) and (JR.Count >= SKILL_FALLBACK_EVIDENCE) then
      begin
        LearnedMs := RingP25Ms(JR);  // v2.0.5e: JR fallback同步25分位, 理由同上
        if (LearnedMs >= 100) and (Int64(LearnedMs) * 4 >= (AnchorUs div 1000)) then
        begin
          ExpUs := Int64(LearnedMs) * 1000;
          if (Int64(LearnedMs) * 2000 < AnchorUs) and (not P^.FastSkillFlagged) then
          begin
            P^.FastSkillFlagged := True;
            SoftSuspectHitLocked(P, ChrName, 'skill_cadence_below_anchor',
              PlayObj, SoftPending, SoftAcc, SoftMac, SoftIP);
          end;
        end;
      end;
    end
    else
      RingAppend(P^.Rings[Win], NowUs);

    case Win of
      swMovement, swWalk, swRun: Batch := g_SpeedBatchMove;
      swAttack:      Batch := g_SpeedBatchAttack;
      swSpell, swMagicAttack: Batch := g_SpeedBatchSpell;
    else Batch := 6;
    end;

    // Batch guard: structured (NO Exit) so the flow always reaches the
    // post-lock soft-suspect dispatch even when the batch is not full yet
    // (an Exit here would swallow an already-counted soft-suspect report).
    BatchReady := False;
    if (Win = swMagicAttack) or ((Win = swAttack) and (MagicIdx > 0)) then
    begin
      // 判定批次取自判定环(全部样本)。
      // v1.4.6: DB延迟=权威锚点时批次满即判 —— 旧代码仍要求"学习环>=10 或
      // 判定环>=64", 而恒定加速施法的学习环被50%守卫饿死, 64次施法前完全不
      // 判定, 表现为"魔法链路永不触发"(普攻无此门槛所以能触发)。
      // 无DB锚点仍走"学习基线/稳定证据", 防止误伤合法快技能。
      if (JR.Count >= Batch + WARMUP_COUNT) and
         (HasSkillDelay or (MR.Count >= SKILL_LEARN_MIN) or
          (JR.Count >= SKILL_FALLBACK_EVIDENCE)) then
      begin
        Recent := RingRecent(JR, Batch + 1);
        BatchReady := True;
      end;
    end
    else
    begin
      if RingCount(P^.Rings[Win]) >= Batch + WARMUP_COUNT then
      begin
        Recent := RingRecent(P^.Rings[Win], Batch + 1);
        BatchReady := True;
      end
      else if RingCount(P^.Rings[Win]) >= FASTJUDGE_MIN + 1 then
      begin
        { v1.4.8 A方案·恒定加速快判通道: 批次未满但已有>=FASTJUDGE_MIN个间隔,
          且"全部"间隔都低于判定线(100%过快)时提前判定 —— 恒定加速首抓从
          "攒满批次"提前到6个样本, 正常玩法6连快不可能出现(网络抖动/追帧
          刷写总伴随>=1个正常间隔), 误报风险极低。判定线下移用最近间隔,
          快判线用通用地板(不经移动学习基线上调, 保持通道独立)。 }
        Recent := RingRecent(P^.Rings[Win], FASTJUDGE_MIN + 1);
        BatchReady := True;
      end;
    end;

    if BatchReady then
    begin
    N := Length(Recent);
    SetLength(Deltas, N - 1);
    for I := 1 to N - 1 do
      Deltas[I - 1] := Recent[I] - Recent[I - 1];

    // P2-4: dynamic tolerance. The first 10 minutes of a session are judged
    // stricter (-2); a 2h+ session without any anomaly is judged more
    // leniently (+2). Keeps veterans from tripping over normal jitter.
    EffTol := g_SpeedTolerance;
    if P^.LogonMs > 0 then
    begin
      if (NowTick - P^.LogonMs) < 600000 then
      begin
        if EffTol > 3 then Dec(EffTol, 2) else EffTol := 1;
      end
      else if ((NowTick - P^.LogonMs) > 7200000) and (Length(P^.Anomalies) = 0) then
      begin
        if EffTol < 9 then Inc(EffTol, 2) else EffTol := 10;
      end;
    end;

    // P1-9 unified judging v4 for ALL windows:
    // a) drop same-tick echoes (< 50ms apart) - multi-hit attacks and
    //    catch-up flushes produce them; they are not real actions
    // b) sustained rate = span over remaining timestamps (burst-immune)
    // c) threshold = 40% absolute floor of expected; movement may
    //    escalate to 60% of the learned quick pace (25th percentile of
    //    deltas in [floor, 3s]). Learning never sees sub-floor or
    //    idle-gap deltas, so a speedhack cannot drag its baseline down
    //    and standing still cannot inflate it.
    SetLength(Accepted, 0);
    LastUs := -1;
    for I := 0 to N - 1 do
    begin
      if (LastUs < 0) or (Recent[I] - LastUs >= 50000) then
      begin
        SetLength(Accepted, Length(Accepted) + 1);
        Accepted[High(Accepted)] := Recent[I];
        LastUs := Recent[I];
      end;
    end;
    { v1.4.1 宽容度接入判定线(修复: P1-9重写后宽容度曾失效):
      地板% = 40 ? (宽容度?5)×4 —— 宽容度越高判定线越低越宽松;
      1=最严(56%), 5=标准(40%), 10=最松(钳到25%)。钳制[25,55]。
      动态修正(登录10分钟内EffTol?2更严 / 2小时无异常+2更松)随之真实生效。 }
    FloorPct := 40 - (EffTol - 5) * 4;
    if FloorPct > 55 then FloorPct := 55;
    if FloorPct < 25 then FloorPct := 25;
    MinDeltaUs := (ExpUs * FloorPct) div 100;
    { v1.4.7 魔法DB锚点收紧: 施法CD(dwMagicDelayTime)由引擎在服务端强制,
      合法玩家相邻同技能施法间隔必然>=CD —— 与移动/普攻不同, 施法节奏
      不存在网络抖动压缩。通用40%地板对CD锚点过松: 2倍速施法(间隔=50%CD)
      恰好从40%地板下漏过。DB锚点技能判定线收紧到70%(按宽容度映射50..80),
      可稳定检出1.43倍以上施法加速。无DB锚点技能(瞬发/半月类)维持通用地板。 }
    if (Win = swMagicAttack) and HasSkillDelay then
    begin
      FloorPct := 70 - (EffTol - 5) * 3;
      if FloorPct > 80 then FloorPct := 80;
      if FloorPct < 50 then FloorPct := 50;
      MinDeltaUs := (ExpUs * FloorPct) div 100;
    end;
    { v1.4.9 移动判定线收紧: 通用40%地板对移动过松 —— 预期350ms时判定线仅
      168ms, 恒定2x加速(间隔175ms)恰好在线上方逃脱, 表现为"跑半天不触发"。
      移动与施法同为引擎节拍控制(合法客户端不存在亚节拍移动), 收紧到70%
      (宽容度映射50..70; 上限70%=245ms低于实测合法跑速262ms=预期的75%,
      不误报)。 }
    if Win in [swMovement, swWalk, swRun] then
    begin
      FloorPct := 70 - (EffTol - 5) * 4;
      if FloorPct > 70 then FloorPct := 70;
      if FloorPct < 50 then FloorPct := 50;
      MinDeltaUs := (ExpUs * FloorPct) div 100;
    end;
    { v2.1 攻击判定线收紧: 与移动/施法同理, 攻击节奏由引擎节拍强制
      (合法客户端不存在亚节拍攻击)。通用40%地板对攻击过松: 2倍速攻击
      (间隔=50%预期)恰好从40%地板(200ms)下漏过, 收紧到70%可稳定检出
      1.43倍以上攻击加速。物理技能攻击(半月/烈火)分技能环已走学习基线,
      此处 swAttack 包含普攻(MagicIdx=0)和未单独建环的技能攻击。 }
    if Win = swAttack then
    begin
      FloorPct := 70 - (EffTol - 5) * 4;
      if FloorPct > 70 then FloorPct := 70;
      if FloorPct < 50 then FloorPct := 50;
      MinDeltaUs := (ExpUs * FloorPct) div 100;
      { v2.0.5c 普攻学习基线(25分位, 与移动窗口同款机制): 实测各玩家真实
        出刀节奏差异极大(489~2398ms)且与引擎名义基准(500ms)偏差不小,
        按名义值判会误报快节奏玩家。学习地板=引擎基准25%: 正常节奏(>=125ms)
        能进学习环自适应, 真加速样本(<地板)进不了学习环无法拖低基线。
        学习基线只允许"低于名义判定线"时下拉(快节奏玩家), 不上抬(慢玩家
        维持名义判定线, 防慢样本放水)。 }
      if RingCount(P^.Rings[swAttack]) >= 30 then
      begin
        LearnedMs := RingP25Ms(P^.Rings[swAttack]);
        FloorMs := (Integer(ExpUs div 1000) * 1) div 4;
        if FloorMs < 100 then FloorMs := 100;
        if (LearnedMs >= FloorMs) and (Int64(LearnedMs) * (FloorPct + 20) div 100 * 1000 < MinDeltaUs) then
        begin
          MinDeltaUs := (Int64(LearnedMs) * (FloorPct + 20)) div 100 * 1000;
          if (P^.DiagFlags and DIAG_ATK_LEARN) = 0 then
          begin
            P^.DiagFlags := P^.DiagFlags or DIAG_ATK_LEARN;
            WriteDebugLog(Format('[SpeedDiag][攻击] 学习基线启用 角色=%s 实测25分位=%dms 判定线=%dms(原%dms)',
              [ChrName, LearnedMs, Integer(MinDeltaUs div 1000), Integer((ExpUs * FloorPct) div 100 div 1000)]));
          end;
        end;
      end;
    end;
    if Win in [swMovement, swWalk, swRun] then
    begin
      if RingCount(P^.Rings[swMovement]) >= 30 then
      begin
        LearnTs := RingRecent(P^.Rings[swMovement], RingCount(P^.Rings[swMovement]));
        LearnCnt := 0;
        SetLength(LearnVals, Length(LearnTs) - 1);
        for I := 1 to Length(LearnTs) - 1 do
        begin
          // only plausibly-moving deltas: at/above the floor, below idle gaps
          if (LearnTs[I] - LearnTs[I - 1] >= MinDeltaUs) and
             (LearnTs[I] - LearnTs[I - 1] <= 3000000) then
          begin
            LearnVals[LearnCnt] := LearnTs[I] - LearnTs[I - 1];
            Inc(LearnCnt);
          end;
        end;
        if LearnCnt >= 20 then
        begin
          SetLength(LearnVals, LearnCnt);
          SortIA(LearnVals);
          // 25th percentile = the player's typical QUICK pace
          // 基线% = 地板% + 20 (保持基线略松于地板; 默认 40+20=60% 与旧版一致)
          LearnedMs := Integer(LearnVals[LearnCnt div 4] div 1000);
          if (Int64(LearnedMs) * (FloorPct + 20)) div 100 * 1000 > MinDeltaUs then
          begin
            MinDeltaUs := (Int64(LearnedMs) * (FloorPct + 20)) div 100 * 1000;
            LearnActive := True;
          end;
        end;
      end;
    end;
    if Length(Accepted) >= 3 then
    begin
      { v1.4.1 占比恢复真实统计: Accepted邻差中低于判定线的连续比例(0-100)。
        持续加速占比高必报; 偶发抖动占比低不报(较旧的纯跨度判定更抗误报) }
      FastCnt := 0;
      MinDUs := 0; MaxDUs := 0;
      for I := 1 to High(Accepted) do
      begin
        GapUs := Accepted[I] - Accepted[I - 1];
        if GapUs < MinDeltaUs then Inc(FastCnt);
        if (MinDUs = 0) or (GapUs < MinDUs) then MinDUs := GapUs;
        if GapUs > MaxDUs then MaxDUs := GapUs;
      end;
      FastRatioPct := (FastCnt * 100) div High(Accepted);
      SpanAvgUs := (Accepted[High(Accepted)] - Accepted[0]) div
        (Length(Accepted) - 1);
      { v2.4 双判据取交集: 均值怕大间隔稀释(加速+卡顿 -> 漏报), 中位数怕
        走走停停(快簇过半 -> 误报) —— 两个统计量同时破线才判。恒定加速
        无论怎么混都同时过线; 单一统计假象(回声残留/停顿混合/走停混合)
        很难同时骗过两者, 误报面收窄。中位数取偶数上中位(对玩家宽容)。 }
      SetLength(GapVals, High(Accepted));
      for I := 1 to High(Accepted) do
        GapVals[I - 1] := Accepted[I] - Accepted[I - 1];
      SortIA(GapVals);
      MedUs := GapVals[Length(GapVals) div 2];
      Viol := (FastRatioPct >= g_SpeedReqFastRatioPct) and
        (SpanAvgUs < MinDeltaUs) and (MedUs < MinDeltaUs);
      { v2.0.8: 离散度门禁 — 批次内最大/最小间隔比>4=节奏不规律(AOE散布回调
        混合真实重铺), 与基线比较无统计意义; 真实加速=紧密一致的短间隔簇
        (比值约1.2~2)。实测技能1014: D=1545~45839ms(29倍)混排被误判 }
      if (MinDUs > 0) and (MaxDUs > MinDUs * 4) then
      begin
        if Viol then
          WriteDebugLog(Format('[SpeedDiag][离散度] 角色=%s 批次间隔%d~%dms(%d倍) 跳过判定(节奏不规律)',
            [ChrName, Integer(MinDUs div 1000), Integer(MaxDUs div 1000),
             Integer(MaxDUs div MinDUs)]));
        Viol := False;
      end;
      { v1.4.8 A方案: 快判批次(样本数<批次+1=未满批)要求100%过快才成立;
        满批批次维持原双条件。快判通道只提前"全过快"的判定,
        部分过快的批次等攒满再按原逻辑判, 不引入新误报面。 }
      if (N > 0) and (N - 1 < Batch) then
        Viol := Viol and (FastRatioPct = 100);
      P^.BurstStreak := 0;
    end
    else
    begin
      SpanAvgUs := (Recent[N - 1] - Recent[0]) div (N - 1);
      if (Win in [swMovement, swWalk, swRun]) and (Length(Accepted) <= 1) and (N >= 4) then
      begin
        { v1.4.8 B方案: 爆发路径降为1批即判(原需连续2批)。
          本分支的前提已极严: 整批判定环内全部是<50ms密集回声(Accepted<=1),
          正常玩法/网络抖动不可能整批同tick —— 洪流型加速(消息洪流注入
          同一引擎tick)首抓提前一个批次。 }
        Inc(P^.BurstStreak);
        FastRatioPct := 100;
        Viol := True;
      end
      else
      begin
        FastRatioPct := 0;
        Viol := False;
      end;
    end;
    TrimmedMeanMs := Integer(SpanAvgUs div 1000);

    // ---- 一次性判定诊断: 首次批次判定的关键量(定位"为何不违规") ----
    case Win of
      swMovement, swWalk, swRun:
        if (P^.DiagFlags and DIAG_JUDGE_MOVE) = 0 then
        begin
          P^.DiagFlags := P^.DiagFlags or DIAG_JUDGE_MOVE;
          WriteDebugLog(Format('[SpeedDiag][移动] 首判定 角色=%s 批次=%d 环样本=%d ' +
            '判定线=%dms(预期%dms) 截尾均值=%dms 过快占比=%d%%(需%d%%) 学习基线=%s 违规=%s',
            [ChrName, Batch, RingCount(P^.Rings[swMovement]),
             Integer(MinDeltaUs div 1000), Integer(ExpUs div 1000), TrimmedMeanMs,
             FastRatioPct, g_SpeedReqFastRatioPct,
             IfThen(LearnActive, '已启用', '未启用'), BoolToStr(Viol, True)]));
        end;
      swAttack:
        if (P^.DiagFlags and DIAG_JUDGE_ATK) = 0 then
        begin
          P^.DiagFlags := P^.DiagFlags or DIAG_JUDGE_ATK;
          WriteDebugLog(Format('[SpeedDiag][攻击] 首判定 角色=%s 技能=%d(0=普攻) ' +
            '批次=%d 判定线=%dms(预期%dms) 截尾均值=%dms 过快占比=%d%%(需%d%%) 违规=%s',
            [ChrName, MagicIdx, Batch, Integer(MinDeltaUs div 1000),
             Integer(ExpUs div 1000), TrimmedMeanMs, FastRatioPct,
             g_SpeedReqFastRatioPct, BoolToStr(Viol, True)]));
        end;
      swMagicAttack:
        if (P^.DiagFlags and DIAG_JUDGE_MAGIC) = 0 then
        begin
          P^.DiagFlags := P^.DiagFlags or DIAG_JUDGE_MAGIC;
          WriteDebugLog(Format('[SpeedDiag][魔法] 首判定 角色=%s 技能=%d 批次=%d ' +
            '学习环=%d 判定环=%d DB锚点=%s(%dms) 判定线=%dms(预期%dms) ' +
            '截尾均值=%dms 过快占比=%d%%(需%d%%) 违规=%s',
            [ChrName, MagicIdx, Batch, MR.Count, JR.Count,
             IfThen(HasSkillDelay, '有', '无'), Integer(DelayUs div 1000),
             Integer(MinDeltaUs div 1000), Integer(ExpUs div 1000), TrimmedMeanMs,
             FastRatioPct, g_SpeedReqFastRatioPct, BoolToStr(Viol, True)]));
        end;
    end;

    // Hard-violation bookkeeping. Soft evidence was already counted above
    // (delivery detector), so every skip below stays soft-safe. The early
    // exits are gone: the flow must reach the post-lock dispatch section.
    if Viol then
    begin
      CoolEnd := P^.LastReportTick + 1500;
      { 同窗口风暴守卫: v1.4.11 测试模式 —— 原同窗口5s抑制改为1.5s,
        与处置后短冷却同口径, 持续加速可实时重复触发 }
      if not ((NowTick < CoolEnd) and (P^.LastReportWin = Win)) then
      begin
        // Sliding window accumulation: append one anomaly
        TrackerCleanupExpired(P);
        SetLength(P^.Anomalies, Length(P^.Anomalies) + 1);
        P^.Anomalies[High(P^.Anomalies)].TickMs := NowTick;
        P^.Anomalies[High(P^.Anomalies)].Window := Win;

        if TrackerCountAnomalies(P) >= g_SpeedThreshold then
        begin
          // Threshold reached -> mark this report timestamp + fill identity fields
          P^.LastReportTick := NowTick;
    P^.LastReportWin  := Win;
    if P^.Account     = '' then P^.Account     := SafeGetAccount(PlayObj);
    if P^.MachineCode = '' then P^.MachineCode := SafeGetMachineID(PlayObj);
    if P^.IP          = '' then P^.IP          := SafeGetIP(PlayObj);
    Account := P^.Account;
    Machine := P^.MachineCode;
    IP      := P^.IP;

    Detail := Format('窗口=%s 过快占比=%d%% 截尾均值=%dms 玩家预期=%dms 归一化=%d%% 5分钟异常数=%d 宽容度=%d 阈值=%d',
      [WindowToChinese(Win), FastRatioPct, TrimmedMeanMs, Integer(ExpUs div 1000),
       Integer((Int64(TrimmedMeanMs) * 100) div (ExpUs div 1000)),  // 归一化: 实测/玩家预期
       TrackerCountAnomalies(P), g_SpeedTolerance, g_SpeedThreshold]);
    if (Win = swMagicAttack) or ((Win = swAttack) and (MagicIdx > 0)) then
    begin
      Detail := Format('[技能%d] ', [MagicIdx]) + Detail;
      // 诊断: 锚点来源(DB延迟/全局基准), 便于排查误判与漏判
      if HasSkillDelay then
        Detail := Detail + Format(' DB延迟=%dms', [DelayUs div 1000])
      else
        Detail := Detail + Format(' 锚点=全局%dms', [AnchorUs div 1000]);
    end;
    // Diagnostic: append speed attributes for movement violations
    if Win in [swMovement, swWalk, swRun] then
      Detail := Detail + Format(' SP=%d Step=%d Base=%d', [CurSP, g_EngineMoveStep, g_EngineMoveMs]);
    // P1-7 raw-delta diagnostic: dump the actual inter-message deltas (ms)
    // so false positives can be traced to burst vs real speed.
    Detail := Detail + ' D=';
    for I := 0 to Length(Deltas) - 1 do
      Detail := Detail + IntToStr(Integer(Deltas[I] div 1000)) + ',';
          HardReport := True;
        end;  // threshold reached
      end;  // storm guard passed
    end;  // Viol
    end;  // batch ready
  finally
    LeaveCriticalSection(g_TrackerLock);
  end;

  // Local logging (OUTSIDE the lock so IO never blocks other threads)
  // Soft-suspect dispatch: runs even without a hard violation, because soft
  // fingerprints exist exactly for the hacks that never trip the statistics.
  if SoftPending then
  begin
    WriteDebugLog('[Speed] soft suspect: character=' + ChrName + ' reason=' + SoftReason);
    if (g_SpeedNotifyMode = 1) and g_SpeedEnabled then
      QueueSpeedReport(ChrName, 'suspect', 'soft=' + SoftReason,
        SoftAcc, SoftMac, SoftIP, 'speed_soft_suspect');
  end;

  // No hard report (no violation / storm guard / below threshold): done.
  if not HardReport then Exit;

  { v1.4.9: 处置路径(日志/推送/动作/安全网)提取为公共过程,
    与 MoveThroughputSample 的吞吐硬违规共用 }
  ExecuteSpeedPunishment(ChrName, PlayObj, Win, Detail, Account, Machine, IP);
end;

{ =========================================================================== }
{                         7 engine Hook implementations                         }
{ =========================================================================== }

{ 惩罚动作中文名(启动日志显示用) }
function SpeedActionCn: string;
begin
  case g_SpeedAction of
    0: Result := '警告';
    1: Result := '踢下线';
    2: Result := '封号';
    3: Result := '封号+机器码';
    4: Result := '仅记录';
  else
    Result := '无';
  end;
end;

procedure HookEngineStartComplete();
begin
  // Engine start complete -> load speed config (!Setup.txt is now readable)
  try
    LoadSpeedConfig;
    LoadEngineSpeedConfig;  // Read engine's actual speed settings from !Setup.txt
    g_MagicDelayMs.Clear;  // 技能列表随引擎启动加载, 延迟缓存重新惰性填充

    // 关键: 未授权时强制关闭封速模块, 防止日志和界面矛盾
    if not g_IsAuthOK then g_SpeedEnabled := False;

    // 授权验证 (版本文件) 未通过也要关闭
    if not g_VersionFileOK then g_SpeedEnabled := False;

    // ---- 统一启动 BOX 输出 ----
    if g_IsAuthOK then
    begin
      M2Log('============================================', False);
      M2Log('  【授权】通过       到期: ' + g_CDKExpireTime, False);
      M2Log('  【封挂】' + IfThen(g_AcEnabled, '已开启', '已关闭') + IfThen(g_SpeedEnabled, '  (封速独立运行)', ''), False);
      M2Log('  【封速】' + IfThen(g_SpeedEnabled, '已开启', '已关闭')
        + '       宽容度=' + IntToStr(g_SpeedTolerance)
        + '  阈值=' + IntToStr(g_SpeedThreshold)
        + '  动作=' + SpeedActionCn, False);
      M2Log('  【引擎】移动=' + IntToStr(g_EngineMoveMs) + 'ms '
        + '攻击=' + IntToStr(g_EngineAttackMs) + 'ms '
        + '魔法=' + IntToStr(g_EngineSpellMs) + 'ms', False);
      M2Log('  【机器码】' + g_MachineCode, False);
      M2Log('============================================', False);
    end
    else
    begin
      M2Log('============================================', False);
      if not g_VersionFileOK then
      begin
        M2Log('  【授权环境】验证失败, 请联系管理员', True);
      end
      else
      begin
        M2Log('  【授权】未激活, 所有功能已锁定', True);
        M2Log('  请点击菜单 -> 版本授权 输入激活码', False);
      end;
      M2Log('  【机器码】' + g_MachineCode, False);
      M2Log('============================================', False);
      // 未激活时直接弹窗告知用户
      if not g_VersionFileOK then
      begin
        MessageBox(0,
          PChar('授权环境验证失败（缺少或版本文件被替换）'#13#10
              + '请联系管理员获取正确的授权文件'#13#10#13#10
              + '机器码: ' + g_MachineCode),
          'CDK 授权插件 - 错误', MB_ICONERROR or MB_OK or MB_TOPMOST or MB_SYSTEMMODAL);
      end
      else
      begin
        MessageBox(0,
          PChar('CDK 插件未激活，所有功能已锁定'#13#10#13#10
              + '请点击 M2 菜单 -> 版本授权 输入激活码'#13#10#13#10
              + '机器码: ' + g_MachineCode),
          'CDK 授权插件 - 未激活', MB_ICONWARNING or MB_OK or MB_TOPMOST or MB_SYSTEMMODAL);
      end;
    end;
  except
    on E: Exception do
      WriteDebugLog('[Speed] HookEngineStartComplete error: ' + E.Message);
  end;
end;

procedure HookPlayerLogin4(PlayObject: _TPlayObject);
var
  Chr, Account, Machine, IPAddr: string; P: PPlayerTracker; Key: string;
begin
  if not g_SpeedEnabled or not g_IsAuthOK then Exit;  // 封速独立于封挂总开关(g_AcEnabled)
  Chr     := SafeGetName(_TBaseObject(PlayObject));
  Account := SafeGetAccount(PlayObject);
  if Chr = '' then Exit;

  // GM accounts (permission > 0) and whitelisted accounts are never sampled.
  if SafeGetPermission(_TBaseObject(PlayObject)) > 0 then Exit;
  if (Account <> '') and g_SpeedWhitelist.ContainsKey(LowerCase(Account)) then Exit;

  { v2.0: 引擎跨DLL回调(SafeGet*)移到锁外预取 —— 旧版在g_TrackerLock内
    调引擎回调, 理论死锁(引擎内部若持锁重入)+锁持有时间放大 }
  Machine  := SafeGetMachineID(PlayObject);
  IPAddr   := SafeGetIP(PlayObject);

  EnterCriticalSection(g_TrackerLock);
  try
    Key := LowerCase(Chr);
    if g_Trackers.TryGetValue(Key, P) then
    begin
      // Re-login detected -> reset all ring buffers, anomaly list & timers.
      FillChar(P^.Rings, SizeOf(P^.Rings), 0);
      FreeAndNil(P^.MagicRings);
      P^.MagicRings := TDictionary<Integer, TRingBuf>.Create;  // 重登: 分技能基准重新学习
      SetLength(P^.Anomalies, 0);
      P^.LogonMs := GetTickCount64;
      P^.LastReportTick := 0;
      P^.SessionID := Integer(P^.LogonMs mod MAXINT);
      P^.LastDelivery := 0;
      P^.DeliveryStreak := 0;
      P^.AtkDistViol := 0;
      P^.SpellStartUs := 0;
      P^.SpellStartIdx := -1;
      P^.SoftSuspectCount := 0;
      P^.SoftWindowTick := 0;
      P^.LastSpellSpeed := -999;
      FreeAndNil(P^.CastGapRings);
      P^.CastGapRings := TDictionary<Integer, TRingBuf>.Create;
      FreeAndNil(P^.AttackRings);
      P^.AttackRings := TDictionary<Integer, TRingBuf>.Create;  // 重登: 分技能攻击基准重新学习
      FreeAndNil(P^.JudgeMagicRings);
      P^.JudgeMagicRings := TDictionary<Integer, TRingBuf>.Create;
      FreeAndNil(P^.JudgeAttackRings);
      P^.JudgeAttackRings := TDictionary<Integer, TRingBuf>.Create;
      P^.FastSkillFlagged := False;
      P^.LastMagicSampleUs := 0;
      P^.DiagFlags := 0;  // 重登=新会话, 诊断日志重新放开一次
      P^.LastMsgX := -1;
      P^.LastMsgY := -1;
      P^.HaveLastMsg := False;
      P^.MoveCellsAccum := 0;
      P^.MoveCellsStartUs := 0;
      P^.LastMoveMsgUs := 0;
      P^.ThroughputStrikes := 0;
      P^.LastThroughputTick := 0;
      P^.LastCastTick := 0;
      P^.LastPosX := -1;
      P^.LastPosY := -1;
      P^.HaveLastPos := False;
    end
    else
    begin
      P := NewTracker(Chr);
      P^.Account     := Account;
      P^.MachineCode := Machine;
      P^.IP          := IPAddr;
      g_Trackers.Add(Key, P);
    end;
  finally
    LeaveCriticalSection(g_TrackerLock);
  end;
end;

procedure HookPlayerFree(PlayObject: _TPlayObject);
var
  Chr, Key: string; P: PPlayerTracker;
begin
  Chr := SafeGetName(_TBaseObject(PlayObject));
  if Chr = '' then Exit;
  EnterCriticalSection(g_TrackerLock);
  try
    Key := LowerCase(Chr);
    if g_Trackers.TryGetValue(Key, P) then
    begin
      g_Trackers.Remove(Key);
      FreeTracker(P);
    end;
  finally
    LeaveCriticalSection(g_TrackerLock);
  end;
end;

procedure HookPlayerRun(PlayObject: _TPlayObject);
var
  Chr: string; NowUs: Int64; MyX, MyY, Jmp: Integer;
  P: PPlayerTracker; Key: string;
  DoSample: Boolean;
  LocalAccount, LocalMachine, LocalIP: string;
begin
  { v2.0 移动采样重构为"位置差分": 每引擎tick比对玩家当前坐标, 坐标变化
    = 真实完成一步, 记QPC时间戳进移动环。
    消息层采样的结构性矛盾(位移过滤上界/下界之争、转身消息、施法污染、
    加速消息被引擎预同步后坐标差归零被拒收、服务器排队冲刷)全部绕开 ——
    位置是引擎结算后的最终事实, 不依赖消息语义。
    - 站立不动坐标不变 -> 零样本, 旧"每tick无条件采样"的站立误杀不存在;
    - 洪流型加速 -> 同tick多次坐标变化, 环内同tick时间戳由回声清洗+爆发路径接管;
    - 施法自动走位以施法节奏污染移动环(v1.4.10实测) -> 施法后2秒内抑制;
    - 传送/坐标纠正(>4格跳变) -> 跳过采样不产生假间隔;
    - 30s登录宽限/白名单/异常升级等PushSample内部机制全部沿用。 }
  if not g_SpeedEnabled or not g_IsAuthOK then Exit;
  SyncClientWhitelistToGateway(False);
  Chr := SafeGetName(_TBaseObject(PlayObject));
  if Chr = '' then Exit;
  if SafeIsDummy(_TBaseObject(PlayObject)) then Exit;
  if SafeGetPermission(_TBaseObject(PlayObject)) > 0 then Exit;
  MyX := SafeGetCurrX(_TBaseObject(PlayObject));
  MyY := SafeGetCurrY(_TBaseObject(PlayObject));
  if (MyX < 0) or (MyY < 0) then Exit;
  NowUs := QpcNowUs;
  DoSample := False;
  Key := LowerCase(Chr);
  { v2.0: 引擎跨DLL回调移到锁外预取(首建tracker时填字段用;
    旧版锁内调SafeGet*有理论死锁风险) —— 每tick三个快速字段读取,
    相比锁内回调的死锁风险与锁持有时间放大是值得的 }
  LocalAccount := SafeGetAccount(PlayObject);
  LocalMachine := SafeGetMachineID(PlayObject);
  LocalIP       := SafeGetIP(PlayObject);
  EnterCriticalSection(g_TrackerLock);
  try
    if not g_Trackers.TryGetValue(Key, P) then
    begin
      P := NewTracker(Chr);
      P^.Account     := LocalAccount;
      P^.MachineCode := LocalMachine;
      P^.IP          := LocalIP;
      g_Trackers.Add(Key, P);
    end;
    if (P^.Account <> '') and (g_SpeedWhitelist.Count > 0) and
       g_SpeedWhitelist.ContainsKey(LowerCase(P^.Account)) then
    begin
      // 白名单: 只更新坐标基准, 不采样
    end
    else if P^.HaveLastPos then
    begin
      if (MyX <> P^.LastPosX) or (MyY <> P^.LastPosY) then
      begin
        Jmp := Abs(MyX - P^.LastPosX);
        if Abs(MyY - P^.LastPosY) > Jmp then Jmp := Abs(MyY - P^.LastPosY);
        if Jmp > 4 then
        begin
          // 传送/坐标纠正: 不采样(避免假间隔), 吞吐窗口由内部>4格守卫自行重开
        end
        else if (P^.LastCastTick > 0) and
                (GetTickCount64 - P^.LastCastTick < 2000) then
        begin
          // 施法中自动走位: 施法节奏归魔法窗口管, 不进移动环
        end
        else
          DoSample := True;  // 真实一步: 走路/跑步
      end;
    end;
    P^.LastPosX := MyX;
    P^.LastPosY := MyY;
    P^.HaveLastPos := True;
  finally
    LeaveCriticalSection(g_TrackerLock);
  end;
  if not DoSample then Exit;
  PushSample(Chr, swMovement, NowUs,
    PlayerExpectedUs(swMovement, _TBaseObject(PlayObject)), PlayObject, 5, 0, 0);
  // 位移吞吐校验(格/墙钟): 用结算后真实坐标, 不受消息目标坐标偏差影响
  MoveThroughputSample(Chr, PlayObject, MyX, MyY, NowUs);
end;

procedure HookPlayerProcessMsgBegin(PlayObject: _TPlayObject;
    wIdent: Word; wParam: Integer; nParam1, nParam2, nParam3: NativeInt;
    MsgObject: _TObject; dwDeliveryTime: LongWord;
    pMsg: PAnsiChar; var boReturn: BOOL);
var
  Chr: string; NowUs: Int64; MyX, MyY: Integer;
begin
  boReturn := False;  // never intercept messages; only passively sample timings.
  if not g_SpeedEnabled or not g_IsAuthOK then Exit;  // 封速独立于封挂总开关(g_AcEnabled)
  Chr := SafeGetName(_TBaseObject(PlayObject));
  if Chr = '' then Exit;
  if SafeIsDummy(_TBaseObject(PlayObject)) then Exit;
  if SafeGetPermission(_TBaseObject(PlayObject)) > 0 then Exit;
  if not g_SpeedDiagAnyMsg then
  begin
    g_SpeedDiagAnyMsg := True;
    WriteDebugLog('[SpeedDiag][消息钩子] 首条消息 wIdent=' + IntToStr(wIdent)
      + ' 角色=' + Chr + ' (钩子已连通)');
  end;
  NowUs := QpcNowUs;
  case wIdent of
    // GEE 实测: 20002=走(1格/步), 20004=跑(2格/步), p1/p2=目标坐标
    // 注意: 战斗中该消息也会为"攻击目标的移动"触发(p1/p2=怪物坐标),
    // 必须校验消息坐标与玩家坐标一致才算玩家自己的移动, 否则怪物移动会污染窗口
    ID_WALK, ID_RUN:
      begin
        MyX := SafeGetCurrX(_TBaseObject(PlayObject));
        MyY := SafeGetCurrY(_TBaseObject(PlayObject));
        if not g_SpeedDiagWalkMsg then
        begin
          g_SpeedDiagWalkMsg := True;
          WriteDebugLog(Format('[SpeedDiag][移动消息] 首条 角色=%s wIdent=%d ' +
            '目标=(%d,%d) 玩家=(%d,%d) 位移过滤=%s',
            [Chr, wIdent, Integer(nParam1), Integer(nParam2), MyX, MyY,
             IfThen((Abs(MyX - Integer(nParam1)) >= 1) or
               (Abs(MyY - Integer(nParam2)) >= 1), '通过', '拒收')]));
        end;
        // p1/p2 是本条消息的目标坐标。
        // v2.0: 移动采样已整体迁至 HookPlayerRun 位置差分 —— 消息层的
        // 位移过滤存在解不开的结构性矛盾(上界/下界之争、施法污染、加速
        // 消息被引擎预同步后坐标差归零被拒收), 位置是引擎结算后的最终
        // 事实。此处仅保留首条消息诊断(钩子连通性排查用)。
      end;
    ID_SPELL_START, ID_SPELL_END:
      // P1-2: pair cast start/end messages; a cast gap far below the skill's
      // own learned baseline is a cast-speed hack fingerprint (soft suspect).
      SpellMsgSample(Chr, PlayObject, wIdent, nParam1, NowUs);
  end;
end;

procedure HookBaseObjectAttack(BaseObject: _TBaseObject;
    Target: _TBaseObject; MagicIdx: Integer; var nPower: Integer);
var
  Chr: string; NowUs: Int64; Lvl: Integer;
begin
  if not g_SpeedEnabled or not g_IsAuthOK then Exit;  // 封速独立于封挂总开关(g_AcEnabled)
  Chr := SafeGetName(BaseObject);
  if Chr = '' then Exit;
  if SafeGetRace(BaseObject) <> 0 then Exit;  // 只采样玩家(RaceServer=0), 排除怪物
  if SafeIsDummy(BaseObject) then Exit;
  if SafeGetPermission(BaseObject) > 0 then Exit;
  NowUs := QpcNowUs;
  Lvl := 5;
  // MagicIdx>0 = 技能攻击(半月/烈火/攻杀等), 走分技能学习环;
  // MagicIdx=0 = 普攻, 走全局 swAttack 环
  PushSample(Chr, swAttack, NowUs, PlayerExpectedUs(swAttack, BaseObject),
    _TPlayObject(BaseObject), Lvl, MagicIdx, 0, Target);
  // P1-1: attack spatial consistency. Melee reach is ~2 cells; three
  // consecutive attacks against a target farther than 3 cells are a
  // teleport-attack / stand-still-swing fingerprint (soft suspect).
  if AttackRangeViolated(Chr, BaseObject, Target) then
    SoftSuspectHit(Chr, 'attack_out_of_range', _TPlayObject(BaseObject));
end;

procedure HookBaseObjectMagicAttack(BaseObject: _TBaseObject;
    Target: _TBaseObject; MagicIdx: Integer; var nPower: Integer);
var
  Chr: string; NowUs: Int64; Lvl: Integer;
begin
  if not g_SpeedEnabled or not g_IsAuthOK then Exit;  // 封速独立于封挂总开关(g_AcEnabled)
  Chr := SafeGetName(BaseObject);
  if Chr = '' then Exit;
  if SafeGetRace(BaseObject) <> 0 then Exit;  // 只采样玩家(RaceServer=0), 排除怪物
  if SafeIsDummy(BaseObject) then Exit;
  if SafeGetPermission(BaseObject) > 0 then Exit;
  if not g_SpeedDiagMagicHook then
  begin
    g_SpeedDiagMagicHook := True;
    WriteDebugLog('[SpeedDiag][魔法钩子] 首次触发 角色=' + Chr
      + ' MagicIdx=' + IntToStr(MagicIdx) + ' (钩子已连通)');
  end;
  NowUs := QpcNowUs;
  Lvl := 5;
  // Patch: an invalid MagicIdx (<= 0) reaching the magic-attack hook means
  // the engine skill check was bypassed (forced-magic-call hack). Report it
  // as a soft suspect and keep the value out of the per-skill statistics.
  if MagicIdx <= 0 then
  begin
    SoftSuspectHit(Chr, 'illegal_magic_idx', _TPlayObject(BaseObject));
    Exit;
  end;
  PushSample(Chr, swMagicAttack, NowUs, PlayerExpectedUs(swMagicAttack, BaseObject),
    _TPlayObject(BaseObject), Lvl, MagicIdx, 0, Target);
end;

// ===========================================================================
//                          Initialization / Finalization
// ===========================================================================

initialization
  InitializeCriticalSection(g_TrackerLock);
  g_Trackers := TObjectDictionary<string, PPlayerTracker>.Create;
  g_SpeedWhitelist := TDictionary<string, Boolean>.Create;
  g_MagicDelayMs := TDictionary<Integer, Integer>.Create;
  // v2.0: 违规上报队列(惰性启动后台线程, 首次入队时才创建)
  InitializeCriticalSection(g_SpeedQueueLock);
  g_SpeedQueue := TQueue<TSpeedReportItem>.Create;
  if not QueryPerformanceFrequency(g_QpcFreq) then g_QpcFreq := 1000000;
  // Default engine speed config (will be overwritten by LoadEngineSpeedConfig)
  g_EngineMoveMs     := DEF_MOVE_MS;
  g_EngineAttackMs   := DEF_ATTACK_MS;
  g_EngineSpellMs    := DEF_SPELL_MS;
  g_EngineMoveStep   := DEF_MOVE_STEP;
  g_EngineAttackStep := DEF_ATTACK_STEP;
  g_EngineSpellStep  := DEF_SPELL_STEP;
  g_EngineSpeedLoaded := False;
  LoadSpeedConfig;

finalization
  // v2.0: 停违规上报线程(队列内残余项丢弃: DLL卸载时不再发网络请求)
  EnterCriticalSection(g_SpeedQueueLock);
  try
    g_SpeedReporterStopped := True;
  finally
    LeaveCriticalSection(g_SpeedQueueLock);
  end;
  if g_SpeedReportThread <> nil then
  begin
    try
      g_SpeedReportThread.Terminate;
      g_SpeedReportThread.WaitFor;
    except
    end;
    FreeAndNil(g_SpeedReportThread);
  end;
  FreeAndNil(g_SpeedQueue);
  DeleteCriticalSection(g_SpeedQueueLock);
  EnterCriticalSection(g_TrackerLock);
  try
    { v2.0.1: 逐个FreeTracker —— 旧版只Free字典, 每个在线玩家的5个
      字典(MagicRings等)全部泄漏(仅进程退出时, 量小但属确定性泄漏) }
    for var P in g_Trackers.Values do
      FreeTracker(P);
    g_Trackers.Free;
  finally
    LeaveCriticalSection(g_TrackerLock);
  end;
  DeleteCriticalSection(g_TrackerLock);
  FreeAndNil(g_SpeedWhitelist);
  FreeAndNil(g_MagicDelayMs);

end.
