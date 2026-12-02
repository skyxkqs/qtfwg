<?php
/**
 * 操作日志
 */
require_once __DIR__ . '/_header.php';

$page = max(1, intval($_GET['page'] ?? 1));
$pageSize = 50;
$offset = ($page - 1) * $pageSize;

$actionFilter = $_GET['action'] ?? '';
$adminFilter = trim($_GET['admin'] ?? '');

$where = [];
$params = [];
if ($actionFilter !== '') {
    $where[] = 'l.action = ?';
    $params[] = $actionFilter;
}
if ($adminFilter !== '') {
    $where[] = 'a.username LIKE ?';
    $params[] = "%{$adminFilter}%";
}
$whereSql = empty($where) ? '' : 'WHERE ' . implode(' AND ', $where);

try {
    $total = db()->prepare("SELECT COUNT(*) AS c FROM operation_logs l LEFT JOIN admins a ON l.admin_id=a.id {$whereSql}");
    $total->execute($params);
    $totalCount = $total->fetch()['c'];

    $stmt = db()->prepare(
        "SELECT l.*, a.username FROM operation_logs l
         LEFT JOIN admins a ON l.admin_id = a.id
         {$whereSql}
         ORDER BY l.id DESC LIMIT {$offset}, {$pageSize}"
    );
    $stmt->execute($params);
    $list = $stmt->fetchAll();

    $totalPages = ceil($totalCount / $pageSize);

    // 获取所有action类型用于筛选
    $actions = db()->query('SELECT DISTINCT action FROM operation_logs ORDER BY action')->fetchAll();
} catch (PDOException $e) {
    $list = [];
    $totalCount = 0;
    $totalPages = 1;
    $actions = [];
}
?>

<div class="card">
    <h2>操作日志</h2>

    <form method="get" class="toolbar">
        <select name="action">
            <option value="">全部操作</option>
            <?php foreach ($actions as $a): ?>
            <option value="<?php echo h($a['action']); ?>" <?php echo $actionFilter===$a['action']?'selected':''; ?>>
                <?php echo h($a['action']); ?>
            </option>
            <?php endforeach; ?>
        </select>
        <input type="text" name="admin" placeholder="管理员" value="<?php echo h($adminFilter); ?>" style="width:150px">
        <button type="submit" class="btn btn-default btn-sm">筛选</button>
        <a href="logs.php" class="btn btn-default btn-sm">重置</a>
        <span class="spacer"></span>
        <span style="color:#999;font-size:13px">共 <?php echo $totalCount; ?> 条</span>
    </form>

    <?php if (empty($list)): ?>
        <div class="empty">暂无日志记录</div>
    <?php else: ?>
    <table>
        <thead>
        <tr>
            <th>ID</th>
            <th>时间</th>
            <th>管理员</th>
            <th>操作</th>
            <th>目标</th>
            <th>详情</th>
            <th>IP</th>
        </tr>
        </thead>
        <tbody>
        <?php foreach ($list as $log): ?>
        <tr>
            <td><?php echo $log['id']; ?></td>
            <td><?php echo h($log['created_at']); ?></td>
            <td><?php echo h($log['username'] ?? '-'); ?></td>
            <td><span class="tag tag-blue"><?php echo h($log['action']); ?></span></td>
            <td style="max-width:200px;word-break:break-all"><?php echo h($log['target'] ?: '-'); ?></td>
            <td style="max-width:300px;word-break:break-all;font-size:12px;color:#666"><?php echo h($log['detail'] ?: '-'); ?></td>
            <td><?php echo h($log['ip']); ?></td>
        </tr>
        <?php endforeach; ?>
        </tbody>
    </table>

    <?php if ($totalPages > 1): ?>
    <div class="pagination">
        <?php
        $queryStr = http_build_query(array_filter(['action'=>$actionFilter, 'admin'=>$adminFilter]));
        for ($p = 1; $p <= $totalPages; $p++):
            $url = "?page={$p}" . ($queryStr ? "&{$queryStr}" : '');
            if ($p == $page) echo "<span class='current'>{$p}</span>";
            else echo "<a href='{$url}'>{$p}</a>";
        endfor;
        ?>
    </div>
    <?php endif; ?>
    <?php endif; ?>
</div>

<?php require_once __DIR__ . '/_footer.php'; ?>
