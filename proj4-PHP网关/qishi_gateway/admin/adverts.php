<?php
/**
 * 广告/公告管理(纯文字)
 * 当前7个位置:
 *   - banner_top        封挂网关 顶部横幅
 *   - gw_sidebar        封挂网关 右侧侧边栏(5卡片, 每行 标题|正文)
 *   - popup             M2授权页 大公告(第1行 lblInfo)
 *   - m2_panel_hl       M2插件面板 高亮标题(第2行 lblNotice2, 紫色加粗)
 *   - m2_panel_1        M2插件面板 功能点1(第3行 lblNotice3, 带●)
 *   - m2_panel_2        M2插件面板 功能点2(第4行 lblNotice4, 带●)
 *   - m2_panel_3        M2插件面板 功能点3(第5行 lblNotice5, 带●)
 */
require_once __DIR__ . '/_header.php';

$adminId = $_SESSION['admin_id'];
$msg = '';
$msgType = '';

// 自动建表(如果adverts表不存在) — position用VARCHAR支持自定义位置(与upgrade.php一致)
try {
    db()->exec("CREATE TABLE IF NOT EXISTS `adverts` (
        `id` INT AUTO_INCREMENT PRIMARY KEY,
        `position` VARCHAR(50) NOT NULL DEFAULT 'banner_top',
        `content` TEXT NOT NULL,
        `enabled` TINYINT(1) DEFAULT 1,
        `sort_order` INT DEFAULT 0,
        `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
        INDEX `idx_position` (`position`),
        INDEX `idx_enabled` (`enabled`)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
} catch (PDOException $e) {
    // 建表失败不影响页面显示
}

// 处理增删改
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    $action = $_POST['action'] ?? '';
    // position白名单: 拒绝任意字符串入库(存储型XSS提权路径的写入侧防线)
    $allowedPositions = ['banner_top', 'gw_sidebar', 'popup',
                         'm2_panel_hl', 'm2_panel_1', 'm2_panel_2', 'm2_panel_3', 'm2_panel_4', 'm2_panel_5', 'm2_panel_6'];
    try {
        if ($action === 'add') {
            $position = trim($_POST['position'] ?? 'banner_top');
            if (!in_array($position, $allowedPositions, true)) $position = 'banner_top';
            $stmt = db()->prepare(
                'INSERT INTO adverts (position, content, enabled, sort_order) VALUES (?, ?, ?, ?)'
            );
            $stmt->execute([
                $position,
                trim($_POST['content'] ?? ''),
                isset($_POST['enabled']) ? 1 : 0,
                intval($_POST['sort_order'] ?? 0),
            ]);
            $msg = '公告已添加';
            $msgType = 'success';
            write_op_log($adminId, 'add_advert', '', '添加公告');
        } elseif ($action === 'edit') {
            $id = intval($_POST['id'] ?? 0);
            $position = trim($_POST['position'] ?? 'banner_top');
            if (!in_array($position, $allowedPositions, true)) $position = 'banner_top';
            $stmt = db()->prepare(
                'UPDATE adverts SET position=?, content=?, enabled=?, sort_order=? WHERE id=?'
            );
            $stmt->execute([
                $position,
                trim($_POST['content'] ?? ''),
                isset($_POST['enabled']) ? 1 : 0,
                intval($_POST['sort_order'] ?? 0),
                $id,
            ]);
            $msg = '公告已更新';
            $msgType = 'success';
            write_op_log($adminId, 'edit_advert', '', '编辑公告ID:' . $id);
        } elseif ($action === 'delete') {
            require_role('superadmin'); // 删除公告仅超级管理员
            $id = intval($_POST['id'] ?? 0);
            db()->prepare('DELETE FROM adverts WHERE id = ?')->execute([$id]);
            $msg = '公告已删除';
            $msgType = 'success';
            write_op_log($adminId, 'delete_advert', '', '删除公告ID:' . $id);
        } elseif ($action === 'toggle') {
            $id = intval($_POST['id'] ?? 0);
            db()->prepare('UPDATE adverts SET enabled = NOT enabled WHERE id = ?')->execute([$id]);
            $msg = '状态已切换';
            $msgType = 'success';
        }
    } catch (PDOException $e) {
        $msg = '操作失败: ' . $e->getMessage();
        $msgType = 'error';
    }
}

// 编辑时获取
$editAdvert = null;
if (isset($_GET['edit'])) {
    try {
        $editId = intval($_GET['edit']);
        $stmt = db()->prepare('SELECT * FROM adverts WHERE id = ? LIMIT 1');
        $stmt->execute([$editId]);
        $editAdvert = $stmt->fetch();
    } catch (PDOException $e) {
        // 忽略
    }
}

// 按位置筛选
$filterPos = $_GET['position'] ?? '';
$adverts = [];
try {
    $sql = 'SELECT * FROM adverts';
    $params = [];
    if ($filterPos) {
        $sql .= ' WHERE position = ?';
        $params[] = $filterPos;
    }
    $sql .= ' ORDER BY position, sort_order, id DESC';
    $stmt = db()->prepare($sql);
    $stmt->execute($params);
    $adverts = $stmt->fetchAll();
} catch (PDOException $e) {
    $msg = '数据库查询失败: ' . $e->getMessage();
    $msgType = 'error';
}

$posLabels = [
    'banner_top'   => '封挂网关-顶部横幅',
    'gw_sidebar'   => '封挂网关-右侧侧边栏(5卡片)',
    'popup'        => 'M2授权页-大公告(第1行)',
    'm2_panel_hl'  => 'M2插件面板-高亮标题(第2行)',
    'm2_panel_1'   => 'M2插件面板-功能点1(第3行)',
    'm2_panel_2'   => 'M2插件面板-功能点2(第4行)',
    'm2_panel_3'   => 'M2插件面板-功能点3(第5行)',
    'm2_panel_4'   => 'M2插件面板-功能点4(第6行)',
    'm2_panel_5'   => 'M2插件面板-功能点5(第7行)',
    'm2_panel_6'   => 'M2插件面板-功能点6(第8行)',
];
?>

<?php if ($msg): ?>
<div class="alert alert-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<div class="card">
    <h2>
        公告管理
        <div class="actions">
            <select onchange="if(this.value)location.href='?position='+this.value;else location.href='?'" style="padding:6px 12px;border:1px solid #d9d9d9;border-radius:4px;font-size:13px">
                <option value="">全部位置</option>
                <?php foreach ($posLabels as $k => $v): ?>
                <option value="<?php echo $k; ?>" <?php echo $filterPos===$k?'selected':''; ?>><?php echo $v; ?></option>
                <?php endforeach; ?>
            </select>
            <button class="btn btn-primary" onclick="document.getElementById('addForm').style.display='block'">+ 添加公告</button>
        </div>
    </h2>

    <!-- 添加/编辑表单 -->
    <div id="addForm" style="display:<?php echo $editAdvert?'block':'none'; ?>;margin-bottom:20px;padding:16px;background:#fafafa;border-radius:8px">
        <h3 style="margin-bottom:16px;font-size:15px"><?php echo $editAdvert?'编辑公告':'添加公告'; ?></h3>
        <form method="post">
            <input type="hidden" name="action" value="<?php echo $editAdvert?'edit':'add'; ?>">
            <?php if ($editAdvert): ?>
            <input type="hidden" name="id" value="<?php echo $editAdvert['id']; ?>">
            <?php endif; ?>
            <div class="form-row">
                <div class="form-group">
                    <label>公告位置</label>
                    <select name="position">
                        <?php foreach ($posLabels as $k => $v): ?>
                        <option value="<?php echo $k; ?>" <?php echo ($editAdvert && $editAdvert['position']===$k)?'selected':''; ?>><?php echo $v; ?></option>
                        <?php endforeach; ?>
                    </select>
                </div>
                <div class="form-group">
                    <label>排序(小的在前)</label>
                    <input type="number" name="sort_order" value="<?php echo $editAdvert?$editAdvert['sort_order']:'0'; ?>">
                </div>
            </div>
            <div class="form-group">
                <label>公告内容(纯文字,支持换行)</label>
                <textarea name="content" rows="4" placeholder="输入公告内容,每行一条消息"><?php echo $editAdvert?h($editAdvert['content']):''; ?></textarea>
            </div>
            <div class="form-group">
                <label style="display:flex;align-items:center;gap:8px;cursor:pointer">
                    <input type="checkbox" name="enabled" <?php echo (!$editAdvert || $editAdvert['enabled'])?'checked':''; ?>>
                    启用
                </label>
            </div>
            <div class="form-actions">
                <button type="button" class="btn btn-default" onclick="document.getElementById('addForm').style.display='none';location.href='?'">取消</button>
                <button type="submit" class="btn btn-primary"><?php echo $editAdvert?'保存修改':'添加'; ?></button>
            </div>
        </form>
    </div>

    <!-- 列表 -->
    <div class="table-wrap">
    <table>
        <thead>
            <tr>
                <th>ID</th>
                <th>位置</th>
                <th>内容预览</th>
                <th>排序</th>
                <th>状态</th>
                <th>操作</th>
            </tr>
        </thead>
        <tbody>
            <?php if (empty($adverts)): ?>
            <tr><td colspan="6" class="empty">暂无公告</td></tr>
            <?php endif; ?>
            <?php foreach ($adverts as $adv): ?>
            <tr>
                <td><?php echo $adv['id']; ?></td>
                <td><span class="tag tag-blue"><?php echo h($posLabels[$adv['position']] ?? $adv['position']); ?></span></td>
                <td style="max-width:400px"><div style="white-space:pre-wrap;word-break:break-all"><?php echo h(mb_substr($adv['content'],0,80)); ?><?php echo mb_strlen($adv['content'])>80?'...':''; ?></div></td>
                <td><?php echo $adv['sort_order']; ?></td>
                <td>
                    <?php if ($adv['enabled']): ?>
                    <span class="tag tag-green">启用</span>
                    <?php else: ?>
                    <span class="tag tag-gray">禁用</span>
                    <?php endif; ?>
                </td>
                <td>
                    <div class="actions">
                        <a href="?edit=<?php echo $adv['id']; ?>" class="btn btn-sm btn-default">编辑</a>
                        <form method="post" style="display:inline">
                            <input type="hidden" name="action" value="toggle">
                            <input type="hidden" name="id" value="<?php echo $adv['id']; ?>">
                            <button type="submit" class="btn btn-sm btn-warning"><?php echo $adv['enabled']?'禁用':'启用'; ?></button>
                        </form>
                        <form method="post" style="display:inline" onsubmit="return confirm('确定删除此公告?')">
                            <input type="hidden" name="action" value="delete">
                            <input type="hidden" name="id" value="<?php echo $adv['id']; ?>">
                            <button type="submit" class="btn btn-sm btn-danger">删除</button>
                        </form>
                    </div>
                </td>
            </tr>
            <?php endforeach; ?>
        </tbody>
    </table>
    </div>
</div>

<div class="card">
    <h2>位置说明</h2>
    <div style="font-size:13px;color:#666;line-height:2">
        <p><b>封挂网关-顶部横幅(banner_top)</b>：封挂网关程序主界面顶部的蓝色渐变横幅(高度~46px)，支持换行，多条按顺序轮播</p>
        <p><b>封挂网关-右侧侧边栏(gw_sidebar)</b>：封挂网关程序右侧的 <b>5个广告卡片</b>，每行一条格式为 <code>标题|正文</code>，共5行分别对应5个卡片（超过5行会被忽略，不足保留默认广告）</p>
        <p><b>M2授权页-大公告(popup)</b>：M2插件授权激活弹窗左下「系统公告」区第1行（旧getnotice接口也回退到此位置）</p>
        <p><b>M2插件面板-高亮标题(m2_panel_hl)</b>：左下「系统公告」区第2行（紫色加粗，通常是宣传标语）</p>
        <p><b>M2插件面板-功能点1/2/3(m2_panel_1~3)</b>：左下区域第3~5行（深灰带圆点，通常是3条功能点介绍）</p>
        <p style="color:#999;margin-top:8px">
            通用接口(封挂网关转发): <code>http://网关IP:端口/v1/gw/adverts?position=banner_top</code><br>
            通用接口(直连PHP): <code>api.php?action=getadverts&position=banner_top</code> (不传position返回全部)<br>
            M2插件专用批量接口: <code>api.php?action=getm2panel</code> (一次返回5条: popup/hl/p1/p2/p3，推荐)<br>
            封挂网关批量接口(Delphi转发): <code>/v1/gw/m2panel?bulk=1</code> (一次返回banner_top/gw_sidebar + M2共7条)
        </p>
    </div>
</div>

<?php require_once __DIR__ . '/_footer.php'; ?>
