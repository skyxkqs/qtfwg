<?php
/**
 * 管理后台公共头部
 * 包含: 登录校验 + CSRF校验 + 导航栏 + HTML头部
 */
require_once __DIR__ . '/../config.php';

if (session_status() === PHP_SESSION_NONE) {
    session_start();
}

// 登录校验
if (empty($_SESSION['admin_id'])) {
    header('Location: login.php');
    exit;
}

// Session过期检查
if (!empty($_SESSION['last_activity']) && (time() - $_SESSION['last_activity'] > SESSION_LIFETIME)) {
    session_destroy();
    header('Location: login.php?expired=1');
    exit;
}
$_SESSION['last_activity'] = time();

// CSRF统一校验: 所有后台POST请求必须携带有效token(表单token由_footer.php自动注入)
if ($_SERVER['REQUEST_METHOD'] === 'POST' && !csrf_verify()) {
    http_response_code(403);
    die('<!DOCTYPE html><meta charset="utf-8"><body style="font-family:Microsoft YaHei;text-align:center;padding-top:80px">'
        . '<h2 style="color:#ff4d4f">403 CSRF校验失败</h2>'
        . '<p>表单令牌缺失或已过期, 请返回页面刷新后重试</p>'
        . '<p><a href="javascript:history.back()">返回</a></p></body>');
}

$currentPage = basename($_SERVER['PHP_SELF']);
$adminName = $_SESSION['admin_username'] ?? '管理员';
$adminRole = $_SESSION['admin_role'] ?? 'operator';
?>
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>其实版本授权 - 管理后台</title>
<style>
*{margin:0;padding:0;box-sizing:border-box}
:root{
  --primary:#1890ff;--primary-hover:#40a9ff;--primary-active:#096dd9;--primary-light:#e6f7ff;
  --purple:#722ed1;--purple-light:#f9f0ff;
  --success:#52c41a;--warning:#faad14;--danger:#ff4d4f;--info:#13c2c2;
  --bg:#f0f2f5;--bg-deep:#e6e8ec;--card:#fff;
  --text:#1f2937;--text-secondary:#4b5563;--text-muted:#8b95a7;
  --border:#f0f0f0;--border-color:#e5e7eb;--border-strong:#d1d5db;
  --shadow-xs:0 1px 2px rgba(16,24,40,.05);
  --shadow:0 2px 10px rgba(16,24,40,.06),0 1px 2px rgba(16,24,40,.04);
  --shadow-hover:0 8px 24px rgba(16,24,40,.10),0 2px 6px rgba(16,24,40,.05);
  --radius:12px;--radius-sm:6px;--radius-lg:16px;
}
::selection{background:var(--primary);color:#fff}
html{scroll-behavior:smooth}
::-webkit-scrollbar{width:8px;height:8px}
::-webkit-scrollbar-thumb{background:#cbd5e1;border-radius:4px;transition:background .2s}
::-webkit-scrollbar-thumb:hover{background:#94a3b8}
::-webkit-scrollbar-track{background:transparent}

body{font-family:"Microsoft YaHei","Segoe UI",-apple-system,BlinkMacSystemFont,sans-serif;background:var(--bg);color:var(--text);font-size:14px;line-height:1.7;
  background-image:
    radial-gradient(circle at 20% 0%,rgba(24,144,255,.06),transparent 40%),
    radial-gradient(circle at 80% 0%,rgba(114,46,209,.05),transparent 40%);
  background-attachment:fixed;min-height:100vh}
a{color:var(--primary);text-decoration:none;transition:color .2s}
a:hover{color:var(--primary-hover)}
code,kbd,pre{font-family:Consolas,"JetBrains Mono",Menlo,monospace}
code{background:#f1f5f9;color:#be185d;padding:2px 6px;border-radius:4px;font-size:12.5px;border:1px solid #e2e8f0}
pre{background:#0f172a;color:#e2e8f0;padding:14px 18px;border-radius:var(--radius);overflow-x:auto;font-size:12.5px;line-height:1.6;
  box-shadow:inset 0 1px 0 rgba(255,255,255,.04)}
pre code{background:transparent;border:none;color:inherit;padding:0}

/* ===== 顶部导航 ===== */
.topbar{background:linear-gradient(90deg,#001529 0%,#002140 55%,#003a6b 100%);color:#fff;height:56px;display:flex;align-items:center;padding:0 24px;
  position:fixed;top:0;left:0;right:0;z-index:100;
  box-shadow:0 2px 10px rgba(0,21,41,.35),0 1px 0 rgba(255,255,255,.04) inset;
  backdrop-filter:blur(8px)}
.topbar::after{content:"";position:absolute;left:0;right:0;bottom:0;height:1px;
  background:linear-gradient(90deg,transparent,rgba(24,144,255,.5),transparent)}
.topbar .logo{font-size:18px;font-weight:bold;margin-right:32px;white-space:nowrap;display:flex;align-items:center;gap:10px}
.topbar .logo .logo-icon{width:30px;height:30px;background:linear-gradient(135deg,var(--primary),#722ed1);border-radius:8px;display:flex;align-items:center;justify-content:center;font-size:14px;font-weight:bold;
  box-shadow:0 4px 12px rgba(24,144,255,.35);position:relative}
.topbar .logo .logo-icon::after{content:"";position:absolute;inset:-2px;border-radius:10px;background:linear-gradient(135deg,var(--primary),#722ed1);
  opacity:.25;filter:blur(6px);z-index:-1}
.topbar .logo span{color:var(--primary);background:linear-gradient(90deg,var(--primary),#9254de);-webkit-background-clip:text;background-clip:text;-webkit-text-fill-color:transparent}
.topbar nav{display:flex;gap:4px;flex:1;overflow-x:auto;scrollbar-width:none}
.topbar nav::-webkit-scrollbar{display:none}
.topbar nav a{color:rgba(255,255,255,.72);padding:8px 14px;border-radius:8px;font-size:14px;transition:all .2s;white-space:nowrap;position:relative}
.topbar nav a:hover{color:#fff;background:rgba(255,255,255,.08)}
.topbar nav a.active{color:#fff;background:linear-gradient(135deg,rgba(24,144,255,.95),rgba(114,46,209,.9));
  box-shadow:0 4px 12px rgba(24,144,255,.35),inset 0 1px 0 rgba(255,255,255,.2)}
.topbar nav a.active::after{content:"";position:absolute;left:50%;bottom:4px;transform:translateX(-50%);
  width:4px;height:4px;border-radius:50%;background:#fff}
.topbar .user-info{display:flex;align-items:center;gap:12px;font-size:13px;margin-left:16px;padding-left:16px;border-left:1px solid rgba(255,255,255,.12)}
.topbar .user-info .role{background:linear-gradient(135deg,var(--primary),#722ed1);padding:3px 9px;border-radius:999px;font-size:11px;font-weight:600;letter-spacing:.5px}
.topbar .user-info a{color:rgba(255,255,255,.72);transition:all .2s}
.topbar .user-info a:hover{color:#fff;text-decoration:underline}

/* ===== 主内容 ===== */
.main{padding:24px;min-height:calc(100vh - 56px);margin-top:56px}
.main.with-banner{padding-top:16px}
.container{max-width:1440px;margin:0 auto}

/* ===== 卡片 ===== */
.card{background:var(--card);border-radius:var(--radius);box-shadow:var(--shadow);padding:22px;margin-bottom:20px;transition:all .25s ease;
  border:1px solid rgba(255,255,255,.8);position:relative;overflow:hidden}
.card::before{content:"";position:absolute;top:0;left:0;right:0;height:1px;background:linear-gradient(90deg,transparent,rgba(24,144,255,.2),transparent)}
.card:hover{box-shadow:var(--shadow-hover);transform:translateY(-1px);border-color:#e6f0ff}
.card h2{font-size:16px;margin-bottom:18px;padding-bottom:14px;border-bottom:1px solid var(--border);
  display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:10px;color:var(--text);font-weight:600;position:relative}
.card h2::before{content:"";display:inline-block;width:4px;height:16px;background:linear-gradient(180deg,var(--primary),#722ed1);border-radius:2px;margin-right:10px;vertical-align:-3px}
.card h2 .actions{display:flex;gap:8px;flex-wrap:wrap}

/* ===== 统计卡片 ===== */
.stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(210px,1fr));gap:16px;margin-bottom:20px}
.stat-card{background:var(--card);border-radius:var(--radius);box-shadow:var(--shadow);padding:22px;transition:all .25s;position:relative;overflow:hidden;
  border:1px solid rgba(255,255,255,.8)}
.stat-card:hover{box-shadow:var(--shadow-hover);transform:translateY(-3px)}
.stat-card::before{content:"";position:absolute;top:0;left:0;right:0;height:3px;background:linear-gradient(90deg,var(--primary),#722ed1)}
.stat-card::after{content:"";position:absolute;right:-24px;top:-24px;width:120px;height:120px;border-radius:50%;
  background:radial-gradient(circle,rgba(24,144,255,.10),transparent 70%)}
.stat-card .label{color:var(--text-muted);font-size:13px;margin-bottom:10px;font-weight:500;letter-spacing:.3px}
.stat-card .value{font-size:30px;font-weight:700;color:var(--text);letter-spacing:-.5px;font-family:"Segoe UI",sans-serif}
.stat-card .value.green{color:var(--success)}
.stat-card .value.blue{color:var(--primary)}
.stat-card .value.orange{color:var(--warning)}
.stat-card .value.red{color:var(--danger)}

/* ===== 表格 ===== */
.table-wrap{overflow-x:auto;-webkit-overflow-scrolling:touch;border-radius:var(--radius-sm);background:#fff}
table{width:100%;border-collapse:collapse;font-size:13px;min-width:600px}
table th{background:#f8fafc;padding:12px 14px;text-align:left;font-weight:600;color:var(--text-secondary);
  border-bottom:2px solid var(--border-color);white-space:nowrap;position:sticky;top:0;
  font-size:12.5px;letter-spacing:.2px}
table td{padding:12px 14px;border-bottom:1px solid var(--border);vertical-align:middle;color:var(--text)}
table tbody tr:nth-child(even) td{background:#fafbfc}
table tbody tr{transition:all .15s}
table tbody tr:hover td{background:#eff6ff !important}
table .actions{display:flex;gap:6px;white-space:nowrap}

/* ===== 按钮 ===== */
.btn{display:inline-flex;align-items:center;justify-content:center;gap:5px;padding:7px 16px;border-radius:var(--radius-sm);font-size:13px;
  cursor:pointer;border:1px solid transparent;transition:all .2s;text-decoration:none;white-space:nowrap;font-weight:500;font-family:inherit}
.btn-primary{background:linear-gradient(135deg,var(--primary),#36a3f7);color:#fff;border-color:transparent;
  box-shadow:0 2px 6px rgba(24,144,255,.3)}
.btn-primary:hover{background:linear-gradient(135deg,var(--primary-hover),#54b4ff);box-shadow:0 4px 14px rgba(24,144,255,.4);transform:translateY(-1px)}
.btn-primary:active{transform:translateY(0);box-shadow:0 1px 3px rgba(24,144,255,.3)}
.btn-danger{background:linear-gradient(135deg,#ff4d4f,#ff7875);color:#fff;border-color:transparent;box-shadow:0 2px 6px rgba(255,77,79,.28)}
.btn-danger:hover{background:linear-gradient(135deg,#ff7875,#ffa39e);box-shadow:0 4px 14px rgba(255,77,79,.35);transform:translateY(-1px)}
.btn-warning{background:linear-gradient(135deg,#faad14,#ffc53d);color:#fff;border-color:transparent;box-shadow:0 2px 6px rgba(250,173,20,.28)}
.btn-warning:hover{background:linear-gradient(135deg,#ffc53d,#ffd666);box-shadow:0 4px 14px rgba(250,173,20,.35);transform:translateY(-1px)}
.btn-success{background:linear-gradient(135deg,#52c41a,#73d13d);color:#fff;border-color:transparent;box-shadow:0 2px 6px rgba(82,196,26,.28)}
.btn-success:hover{background:linear-gradient(135deg,#73d13d,#95de64);box-shadow:0 4px 14px rgba(82,196,26,.35);transform:translateY(-1px)}
.btn-default{background:#fff;color:var(--text);border-color:var(--border-color)}
.btn-default:hover{color:var(--primary);border-color:var(--primary);background:var(--primary-light)}
.btn-sm{padding:3px 10px;font-size:12px;border-radius:4px}
.btn-lg{padding:11px 24px;font-size:15px;border-radius:8px}
.btn:disabled{opacity:.5;cursor:not-allowed;transform:none !important;box-shadow:none !important}

/* ===== 标签 ===== */
.tag{display:inline-block;padding:3px 9px;border-radius:6px;font-size:11.5px;font-weight:600;white-space:nowrap;letter-spacing:.2px}
.tag-green{background:#f6ffed;color:var(--success);border:1px solid #b7eb8f}
.tag-red{background:#fff2f0;color:var(--danger);border:1px solid #ffccc7}
.tag-blue{background:var(--primary-light);color:var(--primary);border:1px solid #91d5ff}
.tag-orange{background:#fff7e6;color:var(--warning);border:1px solid #ffd591}
.tag-gray{background:#f8fafc;color:var(--text-muted);border:1px solid var(--border-color)}
.tag-purple{background:#f9f0ff;color:var(--purple);border:1px solid #d3adf7}
.tag-cyan{background:#e6fffb;color:var(--info);border:1px solid #87e8de}

/* ===== 表单 ===== */
.form-group{margin-bottom:18px}
.form-group label{display:block;margin-bottom:7px;font-size:13px;color:var(--text-secondary);font-weight:500}
.form-group input,.form-group select,.form-group textarea{width:100%;padding:8.5px 12px;border:1px solid var(--border-color);border-radius:var(--radius-sm);
  font-size:14px;transition:all .2s;font-family:inherit;background:#fff;color:var(--text)}
.form-group input::placeholder,.form-group textarea::placeholder{color:#cbd5e1}
.form-group input:hover,.form-group select:hover,.form-group textarea:hover{border-color:#bfc8d6}
.form-group input:focus,.form-group select:focus,.form-group textarea:focus{outline:none;border-color:var(--primary);
  box-shadow:0 0 0 3px rgba(24,144,255,.15),0 1px 2px rgba(16,24,40,.05)}
.form-row{display:grid;grid-template-columns:1fr 1fr;gap:16px}
.form-actions{display:flex;gap:10px;justify-content:flex-end;margin-top:22px;padding-top:18px;
  border-top:1px dashed var(--border);flex-wrap:wrap}
textarea{resize:vertical;min-height:80px}
select{cursor:pointer;background-image:linear-gradient(45deg,transparent 50%,#94a3b8 50%),linear-gradient(135deg,#94a3b8 50%,transparent 50%);
  background-position:calc(100% - 18px) 50%,calc(100% - 14px) 50%;background-size:4px 4px;background-repeat:no-repeat;
  padding-right:34px !important;appearance:none;-webkit-appearance:none;-moz-appearance:none}

/* ===== 弹窗 ===== */
.modal-overlay{display:none;position:fixed;top:0;left:0;right:0;bottom:0;background:rgba(15,23,42,.5);backdrop-filter:blur(4px);
  z-index:1000;justify-content:center;align-items:center;padding:16px}
.modal-overlay.show{display:flex}
.modal{background:#fff;border-radius:var(--radius-lg);width:480px;max-width:100%;max-height:90vh;overflow-y:auto;
  box-shadow:0 30px 80px rgba(15,23,42,.35);animation:modalIn .22s cubic-bezier(.2,.8,.2,1)}
@keyframes modalIn{from{opacity:0;transform:translateY(-24px) scale(.97)}to{opacity:1;transform:translateY(0) scale(1)}}
.modal-header{padding:18px 22px;border-bottom:1px solid var(--border);display:flex;justify-content:space-between;align-items:center}
.modal-header h3{font-size:16px;color:var(--text);font-weight:600}
.modal-header .close{cursor:pointer;font-size:22px;color:var(--text-muted);background:none;border:none;transition:all .2s;
  width:30px;height:30px;border-radius:6px;display:flex;align-items:center;justify-content:center;line-height:1}
.modal-header .close:hover{color:var(--danger);background:#fff2f0}
.modal-body{padding:22px}
.modal-footer{padding:14px 22px;border-top:1px solid var(--border);display:flex;justify-content:flex-end;gap:10px;flex-wrap:wrap;background:#fafbfc;border-radius:0 0 var(--radius-lg) var(--radius-lg)}

/* ===== 搜索栏 ===== */
.toolbar{display:flex;gap:10px;margin-bottom:18px;align-items:center;flex-wrap:wrap}
.toolbar input,.toolbar select{padding:7px 12px;border:1px solid var(--border-color);border-radius:var(--radius-sm);font-size:13px;font-family:inherit;background:#fff;transition:all .2s}
.toolbar input:focus,.toolbar select:focus{outline:none;border-color:var(--primary);box-shadow:0 0 0 2px rgba(24,144,255,.15)}
.toolbar .spacer{flex:1}

/* ===== 分页 ===== */
.pagination{display:flex;gap:5px;justify-content:center;margin-top:20px;flex-wrap:wrap}
.pagination a,.pagination span{padding:7px 13px;border:1px solid var(--border-color);border-radius:var(--radius-sm);font-size:13px;color:var(--text);transition:all .2s;background:#fff}
.pagination a:hover{border-color:var(--primary);color:var(--primary);transform:translateY(-1px);box-shadow:var(--shadow-xs)}
.pagination .current{background:linear-gradient(135deg,var(--primary),#722ed1);color:#fff;border-color:transparent;box-shadow:0 2px 8px rgba(24,144,255,.3);font-weight:600}

/* ===== 提示消息 ===== */
.alert{padding:13px 16px;border-radius:var(--radius-sm);margin-bottom:16px;font-size:13px;display:flex;align-items:flex-start;gap:10px;line-height:1.6;box-shadow:var(--shadow-xs)}
.alert::before{font-family:Consolas,monospace;font-weight:700;margin-top:1px;flex-shrink:0}
.alert-success{background:#f6ffed;color:#237804;border:1px solid #b7eb8f}
.alert-success::before{content:"✓";color:var(--success)}
.alert-error{background:#fff2f0;color:#a8071a;border:1px solid #ffccc7}
.alert-error::before{content:"✗";color:var(--danger)}
.alert-info{background:var(--primary-light);color:#003a8c;border:1px solid #91d5ff}
.alert-info::before{content:"i";color:var(--primary)}
.alert-warning{background:#fffbe6;color:#ad6800;border:1px solid #ffe58f}
.alert-warning::before{content:"!";color:var(--warning)}

/* ===== 空状态 ===== */
.empty{text-align:center;padding:48px 24px;color:var(--text-muted);font-size:14px;background:linear-gradient(180deg,#fafbfc,#fff);border-radius:var(--radius-sm)}
.empty .empty-icon{font-size:52px;margin-bottom:14px;opacity:.25;display:block}

/* ===== 页面标题 ===== */
.page-header{margin-bottom:22px;padding:18px 20px;background:linear-gradient(135deg,#fff,#f8fbff);border-radius:var(--radius);
  border:1px solid #e6f0ff;box-shadow:var(--shadow-xs)}
.page-header h1{font-size:20px;color:var(--text);font-weight:600;display:flex;align-items:center;gap:10px}
.page-header h1::before{content:"";display:inline-block;width:5px;height:22px;background:linear-gradient(180deg,var(--primary),#722ed1);border-radius:3px}
.page-header .page-desc{color:var(--text-muted);font-size:13px;margin-top:6px;margin-left:15px}

/* ===== 数据表 ===== */
.data-table{width:100%;border-collapse:collapse;font-size:13px;min-width:600px;background:#fff;border-radius:var(--radius-sm);overflow:hidden}
.data-table th{background:#f8fafc;padding:12px 14px;text-align:left;font-weight:600;color:var(--text-secondary);border-bottom:2px solid var(--border-color);white-space:nowrap}
.data-table td{padding:12px 14px;border-bottom:1px solid var(--border);vertical-align:middle}
.data-table tbody tr:nth-child(even) td{background:#fafbfc}
.data-table tbody tr:hover td{background:#eff6ff}

/* ===== 徽章 ===== */
.badge{display:inline-block;padding:2.5px 9px;border-radius:999px;font-size:11px;font-weight:600;white-space:nowrap}
.badge-success{background:#f6ffed;color:var(--success);border:1px solid #b7eb8f}
.badge-gray{background:#f8fafc;color:var(--text-muted);border:1px solid var(--border-color)}
.badge-primary{background:var(--primary-light);color:var(--primary);border:1px solid #91d5ff}

/* ===== 页脚 ===== */
.site-footer{margin-top:24px;padding:22px 0 8px;border-top:1px solid var(--border);color:var(--text-muted);font-size:12.5px;text-align:center}
.site-footer .footer-links{margin-bottom:10px;display:flex;justify-content:center;gap:18px;flex-wrap:wrap}
.site-footer .footer-links a{color:var(--text-secondary)}
.site-footer .footer-links a:hover{color:var(--primary)}
.site-footer .copy{opacity:.85}

/* ===== 响应式：平板 ===== */
@media(max-width:1024px){
  .topbar{padding:0 16px}
  .topbar .logo{margin-right:16px;font-size:16px}
  .topbar nav a{padding:7px 11px;font-size:13px}
  .main{padding:16px;margin-top:56px}
  .form-row{grid-template-columns:1fr}
}

/* ===== 响应式：手机 ===== */
@media(max-width:768px){
  body{background-attachment:scroll}
  .topbar{padding:0 12px;height:50px}
  .topbar .logo{font-size:15px;margin-right:0;flex:1}
  .topbar .logo .logo-icon{width:26px;height:26px;font-size:12px}
  .topbar .user-info{margin-left:6px;padding-left:10px}
  .topbar .user-info .role{display:none}
  .topbar .user-info span{display:none}
  .main{padding:12px;margin-top:50px}
  .card{padding:16px;border-radius:10px}
  .card h2{font-size:15px}
  .stats{grid-template-columns:1fr 1fr;gap:12px}
  .stat-card{padding:16px;border-radius:10px}
  .stat-card .value{font-size:22px}
  .modal{width:100%;margin:0;border-radius:12px}
  .form-actions{flex-direction:column}
  .form-actions .btn{width:100%;justify-content:center}
  .toolbar{flex-direction:column;align-items:stretch}
  .toolbar input,.toolbar select,.toolbar .btn{width:100%}
  .toolbar .spacer{display:none}
  table{font-size:12px;min-width:500px}
  table th,table td{padding:8px 10px}
  .page-header{padding:14px 16px}
  .page-header h1{font-size:17px}
}

/* ===== 响应式：小手机 ===== */
@media(max-width:480px){
  .stats{grid-template-columns:1fr}
  .topbar .logo{font-size:14px}
}
</style>
</head>
<body>

<div class="topbar">
    <div class="logo"><div class="logo-icon">擎</div>其实<span>版本授权</span></div>
    <nav id="mainNav">
        <a href="index.php" class="<?php echo $currentPage==='index.php'?'active':''; ?>">仪表盘</a>
        <a href="stats.php" class="<?php echo $currentPage==='stats.php'?'active':''; ?>">统计</a>
        <a href="cdk.php" class="<?php echo $currentPage==='cdk.php'?'active':''; ?>">CDK管理</a>
        <a href="servers.php" class="<?php echo $currentPage==='servers.php'?'active':''; ?>">服务器节点</a>
        <a href="signatures.php" class="<?php echo $currentPage==='signatures.php'?'active':''; ?>">擎天特征库</a>
         <a href="candidate_review.php" class="<?php echo ($currentPage==='candidate_review.php')?'active':''; ?>">待审特征</a>
        <a href="whitelist.php" class="<?php echo $currentPage==='whitelist.php'?'active':''; ?>">进程白名单</a>
        <a href="adverts.php" class="<?php echo ($currentPage==='adverts.php'||$currentPage==='notice.php')?'active':''; ?>">公告/广告</a>
        <?php if ($adminRole === 'superadmin'): ?>
        <a href="updates.php" class="<?php echo $currentPage==='updates.php'?'active':''; ?>">在线更新</a>
                <a href="logs.php" class="<?php echo $currentPage==='logs.php'?'active':''; ?>">操作日志</a>
        <a href="keys.php" class="<?php echo $currentPage==='keys.php'?'active':''; ?>">签名密钥</a>
        <?php endif; ?>
        <a href="users.php" class="<?php echo $currentPage==='users.php'?'active':''; ?>">用户管理</a>
    </nav>
    <div class="user-info">
        <span class="role"><?php echo $adminRole==='superadmin'?'SUPER ADMIN':'OPERATOR'; ?></span>
        <span><?php echo h($adminName); ?></span>
        <a href="logout.php" title="退出登录">✕</a>
    </div>
</div>

<div class="main">
<div class="container">