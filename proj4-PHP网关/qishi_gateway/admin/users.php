<?php
/**
 * 用户管理
 * 管理员列表、添加、修改密码、修改角色、删除
 * v1.3: 整页仅超级管理员可访问(服务端强制校验)
 */
require_once __DIR__ . '/../config.php';
require_role('superadmin'); // 用户管理仅超级管理员(先于页面输出校验, 避免403前泄露导航)
require_once __DIR__ . '/_header.php';

$msg = '';
$msgType = '';
$currentAdminId = $_SESSION['admin_id'];
$currentRole = $_SESSION['admin_role'] ?? 'operator';

// ========== 处理操作 ==========
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    $action = $_POST['action'] ?? '';
    try {
        $pdo = db();

        // 添加管理员
        if ($action === 'add') {
            $username = trim($_POST['username'] ?? '');
            $password = $_POST['password'] ?? '';
            $role = $_POST['role'] ?? 'operator';
            if ($username === '' || $password === '') {
                throw new Exception('用户名和密码不能为空');
            }
            if (strlen($password) < 6) {
                throw new Exception('密码至少6位');
            }
            if (!in_array($role, ['superadmin', 'operator'])) {
                $role = 'operator';
            }
            // 检查用户名是否存在
            $stmt = $pdo->prepare('SELECT id FROM admins WHERE username = ?');
            $stmt->execute([$username]);
            if ($stmt->fetch()) {
                throw new Exception('用户名已存在');
            }
            $hash = password_hash($password, PASSWORD_DEFAULT);
            $stmt = $pdo->prepare('INSERT INTO admins (username, password_hash, role, created_at) VALUES (?,?,?,NOW())');
            $stmt->execute([$username, $hash, $role]);
            write_op_log($currentAdminId, 'add_admin', $username, "添加管理员: {$username} ({$role})");
            $msg = "管理员 {$username} 添加成功";
            $msgType = 'success';
        }

        // 修改密码
        elseif ($action === 'changepwd') {
            $id = (int)($_POST['id'] ?? 0);
            $newPwd = $_POST['new_password'] ?? '';
            if ($id <= 0 || $newPwd === '') {
                throw new Exception('参数错误');
            }
            if (strlen($newPwd) < 6) {
                throw new Exception('密码至少6位');
            }
            $hash = password_hash($newPwd, PASSWORD_DEFAULT);
            $stmt = $pdo->prepare('UPDATE admins SET password_hash = ? WHERE id = ?');
            $stmt->execute([$hash, $id]);
            $targetUser = $pdo->prepare('SELECT username FROM admins WHERE id = ?');
            $targetUser->execute([$id]);
            $u = $targetUser->fetchColumn();
            write_op_log($currentAdminId, 'change_pwd', $u, "修改密码: {$u}");
            $msg = "密码修改成功";
            $msgType = 'success';
        }

        // 修改角色
        elseif ($action === 'changerole') {
            $id = (int)($_POST['id'] ?? 0);
            $role = $_POST['role'] ?? 'operator';
            if ($id <= 0) throw new Exception('参数错误');
            if (!in_array($role, ['superadmin', 'operator'])) $role = 'operator';
            // 不能修改自己的角色
            if ($id == $currentAdminId) {
                throw new Exception('不能修改自己的角色');
            }
            $stmt = $pdo->prepare('UPDATE admins SET role = ? WHERE id = ?');
            $stmt->execute([$role, $id]);
            $msg = '角色修改成功';
            $msgType = 'success';
        }

        // 删除管理员
        elseif ($action === 'delete') {
            $id = (int)($_POST['id'] ?? 0);
            if ($id <= 0) throw new Exception('参数错误');
            if ($id == $currentAdminId) {
                throw new Exception('不能删除自己');
            }
            // 检查是否是最后一个超管
            $stmt = $pdo->prepare('SELECT role FROM admins WHERE id = ?');
            $stmt->execute([$id]);
            $userRole = $stmt->fetchColumn();
            if ($userRole === 'superadmin') {
                $count = (int)$pdo->query('SELECT COUNT(*) FROM admins WHERE role = "superadmin"')->fetchColumn();
                if ($count <= 1) {
                    throw new Exception('不能删除最后一个超级管理员');
                }
            }
            $targetUser = $pdo->prepare('SELECT username FROM admins WHERE id = ?');
            $targetUser->execute([$id]);
            $u = $targetUser->fetchColumn();
            $pdo->prepare('DELETE FROM admins WHERE id = ?')->execute([$id]);
            write_op_log($currentAdminId, 'delete_admin', $u, "删除管理员: {$u}");
            $msg = "管理员 {$u} 已删除";
            $msgType = 'success';
        }

    } catch (Exception $e) {
        $msg = $e->getMessage();
        $msgType = 'error';
    }
}

// 读取管理员列表
$admins = db()->query('SELECT * FROM admins ORDER BY id ASC')->fetchAll();
?>

<div class="page-header">
    <h1>用户管理</h1>
    <p class="page-desc">管理后台管理员账户，支持添加、修改密码、修改角色、删除</p>
</div>

<?php if ($msg): ?>
<div class="alert alert-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<!-- 添加管理员 -->
<div class="card" style="margin-bottom:20px">
    <h3 style="margin-bottom:16px">添加管理员</h3>
    <form method="post" style="display:grid;grid-template-columns:1fr 1fr 1fr auto;gap:12px;align-items:end">
        <input type="hidden" name="action" value="add">
        <div>
            <label style="display:block;font-size:13px;color:#666;margin-bottom:4px">用户名</label>
            <input type="text" name="username" required placeholder="登录用户名" style="width:100%;padding:8px;border:1px solid #d9d9d9;border-radius:4px">
        </div>
        <div>
            <label style="display:block;font-size:13px;color:#666;margin-bottom:4px">密码 (至少6位)</label>
            <input type="password" name="password" required placeholder="初始密码" style="width:100%;padding:8px;border:1px solid #d9d9d9;border-radius:4px">
        </div>
        <div>
            <label style="display:block;font-size:13px;color:#666;margin-bottom:4px">角色</label>
            <select name="role" style="width:100%;padding:8px;border:1px solid #d9d9d9;border-radius:4px">
                <option value="operator">运营 (只读+部分操作)</option>
                <option value="superadmin">超级管理员 (全部权限)</option>
            </select>
        </div>
        <button type="submit" class="btn btn-primary" style="padding:8px 20px">添加</button>
    </form>
</div>

<!-- 管理员列表 -->
<div class="card">
    <h3 style="margin-bottom:16px">管理员列表 (共 <?php echo count($admins); ?> 人)</h3>
    <table class="data-table">
        <thead>
            <tr>
                <th>ID</th>
                <th>用户名</th>
                <th>角色</th>
                <th>最后登录IP</th>
                <th>最后登录时间</th>
                <th>创建时间</th>
                <th>操作</th>
            </tr>
        </thead>
        <tbody>
            <?php foreach ($admins as $a): ?>
            <tr style="<?php echo $a['id']==$currentAdminId?'background:#f0f5ff':''; ?>">
                <td><?php echo $a['id']; ?></td>
                <td>
                    <b><?php echo h($a['username']); ?></b>
                    <?php if ($a['id'] == $currentAdminId): ?>
                    <span class="badge badge-primary" style="margin-left:6px">当前</span>
                    <?php endif; ?>
                </td>
                <td>
                    <?php if ($a['role'] === 'superadmin'): ?>
                    <span class="badge badge-success">超管</span>
                    <?php else: ?>
                    <span class="badge badge-gray">运营</span>
                    <?php endif; ?>
                </td>
                <td><?php echo h($a['last_login_ip'] ?? '-'); ?></td>
                <td><?php echo h($a['last_login_time'] ?? '-'); ?></td>
                <td><?php echo h($a['created_at']); ?></td>
                <td>
                    <!-- 修改密码 -->
                    <button class="btn btn-sm" onclick="showChangePwd(<?php echo $a['id']; ?>, '<?php echo h($a['username']); ?>')">改密码</button>
                    <!-- 修改角色 -->
                    <?php if ($a['id'] != $currentAdminId): ?>
                    <form method="post" style="display:inline">
                        <input type="hidden" name="action" value="changerole">
                        <input type="hidden" name="id" value="<?php echo $a['id']; ?>">
                        <input type="hidden" name="role" value="<?php echo $a['role']==='superadmin'?'operator':'superadmin'; ?>">
                        <button type="submit" class="btn btn-sm" onclick="return confirm('确定将 <?php echo h($a['username']); ?> 改为<?php echo $a['role']==='superadmin'?'运营':'超管'?>？")">
                            转<?php echo $a['role']==='superadmin'?'运营':'超管'?>
                        </button>
                    </form>
                    <!-- 删除 -->
                    <form method="post" style="display:inline" onsubmit="return confirm('确定删除管理员 <?php echo h($a['username']); ?>？此操作不可恢复')">
                        <input type="hidden" name="action" value="delete">
                        <input type="hidden" name="id" value="<?php echo $a['id']; ?>">
                        <button type="submit" class="btn btn-sm btn-danger">删除</button>
                    </form>
                    <?php endif; ?>
                </td>
            </tr>
            <?php endforeach; ?>
        </tbody>
    </table>
</div>

<!-- 修改密码弹窗 -->
<div id="pwdModal" class="modal" style="display:none;position:fixed;top:0;left:0;width:100%;height:100%;background:rgba(0,0,0,.5);z-index:1000;justify-content:center;align-items:center">
    <div style="background:#fff;border-radius:8px;padding:24px;width:360px">
        <h3 style="margin-bottom:16px">修改密码 - <span id="pwdUserName"></span></h3>
        <form method="post">
            <input type="hidden" name="action" value="changepwd">
            <input type="hidden" name="id" id="pwdUserId">
            <div style="margin-bottom:16px">
                <label style="display:block;font-size:13px;color:#666;margin-bottom:4px">新密码 (至少6位)</label>
                <input type="password" name="new_password" required style="width:100%;padding:8px;border:1px solid #d9d9d9;border-radius:4px">
            </div>
            <div style="display:flex;gap:8px;justify-content:flex-end">
                <button type="button" class="btn" onclick="document.getElementById('pwdModal').style.display='none'">取消</button>
                <button type="submit" class="btn btn-primary">确认修改</button>
            </div>
        </form>
    </div>
</div>

<script>
function showChangePwd(id, name) {
    document.getElementById('pwdUserId').value = id;
    document.getElementById('pwdUserName').textContent = name;
    document.getElementById('pwdModal').style.display = 'flex';
}
</script>

<?php require __DIR__ . '/_footer.php'; ?>
