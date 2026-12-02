<?php
/**
 * 其实版本授权 - PHP总网关 一键安装脚本
 * 访问 http://你的域名/install.php 即可完成安装
 * 安装完成后请删除此文件
 */
require_once __DIR__ . '/config.php';

// ========== 安装锁: 已安装则拒绝执行 ==========
$lockFile = __DIR__ . '/installed.lock';
$alreadyInstalled = false;
if (file_exists($lockFile)) {
    $alreadyInstalled = true;
} else {
    try {
        $pdoCheck = db();
        $cnt = $pdoCheck->query('SELECT COUNT(*) FROM admins')->fetchColumn();
        if ($cnt && (int)$cnt > 0) {
            $alreadyInstalled = true;
        }
    } catch (Exception $e) {
        // 表不存在说明未安装, 正常继续
    }
}
if ($alreadyInstalled) {
    http_response_code(403);
    echo '<!DOCTYPE html><html><head><meta charset="UTF-8"><title>已安装</title></head>';
    echo '<body style="font-family:sans-serif;display:flex;justify-content:center;align-items:center;min-height:100vh;margin:0;background:#f0f2f5">';
    echo '<div style="background:#fff;padding:40px;border-radius:8px;box-shadow:0 2px 12px rgba(0,0,0,.1);text-align:center;max-width:420px">';
    echo '<div style="font-size:48px;color:#faad14;margin-bottom:12px">&#9888;</div>';
    echo '<h2 style="color:#333;margin:0 0 12px">系统已安装</h2>';
    echo '<p style="color:#666;font-size:14px;line-height:1.8;margin:0 0 20px">检测到 installed.lock 或管理员账号已存在，安装程序已被锁定。<br>如需重新安装，请先删除 installed.lock 文件并清空数据库。</p>';
    echo '<a href="admin/login.php" style="display:inline-block;padding:10px 24px;background:#1890ff;color:#fff;text-decoration:none;border-radius:6px">进入管理后台</a>';
    echo '</div></body></html>';
    exit;
}

$step = $_GET['step'] ?? 'check';
$msg = '';
$msgType = '';

if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    $action = $_POST['action'] ?? '';

    if ($action === 'install') {
        try {
            // 连接MySQL(不指定数据库, 先创建数据库)
            $dsn = sprintf('mysql:host=%s;port=%d;charset=%s', DB_HOST, DB_PORT, DB_CHARSET);
            $pdo = new PDO($dsn, DB_USER, DB_PASS, [
                PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
            ]);

            // 创建数据库
            $pdo->exec("CREATE DATABASE IF NOT EXISTS `" . DB_NAME . "`
                        DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci");
            $pdo->exec("USE `" . DB_NAME . "`");

            // 建表SQL
            $sql = [];

            // 管理员表
            $sql[] = "CREATE TABLE IF NOT EXISTS `admins` (
                `id` INT AUTO_INCREMENT PRIMARY KEY,
                `username` VARCHAR(50) UNIQUE NOT NULL,
                `password_hash` VARCHAR(255) NOT NULL,
                `role` ENUM('superadmin','operator') DEFAULT 'operator',
                `last_login_ip` VARCHAR(45),
                `last_login_time` DATETIME,
                `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci";

            // CDK授权表
            $sql[] = "CREATE TABLE IF NOT EXISTS `cdk_keys` (
                `id` INT AUTO_INCREMENT PRIMARY KEY,
                `cdk` VARCHAR(64) UNIQUE NOT NULL,
                `remark` VARCHAR(255) DEFAULT '',
                `bound_ip` VARCHAR(45) DEFAULT NULL,
                `bound_machine` VARCHAR(64) DEFAULT NULL,
                `expire_time` DATETIME NOT NULL,
                `status` ENUM('unused','active','disabled','expired') DEFAULT 'unused',
                `created_by` INT,
                `last_verify` DATETIME,
                `first_activate_time` DATETIME DEFAULT NULL,
                `first_activate_ip` VARCHAR(45) DEFAULT NULL,
                `activate_count` INT DEFAULT 0,
                `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
                INDEX `idx_cdk` (`cdk`),
                INDEX `idx_status` (`status`),
                INDEX `idx_bound_ip` (`bound_ip`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci";
            // CDK激活日志表
            $sql[] = "CREATE TABLE IF NOT EXISTS `cdk_activation_logs` (
                `id` INT AUTO_INCREMENT PRIMARY KEY,
                `cdk_id` INT NOT NULL,
                `cdk` VARCHAR(64) NOT NULL,
                `ip` VARCHAR(45) DEFAULT NULL,
                `machine_code` VARCHAR(64) DEFAULT NULL,
                `node_type` ENUM('m2','gateway') DEFAULT 'm2',
                `result` ENUM('success','failed') DEFAULT 'success',
                `fail_reason` VARCHAR(255) DEFAULT NULL,
                `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
                INDEX `idx_cdk_id` (`cdk_id`),
                INDEX `idx_cdk` (`cdk`),
                INDEX `idx_ip` (`ip`),
                INDEX `idx_time` (`created_at`),
                INDEX `idx_result` (`result`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci";

            // 特征库表(v1.3: type改为VARCHAR, 完整支持window_md5/blacklist等全部类型, 避免XML导入报错)
            // v3: 增加 category(家族分类)/remark(备注)/source(来源) 三个管理字段
            $sql[] = "CREATE TABLE IF NOT EXISTS `signatures` (
                `id` INT AUTO_INCREMENT PRIMARY KEY,
                `name` VARCHAR(100) NOT NULL,
                `type` VARCHAR(30) NOT NULL DEFAULT 'process',
                `pattern` TEXT NOT NULL,
                `action` ENUM('kick','ban','warn') DEFAULT 'kick',
                `category` VARCHAR(32) NOT NULL DEFAULT '',
                `remark` VARCHAR(255) NOT NULL DEFAULT '',
                `source` VARCHAR(32) NOT NULL DEFAULT '',
                `enabled` TINYINT(1) DEFAULT 1,
                `version` INT DEFAULT 1,
                `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
                `updated_at` DATETIME ON UPDATE CURRENT_TIMESTAMP,
                INDEX `idx_version` (`version`),
                INDEX `idx_enabled` (`enabled`),
                INDEX `idx_type` (`type`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci";

            // 进程白名单表(v3): 封挂网关采集候选前过滤, 避免正常软件刷屏待审核页
            $sql[] = "CREATE TABLE IF NOT EXISTS `process_whitelist` (
                `id` INT AUTO_INCREMENT PRIMARY KEY,
                `name` VARCHAR(255) NOT NULL DEFAULT '',
                `md5` CHAR(32) NOT NULL DEFAULT '',
                `path` VARCHAR(255) NOT NULL DEFAULT '',
                `note` VARCHAR(255) NOT NULL DEFAULT '',
                `enabled` TINYINT(1) DEFAULT 1,
                `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
                INDEX `idx_name` (`name`),
                INDEX `idx_md5` (`md5`),
                INDEX `idx_enabled` (`enabled`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci";

            // GameLoader版本表
            $sql[] = "CREATE TABLE IF NOT EXISTS `game_loader_versions` (
                `id` INT AUTO_INCREMENT PRIMARY KEY,
                `version` VARCHAR(20) NOT NULL,
                `file_url` VARCHAR(1000) NOT NULL,
                `md5` VARCHAR(32) NOT NULL,
                `file_size` INT DEFAULT 0,
                `release_note` TEXT,
                `enabled` TINYINT(1) DEFAULT 1,
                `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
                INDEX `idx_enabled` (`enabled`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci";

            // 服务器节点表
            $sql[] = "CREATE TABLE IF NOT EXISTS `server_nodes` (
                `id` INT AUTO_INCREMENT PRIMARY KEY,
                `cdk_id` INT,
                `server_ip` VARCHAR(45),
                `machine_code` VARCHAR(64),
                `node_type` ENUM('m2','gateway') DEFAULT 'm2',
                `sig_version` INT DEFAULT 0,
                `last_seen` DATETIME,
                `status` ENUM('online','offline') DEFAULT 'offline',
                `self_destruct` TINYINT NOT NULL DEFAULT 0,
                `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
                INDEX `idx_ip` (`server_ip`),
                INDEX `idx_cdk` (`cdk_id`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci";

            // 操作日志表
            $sql[] = "CREATE TABLE IF NOT EXISTS `operation_logs` (
                `id` INT AUTO_INCREMENT PRIMARY KEY,
                `admin_id` INT,
                `action` VARCHAR(50),
                `target` VARCHAR(100),
                `detail` TEXT,
                `ip` VARCHAR(45),
                `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
                INDEX `idx_admin` (`admin_id`),
                INDEX `idx_time` (`created_at`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci";

            // 广告表(纯文字公告)
            $sql[] = "CREATE TABLE IF NOT EXISTS `adverts` (
                `id` INT AUTO_INCREMENT PRIMARY KEY,
                `position` VARCHAR(50) NOT NULL DEFAULT 'banner_top',
                `content` TEXT NOT NULL,
                `enabled` TINYINT(1) DEFAULT 1,
                `sort_order` INT DEFAULT 0,
                `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
                INDEX `idx_position` (`position`),
                INDEX `idx_enabled` (`enabled`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci";
            // 公告表
            $sql[] = "CREATE TABLE IF NOT EXISTS `notices` (
                `id` INT AUTO_INCREMENT PRIMARY KEY,
                `content` TEXT NOT NULL,
                `enabled` TINYINT(1) DEFAULT 1,
                `updated_at` DATETIME ON UPDATE CURRENT_TIMESTAMP
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci";

            foreach ($sql as $s) {
                $pdo->exec($s);
            }

            // 建列保护: 确保 server_nodes 已有 self_destruct 列(存量库兜底, 缺失则 ALTER 补上)
            $stmtCheck = $pdo->prepare("SHOW COLUMNS FROM `server_nodes` LIKE 'self_destruct'");
            $stmtCheck->execute();
            if (!$stmtCheck->fetch()) {
                $pdo->exec("ALTER TABLE `server_nodes` ADD COLUMN `self_destruct` TINYINT NOT NULL DEFAULT 0");
            }

            // 创建管理员(v1.3: 支持安装时自定义用户名/密码; 密码留空则随机生成并仅显示一次)
            $adminUser = trim($_POST['admin_user'] ?? '') ?: DEFAULT_ADMIN_USER;
            if (!preg_match('/^[A-Za-z0-9_]{3,50}$/', $adminUser)) {
                throw new Exception('管理员用户名只能为3-50位字母/数字/下划线');
            }
            $adminPass = $_POST['admin_pass'] ?? '';
            $isRandomPass = false;
            if ($adminPass === '') {
                // 随机生成12位密码(仅此次安装页显示)
                $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789!@#$%';
                $adminPass = '';
                for ($i = 0; $i < 12; $i++) {
                    $adminPass .= $chars[random_int(0, strlen($chars) - 1)];
                }
                $isRandomPass = true;
            }
            if (strlen($adminPass) < 8) {
                throw new Exception('管理员密码至少8位(建议留空由系统随机生成)');
            }
            $adminHash = password_hash($adminPass, PASSWORD_DEFAULT);
            $stmt = $pdo->prepare(
                'INSERT IGNORE INTO admins (username, password_hash, role, created_at)
                 VALUES (?, ?, "superadmin", NOW())'
            );
            $stmt->execute([$adminUser, $adminHash]);

            // 检查是否真的创建了(用户名可能已存在)
            $cnt = $pdo->prepare('SELECT COUNT(*) FROM admins WHERE username = ?');
            $cnt->execute([$adminUser]);
            if ((int)$cnt->fetchColumn() === 0) {
                throw new Exception('管理员创建失败: 用户名已存在(数据库中已有同名账号), 请换一个用户名');
            }

            // 插入默认公告
            $stmt = $pdo->prepare(
                'INSERT IGNORE INTO notices (id, content, enabled) VALUES (1, ?, 1)'
            );
            $stmt->execute(['提示: CDK 需要向管理员获取 QQ86728310']);

            $msg = '安装成功！管理员账号: ' . $adminUser . ' / 密码: ' . $adminPass
                 . ($isRandomPass ? ' (系统随机生成, 请立即抄存, 此密码仅显示这一次!) ' : '');
            $msgType = 'success';
            // 写安装锁文件, 防止重复安装
            @file_put_contents($lockFile, date('Y-m-d H:i:s') . ' installed by ' . $adminUser . "\n");
            $step = 'done';

        } catch (PDOException $e) {
            error_log('[install] ' . $e->getMessage());
            $msg = '安装失败: 数据库连接或执行异常, 请检查 config.php 配置';
            $msgType = 'error';
        } catch (Exception $e) {
            $msg = '安装失败: ' . $e->getMessage();
            $msgType = 'error';
        }
    }
}
?>
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>其实版本授权 - 安装向导</title>
<style>
*{margin:0;padding:0;box-sizing:border-box}
body{font-family:"Microsoft YaHei",sans-serif;background:#f0f2f5;display:flex;justify-content:center;align-items:center;min-height:100vh}
.box{background:#fff;border-radius:8px;box-shadow:0 2px 12px rgba(0,0,0,.1);padding:40px;width:480px}
h1{font-size:22px;color:#333;margin-bottom:8px;text-align:center}
.sub{color:#999;font-size:13px;text-align:center;margin-bottom:24px}
.info{background:#f8f9fa;border-radius:6px;padding:16px;margin-bottom:20px;font-size:13px;color:#555;line-height:1.8}
.info b{color:#333}
.btn{display:block;width:100%;padding:12px;background:#1890ff;color:#fff;border:none;border-radius:6px;font-size:15px;cursor:pointer;margin-top:16px}
.btn:hover{background:#40a9ff}
.btn:disabled{background:#ccc;cursor:not-allowed}
.msg{padding:12px 16px;border-radius:6px;margin-bottom:16px;font-size:14px}
.msg.success{background:#f6ffed;color:#52c41a;border:1px solid #b7eb8f}
.msg.error{background:#fff2f0;color:#ff4d4f;border:1px solid #ffccc7}
.check-item{display:flex;align-items:center;padding:8px 0;font-size:14px}
.check-item .ok{color:#52c41a;margin-right:8px}
.check-item .fail{color:#ff4d4f;margin-right:8px}
.warn{color:#faad14;font-size:12px;margin-top:12px;text-align:center}
a{color:#1890ff;text-decoration:none}
</style>
</head>
<body>
<div class="box">
    <h1>其实版本授权网关</h1>
    <p class="sub">安装向导</p>

    <?php if ($msg): ?>
    <div class="msg <?php echo $msgType; ?>"><?php echo h($msg); ?></div>
    <?php endif; ?>

    <?php if ($step === 'check'): ?>
    <div class="info">
        <div class="check-item">
            <?php if (version_compare(PHP_VERSION, '7.4', '>=')): ?>
                <span class="ok">✓</span> PHP版本: <?php echo PHP_VERSION; ?>
            <?php else: ?>
                <span class="fail">✗</span> PHP版本过低(需7.4+): <?php echo PHP_VERSION; ?>
            <?php endif; ?>
        </div>
        <div class="check-item">
            <?php if (extension_loaded('pdo_mysql')): ?>
                <span class="ok">✓</span> PDO_MySQL 扩展
            <?php else: ?>
                <span class="fail">✗</span> 缺少 PDO_MySQL 扩展
            <?php endif; ?>
        </div>
        <div class="check-item">
            <?php if (extension_loaded('openssl')): ?>
                <span class="ok">✓</span> OpenSSL 扩展
            <?php else: ?>
                <span class="fail">✗</span> 缺少 OpenSSL 扩展
            <?php endif; ?>
        </div>
        <div style="margin-top:12px;padding-top:12px;border-top:1px solid #eee">
            <div><b>数据库:</b> <?php echo h(DB_NAME); ?> @ <?php echo h(DB_HOST); ?>:<?php echo DB_PORT; ?></div>
        </div>
    </div>
    <form method="post" style="margin-top:16px">
        <input type="hidden" name="action" value="install">
        <div class="form-item">
            <label style="display:block;font-size:13px;color:#555;margin-bottom:6px">管理员用户名</label>
            <input type="text" name="admin_user" value="<?php echo h(DEFAULT_ADMIN_USER); ?>"
                   style="width:100%;padding:10px;border:1px solid #d9d9d9;border-radius:6px;font-size:14px" required>
        </div>
        <div class="form-item" style="margin-top:12px">
            <label style="display:block;font-size:13px;color:#555;margin-bottom:6px">管理员密码 <span style="color:#999">(留空则系统随机生成, 仅显示一次)</span></label>
            <input type="text" name="admin_pass" value="" placeholder="至少8位, 建议留空随机生成"
                   style="width:100%;padding:10px;border:1px solid #d9d9d9;border-radius:6px;font-size:14px">
        </div>
        <button type="submit" class="btn"
            <?php if (!extension_loaded('pdo_mysql')) echo 'disabled'; ?>>
            开始安装
        </button>
    </form>
    <p class="warn">安装前请确认 config.php 中的数据库配置正确</p>

    <?php elseif ($step === 'done'): ?>
    <div class="info" style="text-align:center">
        <div style="font-size:48px;color:#52c41a;margin-bottom:12px">✓</div>
        <p style="font-size:16px;color:#333;margin-bottom:8px">安装完成</p>
        <p style="color:#666;font-size:13px;margin-bottom:16px">
            请立即删除 install.php 文件<br>
            然后前往管理后台登录
        </p>
        <a href="admin/login.php" class="btn" style="text-align:center;text-decoration:none;display:inline-block;width:auto;padding:10px 32px">进入管理后台</a>
    </div>
    <p class="warn" style="color:#ff4d4f">⚠ 安装完成后务必删除 install.php！</p>
    <?php endif; ?>
</div>
</body>
</html>
