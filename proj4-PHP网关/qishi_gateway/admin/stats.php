<?php
/**
 * CDK统计页面
 * 查看CDK生成/激活/使用情况
 */
require_once __DIR__ . '/_header.php';

$msg = '';
$msgType = '';

// ========== 概览统计 ==========
try {
    // CDK总数
    $stmt = db()->query('SELECT COUNT(*) AS c FROM cdk_keys');
    $totalCdk = intval($stmt->fetch()['c']);

    // 各状态数量
    $stmt = db()->query("SELECT status, COUNT(*) AS c FROM cdk_keys GROUP BY status");
    $statusCount = ['unused' => 0, 'active' => 0, 'disabled' => 0, 'expired' => 0];
    while ($row = $stmt->fetch()) {
        $statusCount[$row['status']] = intval($row['c']);
    }
    // 实时计算过期
    $stmt = db()->query("SELECT COUNT(*) AS c FROM cdk_keys WHERE status != 'disabled' AND expire_time < NOW()");
    $realExpired = intval($stmt->fetch()['c']);

    // 激活总次数
    $stmt = db()->query("SELECT COALESCE(SUM(activate_count),0) AS c FROM cdk_keys");
    $totalActivations = intval($stmt->fetch()['c']);

    // 今日激活
    $stmt = db()->prepare("SELECT COUNT(*) AS c FROM cdk_activation_logs WHERE result='success' AND DATE(created_at) = CURDATE()");
    $stmt->execute();
    $todayActivations = intval($stmt->fetch()['c']);

    // 本周激活
    $stmt = db()->prepare("SELECT COUNT(*) AS c FROM cdk_activation_logs WHERE result='success' AND YEARWEEK(created_at,1) = YEARWEEK(NOW(),1)");
    $stmt->execute();
    $weekActivations = intval($stmt->fetch()['c']);

    // 今日失败
    $stmt = db()->prepare("SELECT COUNT(*) AS c FROM cdk_activation_logs WHERE result='failed' AND DATE(created_at) = CURDATE()");
    $stmt->execute();
    $todayFailed = intval($stmt->fetch()['c']);

    // 已激活CDK数(有过激活记录的)
    $stmt = db()->query("SELECT COUNT(*) AS c FROM cdk_keys WHERE activate_count > 0");
    $activatedCount = intval($stmt->fetch()['c']);

} catch (PDOException $e) {
    $totalCdk = 0; $statusCount = ['unused'=>0,'active'=>0,'disabled'=>0,'expired'=>0];
    $realExpired = 0; $totalActivations = 0; $todayActivations = 0;
    $weekActivations = 0; $todayFailed = 0; $activatedCount = 0;
    $msg = '统计查询失败: ' . $e->getMessage();
    $msgType = 'error';
}

// ========== 最活跃CDK TOP10 ==========
$topCdks = [];
try {
    $stmt = db()->query(
        "SELECT cdk, remark, bound_machine, activate_count, last_verify, expire_time, status
         FROM cdk_keys WHERE activate_count > 0 ORDER BY activate_count DESC LIMIT 10"
    );
    $topCdks = $stmt->fetchAll();
} catch (PDOException $e) {}

// ========== 最近激活日志 ==========
$recentLogs = [];
try {
    $stmt = db()->query(
        "SELECT * FROM cdk_activation_logs ORDER BY id DESC LIMIT 50"
    );
    $recentLogs = $stmt->fetchAll();
} catch (PDOException $e) {}

// ========== IP分布 TOP10 ==========
$topIps = [];
try {
    $stmt = db()->query(
        "SELECT ip, COUNT(*) AS cnt, COUNT(DISTINCT cdk) AS cdk_count
         FROM cdk_activation_logs WHERE result='success' AND ip IS NOT NULL
         GROUP BY ip ORDER BY cnt DESC LIMIT 10"
    );
    $topIps = $stmt->fetchAll();
} catch (PDOException $e) {}

// ========== 按天激活趋势(最近14天) ==========
$dailyStats = [];
try {
    $stmt = db()->query(
        "SELECT DATE(created_at) AS d, result, COUNT(*) AS cnt
         FROM cdk_activation_logs
         WHERE created_at >= DATE_SUB(CURDATE(), INTERVAL 14 DAY)
         GROUP BY DATE(created_at), result ORDER BY d"
    );
    $raw = $stmt->fetchAll();
    $dailyMap = [];
    foreach ($raw as $r) {
        $dailyMap[$r['d']][$r['result']] = intval($r['cnt']);
    }
    for ($i = 13; $i >= 0; $i--) {
        $d = date('Y-m-d', strtotime("-{$i} days"));
        $dailyStats[] = [
            'date' => $d,
            'success' => $dailyMap[$d]['success'] ?? 0,
            'failed' => $dailyMap[$d]['failed'] ?? 0,
        ];
    }
} catch (PDOException $e) {}
?>
<?php if ($msg): ?>
<div class="alert alert-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<!-- 概览卡片 -->
<div class="stats">
    <div class="stat-card">
        <div class="label">CDK总数</div>
        <div class="value blue"><?php echo $totalCdk; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">已激活</div>
        <div class="value green"><?php echo $activatedCount; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">未使用</div>
        <div class="value"><?php echo $statusCount['unused']; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">已过期</div>
        <div class="value orange"><?php echo $realExpired; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">已禁用</div>
        <div class="value red"><?php echo $statusCount['disabled']; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">累计激活次数</div>
        <div class="value blue"><?php echo $totalActivations; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">今日激活</div>
        <div class="value green"><?php echo $todayActivations; ?></div>
    </div>
    <div class="stat-card">
        <div class="label">今日失败</div>
        <div class="value red"><?php echo $todayFailed; ?></div>
    </div>
</div>

<div class="card">
    <h2>最近14天激活趋势</h2>
    <table>
        <thead>
        <tr>
            <th>日期</th>
            <th>成功</th>
            <th>失败</th>
            <th>趋势</th>
        </tr>
        </thead>
        <tbody>
        <?php foreach ($dailyStats as $d): ?>
        <tr>
            <td><?php echo $d['date']; ?></td>
            <td><span style="color:#52c41a"><?php echo $d['success']; ?></span></td>
            <td><span style="color:#ff4d4f"><?php echo $d['failed']; ?></span></td>
            <td>
                <?php
                $max = max(1, max(array_column($dailyStats, 'success')));
                $w = intval($d['success'] / $max * 200);
                echo '<div style="background:#1890ff;height:12px;width:' . $w . 'px;border-radius:2px"></div>';
                ?>
            </td>
        </tr>
        <?php endforeach; ?>
        </tbody>
    </table>
</div>

<div class="card">
    <h2>最活跃CDK TOP10</h2>
    <?php if (empty($topCdks)): ?>
        <div class="empty">暂无数据</div>
    <?php else: ?>
    <table>
        <thead>
        <tr>
            <th>CDK</th>
            <th>备注</th>
            <th>机器码</th>
            <th>激活次数</th>
            <th>最后验证</th>
            <th>过期时间</th>
            <th>状态</th>
        </tr>
        </thead>
        <tbody>
        <?php foreach ($topCdks as $row): ?>
        <tr>
            <td><code style="background:#f5f5f5;padding:2px 6px;border-radius:3px"><?php echo h($row['cdk']); ?></code></td>
            <td><?php echo h($row['remark'] ?: '-'); ?></td>
            <td style="font-size:11px"><?php echo h($row['bound_machine'] ?: '-'); ?></td>
            <td><b style="color:#1890ff"><?php echo $row['activate_count']; ?></b></td>
            <td><?php echo h($row['last_verify'] ?: '-'); ?></td>
            <td><?php echo h($row['expire_time']); ?></td>
            <td>
                <?php
                $s = $row['status'];
                if ($s !== 'disabled' && strtotime($row['expire_time']) < time()) {
                    echo '<span class="tag tag-orange">已过期</span>';
                } else {
                    $sm = ['unused'=>'未使用','active'=>'激活中','disabled'=>'已禁用','expired'=>'已过期'];
                    $tm = ['unused'=>'tag-gray','active'=>'tag-green','disabled'=>'tag-red','expired'=>'tag-orange'];
                    echo '<span class="tag ' . ($tm[$s] ?? 'tag-gray') . '">' . ($sm[$s] ?? $s) . '</span>';
                }
                ?>
            </td>
        </tr>
        <?php endforeach; ?>
        </tbody>
    </table>
    <?php endif; ?>
</div>

<div class="card">
    <h2>激活IP分布 TOP10</h2>
    <?php if (empty($topIps)): ?>
        <div class="empty">暂无数据</div>
    <?php else: ?>
    <table>
        <thead>
        <tr>
            <th>IP地址</th>
            <th>激活次数</th>
            <th>涉及CDK数</th>
        </tr>
        </thead>
        <tbody>
        <?php foreach ($topIps as $row): ?>
        <tr>
            <td><?php echo h($row['ip']); ?></td>
            <td><b><?php echo $row['cnt']; ?></b></td>
            <td><?php echo $row['cdk_count']; ?></td>
        </tr>
        <?php endforeach; ?>
        </tbody>
    </table>
    <?php endif; ?>
</div>

<div class="card">
    <h2>最近激活日志 (最近50条)</h2>
    <?php if (empty($recentLogs)): ?>
        <div class="empty">暂无日志</div>
    <?php else: ?>
    <table>
        <thead>
        <tr>
            <th>时间</th>
            <th>CDK</th>
            <th>IP</th>
            <th>机器码</th>
            <th>类型</th>
            <th>结果</th>
            <th>失败原因</th>
        </tr>
        </thead>
        <tbody>
        <?php foreach ($recentLogs as $log): ?>
        <tr>
            <td><?php echo h($log['created_at']); ?></td>
            <td style="font-size:11px"><?php echo h($log['cdk']); ?></td>
            <td><?php echo h($log['ip'] ?: '-'); ?></td>
            <td style="font-size:11px"><?php echo h($log['machine_code'] ?: '-'); ?></td>
            <td><?php echo $log['node_type'] === 'gateway' ? '封挂网关' : 'M2插件'; ?></td>
            <td>
                <?php if ($log['result'] === 'success'): ?>
                    <span class="tag tag-green">成功</span>
                <?php else: ?>
                    <span class="tag tag-red">失败</span>
                <?php endif; ?>
            </td>
            <td style="font-size:12px;color:#999"><?php echo h($log['fail_reason'] ?: '-'); ?></td>
        </tr>
        <?php endforeach; ?>
        </tbody>
    </table>
    <?php endif; ?>
</div>

<?php require_once __DIR__ . '/_footer.php'; ?>
