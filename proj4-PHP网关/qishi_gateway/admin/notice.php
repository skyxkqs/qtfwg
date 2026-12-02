<?php
/**
 * 公告设置
 */
require_once __DIR__ . '/_header.php';

$adminId = $_SESSION['admin_id'];
$msg = '';
$msgType = '';

// 读取当前公告
try {
    $stmt = db()->query('SELECT * FROM notices WHERE id = 1 LIMIT 1');
    $notice = $stmt->fetch();
    if (!$notice) {
        db()->exec("INSERT INTO notices (id, content, enabled) VALUES (1, '', 1)");
        $notice = ['id' => 1, 'content' => '', 'enabled' => 1];
    }
} catch (PDOException $e) {
    $notice = ['id' => 1, 'content' => '', 'enabled' => 1];
}

if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    $content = trim($_POST['content'] ?? '');
    $enabled = isset($_POST['enabled']) ? 1 : 0;

    try {
        $stmt = db()->prepare('UPDATE notices SET content = ?, enabled = ? WHERE id = 1');
        $stmt->execute([$content, $enabled]);
        $notice['content'] = $content;
        $notice['enabled'] = $enabled;
        write_op_log($adminId, 'update_notice', '', $enabled ? '更新公告' : '关闭公告');
        $msg = '公告已保存';
        $msgType = 'success';
    } catch (PDOException $e) {
        $msg = '保存失败: ' . $e->getMessage();
        $msgType = 'error';
    }
}
?>

<?php if ($msg): ?>
<div class="alert alert-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<div class="card" style="max-width:700px">
    <h2>公告设置</h2>
    <p style="color:#999;font-size:13px;margin-bottom:16px">
        此公告会通过 /api/getnotice 接口返回给M2插件, 显示在授权激活窗体上
    </p>

    <form method="post">
        <div class="form-group">
            <label>公告内容</label>
            <textarea name="content" rows="6" placeholder="输入公告内容, 支持换行"><?php echo h($notice['content']); ?></textarea>
        </div>
        <div class="form-group">
            <label style="display:flex;align-items:center;gap:8px;cursor:pointer">
                <input type="checkbox" name="enabled" <?php echo $notice['enabled']?'checked':''; ?>>
                启用公告
            </label>
        </div>
        <div class="form-actions">
            <button type="submit" class="btn btn-primary">保存</button>
        </div>
    </form>
</div>

<?php require_once __DIR__ . '/_footer.php'; ?>
