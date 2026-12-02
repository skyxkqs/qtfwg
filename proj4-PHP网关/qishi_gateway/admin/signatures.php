<?php
/**
 * 特征库管理
 */
require_once __DIR__ . '/_header.php';

$adminId = $_SESSION['admin_id'];
$msg = '';
$msgType = '';

// ========== 处理操作 ==========
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    $action = $_POST['action'] ?? '';

    // 新增/编辑
    if ($action === 'save') {
        $id = intval($_POST['id'] ?? 0);
        $name = trim($_POST['name'] ?? '');
        $type = $_POST['type'] ?? 'process';
        $pattern = trim($_POST['pattern'] ?? '');
        $actionType = $_POST['action_type'] ?? 'kick';
        $category = mb_substr(trim($_POST['category'] ?? ''), 0, 32, 'UTF-8');
        $remark   = mb_substr(trim($_POST['remark'] ?? ''), 0, 255, 'UTF-8');
        $source   = mb_substr(trim($_POST['source'] ?? ''), 0, 32, 'UTF-8');
        if (!in_array($actionType, ['kick', 'ban', 'warn'], true)) $actionType = 'kick';
        $enabled = isset($_POST['enabled']) ? 1 : 0;

        // type白名单校验
        $allowedTypes = ['process', 'window', 'window_md5', 'blacklist', 'memory', 'file_hash'];
        if (!in_array($type, $allowedTypes, true)) {
            $msg = '非法的特征类型';
            $msgType = 'error';
        } elseif (empty($name) || empty($pattern)) {
            $msg = '名称和特征值不能为空';
            $msgType = 'error';
        } else {
            try {
                if ($id > 0) {
                    $stmt = db()->prepare(
                        'UPDATE signatures SET name=?, type=?, pattern=?, action=?, category=?, remark=?, source=?, enabled=? WHERE id=?'
                    );
                    $stmt->execute([$name, $type, $pattern, $actionType, $category, $remark, $source, $enabled, $id]);
                    write_op_log($adminId, 'edit_signature', $name, "ID:{$id}");
                    $msg = '特征已更新';
                } else {
                    $stmt = db()->prepare(
                        'INSERT INTO signatures (name, type, pattern, action, category, remark, source, enabled, version, created_at)
                         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NOW())'
                    );
                    $stmt->execute([$name, $type, $pattern, $actionType, $category, $remark, $source, $enabled, get_max_version() + 1]);
                    write_op_log($adminId, 'add_signature', $name, "类型:{$type}");
                    $msg = '特征已添加';
                }
                bump_version();
                $msgType = 'success';
            } catch (PDOException $e) {
                $msg = '保存失败: ' . $e->getMessage();
                $msgType = 'error';
            }
        }
    }

    // 删除(仅超级管理员)
    if ($action === 'delete') {
        require_role('superadmin');
        $id = intval($_POST['id'] ?? 0);
        try {
            $stmt = db()->prepare('SELECT name FROM signatures WHERE id = ?');
            $stmt->execute([$id]);
            $row = $stmt->fetch();
            if ($row) {
                db()->prepare('DELETE FROM signatures WHERE id = ?')->execute([$id]);
                bump_version();
                write_op_log($adminId, 'delete_signature', $row['name'], "ID:{$id}");
                $msg = '特征已删除';
                $msgType = 'success';
            }
        } catch (PDOException $e) {
            $msg = '删除失败: ' . $e->getMessage();
            $msgType = 'error';
        }
    }

    // 切换启用状态
    if ($action === 'toggle') {
        $id = intval($_POST['id'] ?? 0);
        try {
            $stmt = db()->prepare('SELECT name, enabled FROM signatures WHERE id = ?');
            $stmt->execute([$id]);
            $row = $stmt->fetch();
            if ($row) {
                $newEnabled = $row['enabled'] ? 0 : 1;
                db()->prepare('UPDATE signatures SET enabled = ? WHERE id = ?')->execute([$newEnabled, $id]);
                bump_version();
                write_op_log($adminId, 'toggle_signature', $row['name'], $newEnabled ? '启用' : '禁用');
                $msg = $newEnabled ? '已启用' : '已禁用';
                $msgType = 'success';
            }
        } catch (PDOException $e) {
            $msg = '操作失败: ' . $e->getMessage();
            $msgType = 'error';
        }
    }
}

$typeMap = ['process'=>'进程名','window'=>'窗口标题','window_md5'=>'窗口MD5','blacklist'=>'黑名单','memory'=>'内存特征','file_hash'=>'文件哈希'];
$actionMap = ['kick'=>'踢下线','ban'=>'封号','warn'=>'警告'];

// ========== 查询列表(按类型分Tab + 分页, 避免一页渲染1600+条卡顿) ==========
$typeFilter = $_GET['type'] ?? '';
if ($typeFilter !== '' && !isset($typeMap[$typeFilter])) { $typeFilter = ''; }

$perPage = 100;
$page = max(1, intval($_GET['page'] ?? 1));
$typeCounts = [];
$totalAll = 0;
$totalRows = 0;
$totalPages = 1;
$list = [];
$currentVersion = 0;

try {
    // 各类型条数(用于Tab角标)
    $tcRows = db()->query('SELECT type, COUNT(*) AS cnt FROM signatures GROUP BY type')->fetchAll();
    foreach ($tcRows as $tr) {
        $typeCounts[$tr['type']] = (int)$tr['cnt'];
        $totalAll += (int)$tr['cnt'];
    }

    $where = [];
    $params = [];
    if ($typeFilter !== '') { $where[] = 'type = ?'; $params[] = $typeFilter; }
    $whereSql = empty($where) ? '' : 'WHERE ' . implode(' AND ', $where);

    // 当前筛选下总数
    $cntStmt = db()->prepare("SELECT COUNT(*) FROM signatures {$whereSql}");
    $cntStmt->execute($params);
    $totalRows = (int)$cntStmt->fetchColumn();
    $totalPages = max(1, (int)ceil($totalRows / $perPage));
    if ($page > $totalPages) { $page = $totalPages; }
    $offset = ($page - 1) * $perPage;

    // 仅取当前页(最多$perPage条), 大幅降低DOM渲染量
    $stmt = db()->prepare("SELECT * FROM signatures {$whereSql} ORDER BY id DESC LIMIT {$perPage} OFFSET {$offset}");
    $stmt->execute($params);
    $list = $stmt->fetchAll();
    $currentVersion = get_max_version();
} catch (PDOException $e) {
    $list = [];
}

// 编辑弹窗: 直接按ID取行, 不受当前分页/类型限制
$editId = intval($_GET['edit'] ?? 0);
$editRow = null;
if ($editId > 0) {
    try {
        $eStmt = db()->prepare('SELECT * FROM signatures WHERE id = ?');
        $eStmt->execute([$editId]);
        $editRow = $eStmt->fetch() ?: null;
    } catch (PDOException $e) { $editRow = null; }
}

// 保留当前Tab+页码的查询串(用于编辑/启停/删除后回到原位置)
$ctx = ($typeFilter !== '' ? 'type=' . urlencode($typeFilter) . '&' : '') . 'page=' . $page;
?>

<?php if ($msg): ?>
<div class="alert alert-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<div class="card">
    <h2>
        特征库管理
        <span style="font-size:12px;color:#999;font-weight:normal">当前版本: v<?php echo $currentVersion; ?></span>
        <span class="actions">
            <button class="btn btn-primary btn-sm" onclick="document.getElementById('editModal').classList.add('show')">+ 添加特征</button>
            <a href="import_features.php" class="btn btn-sm" style="margin-left:8px">导入XML</a>
            <a href="export_features.php" class="btn btn-sm" style="margin-left:8px">导出XML</a>
        </span>
    </h2>

    <?php
    // 类型Tab: 全部 + 各类型(带条数角标)
    $tabs = ['' => '全部'] + $typeMap;
    ?>
    <div style="display:flex;flex-wrap:wrap;gap:8px;margin-bottom:14px;padding-bottom:12px;border-bottom:1px solid #f0f0f0">
        <?php foreach ($tabs as $k => $v):
            $cnt = $k === '' ? $totalAll : ($typeCounts[$k] ?? 0);
            $active = ($typeFilter === $k);
            $href = 'signatures.php' . ($k === '' ? '' : '?type=' . urlencode($k));
        ?>
        <a href="<?php echo $href; ?>" class="btn btn-sm <?php echo $active ? 'btn-primary' : 'btn-default'; ?>" style="margin:0">
            <?php echo h($v); ?> <span style="opacity:.75">(<?php echo $cnt; ?>)</span>
        </a>
        <?php endforeach; ?>
    </div>

    <div style="display:flex;align-items:center;gap:16px;margin-bottom:12px;font-size:13px;color:#999">
        <span>共 <?php echo $totalRows; ?> 条</span>
        <span>第 <?php echo $page; ?> / <?php echo $totalPages; ?> 页</span>
        <span>每页 <?php echo $perPage; ?> 条</span>
    </div>

    <?php if (empty($list)): ?>
        <div class="empty">暂无特征数据</div>
    <?php else: ?>
    <table>
        <thead>
        <tr>
            <th>ID</th>
            <th>名称</th>
            <th>类型</th>
            <th>分类</th>
            <th>特征值</th>
            <th>动作</th>
            <th>来源</th>
            <th>状态</th>
            <th>更新时间</th>
            <th>操作</th>
        </tr>
        </thead>
        <tbody>
        <?php foreach ($list as $row): ?>
        <tr>
            <td><?php echo $row['id']; ?></td>
            <td<?php echo !empty($row['remark']) ? ' title="' . h($row['remark']) . '"' : ''; ?>><?php echo h($row['name']); ?><?php if (!empty($row['remark'])): ?><span style="color:#bbb;font-size:11px"> ⓘ</span><?php endif; ?></td>
            <td><span class="tag tag-blue"><?php echo $typeMap[$row['type']] ?? $row['type']; ?></span></td>
            <td><?php echo ($row['category'] ?? '') !== '' ? h($row['category']) : '<span style="color:#ccc">-</span>'; ?></td>
            <td><code style="font-size:11px;word-break:break-all;max-width:300px;display:inline-block"><?php echo h($row['pattern']); ?></code></td>
            <td>
                <?php
                $a = $row['action'];
                $aTag = ['kick'=>'tag-orange','ban'=>'tag-red','warn'=>'tag-blue'];
                echo '<span class="tag ' . ($aTag[$a] ?? 'tag-gray') . '">' . ($actionMap[$a] ?? $a) . '</span>';
                ?>
            </td>
            <td><?php echo ($row['source'] ?? '') !== '' ? h($row['source']) : '<span style="color:#ccc">-</span>'; ?></td>
            <td>
                <?php if ($row['enabled']): ?>
                    <span class="tag tag-green">启用</span>
                <?php else: ?>
                    <span class="tag tag-gray">禁用</span>
                <?php endif; ?>
            </td>
            <td><?php echo h($row['updated_at'] ?: $row['created_at']); ?></td>
            <td>
                <div class="actions">
                    <a href="signatures.php?<?php echo $ctx; ?>&edit=<?php echo $row['id']; ?>" class="btn btn-sm btn-default">编辑</a>
                    <form method="post" action="signatures.php?<?php echo $ctx; ?>" style="display:inline">
                        <input type="hidden" name="action" value="toggle">
                        <input type="hidden" name="id" value="<?php echo $row['id']; ?>">
                        <button class="btn btn-sm <?php echo $row['enabled']?'btn-warning':'btn-primary'; ?>">
                            <?php echo $row['enabled']?'禁用':'启用'; ?>
                        </button>
                    </form>
                    <form method="post" action="signatures.php?<?php echo $ctx; ?>" style="display:inline" onsubmit="return confirm('确定删除此特征?')">
                        <input type="hidden" name="action" value="delete">
                        <input type="hidden" name="id" value="<?php echo $row['id']; ?>">
                        <button class="btn btn-sm btn-danger">删除</button>
                    </form>
                </div>
            </td>
        </tr>
        <?php endforeach; ?>
        </tbody>
    </table>

    <?php if ($totalPages > 1): ?>
    <div style="display:flex;justify-content:center;align-items:center;gap:6px;margin-top:18px;flex-wrap:wrap">
        <?php
        $qs = ($typeFilter !== '' ? 'type=' . urlencode($typeFilter) . '&' : '');
        $start = max(1, $page - 3);
        $end   = min($totalPages, $page + 3);
        ?>
        <a class="btn btn-sm btn-default" href="signatures.php?<?php echo $qs; ?>page=1">首页</a>
        <a class="btn btn-sm btn-default" href="signatures.php?<?php echo $qs; ?>page=<?php echo max(1, $page - 1); ?>">上一页</a>
        <?php if ($start > 1): ?><span style="color:#bbb">...</span><?php endif; ?>
        <?php for ($p = $start; $p <= $end; $p++): ?>
        <a class="btn btn-sm <?php echo $p === $page ? 'btn-primary' : 'btn-default'; ?>" href="signatures.php?<?php echo $qs; ?>page=<?php echo $p; ?>"><?php echo $p; ?></a>
        <?php endfor; ?>
        <?php if ($end < $totalPages): ?><span style="color:#bbb">...</span><?php endif; ?>
        <a class="btn btn-sm btn-default" href="signatures.php?<?php echo $qs; ?>page=<?php echo min($totalPages, $page + 1); ?>">下一页</a>
        <a class="btn btn-sm btn-default" href="signatures.php?<?php echo $qs; ?>page=<?php echo $totalPages; ?>">末页</a>
    </div>
    <?php endif; ?>
    <?php endif; ?>
</div>

<!-- 添加/编辑弹窗 -->
<div class="modal-overlay" id="editModal" style="<?php echo $editRow ? 'display:flex' : ''; ?>">
    <div class="modal">
        <div class="modal-header">
            <h3><?php echo $editRow ? '编辑特征' : '添加特征'; ?></h3>
            <button class="close" onclick="location.href='signatures.php?<?php echo $ctx; ?>'">&times;</button>
        </div>
        <form method="post" action="signatures.php?<?php echo $ctx; ?>">
            <input type="hidden" name="action" value="save">
            <input type="hidden" name="id" value="<?php echo $editRow['id'] ?? 0; ?>">
            <div class="modal-body">
                <div class="form-group">
                    <label>特征名称</label>
                    <input type="text" name="name" value="<?php echo h($editRow['name'] ?? ''); ?>" placeholder="如: 某某外挂" required>
                </div>
                <div class="form-row">
                    <div class="form-group">
                        <label>特征类型</label>
                        <select name="type">
                            <?php foreach ($typeMap as $k => $v): ?>
                            <option value="<?php echo $k; ?>" <?php echo ($editRow['type']??'process')===$k?'selected':''; ?>><?php echo $v; ?></option>
                            <?php endforeach; ?>
                        </select>
                    </div>
                    <div class="form-group">
                        <label>处理动作</label>
                        <select name="action_type">
                            <?php foreach ($actionMap as $k => $v): ?>
                            <option value="<?php echo $k; ?>" <?php echo ($editRow['action']??'kick')===$k?'selected':''; ?>><?php echo $v; ?></option>
                            <?php endforeach; ?>
                        </select>
                    </div>
                </div>
                <div class="form-group">
                    <label>特征值</label>
                    <textarea name="pattern" rows="3" placeholder="进程名/窗口标题/MD5/内存特征等" required><?php echo h($editRow['pattern'] ?? ''); ?></textarea>
                </div>
                <div class="form-row">
                    <div class="form-group">
                        <label>家族分类</label>
                        <input type="text" name="category" maxlength="32" value="<?php echo h($editRow['category'] ?? ''); ?>" placeholder="如: 变速 / 加速 / 注入">
                    </div>
                    <div class="form-group">
                        <label>来源</label>
                        <input type="text" name="source" maxlength="32" value="<?php echo h($editRow['source'] ?? ''); ?>" placeholder="如: 候选 / 手工 / 导入">
                    </div>
                </div>
                <div class="form-group">
                    <label>备注</label>
                    <input type="text" name="remark" maxlength="255" value="<?php echo h($editRow['remark'] ?? ''); ?>" placeholder="可选说明">
                </div>
                <div class="form-group">
                    <label style="display:flex;align-items:center;gap:8px;cursor:pointer">
                        <input type="checkbox" name="enabled" <?php echo ($editRow['enabled']??1)?'checked':''; ?>>
                        启用此特征
                    </label>
                </div>
                <p style="color:#999;font-size:12px">保存后特征库版本号自动+1, 封挂网关同步时获取最新版本</p>
            </div>
            <div class="modal-footer">
                <a href="signatures.php?<?php echo $ctx; ?>" class="btn btn-default">取消</a>
                <button type="submit" class="btn btn-primary">保存</button>
            </div>
        </form>
    </div>
</div>

<?php require_once __DIR__ . '/_footer.php'; ?>
