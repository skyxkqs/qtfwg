<?php
/**
 * 进程白名单管理 (v3)
 * 封挂网关在采集"待审候选"之前, 用本表过滤正常软件(浏览器/输入法/开发工具等),
 * 避免正常程序刷屏待审核页。改动会 bump_version, 触发网关重新同步。
 */
require_once __DIR__ . '/_header.php';

$adminId  = $_SESSION['admin_id'];
$msg      = '';
$msgType  = '';

// 懒建表(兜底; 正常由 install.php / upgrade.php 建)
try {
    db()->exec("CREATE TABLE IF NOT EXISTS `process_whitelist` (
        `id` INT AUTO_INCREMENT PRIMARY KEY,
        `name` VARCHAR(255) NOT NULL DEFAULT '',
        `md5` CHAR(32) NOT NULL DEFAULT '',
        `path` VARCHAR(255) NOT NULL DEFAULT '',
        `window_class` VARCHAR(128) NOT NULL DEFAULT '',
        `window_title` VARCHAR(255) NOT NULL DEFAULT '',
        `window_md5_utf8` CHAR(32) NOT NULL DEFAULT '',
        `window_md5_gbk` CHAR(32) NOT NULL DEFAULT '',
        `note` VARCHAR(255) NOT NULL DEFAULT '',
        `enabled` TINYINT(1) DEFAULT 1,
        `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
        INDEX `idx_name` (`name`),
        INDEX `idx_md5` (`md5`),
        INDEX `idx_enabled` (`enabled`)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
} catch (PDOException $e) {
}
// v3.x 迁移: 老表补"窗口维度"列(窗口候选也能加白)
foreach (array(
    'window_class'    => "VARCHAR(128) NOT NULL DEFAULT ''",
    'window_title'    => "VARCHAR(255) NOT NULL DEFAULT ''",
    'window_md5_utf8' => "CHAR(32) NOT NULL DEFAULT ''",
    'window_md5_gbk'  => "CHAR(32) NOT NULL DEFAULT ''",
) as $wcol => $wddl) {
    try { db()->exec("ALTER TABLE `process_whitelist` ADD COLUMN `{$wcol}` {$wddl}"); } catch (PDOException $e) {}
}

// ========== 处理操作 ==========
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    $action = $_POST['action'] ?? '';

    if ($action === 'save') {
        $id   = intval($_POST['id'] ?? 0);
        $name = mb_substr(trim($_POST['name'] ?? ''), 0, 255, 'UTF-8');
        $md5  = strtolower(preg_replace('/[^0-9a-fA-F]/', '', $_POST['md5'] ?? ''));
        if ($md5 !== '' && strlen($md5) !== 32) $md5 = '';
        $path = mb_substr(trim($_POST['path'] ?? ''), 0, 255, 'UTF-8');
        // v3.x 窗口维度(窗口候选也能加白; 网关按这些字段过滤窗口候选)
        $wclass = mb_substr(trim($_POST['window_class'] ?? ''), 0, 128, 'UTF-8');
        $wtitle = mb_substr(trim($_POST['window_title'] ?? ''), 0, 255, 'UTF-8');
        $wmu = strtolower(preg_replace('/[^0-9a-fA-F]/', '', $_POST['window_md5_utf8'] ?? ''));
        if (strlen($wmu) !== 32) $wmu = '';
        $wmg = strtolower(preg_replace('/[^0-9a-fA-F]/', '', $_POST['window_md5_gbk'] ?? ''));
        if (strlen($wmg) !== 32) $wmg = '';
        $note = mb_substr(trim($_POST['note'] ?? ''), 0, 255, 'UTF-8');
        $enabled = isset($_POST['enabled']) ? 1 : 0;

        if ($name === '' && $md5 === '' && $path === '' && $wclass === '' && $wtitle === '' && $wmu === '' && $wmg === '') {
            $msg = '进程名 / MD5 / 路径 / 窗口类名 / 窗口名 / 窗口MD5 至少填一个';
            $msgType = 'error';
        } else {
            try {
                if ($id > 0) {
                    $stmt = db()->prepare('UPDATE process_whitelist SET name=?, md5=?, path=?, window_class=?, window_title=?, window_md5_utf8=?, window_md5_gbk=?, note=?, enabled=? WHERE id=?');
                    $stmt->execute([$name, $md5, $path, $wclass, $wtitle, $wmu, $wmg, $note, $enabled, $id]);
                    write_op_log($adminId, 'edit_whitelist', $name, "ID:{$id}");
                    $msg = '白名单已更新';
                } else {
                    $stmt = db()->prepare('INSERT INTO process_whitelist (name, md5, path, window_class, window_title, window_md5_utf8, window_md5_gbk, note, enabled, created_at) VALUES (?,?,?,?,?,?,?,?,?,NOW())');
                    $stmt->execute([$name, $md5, $path, $wclass, $wtitle, $wmu, $wmg, $note, $enabled]);
                    write_op_log($adminId, 'add_whitelist', $name, "md5:{$md5} wclass:{$wclass} wtitle:{$wtitle}");
                    $msg = '白名单已添加';
                }
                bump_version();
                $msgType = 'success';
            } catch (PDOException $e) {
                $msg = '保存失败: ' . $e->getMessage();
                $msgType = 'error';
            }
        }
    }

    if ($action === 'cleanup_bogus') {
        require_role('superadmin');
        try {
            // 清理旧版"窗口候选加白"留下的死数据: name=窗口:xxx 且没有任何可匹配维度
            $n = db()->exec("DELETE FROM process_whitelist WHERE name LIKE '窗口:%' AND md5 = '' AND path = '' AND window_class = '' AND window_md5_utf8 = '' AND window_md5_gbk = ''");
            bump_version();
            $msg = '已清理无效白名单 ' . intval($n) . ' 条';
            $msgType = 'success';
        } catch (PDOException $e) {
            $msg = '清理失败: ' . $e->getMessage();
            $msgType = 'error';
        }
    }

    if ($action === 'delete') {
        require_role('superadmin');
        $id = intval($_POST['id'] ?? 0);
        try {
            db()->prepare('DELETE FROM process_whitelist WHERE id=?')->execute([$id]);
            bump_version();
            write_op_log($adminId, 'del_whitelist', '', "ID:{$id}");
            $msg = '已删除';
            $msgType = 'success';
        } catch (PDOException $e) {
            $msg = '删除失败: ' . $e->getMessage();
            $msgType = 'error';
        }
    }

    if ($action === 'toggle') {
        $id = intval($_POST['id'] ?? 0);
        try {
            db()->prepare('UPDATE process_whitelist SET enabled = 1 - enabled WHERE id=?')->execute([$id]);
            bump_version();
            $msg = '状态已切换';
            $msgType = 'success';
        } catch (PDOException $e) {
            $msg = '操作失败: ' . $e->getMessage();
            $msgType = 'error';
        }
    }
}

// ========== 查询 ==========
$kw = trim($_GET['kw'] ?? '');
$where = '';
$params = [];
if ($kw !== '') {
    $where = 'WHERE name LIKE ? OR md5 LIKE ? OR path LIKE ? OR window_class LIKE ? OR window_title LIKE ?';
    $params = ["%$kw%", "%$kw%", "%$kw%", "%$kw%", "%$kw%"];
}
try {
    $stmt = db()->prepare("SELECT * FROM process_whitelist {$where} ORDER BY id DESC LIMIT 500");
    $stmt->execute($params);
    $list = $stmt->fetchAll();
} catch (PDOException $e) {
    $list = [];
}

$editId = intval($_GET['edit'] ?? 0);
$editRow = null;
foreach ($list as $r) {
    if ((int)$r['id'] === $editId) { $editRow = $r; break; }
}
?>

<div class="page-header">
    <h1>进程白名单</h1>
    <p class="page-desc">封挂网关采集候选前按此表过滤。命中的进程不会进入待审特征列表（正常软件不再刷屏）。</p>
</div>

<?php if ($msg): ?>
<div class="alert alert-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<div class="card">
    <h2>
        白名单 (<?php echo count($list); ?>)
        <span class="actions">
            <?php if (($adminRole ?? 'operator') === 'superadmin'): ?>
            <form method="post" style="display:inline" onsubmit="return confirm('清理掉旧版遗留的无效白名单(窗口:xxx, 无任何可匹配维度)?')">
                <input type="hidden" name="action" value="cleanup_bogus">
                <button class="btn btn-default btn-sm" title="删除旧版窗口候选加白留下的死数据">清理无效白名单</button>
            </form>
            <?php endif; ?>
            <button class="btn btn-primary btn-sm" onclick="document.getElementById('wlModal').classList.add('show')">+ 添加白名单</button>
        </span>
    </h2>

    <form method="get" class="toolbar">
        <input type="text" name="kw" value="<?php echo h($kw); ?>" placeholder="按 进程名 / MD5 / 路径 搜索">
        <button type="submit" class="btn btn-default btn-sm">搜索</button>
        <a href="whitelist.php" class="btn btn-default btn-sm">重置</a>
    </form>

    <?php if (empty($list)): ?>
        <div class="empty"><span class="empty-icon">🛡</span>暂无白名单</div>
    <?php else: ?>
    <div class="table-wrap">
    <table>
        <thead>
        <tr>
            <th>ID</th>
            <th>进程名</th>
            <th>MD5</th>
            <th>路径</th>
            <th>窗口(类名 / 窗口名 / 窗口MD5)</th>
            <th>备注</th>
            <th>状态</th>
            <th>创建时间</th>
            <th>操作</th>
        </tr>
        </thead>
        <tbody>
        <?php foreach ($list as $row): ?>
        <tr>
            <td><?php echo $row['id']; ?></td>
            <td><?php echo $row['name'] !== '' ? h($row['name']) : '<span style="color:#ccc">-</span>'; ?></td>
            <td><?php echo $row['md5'] !== '' ? '<code style="font-size:11px">' . h($row['md5']) . '</code>' : '<span style="color:#ccc">-</span>'; ?></td>
            <td style="max-width:280px;word-break:break-all;font-size:12px;color:#666"><?php echo $row['path'] !== '' ? h($row['path']) : '<span style="color:#ccc">-</span>'; ?></td>
            <td style="font-size:12px;color:#7a5b2a;word-break:break-all">
                <?php
                $rwc = strval($row['window_class'] ?? ''); $rwt = strval($row['window_title'] ?? '');
                $rwu = strval($row['window_md5_utf8'] ?? ''); $rwg = strval($row['window_md5_gbk'] ?? '');
                if ($rwc === '' && $rwt === '' && $rwu === '') { echo '<span style="color:#ccc">-</span>'; }
                else {
                    if ($rwc !== '') echo '<div><b>类名:</b> ' . h($rwc) . '</div>';
                    if ($rwt !== '') echo '<div><b>窗口:</b> ' . h($rwt) . '</div>';
                    if ($rwu !== '') echo '<div><b>MD5-U8:</b> <code style="font-size:10px">' . h($rwu) . '</code></div>';
                    if ($rwg !== '' && strcasecmp($rwg, $rwu) !== 0) echo '<div><b>MD5-GBK:</b> <code style="font-size:10px">' . h($rwg) . '</code></div>';
                }
                ?>
            </td>
            <td style="color:#666;font-size:12px"><?php echo h($row['note']); ?></td>
            <td>
                <?php if ($row['enabled']): ?>
                    <span class="tag tag-green">启用</span>
                <?php else: ?>
                    <span class="tag tag-gray">禁用</span>
                <?php endif; ?>
            </td>
            <td><?php echo h($row['created_at']); ?></td>
            <td>
                <div class="actions">
                    <a href="whitelist.php?edit=<?php echo $row['id']; ?>&kw=<?php echo urlencode($kw); ?>" class="btn btn-sm btn-default">编辑</a>
                    <form method="post" style="display:inline">
                        <input type="hidden" name="action" value="toggle">
                        <input type="hidden" name="id" value="<?php echo $row['id']; ?>">
                        <button class="btn btn-sm <?php echo $row['enabled'] ? 'btn-warning' : 'btn-primary'; ?>"><?php echo $row['enabled'] ? '禁用' : '启用'; ?></button>
                    </form>
                    <?php if ($adminRole === 'superadmin'): ?>
                    <form method="post" style="display:inline" onsubmit="return confirm('确定删除此白名单?')">
                        <input type="hidden" name="action" value="delete">
                        <input type="hidden" name="id" value="<?php echo $row['id']; ?>">
                        <button class="btn btn-sm btn-danger">删除</button>
                    </form>
                    <?php endif; ?>
                </div>
            </td>
        </tr>
        <?php endforeach; ?>
        </tbody>
    </table>
    </div>
    <?php endif; ?>
</div>

<!-- 添加/编辑弹窗 -->
<div class="modal-overlay" id="wlModal" style="<?php echo $editRow ? 'display:flex' : ''; ?>">
    <div class="modal">
        <div class="modal-header">
            <h3><?php echo $editRow ? '编辑白名单' : '添加白名单'; ?></h3>
            <button class="close" onclick="location.href='whitelist.php'">&times;</button>
        </div>
        <form method="post">
            <input type="hidden" name="action" value="save">
            <input type="hidden" name="id" value="<?php echo $editRow['id'] ?? 0; ?>">
            <div class="modal-body">
                <div class="form-group">
                    <label>进程名</label>
                    <input type="text" name="name" maxlength="255" value="<?php echo h($editRow['name'] ?? ''); ?>" placeholder="如: chrome.exe（可留空, 用MD5/路径匹配）">
                </div>
                <div class="form-group">
                    <label>文件 MD5（可选）</label>
                    <input type="text" name="md5" maxlength="32" value="<?php echo h($editRow['md5'] ?? ''); ?>" placeholder="32位十六进制">
                </div>
                <div class="form-group">
                    <label>路径（可选，前缀匹配）</label>
                    <input type="text" name="path" maxlength="255" value="<?php echo h($editRow['path'] ?? ''); ?>" placeholder="如: C:\Program Files\...">
                </div>
                <div style="border-top:1px dashed #e8e8e8;margin:6px 0;padding-top:8px">
                    <p style="color:#999;font-size:12px;margin:0 0 6px">窗口维度（可选；窗口类候选加白用，网关按"类名/窗口名/窗口MD5"过滤窗口候选）</p>
                    <div class="form-group">
                        <label>窗口类名</label>
                        <input type="text" name="window_class" maxlength="128" value="<?php echo h($editRow['window_class'] ?? ''); ?>" placeholder="如: CabinetWClass">
                    </div>
                    <div class="form-group">
                        <label>窗口名（标题）</label>
                        <input type="text" name="window_title" maxlength="255" value="<?php echo h($editRow['window_title'] ?? ''); ?>" placeholder="窗口标题">
                    </div>
                    <div class="form-group">
                        <label>窗口MD5-UTF8（可选）</label>
                        <input type="text" name="window_md5_utf8" maxlength="32" value="<?php echo h($editRow['window_md5_utf8'] ?? ''); ?>" placeholder="32位十六进制">
                    </div>
                    <div class="form-group">
                        <label>窗口MD5-GBK（可选）</label>
                        <input type="text" name="window_md5_gbk" maxlength="32" value="<?php echo h($editRow['window_md5_gbk'] ?? ''); ?>" placeholder="32位十六进制">
                    </div>
                </div>
                <div class="form-group">
                    <label>备注</label>
                    <input type="text" name="note" maxlength="255" value="<?php echo h($editRow['note'] ?? ''); ?>" placeholder="可选说明">
                </div>
                <div class="form-group">
                    <label style="display:flex;align-items:center;gap:8px;cursor:pointer">
                        <input type="checkbox" name="enabled" <?php echo ($editRow['enabled'] ?? 1) ? 'checked' : ''; ?>>
                        启用此白名单
                    </label>
                </div>
                <p style="color:#999;font-size:12px">进程名 / MD5 / 路径 / 窗口类名 / 窗口名 / 窗口MD5 至少填一个。保存后网关同步时生效。</p>
            </div>
            <div class="modal-footer">
                <a href="whitelist.php" class="btn btn-default">取消</a>
                <button type="submit" class="btn btn-primary">保存</button>
            </div>
        </form>
    </div>
</div>

<?php require_once __DIR__ . '/_footer.php'; ?>
