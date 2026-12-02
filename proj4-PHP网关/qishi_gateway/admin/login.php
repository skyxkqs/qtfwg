<?php
/**
 * 管理员登录
 * v1.3: 增加CSRF校验 + 登录防爆破(连续失败锁定IP)
 */
require_once __DIR__ . '/../config.php';

if (session_status() === PHP_SESSION_NONE) {
    session_start();
}

// 已登录则跳转
if (!empty($_SESSION['admin_id'])) {
    header('Location: index.php');
    exit;
}

$error = '';
$username = '';

if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    // CSRF校验(登录页独立处理, 不经过_header.php)
    if (!csrf_verify()) {
        $error = '令牌校验失败, 请刷新页面后重试';
    } else {
        $username = trim($_POST['username'] ?? '');
        $password = $_POST['password'] ?? '';

        // 防爆破: 检查IP是否已被锁定
        $lockRemaining = login_fail_remaining(client_ip());
        if ($lockRemaining > 0) {
            $error = '尝试次数过多, 该IP已被锁定, 请 ' . intval(ceil($lockRemaining / 60)) . ' 分钟后再试';
        } elseif (empty($username) || empty($password)) {
            $error = '请输入用户名和密码';
        } else {
            try {
                $stmt = db()->prepare('SELECT * FROM admins WHERE username = ? LIMIT 1');
                $stmt->execute([$username]);
                $admin = $stmt->fetch();

                if ($admin && password_verify($password, $admin['password_hash'])) {
                    // 登录成功: 清除失败计数
                    login_fail_clear(client_ip());

                    // 会话固定攻击防护: 重新生成会话ID
                    session_regenerate_id(true);

                    $_SESSION['admin_id'] = $admin['id'];
                    $_SESSION['admin_username'] = $admin['username'];
                    $_SESSION['admin_role'] = $admin['role'];
                    $_SESSION['last_activity'] = time();
                    // 重新生成CSRF token(登录前后身份不同)
                    $_SESSION['csrf_token'] = bin2hex(random_bytes(32));

                    // 更新登录信息
                    $stmt = db()->prepare(
                        'UPDATE admins SET last_login_ip = ?, last_login_time = NOW() WHERE id = ?'
                    );
                    $stmt->execute([client_ip(), $admin['id']]);

                    write_op_log($admin['id'], 'login', $admin['username'], '管理员登录');

                    header('Location: index.php');
                    exit;
                } else {
                    login_fail_record(client_ip());
                    $left = LOGIN_MAX_FAILS - 1;
                    // 读回真实剩余次数
                    $lfFile = runtime_dir() . '/lf_' . md5(client_ip()) . '.json';
                    $lfData = @json_decode((string)@file_get_contents($lfFile), true);
                    $left = is_array($lfData) ? max(0, LOGIN_MAX_FAILS - intval($lfData['fails'])) : 0;
                    $error = '用户名或密码错误' . ($left > 0 ? " (剩余 {$left} 次尝试机会)" : ', 该IP已被临时锁定');
                }
            } catch (PDOException $e) {
                error_log('[admin:login] ' . $e->getMessage());
                $error = '数据库错误, 请稍后重试';
            }
        }
    }
}

$expired = isset($_GET['expired']);
?>
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>登录 - 其实版本授权管理后台</title>
<style>
*{margin:0;padding:0;box-sizing:border-box}
body{font-family:"Microsoft YaHei","Segoe UI",-apple-system,sans-serif;background:linear-gradient(135deg,#667eea 0%,#764ba2 100%);display:flex;justify-content:center;align-items:center;min-height:100vh;position:relative;overflow:hidden}
/* 背景装饰 */
body::before,body::after{content:'';position:absolute;border-radius:50%;background:rgba(255,255,255,.05)}
body::before{width:400px;height:400px;top:-100px;right:-100px;animation:float 6s ease-in-out infinite}
body::after{width:300px;height:300px;bottom:-80px;left:-80px;animation:float 8s ease-in-out infinite reverse}
@keyframes float{0%,100%{transform:translateY(0)}50%{transform:translateY(-20px)}}
.login-box{background:#fff;border-radius:16px;box-shadow:0 20px 60px rgba(0,0,0,.3);padding:40px;width:380px;position:relative;z-index:1;animation:slideUp .5s ease}
@keyframes slideUp{from{opacity:0;transform:translateY(30px)}to{opacity:1;transform:translateY(0)}}
.login-logo{width:64px;height:64px;background:linear-gradient(135deg,#667eea,#764ba2);border-radius:16px;display:flex;align-items:center;justify-content:center;margin:0 auto 16px;font-size:28px;color:#fff;font-weight:bold;box-shadow:0 8px 24px rgba(102,126,234,.4)}
.login-box h1{font-size:22px;text-align:center;margin-bottom:6px;color:#333;font-weight:600}
.login-box .sub{text-align:center;color:#999;font-size:13px;margin-bottom:28px}
.form-group{margin-bottom:18px;position:relative}
.form-group label{display:block;margin-bottom:6px;font-size:13px;color:#666;font-weight:500}
.form-group input{width:100%;padding:12px 14px;border:1px solid #e0e0e0;border-radius:8px;font-size:14px;transition:all .2s;font-family:inherit}
.form-group input:focus{outline:none;border-color:#667eea;box-shadow:0 0 0 3px rgba(102,126,234,.1)}
.form-group input::placeholder{color:#ccc}
.btn{width:100%;padding:12px;background:linear-gradient(135deg,#667eea,#764ba2);color:#fff;border:none;border-radius:8px;font-size:15px;cursor:pointer;margin-top:8px;transition:all .2s;font-weight:500;letter-spacing:2px}
.btn:hover{transform:translateY(-1px);box-shadow:0 6px 20px rgba(102,126,234,.4)}
.btn:active{transform:translateY(0)}
.error{background:#fff2f0;color:#ff4d4f;border:1px solid #ffccc7;padding:10px 14px;border-radius:8px;margin-bottom:16px;font-size:13px;display:flex;align-items:center;gap:8px}
.info{background:#e6f7ff;color:#1890ff;border:1px solid #91d5ff;padding:10px 14px;border-radius:8px;margin-bottom:16px;font-size:13px;display:flex;align-items:center;gap:8px}
.footer{text-align:center;margin-top:24px;color:#bbb;font-size:12px}
/* 响应式 */
@media(max-width:480px){
  .login-box{width:92%;padding:28px 20px}
  .login-logo{width:52px;height:52px;font-size:22px}
  .login-box h1{font-size:19px}
}
</style>
</head>
<body>
<div class="login-box">
    <div class="login-logo">擎</div>
    <h1>其实版本授权</h1>
    <p class="sub">管理后台登录</p>

    <?php if ($expired): ?>
    <div class="info">登录已过期，请重新登录</div>
    <?php endif; ?>

    <?php if ($error): ?>
    <div class="error"><?php echo h($error); ?></div>
    <?php endif; ?>

    <form method="post">
        <input type="hidden" name="csrf_token" value="<?php echo csrf_token(); ?>">
        <div class="form-group">
            <label>用户名</label>
            <input type="text" name="username" value="<?php echo h($username); ?>"
                   placeholder="请输入用户名" autofocus required>
        </div>
        <div class="form-group">
            <label>密码</label>
            <input type="password" name="password" placeholder="请输入密码" required>
        </div>
        <button type="submit" class="btn">登 录</button>
    </form>

    <div class="footer">其实版本授权系统 v1.3</div>
</div>
</body>
</html>
