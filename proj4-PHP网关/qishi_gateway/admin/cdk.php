<?php
/**
 * CDK管理
 */
require_once __DIR__ . '/_header.php';

$adminId = $_SESSION['admin_id'];
$msg = '';
$msgType = '';

// ========== 处理操作 ==========
// v2.0.1: 生成/延期/禁用/删除全部 require_role(superadmin) —— 旧版仅delete分支
// 有权限校验, operator可无限签发/延期卡密(卡密=钱的等价物, 不能下放运营)
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    $action = $_POST['action'] ?? '';

    // 生成CDK
    if ($action === 'add') {
        require_role('superadmin');
        $count = max(1, min(100, intval($_POST['count'] ?? 1)));
        $days = max(1, intval($_POST['days'] ?? DEFAULT_CDK_DAYS));
        $remark = trim($_POST['remark'] ?? '');
        $boundMachine = trim($_POST['bound_machine'] ?? '');
        $expireTime = date('Y-m-d H:i:s', strtotime("+{$days} days"));

        $generated = [];
        try {
            for ($i = 0; $i < $count; $i++) {
                $cdk = generate_cdk();
                $stmt = db()->prepare(
                    'INSERT INTO cdk_keys (cdk, remark, bound_machine, expire_time, status, created_by, created_at)
                     VALUES (?, ?, ?, ?, "unused", ?, NOW())'
                );
                $stmt->execute([$cdk, $remark, $boundMachine ?: null, $expireTime, $adminId]);
                $generated[] = $cdk;
            }
            // v2.0.1: 卡密脱敏进日志(前4后4), 完整卡密只显示在操作结果页 ——
            // 旧版明文入operation_logs, 任何operator在logs.php都能捞卡密
            $masked = array_map(function ($c) {
                return substr($c, 0, 4) . '****' . substr($c, -4);
            }, array_slice($generated, 0, 3));
            write_op_log($adminId, 'add_cdk', implode(',', $masked),
                "生成{$count}个CDK, 有效期{$days}天" . ($boundMachine ? ", 绑定机器码:***" : ''));
            $msg = "成功生成 {$count} 个CDK，有效期 {$days} 天" . ($boundMachine ? "，已绑定机器码" : '');
            $msgType = 'success';
        } catch (PDOException $e) {
            $msg = '生成失败: ' . $e->getMessage();
            $msgType = 'error';
        }
    }

    // 禁用/启用CDK
    if ($action === 'toggle') {
        require_role('superadmin');
        $id = intval($_POST['id'] ?? 0);
        $newStatus = $_POST['status'] ?? '';
        if (in_array($newStatus, ['active', 'disabled', 'unused'])) {
            try {
                $stmt = db()->prepare('SELECT cdk FROM cdk_keys WHERE id = ?');
                $stmt->execute([$id]);
                $row = $stmt->fetch();
                if ($row) {
                    // v2.0.1: 日志同步脱敏
                    $maskedCdk = substr($row['cdk'], 0, 4) . '****' . substr($row['cdk'], -4);
                    db()->prepare('UPDATE cdk_keys SET status = ? WHERE id = ?')
                        ->execute([$newStatus, $id]);
                    write_op_log($adminId, 'toggle_cdk', $maskedCdk, "状态改为{$newStatus}");
                    $msg = 'CDK状态已更新';
                    $msgType = 'success';
                }
            } catch (PDOException $e) {
                $msg = '操作失败: ' . $e->getMessage();
                $msgType = 'error';
            }
        }
    }

    // 延期
    if ($action === 'extend') {
        require_role('superadmin');
        $id = intval($_POST['id'] ?? 0);
        $days = max(1, intval($_POST['days'] ?? 30));
        try {
            $stmt = db()->prepare('SELECT cdk, expire_time FROM cdk_keys WHERE id = ?');
            $stmt->execute([$id]);
            $row = $stmt->fetch();
            if ($row) {
                $baseTime = max(time(), strtotime($row['expire_time']));
                $newExpire = date('Y-m-d H:i:s', strtotime("+{$days} days", $baseTime));
                db()->prepare('UPDATE cdk_keys SET expire_time = ?, status = "active" WHERE id = ?')
                    ->execute([$newExpire, $id]);
                // v2.0.1: 日志同步脱敏
                $maskedCdk = substr($row['cdk'], 0, 4) . '****' . substr($row['cdk'], -4);
                write_op_log($adminId, 'extend_cdk', $maskedCdk, "延期{$days}天至{$newExpire}");
                $msg = "CDK已延期 {$days} 天，新过期时间: {$newExpire}";
                $msgType = 'success';
            }
        } catch (PDOException $e) {
            $msg = '延期失败: ' . $e->getMessage();
            $msgType = 'error';
        }
    }

    // 删除(仅超级管理员)
    if ($action === 'delete') {
        require_role('superadmin');
        $id = intval($_POST['id'] ?? 0);
        try {
            $stmt = db()->prepare('SELECT cdk FROM cdk_keys WHERE id = ?');
            $stmt->execute([$id]);
            $row = $stmt->fetch();
            if ($row) {
                db()->prepare('DELETE FROM cdk_keys WHERE id = ?')->execute([$id]);
                write_op_log($adminId, 'delete_cdk', $row['cdk'], '删除CDK');
                $msg = 'CDK已删除';
                $msgType = 'success';
            }
        } catch (PDOException $e) {
            $msg = '删除失败: ' . $e->getMessage();
            $msgType = 'error';
        }
    }
}

// ========== 查询列表 ==========
$page = max(1, intval($_GET['page'] ?? 1));
$pageSize = 20;
$offset = ($page - 1) * $pageSize;

$search = trim($_GET['search'] ?? '');
$statusFilter = $_GET['status'] ?? '';

$where = [];
$params = [];
if ($search !== '') {
    $where[] = '(cdk LIKE ? OR remark LIKE ? OR bound_ip LIKE ? OR bound_machine LIKE ?)';
    $kw = "%{$search}%";
    $params = array_merge($params, [$kw, $kw, $kw, $kw]);
}
if ($statusFilter !== '') {
    $where[] = 'status = ?';
    $params[] = $statusFilter;
}
$whereSql = empty($where) ? '' : 'WHERE ' . implode(' AND ', $where);

try {
    $total = db()->prepare("SELECT COUNT(*) AS c FROM cdk_keys {$whereSql}");
    $total->execute($params);
    $totalCount = $total->fetch()['c'];

    $stmt = db()->prepare(
        "SELECT * FROM cdk_keys {$whereSql} ORDER BY id DESC LIMIT {$offset}, {$pageSize}"
    );
    $stmt->execute($params);
    $list = $stmt->fetchAll();

    $totalPages = ceil($totalCount / $pageSize);
} catch (PDOException $e) {
    $list = [];
    $totalCount = 0;
    $totalPages = 1;
    $msg = '查询失败: ' . $e->getMessage();
    $msgType = 'error';
}

$statusMap = ['unused'=>'未使用','active'=>'激活中','disabled'=>'已禁用','expired'=>'已过期'];
$tagMap = ['unused'=>'tag-gray','active'=>'tag-green','disabled'=>'tag-red','expired'=>'tag-orange'];
?>

<?php if ($msg): ?>
<div class="alert alert-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<?php if (!empty($generated)): ?>
<div class="card" style="border-left:4px solid #52c41a">
    <h2 style="font-size:15px">
        本次生成 <?php echo count($generated); ?> 个 CDK
        <span class="actions">
            <button type="button" class="btn btn-primary btn-sm" data-copy="<?php echo h(implode("\n", $generated)); ?>">复制全部</button>
        </span>
    </h2>
    <div style="display:flex;flex-wrap:wrap;gap:8px">
        <?php foreach ($generated as $g): ?>
        <span style="display:inline-flex;align-items:center;gap:6px;background:#f6ffed;border:1px solid #b7eb8f;border-radius:4px;padding:4px 8px">
            <code style="background:transparent"><?php echo h($g); ?></code>
            <button type="button" class="btn btn-sm btn-default" data-copy="<?php echo h($g); ?>">复制</button>
        </span>
        <?php endforeach; ?>
    </div>
    <p style="color:#999;font-size:12px;margin-top:8px">请及时复制保存；完整卡密仅此处明文显示（操作日志已脱敏）。</p>
</div>
<?php endif; ?>

<div class="card">
    <h2>
        CDK管理
        <span class="actions">
            <button class="btn btn-primary btn-sm" onclick="document.getElementById('addModal').classList.add('show')">+ 生成CDK</button>
        </span>
    </h2>

    <!-- 搜索栏 -->
    <form method="get" class="toolbar">
        <input type="text" name="search" placeholder="搜索CDK/备注/IP/机器码" value="<?php echo h($search); ?>" style="width:280px">
        <select name="status">
            <option value="">全部状态</option>
            <?php foreach ($statusMap as $k => $v): ?>
            <option value="<?php echo $k; ?>" <?php echo $statusFilter===$k?'selected':''; ?>><?php echo $v; ?></option>
            <?php endforeach; ?>
        </select>
        <button type="submit" class="btn btn-default btn-sm">搜索</button>
        <a href="cdk.php" class="btn btn-default btn-sm">重置</a>
        <span class="spacer"></span>
        <span style="color:#999;font-size:13px">共 <?php echo $totalCount; ?> 条</span>
    </form>

    <!-- 列表 -->
    <?php if (empty($list)): ?>
        <div class="empty">暂无CDK数据</div>
    <?php else: ?>
    <table>
        <thead>
        <tr>
            <th>ID</th>
            <th>CDK</th>
            <th>备注</th>
            <th>激活IP</th>
            <th>机器码</th>
            <th>状态</th>
            <th>过期时间</th>
            <th>激活次数</th>
            <th>首次激活</th>
            <th>最后验证</th>
            <th>操作</th>
        </tr>
        </thead>
        <tbody>
        <?php foreach ($list as $row): ?>
        <tr>
            <td><?php echo $row['id']; ?></td>
            <td>
                <code style="background:#f5f5f5;padding:2px 6px;border-radius:3px"><?php echo h($row['cdk']); ?></code>
                <button type="button" class="btn btn-sm btn-default" data-copy="<?php echo h($row['cdk']); ?>" title="复制CDK">复制</button>
            </td>
            <td><?php echo h($row['remark'] ?: '-'); ?></td>
            <td><?php echo h($row['first_activate_ip'] ?: '-'); ?></td>
            <td style="font-size:11px"><?php echo h($row['bound_machine'] ?: '-'); ?></td>
            <td>
                <?php
                $s = $row['status'];
                // 实时判断过期
                if ($s !== 'disabled' && strtotime($row['expire_time']) < time()) {
                    echo '<span class="tag tag-orange">已过期</span>';
                } else {
                    echo '<span class="tag ' . ($tagMap[$s] ?? 'tag-gray') . '">' . ($statusMap[$s] ?? $s) . '</span>';
                }
                ?>
            </td>
            <td><?php echo h($row['expire_time']); ?></td>
            <td><?php echo intval($row['activate_count'] ?? 0); ?></td>
            <td style="font-size:11px"><?php echo h($row['first_activate_time'] ?: '-'); ?></td>
            <td><?php echo h($row['last_verify'] ?: '-'); ?></td>
            <td>
                <div class="actions">
                    <?php if ($row['status'] === 'disabled'): ?>
                        <form method="post" style="display:inline" onsubmit="return confirm('确定启用此CDK?')">
                            <input type="hidden" name="action" value="toggle">
                            <input type="hidden" name="id" value="<?php echo $row['id']; ?>">
                            <input type="hidden" name="status" value="active">
                            <button class="btn btn-sm btn-default">启用</button>
                        </form>
                    <?php else: ?>
                        <form method="post" style="display:inline" onsubmit="return confirm('确定禁用此CDK? 禁用后该服务器将无法验证')">
                            <input type="hidden" name="action" value="toggle">
                            <input type="hidden" name="id" value="<?php echo $row['id']; ?>">
                            <input type="hidden" name="status" value="disabled">
                            <button class="btn btn-sm btn-warning">禁用</button>
                        </form>
                    <?php endif; ?>
                    <button class="btn btn-sm btn-default" onclick="showExtend(<?php echo $row['id']; ?>, '<?php echo h($row['cdk']); ?>')">延期</button>
                    <form method="post" style="display:inline" onsubmit="return confirm('确定删除此CDK? 此操作不可恢复!')">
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

    <!-- 分页 -->
    <?php if ($totalPages > 1): ?>
    <div class="pagination">
        <?php
        $queryStr = http_build_query(array_filter(['search'=>$search, 'status'=>$statusFilter]));
        for ($p = 1; $p <= $totalPages; $p++):
            $url = "?page={$p}" . ($queryStr ? "&{$queryStr}" : '');
            if ($p == $page):
                echo "<span class='current'>{$p}</span>";
            else:
                echo "<a href='{$url}'>{$p}</a>";
            endif;
        endfor;
        ?>
    </div>
    <?php endif; ?>
    <?php endif; ?>
</div>

<!-- 生成CDK弹窗 -->
<div class="modal-overlay" id="addModal">
    <div class="modal">
        <div class="modal-header">
            <h3>生成CDK</h3>
            <button class="close" onclick="document.getElementById('addModal').classList.remove('show')">&times;</button>
        </div>
        <form method="post">
            <input type="hidden" name="action" value="add">
            <div class="modal-body">
                <div class="form-group">
                    <label>生成数量 (1-100)</label>
                    <input type="number" name="count" value="1" min="1" max="100" required>
                </div>
                <div class="form-group">
                    <label>有效期 (天)</label>
                    <input type="number" name="days" value="<?php echo DEFAULT_CDK_DAYS; ?>" min="1" required>
                </div>
                <div class="form-group">
                    <label>备注 (可选)</label>
                    <input type="text" name="remark" placeholder="如: 某某服务器授权">
                </div>
                <div class="form-group">
                    <label>绑定机器码 (可选，服主提供后填写)</label>
                    <input type="text" name="bound_machine" placeholder="如: ABCD-1234-EFGH-5678，不填则首次激活自动绑定">
                </div>
            </div>
            <div class="modal-footer">
                <button type="button" class="btn btn-default" onclick="document.getElementById('addModal').classList.remove('show')">取消</button>
                <button type="submit" class="btn btn-primary">生成</button>
            </div>
        </form>
    </div>
</div>

<!-- 延期弹窗 -->
<div class="modal-overlay" id="extendModal">
    <div class="modal">
        <div class="modal-header">
            <h3>CDK延期</h3>
            <button class="close" onclick="document.getElementById('extendModal').classList.remove('show')">&times;</button>
        </div>
        <form method="post">
            <input type="hidden" name="action" value="extend">
            <input type="hidden" name="id" id="extendId">
            <div class="modal-body">
                <div class="form-group">
                    <label>CDK</label>
                    <input type="text" id="extendCdk" readonly style="background:#f5f5f5">
                </div>
                <div class="form-group">
                    <label>延期天数</label>
                    <input type="number" name="days" value="30" min="1" required>
                </div>
                <p style="color:#999;font-size:12px">延期将从当前过期时间(或当前时间,取较晚者)开始计算</p>
            </div>
            <div class="modal-footer">
                <button type="button" class="btn btn-default" onclick="document.getElementById('extendModal').classList.remove('show')">取消</button>
                <button type="submit" class="btn btn-primary">确认延期</button>
            </div>
        </form>
    </div>
</div>

<script>
function showExtend(id, cdk) {
    document.getElementById('extendId').value = id;
    document.getElementById('extendCdk').value = cdk;
    document.getElementById('extendModal').classList.add('show');
}
// 复制CDK到剪贴板(优先 Clipboard API, 非 https 上下文回退 execCommand)
function copyCdkText(text, btn) {
    var orig = btn.getAttribute('data-label') || btn.textContent;
    btn.setAttribute('data-label', orig);
    function ok() {
        btn.textContent = '已复制';
        setTimeout(function () { btn.textContent = orig; }, 1200);
    }
    function fallback() {
        var ta = document.createElement('textarea');
        ta.value = text;
        ta.style.position = 'fixed';
        ta.style.top = '-9999px';
        document.body.appendChild(ta);
        ta.focus();
        ta.select();
        try { document.execCommand('copy'); ok(); }
        catch (e) { alert('复制失败，请手动选中复制'); }
        document.body.removeChild(ta);
    }
    if (navigator.clipboard && window.isSecureContext) {
        navigator.clipboard.writeText(text).then(ok).catch(fallback);
    } else {
        fallback();
    }
}
document.addEventListener('click', function (e) {
    var b = e.target.closest('[data-copy]');
    if (b) { copyCdkText(b.getAttribute('data-copy'), b); }
});
// 点击遮罩关闭
document.querySelectorAll('.modal-overlay').forEach(function(el) {
    el.addEventListener('click', function(e) {
        if (e.target === el) el.classList.remove('show');
    });
});
</script>

<?php require_once __DIR__ . '/_footer.php'; ?>
