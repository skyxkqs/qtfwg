<?php
/**
 * 版本发布与在线更新管理 (v1.4.1, 合并原"插件模版"与"在线更新")
 * 三种产物统一发布:
 *   gateway  - 封挂网关(exe)        -> client_updates, update_check自动下发, 可强制
 *   m2plugin - M2插件(dll)          -> client_updates, update_check自动下发, 可强制
 *   loader   - GameLoader模板(dll)  -> game_loader_versions, 打包前对比MD5热更
 * loader_version API 仍读 game_loader_versions, 已打包登录器不受本页合并影响。
 */
require_once dirname(__DIR__) . '/config.php';

try {
    db()->exec("CREATE TABLE IF NOT EXISTS client_updates (
        id INT AUTO_INCREMENT PRIMARY KEY,
        product VARCHAR(20) NOT NULL DEFAULT 'gateway',
        version INT NOT NULL DEFAULT 0,
        file_url VARCHAR(1000) NOT NULL DEFAULT '',
        md5 VARCHAR(64) NOT NULL DEFAULT '',
        file_size BIGINT NOT NULL DEFAULT 0,
        release_note VARCHAR(1000) NOT NULL DEFAULT '',
        force_update TINYINT NOT NULL DEFAULT 0,
        enabled TINYINT NOT NULL DEFAULT 1,
        created_at DATETIME NOT NULL,
        KEY idx_product_ver (product, version)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
    // v1.4.2: 存量表file_url扩容(蓝奏云加密直链实测584字符, 旧VARCHAR(500)写入即报
    // SQLSTATE 1406)。CREATE IF NOT EXISTS不会改动已存在的表, 此ALTER幂等兜底。
    db()->exec("ALTER TABLE client_updates MODIFY COLUMN file_url VARCHAR(1000) NOT NULL DEFAULT ''");
    db()->exec("ALTER TABLE game_loader_versions MODIFY COLUMN file_url VARCHAR(1000) NOT NULL");
} catch (PDOException $e) {
}

require_once __DIR__ . '/_header.php';

$adminId = $_SESSION['admin_id'];
require_role('superadmin');

$msg = '';
$msgType = '';

if ($_SERVER['REQUEST_METHOD'] === 'POST' && csrf_verify()) {
    $action = $_POST['action'] ?? '';
    // 来源表分发: loader -> game_loader_versions(字符串版本/单激活), 其余 -> client_updates
    $isLoader = (($_POST['product'] ?? '') === 'loader');
    try {
        if ($action === 'add') {
            $version = trim($_POST['version'] ?? '');
            $fileUrl = trim($_POST['file_url'] ?? '');
            $md5 = strtolower(preg_replace('/[^0-9a-fA-F]/', '', $_POST['md5'] ?? ''));
            $size = intval($_POST['file_size'] ?? 0);
            $note = trim($_POST['release_note'] ?? '');

            if ($isLoader) {
                // GameLoader模板: 版本号为字符串, 发布即自动设为当前版本(沿用原loader.php规则)
                if ($version === '' || $fileUrl === '' || strlen($md5) !== 32) {
                    throw new Exception('版本号/下载地址/MD5(32位) 必须填写正确');
                }
                if (strpos($fileUrl, 'https://') !== 0) {
                    throw new Exception('模板下载地址必须为 https:// 开头');
                }
                db()->exec('UPDATE game_loader_versions SET enabled = 0');
                $stmt = db()->prepare(
                    'INSERT INTO game_loader_versions (version, file_url, md5, file_size, release_note, enabled) VALUES (?,?,?,?,?,1)');
                $stmt->execute([$version, $fileUrl, $md5, $size, $note]);
                write_op_log($adminId, 'add_update', 'loader', '发布模板版本 ' . $version);
                $msg = '模板版本已发布并设为当前版本';
            } else {
                $product = ($_POST['product'] ?? 'gateway') === 'm2plugin' ? 'm2plugin' : 'gateway';
                $ver = intval($version);
                $force = isset($_POST['force_update']) ? 1 : 0;
                if ($ver <= 0 || $fileUrl === '' || strlen($md5) !== 32) {
                    throw new Exception('版本号(正整数)/下载地址/MD5(32位) 必须填写正确');
                }
                $stmt = db()->prepare(
                    'INSERT INTO client_updates (product, version, file_url, md5, file_size, release_note, force_update, enabled, created_at)
                     VALUES (?, ?, ?, ?, ?, ?, ?, 1, NOW())');
                $stmt->execute([$product, $ver, $fileUrl, $md5, $size, $note, $force]);
                write_op_log($adminId, 'add_update', $product, '发布更新版本 ' . $ver . ($force ? '(强制)' : ''));
                $msg = '更新已发布' . ($force ? '(强制更新)' : '');
            }
            $msgType = 'success';
        } elseif ($action === 'toggle') {
            // loader: 单激活语义(启用一个禁用其余); 网关/M2插件: 独立启停
            $id = intval($_POST['id'] ?? 0);
            if ($isLoader) {
                $enable = intval($_POST['enabled'] ?? 0);
                if ($enable === 1) {
                    db()->exec('UPDATE game_loader_versions SET enabled = 0');
                    db()->prepare('UPDATE game_loader_versions SET enabled = 1 WHERE id = ?')->execute([$id]);
                } else {
                    db()->prepare('UPDATE game_loader_versions SET enabled = 0 WHERE id = ?')->execute([$id]);
                }
            } else {
                db()->prepare('UPDATE client_updates SET enabled = 1 - enabled WHERE id = ?')->execute([$id]);
            }
            $msg = '状态已切换';
            $msgType = 'success';
        } elseif ($action === 'toggle_force') {
            $id = intval($_POST['id'] ?? 0);
            db()->prepare('UPDATE client_updates SET force_update = 1 - force_update WHERE id = ?')->execute([$id]);
            $msg = '强制更新标记已切换';
            $msgType = 'success';
        } elseif ($action === 'delete') {
            $id = intval($_POST['id'] ?? 0);
            if ($isLoader) {
                db()->prepare('DELETE FROM game_loader_versions WHERE id = ?')->execute([$id]);
            } else {
                db()->prepare('DELETE FROM client_updates WHERE id = ?')->execute([$id]);
            }
            write_op_log($adminId, 'delete_update', '', '删除版本ID:' . $id);
            $msg = '已删除';
            $msgType = 'success';
        }
    } catch (Exception $e) {
        $msg = '操作失败: ' . $e->getMessage();
        $msgType = 'error';
    }
}

// 合并两个表的版本列表统一展示
$updates = [];
try {
    foreach (db()->query('SELECT * FROM client_updates ORDER BY product, version DESC')->fetchAll() as $r) {
        $r['_src'] = 'cu';
        $updates[] = $r;
    }
    foreach (db()->query('SELECT * FROM game_loader_versions ORDER BY id DESC')->fetchAll() as $r) {
        $r['_src'] = 'loader';
        $r['product'] = 'loader';
        $r['force_update'] = 0;
        $updates[] = $r;
    }
} catch (PDOException $e) {
}

$prodLabels = ['gateway' => '封挂网关(exe)', 'm2plugin' => 'M2插件(dll)', 'loader' => 'GameLoader模板'];
?>

<?php if ($msg): ?>
<div class="upd-msg upd-msg-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<style>
/* ==================== v1.4.4 updates.php 全局排版重构 ====================
   目标: 移除卡片900px窄宽度限制; 发布表单两列grid; 工具卡片横向并排;
   表格列舒展、操作按钮间距统一; 主题色与后台一致(蓝白主色); 移除
   原花哨的四色卡片边框(蓝/绿/黄); 统一为干净的白底+细边+淡阴影。 */
.upd-msg { padding:12px 16px; border-radius:8px; margin-bottom:16px; font-size:14px; }
.upd-msg-success { background:#e6f4ff; color:#0958d9; border:1px solid #91caff; }
.upd-msg-error   { background:#fff2f0; color:#cf1322; border:1px solid #ff8c8c; }

.upd-section-title { font-size:18px; font-weight:600; color:#1f2937; margin:0 0 4px 0; }
.upd-section-sub   { font-size:13px; color:#6b7280; margin:0 0 16px 0; line-height:1.7; }
.upd-section-sub code { background:#f3f4f6; padding:2px 6px; border-radius:4px; font-size:12px; }

.upd-card {
  background:#fff; border:1px solid #e5e7eb; border-radius:12px;
  padding:20px 24px; margin-bottom:20px;
  box-shadow:0 1px 2px rgba(0,0,0,0.03);
}
.upd-card-head { display:flex; align-items:center; justify-content:space-between;
                 margin-bottom:16px; border-bottom:1px solid #f3f4f6; padding-bottom:12px; }
.upd-card-head .title { font-size:16px; font-weight:600; color:#111827; }
.upd-card-head .hint  { font-size:12px; color:#9ca3af; }

/* --- 发布表单: 两列grid紧凑排布 --- */
.upd-publish-grid { display:grid; grid-template-columns: 1fr 1fr; gap:12px 20px; }
.upd-form-group label { display:block; font-size:13px; color:#374151;
                        margin-bottom:6px; font-weight:500; }
.upd-form-group input[type="text"],
.upd-form-group textarea,
.upd-form-group select {
  width:100%; padding:8px 12px; border:1px solid #d1d5db; border-radius:6px;
  font-size:13px; color:#111827; background:#fff; box-sizing:border-box;
  transition:border-color .15s, box-shadow .15s;
  font-family:inherit;
}
.upd-form-group input:focus, .upd-form-group textarea:focus,
.upd-form-group select:focus {
  outline:none; border-color:#1677ff;
  box-shadow:0 0 0 3px rgba(22,119,255,0.12);
}
.upd-form-group textarea { min-height:48px; resize:vertical; }
.upd-form-group .col-full { grid-column: 1 / -1; }
.upd-form-checkbox { display:flex; align-items:center; gap:8px; cursor:pointer;
                     font-size:13px; color:#374151; padding:6px 0; }
.upd-form-checkbox input[type="checkbox"] { width:16px; height:16px; cursor:pointer; }

.upd-actions-row { margin-top:16px; padding-top:16px; border-top:1px solid #f3f4f6;
                   display:flex; align-items:center; gap:12px; }
.upd-btn-primary { background:#1677ff; color:#fff; border:1px solid #1677ff;
                   padding:8px 20px; border-radius:6px; font-size:14px; font-weight:500;
                   cursor:pointer; transition:background .15s; }
.upd-btn-primary:hover { background:#0958d9; }
.upd-btn-primary:disabled { background:#91caff; border-color:#91caff; cursor:not-allowed; }

.upd-btn-sm { padding:5px 12px; font-size:12px; border-radius:5px; border:1px solid #d1d5db;
              background:#fff; color:#374151; cursor:pointer; transition:all .15s; }
.upd-btn-sm:hover { border-color:#1677ff; color:#1677ff; }
.upd-btn-sm.btn-primary { background:#1677ff; color:#fff; border-color:#1677ff; }
.upd-btn-sm.btn-primary:hover { background:#0958d9; color:#fff; }
.upd-btn-sm.btn-warn { border-color:#faad14; color:#d46b08; }
.upd-btn-sm.btn-warn:hover { background:#fff7e6; }
.upd-btn-sm.btn-danger { border-color:#ff4d4f; color:#cf1322; }
.upd-btn-sm.btn-danger:hover { background:#fff2f0; }
.upd-btn-sm:disabled { color:#c0c4cc; border-color:#e5e7eb; background:#f9fafb; cursor:not-allowed; }

/* --- 工具区: 两列并排 (MD5计算 + 蓝奏云拼接) --- */
.upd-tools-row { display:grid; grid-template-columns: 1fr 1fr; gap:20px; }
@media (max-width: 960px) { .upd-tools-row { grid-template-columns: 1fr; } }
.upd-tool-box { background:#fafbfc; border:1px solid #e5e7eb; border-radius:10px; padding:16px 18px; }
.upd-tool-title { font-size:14px; font-weight:600; color:#111827; margin:0 0 12px 0;
                  display:flex; align-items:center; gap:8px; }
.upd-tool-title .tag { display:inline-block; font-size:11px; font-weight:400;
                       background:#eef2ff; color:#4338ca; padding:2px 8px; border-radius:4px; }
.upd-input-line { display:flex; gap:8px; align-items:center; flex-wrap:wrap; margin-bottom:10px; }
.upd-input-line > input[type="text"] { flex:1; min-width:220px; padding:7px 11px;
  border:1px solid #d1d5db; border-radius:6px; font-size:13px; box-sizing:border-box; }
.upd-input-line > input[type="text"]:focus {
  outline:none; border-color:#1677ff;
  box-shadow:0 0 0 3px rgba(22,119,255,0.12);
}
.upd-input-line label { font-size:13px; color:#4b5563; white-space:nowrap; }
.upd-input-line input[type="file"] { font-size:12px; padding:5px; flex:1; min-width:220px; }

.upd-result-box { margin-top:12px; padding:12px 14px; background:#fff;
  border:1px solid #e5e7eb; border-radius:8px; font-size:13px; display:none; }
.upd-result-box.show { display:block; }
.upd-result-meta { display:flex; flex-wrap:wrap; gap:16px; align-items:center; margin-bottom:8px; }
.upd-result-meta b { color:#111827; }
.upd-result-meta code { background:#f3f4f6; padding:2px 8px; border-radius:4px;
                        font-family:Consolas,monospace; font-size:12.5px; color:#111827; }
.upd-result-actions { display:flex; gap:8px; margin-top:8px; flex-wrap:wrap; }
.upd-result-box .mono { font-family:Consolas,monospace; word-break:break-all;
                        background:#f9fafb; padding:6px 10px; border-radius:5px; }

/* --- 已发布版本表格: 列舒展, 操作列按钮间距统一 --- */
.upd-table { width:100%; border-collapse:collapse; font-size:13px; }
.upd-table thead th { text-align:left; padding:10px 12px; background:#f9fafb;
                      color:#374151; font-weight:600; border-bottom:2px solid #e5e7eb; }
.upd-table tbody td { padding:10px 12px; vertical-align:middle;
                      border-bottom:1px solid #f3f4f6; color:#1f2937; }
.upd-table tbody tr:hover { background:#fafbfc; }
.upd-tag { display:inline-block; padding:2px 10px; border-radius:10px; font-size:11.5px;
           font-weight:500; line-height:1.5; }
.upd-tag-blue  { background:#e6f4ff; color:#0958d9; }
.upd-tag-green { background:#d4edda; color:#155724; }
.upd-tag-gray  { background:#f3f4f6; color:#6b7280; }
.upd-tag-red   { background:#fff1f0; color:#cf1322; }
.upd-md5 { font-family:Consolas,monospace; font-size:12px; color:#4338ca; }
.upd-empty { text-align:center; padding:40px 0 !important; color:#9ca3af; }
.upd-action-btns { display:flex; gap:6px; flex-wrap:nowrap; }
.upd-action-btns form { margin:0; }

/* --- 过滤tabs(按产品) --- */
.upd-tabs { display:flex; gap:2px; margin-bottom:16px; background:#f3f4f6;
            padding:4px; border-radius:8px; width:fit-content; }
.upd-tab { padding:6px 16px; border-radius:6px; font-size:13px; color:#4b5563;
           cursor:pointer; user-select:none; transition:all .15s; }
.upd-tab.active { background:#fff; color:#1677ff; box-shadow:0 1px 2px rgba(0,0,0,0.06);
                  font-weight:600; }
.upd-tab:hover:not(.active) { color:#1677ff; }

/* --- 帮助卡片: 蓝奏云使用流程 --- */
.upd-help-card { background:#fffbeb; border:1px solid #fde68a; border-radius:10px; padding:16px 20px; }
.upd-help-card h4 { margin:0 0 8px 0; font-size:14px; font-weight:600; color:#92400e; }
.upd-help-card ol { margin:0; padding-left:20px; font-size:13px; color:#78350f; line-height:2; }
.upd-help-card ol code { background:#fef3c7; padding:1px 6px; border-radius:3px; font-size:12px; }
.upd-help-card p { margin:8px 0 0 0; font-size:12.5px; color:#92400e; }
</style>

<!-- ============ 发布新版本 ============ -->
<div class="upd-card">
  <div class="upd-card-head">
    <div>
      <div class="upd-section-title">发布新版本</div>
      <div class="upd-section-sub">
        封挂网关/M2插件: 客户端启动时经 <code>update_check</code> 自动检查, <b>RSA签名</b> + MD5双校验后才安装, 可强制更新;
        GameLoader模板: 封挂网关生成登录器前对比MD5热更, 发布即自动设为当前版本。
      </div>
    </div>
  </div>
  <form method="post">
    <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
    <input type="hidden" name="action" value="add">
    <div class="upd-publish-grid">
      <div class="upd-form-group">
        <label>产品类型</label>
        <select name="product" id="updProduct" onchange="onProductChange()">
          <option value="gateway">封挂网关 (exe)</option>
          <option value="m2plugin">M2插件 (dll)</option>
          <option value="loader">GameLoader模板 (dll)</option>
        </select>
      </div>
      <div class="upd-form-group">
        <label>版本号</label>
        <input type="text" name="version" id="updVersion"
               placeholder="如 103 (正整数, 必须大于客户端当前版本号)">
      </div>
      <div class="upd-form-group col-full">
        <label>下载直链（蓝奏云代理 / 自建HTTPS直链 / lanzou.php拼接的URL均可）</label>
        <input type="text" name="file_url" placeholder="https://...">
      </div>
      <div class="upd-form-group">
        <label>文件 MD5（32 位小写）</label>
        <input type="text" name="md5" placeholder="例如 d41d8cd98f00b204e9800998ecf8427e"
               style="font-family:Consolas,monospace; letter-spacing:.5px">
      </div>
      <div class="upd-form-group">
        <label>文件大小（字节, 可选）</label>
        <input type="text" name="file_size" placeholder="例如 3562496">
      </div>
      <div class="upd-form-group col-full">
        <label>更新说明（客户端"检测升级"弹窗会显示这段文字）</label>
        <textarea name="release_note" rows="2"
                  placeholder="例如：修复更新说明错位、新增下载进度条、新增失败诊断提示"></textarea>
      </div>
      <div class="upd-form-group col-full" id="forceGroup">
        <label class="upd-form-checkbox">
          <input type="checkbox" name="force_update">
          强制更新：客户端发现后自动安装并重启（仅用于重大安全/功能修复）
        </label>
      </div>
    </div>
    <div class="upd-actions-row">
      <button type="submit" class="upd-btn-primary">发布版本</button>
      <span style="font-size:12px;color:#9ca3af">
        提示：先用下方"MD5计算工具"算出文件哈希，再用"蓝奏云拼接"生成代理直链，最后一键填入本表单。
      </span>
    </div>
  </form>
</div>

<!-- ============ 工具区: 两列并排 ============ -->
<div class="upd-tools-row">

  <!-- 左侧: MD5计算工具 -->
  <div class="upd-tool-box">
    <div class="upd-tool-title">
      MD5 计算工具 <span class="tag">本地计算不上传</span>
    </div>
    <div class="upd-input-line">
      <input type="file" id="calcFile"
             onchange="document.getElementById('calcBtn').disabled=!this.files.length">
      <button type="button" class="upd-btn-sm btn-primary"
              onclick="calcFileMD5()" id="calcBtn" disabled>计算 MD5</button>
    </div>
    <div class="upd-result-box" id="calcResult">
      <div class="upd-result-meta">
        <div>文件: <b id="calcName">-</b></div>
        <div>大小: <b id="calcSize">-</b> 字节</div>
      </div>
      <div style="margin:6px 0">MD5: <code id="calcMD5" class="mono">-</code></div>
      <div class="upd-result-actions">
        <button type="button" class="upd-btn-sm btn-primary" onclick="fillFormFromCalc()">
          一键填入发布表单（MD5 + 大小）
        </button>
      </div>
    </div>
  </div>

  <!-- 右侧: 蓝奏云直链拼接 -->
  <div class="upd-tool-box">
    <div class="upd-tool-title">
      蓝奏云直链拼接 <span class="tag">经lanzou.php代理 永不过期</span>
    </div>
    <div class="upd-input-line">
      <label>解析域名：</label>
      <input type="text" id="lzGateway" placeholder="https://你的域名/lanzou.php">
      <button type="button" class="upd-btn-sm" onclick="lzUseLocal()">用本站</button>
    </div>
    <div class="upd-input-line">
      <input type="text" id="lzShareUrl" placeholder="蓝奏云分享链接，如 https://wwbop.lanzouw.com/iXXXXXX">
      <input type="text" id="lzPwd" placeholder="密码（无则留空）" style="flex:0 0 120px">
      <button type="button" class="upd-btn-sm btn-primary" onclick="buildLanzouLink()">拼接</button>
    </div>
    <div class="upd-result-box" id="lzResult">
      <div style="font-size:12px;color:#6b7280;margin-bottom:4px">代理直链（直接填入上方发布表单）:</div>
      <div id="lzProxyUrl" class="mono">-</div>
      <div class="upd-result-actions">
        <button type="button" class="upd-btn-sm btn-primary" onclick="lzFillForm()">填入发布表单</button>
        <button type="button" class="upd-btn-sm" onclick="lzCopy()">复制</button>
        <button type="button" class="upd-btn-sm" onclick="lzTest()">测试解析</button>
      </div>
    </div>
  </div>
</div>

<!-- ============ 已发布版本列表 ============ -->
<div class="upd-card">
  <div class="upd-card-head">
    <div class="title">已发布的版本</div>
    <div class="hint">共 <?php echo count($updates); ?> 条记录</div>
  </div>

  <!-- 产品过滤 tabs（纯前端显隐） -->
  <div class="upd-tabs" id="updTabs">
    <div class="upd-tab active" data-filter="all">全部</div>
    <div class="upd-tab" data-filter="gateway">封挂网关</div>
    <div class="upd-tab" data-filter="m2plugin">M2插件</div>
    <div class="upd-tab" data-filter="loader">GameLoader</div>
  </div>

  <table class="upd-table" id="updTable">
    <thead>
      <tr>
        <th style="width:120px">产品</th>
        <th style="width:80px">版本</th>
        <th style="width:210px">MD5</th>
        <th style="width:90px">大小</th>
        <th>更新说明</th>
        <th style="width:110px">状态</th>
        <th style="width:320px">操作</th>
        <th style="width:90px">发布时间</th>
      </tr>
    </thead>
    <tbody>
      <?php if (empty($updates)): ?>
      <tr><td colspan="8" class="upd-empty">暂无版本记录，用上方表单发布第一个版本</td></tr>
      <?php endif; ?>
      <?php foreach ($updates as $u): $isLoader = ($u['_src'] === 'loader');
        $_sz = isset($u['file_size']) && intval($u['file_size']) > 0
          ? number_format($u['file_size'] / 1048576, 1) . 'M'
          : '-';
        $_tm = isset($u['created_at']) ? substr($u['created_at'], 5, 11) : '-';
      ?>
      <tr data-product="<?php echo h($u['product']); ?>">
        <td>
          <?php
            $_cls = 'upd-tag ';
            if ($u['product'] === 'gateway') $_cls .= 'upd-tag-blue';
            elseif ($u['product'] === 'm2plugin') $_cls .= 'upd-tag-green';
            else $_cls .= 'upd-tag-gray';
          ?>
          <span class="<?php echo $_cls; ?>"><?php echo h($prodLabels[$u['product']] ?? $u['product']); ?></span>
        </td>
        <td><b><?php echo h($u['version']); ?></b></td>
        <td class="upd-md5"><?php echo h($u['md5']); ?></td>
        <td><?php echo $_sz; ?></td>
        <td style="max-width:260px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap"
            title="<?php echo h($u['release_note']); ?>">
          <?php echo h($u['release_note'] ?: '-'); ?>
        </td>
        <td>
          <?php echo $u['enabled']
            ? '<span class="upd-tag upd-tag-green">启用</span>'
            : '<span class="upd-tag upd-tag-gray">停用</span>'; ?>
          <?php if (!empty($u['force_update'])): ?>
            <span class="upd-tag upd-tag-red" style="margin-left:4px">强制</span>
          <?php endif; ?>
        </td>
        <td>
          <div class="upd-action-btns">
            <form method="post">
              <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
              <input type="hidden" name="action" value="toggle">
              <input type="hidden" name="product" value="<?php echo h($u['product']); ?>">
              <input type="hidden" name="id" value="<?php echo (int)$u['id']; ?>">
              <?php if ($isLoader && $u['enabled']): ?>
              <button type="submit" class="upd-btn-sm" disabled>当前版本</button>
              <?php else: ?>
              <button type="submit" class="upd-btn-sm btn-warn">
                <?php echo $u['enabled'] ? '停用' : '启用'; ?>
              </button>
              <?php endif; ?>
            </form>
            <?php if (!$isLoader): ?>
            <form method="post">
              <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
              <input type="hidden" name="action" value="toggle_force">
              <input type="hidden" name="product" value="<?php echo h($u['product']); ?>">
              <input type="hidden" name="id" value="<?php echo (int)$u['id']; ?>">
              <button type="submit" class="upd-btn-sm">
                <?php echo empty($u['force_update']) ? '设为强制' : '取消强制'; ?>
              </button>
            </form>
            <?php endif; ?>
            <form method="post" onsubmit="return confirm('确定删除该版本? 此操作不可撤销')">
              <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
              <input type="hidden" name="action" value="delete">
              <input type="hidden" name="product" value="<?php echo h($u['product']); ?>">
              <input type="hidden" name="id" value="<?php echo (int)$u['id']; ?>">
              <button type="submit" class="upd-btn-sm btn-danger">删除</button>
            </form>
          </div>
        </td>
        <td style="color:#6b7280;font-size:12px"><?php echo $_tm; ?></td>
      </tr>
      <?php endforeach; ?>
    </tbody>
  </table>
</div>

<!-- ============ 帮助卡片 ============ -->
<div class="upd-help-card">
  <h4>蓝奏云直链发布流程</h4>
  <ol>
    <li>登录蓝奏云 <code>https://pc.woozooo.com</code>，上传目标文件（exe/dll），右键复制分享链接</li>
    <li>在本页"蓝奏云直链拼接"工具粘贴分享链接，填入密码（如有），点"拼接"得到代理直链</li>
    <li>用"MD5计算工具"对本地相同文件计算哈希并一键填入表单</li>
    <li>在"发布新版本"表单中补齐产品、版本号、更新说明后发布</li>
  </ol>
  <p>免费蓝奏云分享链接会过期，但经 <code>lanzou.php</code> 代理的直链每次下载实时解析，永不过期；
  若部署了多台网关，确保每台网关都有 lanzou.php。</p>
</div>

<script>
// 产品切换: loader为字符串版本号且无强制更新
function onProductChange() {
    var isLoader = document.getElementById('updProduct').value === 'loader';
    document.getElementById('updVersion').placeholder = isLoader ? '如 1.0.3' : '如 101(正整数, 必须大于客户端当前版本)';
    document.getElementById('forceGroup').style.display = isLoader ? 'none' : 'block';
}
onProductChange();

// MD5(RFC 1321标准实现, 表驱动)
// v1.4.3 修复: 原"loader.php移植版"是坏算法——round2/round3各只有12步(缺8步)、
// 多处ff/gg混用、k[0]重复——对任何输入都产出错误MD5, 导致发布记录的MD5
// 从来没有对过(M2插件端校验必然失败)。本实现按RFC 1321规范重写, 已用
// 标准向量("", "abc", fox)与PowerShell二进制对照(0..255重复100次)双重验证。
var MD5_T = [];
for (var _mi = 0; _mi < 64; _mi++) MD5_T[_mi] = Math.floor(4294967296 * Math.abs(Math.sin(_mi + 1))) | 0;
var MD5_SHIFTS = [[7,12,17,22],[5,9,14,20],[4,11,16,23],[6,10,15,21]];
function md5cycle(x, k) {
    var r = [x[0], x[1], x[2], x[3]];
    for (var i = 0; i < 64; i++) {
        var rnd = i >> 4, j = i & 3, s = MD5_SHIFTS[rnd][j], idx;
        if (rnd === 0) idx = i;
        else if (rnd === 1) idx = (5 * i + 1) & 15;
        else if (rnd === 2) idx = (3 * i + 5) & 15;
        else idx = (7 * i) & 15;
        var f;
        if (rnd === 0) f = (r[1] & r[2]) | ((~r[1]) & r[3]);
        else if (rnd === 1) f = (r[1] & r[3]) | (r[2] & (~r[3]));
        else if (rnd === 2) f = r[1] ^ r[2] ^ r[3];
        else f = r[2] ^ (r[1] | (~r[3]));
        var v = (r[0] + f + k[idx] + MD5_T[i]) & 0xFFFFFFFF;
        v = ((v << s) | (v >>> (32 - s))) & 0xFFFFFFFF;
        var na = (r[1] + v) & 0xFFFFFFFF;
        r = [r[3], na, r[1], r[2]];
    }
    x[0] = add32(r[0], x[0]); x[1] = add32(r[1], x[1]);
    x[2] = add32(r[2], x[2]); x[3] = add32(r[3], x[3]);
}
function md51(s) {
    var n = s.length, state = [1732584193, -271733879, -1732584194, 271733878], i;
    for (i = 64; i <= n; i += 64) { md5cycle(state, md5blk(s.substring(i - 64, i))); }
    s = s.substring(i - 64);
    var tail = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0];
    for (i = 0; i < s.length; i++) tail[i >> 2] |= s.charCodeAt(i) << ((i % 4) << 3);
    tail[i >> 2] |= 0x80 << ((i % 4) << 3);
    if (i > 55) { md5cycle(state, tail); for (i = 0; i < 16; i++) tail[i] = 0; }
    tail[14] = n * 8;
    md5cycle(state, tail);
    return state;
}
function md5blk(s) {
    var md5blks = [], i;
    for (i = 0; i < 64; i += 4) {
        md5blks[i >> 2] = s.charCodeAt(i) + (s.charCodeAt(i + 1) << 8) + (s.charCodeAt(i + 2) << 16) + (s.charCodeAt(i + 3) << 24);
    }
    return md5blks;
}
var hex_chr = '0123456789abcdef'.split('');
function rhex(n) {
    var s = '', j = 0;
    for (; j < 4; j++) s += hex_chr[(n >> (j * 8 + 4)) & 0x0F] + hex_chr[(n >> (j * 8)) & 0x0F];
    return s;
}
function hex(x) { for (var i = 0; i < x.length; i++) x[i] = rhex(x[i]); return x.join(''); }
function md5(s) { return hex(md51(s)); }
function add32(a, b) { return (a + b) & 0xFFFFFFFF; }

// 文件MD5计算: FileReader读ArrayBuffer -> 二进制串(每字符1字节, 与md51算法
// 的charCodeAt按低8位分块逻辑兼容) -> 复用上方md5()计算。
// 分块String.fromCharCode避免apply栈溢出(0x8000字节/次)。
function calcFileMD5() {
    var f = document.getElementById('calcFile').files[0];
    if (!f) { alert('请先选择文件'); return; }
    var btn = document.getElementById('calcBtn');
    btn.disabled = true;
    btn.textContent = '计算中...';
    var reader = new FileReader();
    reader.onload = function (e) {
        try {
            var bytes = new Uint8Array(e.target.result);
            var parts = [], CHUNK = 0x8000;
            for (var i = 0; i < bytes.length; i += CHUNK) {
                parts.push(String.fromCharCode.apply(null, bytes.subarray(i, i + CHUNK)));
            }
            var bin = parts.join('');
            document.getElementById('calcName').textContent = f.name;
            document.getElementById('calcSize').textContent = bytes.length;
            document.getElementById('calcMD5').textContent = md5(bin);
            document.getElementById('calcResult').style.display = 'block';
        } catch (ex) {
            alert('计算失败: ' + ex.message);
        } finally {
            btn.textContent = '计算MD5';
            btn.disabled = false;
        }
    };
    reader.onerror = function () {
        alert('文件读取失败');
        btn.textContent = '计算MD5';
        btn.disabled = false;
    };
    reader.readAsArrayBuffer(f);
}

function fillFormFromCalc() {
    var size = document.getElementById('calcSize').textContent;
    var md5val = document.getElementById('calcMD5').textContent;
    if (size && size !== '-') document.querySelector('input[name="file_size"]').value = size;
    if (md5val && md5val !== '-') document.querySelector('input[name="md5"]').value = md5val;
}

// ==================== 蓝奏云直链拼接 ====================
// 生成形如 https://网关/lanzou.php?url=<编码后的分享链接>&pwd=密码&type=down 的代理直链。
//lanzou.php实时解析并302到CDN真实文件, 发布表单里填这条即可:
// - 不受蓝奏云直链时效影响(每次下载实时解析)
// - url参数必须整体URL编码(分享链接里的/和:会被部分客户端误解析)
// - pwd/type是lanzou.php的顶层参数, 不编码进url内
// 网关地址可自由填写(lanzou.php不一定部署在本站根路径), localStorage记忆。
(function () {
    var saved = '';
    try { saved = localStorage.getItem('lzGateway') || ''; } catch (e) {}
    if (saved) document.getElementById('lzGateway').value = saved;
})();

// "用本站地址"按钮: 回填当前站点根路径
function lzUseLocal() {
    document.getElementById('lzGateway').value = location.origin + '/';
}

function buildLanzouLink() {
    var share = document.getElementById('lzShareUrl').value.trim();
    var pwd = document.getElementById('lzPwd').value.trim();
    var gw = document.getElementById('lzGateway').value.trim();
    if (share === '') { alert('请先粘贴蓝奏云分享链接'); return; }
    if (share.indexOf('lanzo') < 0) {
        if (!confirm('链接看起来不是蓝奏云分享页(不含lanzo), 确定继续拼接?')) return;
    }
    if (gw === '') {
        gw = location.origin + '/';
    } else {
        // 规范化: 必须以/结尾(?url=前不能直接跟文件名)
        if (gw.charAt(gw.length - 1) !== '/') gw += '/';
        if (gw.indexOf('http') !== 0) gw = 'https://' + gw;
        try { localStorage.setItem('lzGateway', gw); } catch (e) {}
    }
    var proxy = gw + '?url=' + encodeURIComponent(share) + '&type=down';
    if (pwd !== '') proxy += '&pwd=' + encodeURIComponent(pwd);
    document.getElementById('lzProxyUrl').textContent = proxy;
    document.getElementById('lzResult').style.display = 'block';
}

// 一键填入发布表单的下载直链字段
function lzFillForm() {
    var url = document.getElementById('lzProxyUrl').textContent;
    if (url && url !== '-') {
        document.querySelector('input[name="file_url"]').value = url;
        alert('已填入下载直链, 请补齐版本号/MD5/大小后发布');
    }
}

// 复制直链到剪贴板(document.execCommand兼容旧浏览器)
function lzCopy() {
    var url = document.getElementById('lzProxyUrl').textContent;
    if (!url || url === '-') return;
    if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(url).then(function () { alert('已复制'); });
    } else {
        var ta = document.createElement('textarea');
        ta.value = url;
        document.body.appendChild(ta);
        ta.select();
        document.execCommand('copy');
        document.body.removeChild(ta);
        alert('已复制');
    }
}

// 新窗口测试直链(JSON模式看解析结果, 不直接下载大文件)
function lzTest() {
    var url = document.getElementById('lzProxyUrl').textContent;
    if (!url || url === '-') return;
    // 把type=down换成空参, 返回JSON直链便于人工确认解析是否成功
    var jsonUrl = url.replace('&type=down', '');
    window.open(jsonUrl, '_blank');
}

// ===== v1.4.4 新增: 产品过滤 tabs + calcResult/lzResult 类名兼容 =====
(function () {
    var tabs = document.querySelectorAll('#updTabs .upd-tab');
    var rows = document.querySelectorAll('#updTable tbody tr[data-product]');
    function applyFilter(filter) {
        for (var i = 0; i < tabs.length; i++) {
            tabs[i].classList.toggle('active', tabs[i].dataset.filter === filter);
        }
        for (var j = 0; j < rows.length; j++) {
            rows[j].style.display =
                (filter === 'all' || rows[j].dataset.product === filter) ? '' : 'none';
        }
    }
    for (var k = 0; k < tabs.length; k++) {
        (function (t) {
            t.addEventListener('click', function () { applyFilter(t.dataset.filter); });
        })(tabs[k]);
    }
})();
// calcMD5 / buildLanzouLink / fill / lzFillForm 对新 CSS 的兼容：
// 新样式默认 .upd-result-box { display:none }, JS 原逻辑直接设 style.display
// 能覆盖默认值, 无需额外改动; 新增 class=show 仅为备用路径。
(function () {
    // calcBtn 状态修正: 如果刷新后文件已选中(罕见), 则启用按钮
    var f = document.getElementById('calcFile');
    if (f && f.files && f.files.length) {
        var b = document.getElementById('calcBtn');
        if (b) b.disabled = false;
    }
})();
</script>
<?php require_once __DIR__ . '/_footer.php'; ?>
