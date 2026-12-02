<?php
/**
 * 服务器节点
 * v1.4: 在线状态标签(在线/离线) + 自动清理离线超过24小时的节点
 */
require_once __DIR__ . '/_header.php';

$adminId = $_SESSION['admin_id'];
$msg = '';
$msgType = '';

// ========== 处理操作: 下发自毁指令 ==========
// POST已由 _header.php 统一做CSRF校验; 仿 cdk.php 的 action 处理风格
if ($_SERVER['REQUEST_METHOD'] === 'POST' && ($_POST['action'] ?? '') === 'destruct') {
    // #6b: 自毁为破坏性操作(kill switch), 限超级管理员 —— 与 cdk.php/keys.php 一致
    require_role('superadmin');
    $id = intval($_POST['id'] ?? 0);
    try {
        $stmt = db()->prepare('SELECT machine_code FROM server_nodes WHERE id = ?');
        $stmt->execute([$id]);
        $row = $stmt->fetch();
        if ($row) {
            $machineCode = (string)($row['machine_code'] ?? '');
            db()->prepare('UPDATE server_nodes SET self_destruct = 1 WHERE id = ?')->execute([$id]);
            write_op_log($adminId, 'self_destruct', $machineCode !== '' ? $machineCode : ('node_' . $id), '网关自毁下发');
            $msg = '已下发自毁指令，该网关下次上报广告时将被命令自毁灭活';
            $msgType = 'success';
        } else {
            $msg = '未找到该节点';
            $msgType = 'error';
        }
    } catch (PDOException $e) {
        $msg = '自毁下发失败: ' . $e->getMessage();
        $msgType = 'error';
    }
}

// ========== 自动清理: 离线超过24小时的节点 ==========
try {
    $del = db()->prepare('DELETE FROM server_nodes WHERE last_seen < DATE_SUB(NOW(), INTERVAL 24 HOUR)');
    $del->execute();
    $cleaned = $del->rowCount();
    if ($cleaned > 0) {
        write_op_log($adminId, 'clean_server_nodes', 'auto', "自动清理离线超24小时节点 {$cleaned} 个");
    }
} catch (PDOException $e) {
    // 清理失败不影响列表显示
}

// ========== 查询节点列表(带在线状态计算) ==========
try {
    $stmt = db()->query(
        'SELECT n.*, c.cdk, c.remark AS cdk_remark, c.expire_time, c.status AS cdk_status
         FROM server_nodes n
         LEFT JOIN cdk_keys c ON n.cdk_id = c.id
         ORDER BY n.last_seen DESC'
    );
    $list = $stmt->fetchAll();
} catch (PDOException $e) {
    $list = [];
    $msg = '查询失败: ' . $e->getMessage();
    $msgType = 'error';
}

// 统计
$onlineCount = 0;
$offlineCount = 0;
foreach ($list as $row) {
    if (strtotime($row['last_seen'] ?? '') > time() - 900) $onlineCount++;
    else $offlineCount++;
}
?>
<?php if (!empty($cleaned)): ?>
<div class="alert alert-info">已自动清理 <?php echo $cleaned; ?> 个离线超过24小时的节点</div>
<?php endif; ?>

<?php if ($msg): ?>
<div class="alert alert-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<div class="card">
    <h2>
        服务器节点
        <span class="actions">
            <span class="tag tag-green">在线 <?php echo $onlineCount; ?></span>
            <span class="tag tag-gray">离线 <?php echo $offlineCount; ?></span>
        </span>
    </h2>

    <?php if (empty($list)): ?>
    <div class="empty">暂无服务器节点记录<br><span style="font-size:12px">M2插件或封挂网关验证CDK后会自动注册</span></div>
    <?php else: ?>
    <table>
        <thead>
        <tr>
            <th>ID</th>
            <th>状态</th>
            <th>类型</th>
            <th>服务器IP</th>
            <th>机器码</th>
            <th>关联CDK</th>
            <th>CDK备注</th>
            <th>特征库版本</th>
            <th>最后在线</th>
            <th>操作</th>
        </tr>
        </thead>
        <tbody>
        <?php foreach ($list as $row): ?>
        <?php
            // 在线判定: 15分钟内有上报(与封挂网关3分钟心跳周期匹配)
            $lastSeen = $row['last_seen'] ?? '';
            $isOnline = ($lastSeen !== '' && strtotime($lastSeen) > time() - 900);
            $offlineMinutes = $lastSeen !== '' ? intval((time() - strtotime($lastSeen)) / 60) : 0;
        ?>
        <tr>
            <td><?php echo $row['id']; ?></td>
            <td>
                <?php if ($isOnline): ?>
                    <span class="tag tag-green">在线</span>
                <?php elseif ($offlineMinutes < 60): ?>
                    <span class="tag tag-gray">离线 <?php echo $offlineMinutes; ?>分钟</span>
                <?php else: ?>
                    <span class="tag tag-red">离线 <?php echo intval($offlineMinutes / 60); ?>小时</span>
                <?php endif; ?>
            </td>
            <td>
                <?php if ($row['node_type'] === 'gateway'): ?>
                    <span class="tag tag-orange">封挂网关</span>
                <?php else: ?>
                    <span class="tag tag-blue">M2插件</span>
                <?php endif; ?>
            </td>
            <td><?php echo h($row['server_ip'] ?: '-'); ?></td>
            <td style="font-size:11px"><?php echo h($row['machine_code'] ?: '-'); ?></td>
            <td><code style="font-size:11px"><?php echo h($row['cdk'] ?: '-'); ?></code></td>
            <td><?php echo h($row['cdk_remark'] ?: '-'); ?></td>
            <td>v<?php echo intval($row['sig_version']); ?></td>
            <td><?php echo h($lastSeen ?: '-'); ?></td>
            <td>
                <div class="actions">
                    <form method="post" style="display:inline" onsubmit="return confirm('确定对该节点下发自毁指令? 该网关/插件下次上报广告时将被命令自毁灭活!')">
                        <input type="hidden" name="action" value="destruct">
                        <input type="hidden" name="id" value="<?php echo $row['id']; ?>">
                        <button class="btn btn-sm btn-danger">自毁</button>
                    </form>
                </div>
            </td>
        </tr>
        <?php endforeach; ?>
        </tbody>
    </table>
    <?php endif; ?>
</div>

<div class="card" style="background:#fffbe6;border-color:#ffe58f">
    <h4 style="color:#d48806;margin-bottom:8px">节点状态说明</h4>
    <ul style="font-size:13px;color:#666;line-height:2;padding-left:20px">
        <li><b>在线</b>：15分钟内有心跳上报（网关每3分钟心跳一次）</li>
        <li><b>离线</b>：超过15分钟无上报，显示离线时长</li>
        <li><b>自动清理</b>：离线超过 <b>24小时</b> 的节点在每次打开本页时自动删除（清理操作已写入操作日志）</li>
        <li>M2插件的在线状态依赖其所在服务器的网关心跳（同机部署）；仅激活过一次未再上报的旧节点会被24小时规则清掉</li>
    </ul>
</div>

<?php require __DIR__ . '/_footer.php'; ?>
