<?php
/**
 * 仪表盘
 */
require_once __DIR__ . '/_header.php';

// 统计数据
try {
    $totalCdk = db()->query('SELECT COUNT(*) AS c FROM cdk_keys')->fetch()['c'];
    $activeCdk = db()->query("SELECT COUNT(*) AS c FROM cdk_keys WHERE status='active'")->fetch()['c'];
    $expiredCdk = db()->query("SELECT COUNT(*) AS c FROM cdk_keys WHERE status='expired' OR (status!='disabled' AND expire_time < NOW())")->fetch()['c'];
    $totalSig = db()->query('SELECT COUNT(*) AS c FROM signatures')->fetch()['c'];
    $enabledSig = db()->query('SELECT COUNT(*) AS c FROM signatures WHERE enabled=1')->fetch()['c'];
    $onlineServers = db()->query("SELECT COUNT(*) AS c FROM server_nodes WHERE status='online' AND last_seen > DATE_SUB(NOW(), INTERVAL 15 MINUTE)")->fetch()['c'];
    $totalServers = db()->query('SELECT COUNT(*) AS c FROM server_nodes')->fetch()['c'];
    $sigVersion = db()->query('SELECT MAX(version) AS v FROM signatures')->fetch()['v'] ?? 0;

    // 最近操作日志
    $recentLogs = db()->query(
        'SELECT l.*, a.username FROM operation_logs l
         LEFT JOIN admins a ON l.admin_id = a.id
         ORDER BY l.created_at DESC LIMIT 10'
    )->fetchAll();

    // 最近CDK
    $recentCdks = db()->query(
        'SELECT * FROM cdk_keys ORDER BY created_at DESC LIMIT 5'
    )->fetchAll();

    // 即将过期的CDK(7天内)
    $expiringCdks = db()->query(
        "SELECT * FROM cdk_keys
         WHERE status='active' AND expire_time BETWEEN NOW() AND DATE_ADD(NOW(), INTERVAL 7 DAY)
         ORDER BY expire_time ASC LIMIT 5"
    )->fetchAll();

} catch (PDOException $e) {
    $totalCdk = $activeCdk = $expiredCdk = $totalSig = $enabledSig = 0;
    $onlineServers = $totalServers = $sigVersion = 0;
    $recentLogs = $recentCdks = $expiringCdks = [];
}
?>

<!-- 页面标题 -->
<div class="page-header">
    <h1>仪表盘</h1>
    <div class="page-desc">欢迎回来，<?php echo h($adminName); ?>。这里可以快速查看网关运营概况、CDK授权与服务器节点状态。</div>
</div>

<div class="stats">
    <div class="stat-card">
        <div class="label">CDK总数</div>
        <div class="value blue"><?php echo $totalCdk; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">激活中</div>
        <div class="value green"><?php echo $activeCdk; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">已过期</div>
        <div class="value red"><?php echo $expiredCdk; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">特征库</div>
        <div class="value orange"><?php echo $enabledSig; ?>/<?php echo $totalSig; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">在线服务器</div>
        <div class="value green"><?php echo $onlineServers; ?>/<?php echo $totalServers; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">特征库版本</div>
        <div class="value"><?php echo $sigVersion; ?></div>
    </div>
</div>

<div style="display:grid;grid-template-columns:1fr 1fr;gap:20px">
    <!-- 即将过期CDK -->
    <div class="card">
        <h2>即将过期的CDK <span style="font-size:12px;color:#999;font-weight:normal">(7天内)</span></h2>
        <?php if (empty($expiringCdks)): ?>
            <div class="empty">暂无即将过期的CDK</div>
        <?php else: ?>
        <table>
            <thead><tr><th>CDK</th><th>备注</th><th>过期时间</th></tr></thead>
            <tbody>
            <?php foreach ($expiringCdks as $row): ?>
            <tr>
                <td><code><?php echo h($row['cdk']); ?></code></td>
                <td><?php echo h($row['remark'] ?: '-'); ?></td>
                <td><span class="tag tag-orange"><?php echo h($row['expire_time']); ?></span></td>
            </tr>
            <?php endforeach; ?>
            </tbody>
        </table>
        <?php endif; ?>
    </div>

    <!-- 最近CDK -->
    <div class="card">
        <h2>最近生成的CDK</h2>
        <?php if (empty($recentCdks)): ?>
            <div class="empty">暂无CDK记录</div>
        <?php else: ?>
        <table>
            <thead><tr><th>CDK</th><th>状态</th><th>创建时间</th></tr></thead>
            <tbody>
            <?php foreach ($recentCdks as $row): ?>
            <tr>
                <td><code><?php echo h($row['cdk']); ?></code></td>
                <td>
                    <?php
                    $statusMap = ['unused'=>'未使用','active'=>'激活中','disabled'=>'已禁用','expired'=>'已过期'];
                    $tagMap = ['unused'=>'tag-gray','active'=>'tag-green','disabled'=>'tag-red','expired'=>'tag-orange'];
                    $s = $row['status'];
                    echo '<span class="tag ' . ($tagMap[$s] ?? 'tag-gray') . '">' . ($statusMap[$s] ?? $s) . '</span>';
                    ?>
                </td>
                <td><?php echo h($row['created_at']); ?></td>
            </tr>
            <?php endforeach; ?>
            </tbody>
        </table>
        <?php endif; ?>
    </div>
</div>

<!-- 最近操作日志 -->
<div class="card">
    <h2>最近操作日志</h2>
    <?php if (empty($recentLogs)): ?>
        <div class="empty">暂无操作记录</div>
    <?php else: ?>
    <table>
        <thead><tr><th>时间</th><th>管理员</th><th>操作</th><th>目标</th><th>详情</th><th>IP</th></tr></thead>
        <tbody>
        <?php foreach ($recentLogs as $log): ?>
        <tr>
            <td><?php echo h($log['created_at']); ?></td>
            <td><?php echo h($log['username'] ?? '-'); ?></td>
            <td><span class="tag tag-blue"><?php echo h($log['action']); ?></span></td>
            <td><?php echo h($log['target'] ?: '-'); ?></td>
            <td><?php echo h($log['detail'] ?: '-'); ?></td>
            <td><?php echo h($log['ip']); ?></td>
        </tr>
        <?php endforeach; ?>
        </tbody>
    </table>
    <?php endif; ?>
</div>

<?php require_once __DIR__ . '/_footer.php'; ?>
