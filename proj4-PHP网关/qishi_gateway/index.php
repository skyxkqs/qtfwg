<?php
/**
 * 擎天反外挂 - 产品主页
 * 纯静态展示页: 品牌展示 / 工作原理 / 核心能力 / 产品矩阵。
 * 不连接数据库、不开启会话、不引用后台模板, 零外部依赖, 公开可访问。
 * 部署: 将本文件复制为 qishi_gateway 根目录下的 index.php。
 */
$year = date('Y');
function eh($s) { echo htmlspecialchars((string)$s, ENT_QUOTES, 'UTF-8'); }
?>
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<meta name="description" content="擎天反外挂 - 传奇服务端安全防护体系: 三链路封速检测、封挂网关、M2插件、登录器模板一体化解决方案">
<title>擎天反外挂 · 服务端安全防护体系</title>
<style>
*{margin:0;padding:0;box-sizing:border-box}
:root{
  --bg:#0a0e1a;--bg2:#0d1424;--bg3:#111a30;
  --card:rgba(255,255,255,.04);--card-hover:rgba(255,255,255,.07);
  --border:rgba(255,255,255,.09);--border-hi:rgba(56,160,255,.45);
  --text:#e8eef8;--text2:#a8b6cc;--muted:#5d6b85;
  --accent:#38a0ff;--accent2:#25d0c0;--gold:#f0b34a;--danger:#ff5d6c;
}
html{scroll-behavior:smooth}
body{
  font-family:"Microsoft YaHei","PingFang SC","Segoe UI",sans-serif;
  background:var(--bg);color:var(--text);line-height:1.7;overflow-x:hidden;
}
::selection{background:var(--accent);color:#fff}
a{color:inherit;text-decoration:none}
.wrap{max-width:1120px;margin:0 auto;padding:0 24px}

/* ===== 背景氛围 ===== */
.bg-glow{position:fixed;inset:0;pointer-events:none;z-index:0;
  background:
    radial-gradient(600px 400px at 15% -5%, rgba(56,160,255,.14), transparent 60%),
    radial-gradient(500px 400px at 85% 10%, rgba(37,208,192,.08), transparent 60%),
    radial-gradient(800px 600px at 50% 110%, rgba(56,160,255,.07), transparent 60%);}
.bg-grid{position:fixed;inset:0;pointer-events:none;z-index:0;opacity:.5;
  background-image:linear-gradient(rgba(255,255,255,.025) 1px,transparent 1px),
                   linear-gradient(90deg,rgba(255,255,255,.025) 1px,transparent 1px);
  background-size:56px 56px;
  mask-image:linear-gradient(to bottom,rgba(0,0,0,.9),transparent 75%);
  -webkit-mask-image:linear-gradient(to bottom,rgba(0,0,0,.9),transparent 75%);}
main{position:relative;z-index:1}

/* ===== 导航 ===== */
header.nav{position:sticky;top:0;z-index:50;
  background:rgba(10,14,26,.82);backdrop-filter:blur(12px);
  border-bottom:1px solid var(--border)}
.nav-in{display:flex;align-items:center;justify-content:space-between;height:64px}
.logo{display:flex;align-items:center;gap:10px;font-size:18px;font-weight:700;letter-spacing:1px}
.logo .mark{width:34px;height:34px;border-radius:9px;display:flex;align-items:center;justify-content:center;
  background:linear-gradient(135deg,var(--accent),var(--accent2));
  box-shadow:0 0 18px rgba(56,160,255,.45);font-size:17px;color:#04101f;font-weight:900}
.logo small{font-size:11px;color:var(--muted);font-weight:400;margin-left:2px}
.nav-links{display:flex;gap:28px;font-size:14px;color:var(--text2)}
.nav-links a{transition:color .15s}
.nav-links a:hover{color:var(--accent)}
.btn-admin{padding:8px 20px;border-radius:8px;font-size:13.5px;border:1px solid var(--border-hi);
  color:var(--accent);background:rgba(56,160,255,.08);transition:all .2s;white-space:nowrap}
.btn-admin:hover{background:var(--accent);color:#04101f;box-shadow:0 0 22px rgba(56,160,255,.5)}

/* ===== Hero ===== */
.hero{padding:96px 0 80px;text-align:center}
.hero .badge{display:inline-flex;align-items:center;gap:8px;padding:6px 16px;border-radius:999px;
  font-size:12.5px;color:var(--accent2);border:1px solid rgba(37,208,192,.35);
  background:rgba(37,208,192,.07);margin-bottom:26px}
.hero .badge i{width:7px;height:7px;border-radius:50%;background:var(--accent2);
  box-shadow:0 0 8px var(--accent2);animation:pulse 2s infinite}
@keyframes pulse{0%,100%{opacity:1}50%{opacity:.35}}
.hero h1{font-size:44px;line-height:1.25;font-weight:800;letter-spacing:1px;
  background:linear-gradient(120deg,#fff 30%,#7fc3ff 70%,var(--accent2));
  -webkit-background-clip:text;background-clip:text;-webkit-text-fill-color:transparent}
.hero h1 .em{background:linear-gradient(120deg,var(--accent),var(--accent2));
  -webkit-background-clip:text;background-clip:text;-webkit-text-fill-color:transparent}
.hero p.sub{margin:22px auto 0;max-width:640px;font-size:16px;color:var(--text2)}

/* ===== 通用区块 ===== */
section.block{padding:78px 0}
.sec-head{text-align:center;margin-bottom:52px}
.sec-head .kicker{font-size:12.5px;letter-spacing:4px;color:var(--accent);text-transform:uppercase}
.sec-head h2{font-size:32px;font-weight:800;margin-top:10px}
.sec-head p{color:var(--text2);margin-top:12px;font-size:14.5px}

/* ===== 工作流 ===== */
.flow{display:grid;grid-template-columns:repeat(4,1fr);gap:0;margin-top:10px}
.flow .step{position:relative;padding:0 18px;text-align:center}
.flow .step .dot{width:54px;height:54px;margin:0 auto 16px;border-radius:50%;display:flex;
  align-items:center;justify-content:center;font-size:20px;font-weight:800;
  background:rgba(56,160,255,.1);border:1px solid var(--border-hi);color:var(--accent)}
.flow .step:not(:last-child)::after{content:'';position:absolute;top:27px;left:calc(50% + 34px);
  width:calc(100% - 68px);height:1px;
  background:linear-gradient(90deg,var(--border-hi),transparent)}
.flow h4{font-size:15px;margin-bottom:8px}
.flow p{font-size:12.5px;color:var(--muted);line-height:1.75}

/* ===== 能力矩阵 ===== */
.feat-grid{display:grid;grid-template-columns:repeat(3,1fr);gap:22px}
.feat{background:var(--card);border:1px solid var(--border);border-radius:16px;padding:28px 26px;
  transition:all .25s;position:relative;overflow:hidden}
.feat:hover{background:var(--card-hover);border-color:var(--border-hi);transform:translateY(-4px);
  box-shadow:0 14px 40px rgba(0,0,0,.35)}
.feat::before{content:'';position:absolute;top:0;left:0;right:0;height:2px;
  background:linear-gradient(90deg,transparent,var(--accent),transparent);opacity:0;transition:opacity .25s}
.feat:hover::before{opacity:1}
.feat .ico{width:46px;height:46px;border-radius:12px;display:flex;align-items:center;justify-content:center;
  font-size:21px;margin-bottom:18px;background:rgba(56,160,255,.12);border:1px solid rgba(56,160,255,.25)}
.feat h3{font-size:17px;margin-bottom:10px;font-weight:700}
.feat p{font-size:13.5px;color:var(--text2);line-height:1.8}
.feat .tags{margin-top:14px;display:flex;gap:8px;flex-wrap:wrap}
.feat .tag{font-size:11px;padding:3px 10px;border-radius:999px;color:var(--accent2);
  background:rgba(37,208,192,.08);border:1px solid rgba(37,208,192,.22)}

/* ===== 产品矩阵 ===== */
.prod-grid{display:grid;grid-template-columns:repeat(3,1fr);gap:22px}
.prod{background:linear-gradient(180deg,var(--bg3),var(--bg2));border:1px solid var(--border);
  border-radius:18px;padding:30px 28px;transition:all .25s;position:relative}
.prod:hover{border-color:var(--border-hi);transform:translateY(-5px);
  box-shadow:0 18px 50px rgba(0,0,0,.4)}
.prod .ribbon{position:absolute;top:0;right:22px;padding:3px 12px;font-size:11px;border-radius:0 0 6px 6px}
.prod .ver{font-size:12px;color:var(--accent);font-family:Consolas,monospace;margin-bottom:14px;letter-spacing:1px}
.prod h3{font-size:19px;font-weight:700;margin-bottom:12px}
.prod ul{list-style:none}
.prod ul li{font-size:13.5px;color:var(--text2);padding:7px 0 7px 22px;position:relative;
  border-bottom:1px dashed rgba(255,255,255,.06)}
.prod ul li:last-child{border-bottom:none}
.prod ul li::before{content:'✓';position:absolute;left:0;color:var(--accent2);font-weight:700}
.prod .foot{margin-top:20px;padding-top:16px;border-top:1px solid var(--border);
  font-size:12px;color:var(--muted)}

/* ===== 页脚 ===== */
footer{border-top:1px solid var(--border);padding:36px 0;margin-top:30px;
  background:rgba(0,0,0,.25)}
.foot-in{display:flex;align-items:center;justify-content:center;flex-wrap:wrap;gap:16px}
.foot-in .cp{font-size:13px;color:var(--muted)}
.foot-in .cp b{color:var(--text2)}

/* ===== 响应式 ===== */
@media (max-width:920px){
  .feat-grid,.prod-grid{grid-template-columns:1fr 1fr}
  .flow{grid-template-columns:1fr 1fr;gap:34px 0}
  .flow .step:not(:last-child)::after{display:none}
  .nav-links{display:none}
  .hero h1{font-size:32px}
}
@media (max-width:600px){
  .feat-grid,.prod-grid{grid-template-columns:1fr}
  .flow{grid-template-columns:1fr}
  .hero{padding:64px 0 56px}
  .hero h1{font-size:27px}
}
</style>
</head>
<body>
<div class="bg-glow"></div>
<div class="bg-grid"></div>

<!-- ============ 导航 ============ -->
<header class="nav">
  <div class="wrap nav-in">
    <div class="logo">
      <div class="mark">擎</div>
      <div>擎天反外挂<small>QingT GATEWAY</small></div>
    </div>
    <nav class="nav-links">
      <a href="#workflow">工作原理</a>
      <a href="#features">核心能力</a>
      <a href="#products">产品矩阵</a>
    </nav>
    <a class="btn-admin" href="admin/login.php">管理后台</a>
  </div>
</header>

<main>
<!-- ============ Hero ============ -->
<div class="hero">
  <div class="wrap">
    <div class="badge"><i></i>服务端安全防护体系 · 持续运行中</div>
    <h1>让 <span class="em">外挂程序</span> 无所遁形<br>让服主高枕无忧</h1>
    <p class="sub">面向传奇服务端的一体化反外挂解决方案 —— 封速检测、封挂网关、M2插件、登录器插件
       四位一体，从引擎层到网关层构建纵深防御。</p>
  </div>
</div>

<!-- ============ 工作原理 ============ -->
<section class="block" id="workflow">
  <div class="wrap">
    <div class="sec-head">
      <div class="kicker">HOW IT WORKS</div>
      <h2>从检测到处置</h2>
      <p>采样 → 判定 → 上报 → 处置, 四步闭环秒级响应</p>
    </div>
    <div class="flow">
      <div class="step">
        <div class="dot">1</div>
        <h4>引擎层采样</h4>
        <p>M2 插件挂入引擎钩子, 按移动 / 攻击 / 魔法三链路分别采集原始间隔样本</p>
      </div>
      <div class="step">
        <div class="dot">2</div>
        <h4>本地判定</h4>
        <p>自适应基线学习 + 阈值判定, 快速通道提前触发, 吞吐窗口兜底低倍加速</p>
      </div>
      <div class="step">
        <div class="dot">3</div>
        <h4>网关上报</h4>
        <p>违规样本签名上报网关, 与跨会话历史累计聚类, 形成账号级加速画像</p>
      </div>
      <div class="step">
        <div class="dot">4</div>
        <h4>集中处置</h4>
        <p>网关按策略执行踢线 / 警告 / 封号 / 封 IP / 封机器码, 并留存审计日志</p>
      </div>
    </div>
  </div>
</section>

<!-- ============ 核心能力 ============ -->
<section class="block" id="features">
  <div class="wrap">
    <div class="sec-head">
      <div class="kicker">CAPABILITIES</div>
      <h2>核心防护能力</h2>
      <p>三链路封速检测引擎 + 网关集中处置, 覆盖移动 / 攻击 / 魔法全场景</p>
    </div>
    <div class="feat-grid">
      <div class="feat">
        <div class="ico">⚡</div>
        <h3>三链路封速检测</h3>
        <p>移动（位置差分+吞吐检测）、攻击（统计路径）、魔法（自适应学习基线+DB地板）三链路并行,
           开加速稳定触发, 正常玩家零误判。</p>
        <div class="tags"><span class="tag">位置差分</span><span class="tag">吞吐检测</span><span class="tag">自适应基线</span></div>
      </div>
      <div class="feat">
        <div class="ico">🛡️</div>
        <h3>网关集中处置</h3>
        <p>违规判定数据上报网关, 由网关统一执行踢下线、封号、封 IP、封机器码等处置,
           本地模块零处置权限, 策略集中可控。</p>
        <div class="tags"><span class="tag">集中管控</span><span class="tag">多维度封禁</span></div>
      </div>
      <div class="feat">
        <div class="ico">🔒</div>
        <h3>RSA + MD5 双校验更新</h3>
        <p>更新指令经 RSA-2048 私钥签名, 客户端公钥验签 + 文件 MD5 校验通过才安装,
           中间人无法植入恶意更新包。</p>
        <div class="tags"><span class="tag">防篡改</span><span class="tag">防中间人</span></div>
      </div>
      <div class="feat">
        <div class="ico">🔄</div>
        <h3>在线自动更新</h3>
        <p>网关与 M2 插件均支持在线检测升级: 弹窗展示版本对比与更新说明,
           进度条实时下载, 校验通过自动换入, 全程不断服。</p>
        <div class="tags"><span class="tag">两步式弹窗</span><span class="tag">实时进度</span></div>
      </div>
      <div class="feat">
        <div class="ico">🧠</div>
        <h3>防破解防绕过</h3>
        <p>通信全程加密传输, 激活结果经私钥签名无法伪造; 插件内置反调试与完整性自检,
           改包、模拟请求、时钟回拨等常见破解手段均无效。</p>
        <div class="tags"><span class="tag">加密传输</span><span class="tag">防伪造</span><span class="tag">反调试</span></div>
      </div>
      <div class="feat">
        <div class="ico">📦</div>
        <h3>登录器热更模板</h3>
        <p>GameLoader 模板化分发, 打包登录器前自动对比 MD5 热更,
           版本发布即生效, 已分发登录器无需重新打包。</p>
        <div class="tags"><span class="tag">模板化</span><span class="tag">MD5 热更</span></div>
      </div>
    </div>
  </div>
</section>

<!-- ============ 产品矩阵 ============ -->
<section class="block" id="products">
  <div class="wrap">
    <div class="sec-head">
      <div class="kicker">PRODUCTS</div>
      <h2>产品矩阵</h2>
      <p>三个组件各司其职, 通过签名授权体系协同联动</p>
    </div>
    <div class="prod-grid">
      <div class="prod">
        <div class="ribbon" style="background:rgba(56,160,255,.18);color:var(--accent)">核心组件</div>
        <div class="ver">擎天反挂网关</div>
        <h3>封挂网关</h3>
        <ul>
          <li>违规数据汇总与集中处置中心</li>
          <li>在线客户端监控 / 截图取证</li>
          <li>特征库同步与候选特征审核</li>
          <li>封禁名单 / 白名单管理</li>
        </ul>
        <div class="foot">支持在线自动升级 · 强制更新</div>
      </div>
      <div class="prod">
        <div class="ribbon" style="background:rgba(37,208,192,.16);color:var(--accent2)">引擎层</div>
        <div class="ver">擎天反挂插件</div>
        <h3>M2 反外挂插件</h3>
        <ul>
          <li>挂入 M2 引擎的消息与跑步钩子</li>
          <li>移动 / 攻击 / 魔法三链路采样判定</li>
          <li>宽松 / 均衡 / 严格 × 10 级宽容度</li>
          <li>CDK 授权激活 + 网关反向校验</li>
        </ul>
        <div class="foot">重启 M2 即完成升级 · 全程不断服</div>
      </div>
      <div class="prod">
        <div class="ribbon" style="background:rgba(240,179,74,.15);color:var(--gold)">分发层</div>
        <div class="ver">擎天登录器插件</div>
        <h3>登录器插件</h3>
        <ul>
          <li>统一登录器底包模板管理</li>
          <li>打包前自动 MD5 对比热更</li>
          <li>发布新模板即时生效</li>
          <li>网关侧一键打包, 免手工替换</li>
        </ul>
        <div class="foot">模板版本独立管理 · 单激活语义</div>
      </div>
    </div>
  </div>
</section>
</main>

<!-- ============ 页脚 ============ -->
<footer>
  <div class="wrap foot-in">
    <div class="cp">© <?php eh($year); ?> <b>擎天反外挂</b> · 服务端安全防护体系</div>
  </div>
</footer>
</body>
</html>
