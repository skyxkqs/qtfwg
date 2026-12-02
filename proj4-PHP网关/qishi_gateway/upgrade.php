<?php
/**
 * 其实版本授权 - 升级脚本
 * 从旧版本升级到支持CDK激活日志+机器码绑定+统计的版本
 * 访问 http://你的域名/upgrade.php 执行升级，完成后删除此文件
 */
require_once __DIR__ . '/config.php';

// ========== 升级脚本必须管理员登录态才能执行 ==========
if (session_status() === PHP_SESSION_NONE) {
    session_start();
}
if (empty($_SESSION['admin_id'])) {
    http_response_code(403);
    echo '<!DOCTYPE html><html><head><meta charset="UTF-8"><title>无权访问</title></head>';
    echo '<body style="font-family:sans-serif;display:flex;justify-content:center;align-items:center;min-height:100vh;margin:0;background:#f0f2f5">';
    echo '<div style="background:#fff;padding:40px;border-radius:8px;box-shadow:0 2px 12px rgba(0,0,0,.1);text-align:center;max-width:420px">';
    echo '<div style="font-size:48px;color:#ff4d4f;margin-bottom:12px">&#128274;</div>';
    echo '<h2 style="color:#333;margin:0 0 12px">无权访问</h2>';
    echo '<p style="color:#666;font-size:14px;line-height:1.8;margin:0 0 20px">升级脚本需要管理员登录后才能执行。<br>请先登录管理后台，再访问此页面。</p>';
    echo '<a href="admin/login.php" style="display:inline-block;padding:10px 24px;background:#1890ff;color:#fff;text-decoration:none;border-radius:6px">前往登录</a>';
    echo '</div></body></html>';
    exit;
}

// #6b: 升级脚本会修改表结构, 限超级管理员(原先仅校验登录态)
if (($_SESSION['admin_role'] ?? 'operator') !== 'superadmin') {
    http_response_code(403);
    die('<!DOCTYPE html><meta charset="utf-8"><body style="font-family:Microsoft YaHei;text-align:center;padding-top:80px">'
        . '<h2 style="color:#ff4d4f">403 权限不足</h2>'
        . '<p>升级脚本仅超级管理员可执行。</p>'
        . '<p><a href="admin/index.php">返回管理后台</a></p></body>');
}

$msg = '';
$msgType = '';
$steps = [];

if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    try {
        $pdo = db();

        // 1. 给 cdk_keys 加字段(如果不存在)
        try {
            $pdo->exec("ALTER TABLE `cdk_keys` ADD COLUMN `first_activate_time` DATETIME DEFAULT NULL");
            $steps[] = '✓ cdk_keys 增加 first_activate_time 字段';
        } catch (PDOException $e) {
            $steps[] = '- first_activate_time 字段已存在，跳过';
        }
        try {
            $pdo->exec("ALTER TABLE `cdk_keys` ADD COLUMN `first_activate_ip` VARCHAR(45) DEFAULT NULL");
            $steps[] = '✓ cdk_keys 增加 first_activate_ip 字段';
        } catch (PDOException $e) {
            $steps[] = '- first_activate_ip 字段已存在，跳过';
        }
        try {
            $pdo->exec("ALTER TABLE `cdk_keys` ADD COLUMN `activate_count` INT DEFAULT 0");
            $steps[] = '✓ cdk_keys 增加 activate_count 字段';
        } catch (PDOException $e) {
            $steps[] = '- activate_count 字段已存在，跳过';
        }
        // 修改 bound_machine 字段长度(从32改64)
        try {
            $pdo->exec("ALTER TABLE `cdk_keys` MODIFY COLUMN `bound_machine` VARCHAR(64) DEFAULT NULL");
            $steps[] = '✓ cdk_keys bound_machine 字段长度扩展为64';
        } catch (PDOException $e) {
            $steps[] = '- bound_machine 字段修改失败: ' . $e->getMessage();
        }

        // 2. 创建 cdk_activation_logs 表
        $pdo->exec("CREATE TABLE IF NOT EXISTS `cdk_activation_logs` (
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
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
        $steps[] = '✓ cdk_activation_logs 表已创建';

        // 3. 创建 game_loader_versions 表 (GameLoader动态更新)
        $pdo->exec("CREATE TABLE IF NOT EXISTS `game_loader_versions` (
            `id` INT AUTO_INCREMENT PRIMARY KEY,
            `version` VARCHAR(20) NOT NULL,
            `file_url` VARCHAR(1000) NOT NULL,
            `md5` VARCHAR(32) NOT NULL,
            `file_size` INT DEFAULT 0,
            `release_note` TEXT,
            `enabled` TINYINT(1) DEFAULT 1,
            `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
            INDEX `idx_enabled` (`enabled`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
        $steps[] = '✓ game_loader_versions 表已创建';

        // v1.4.2: file_url 扩容 —— 蓝奏云加密直链实测584字符, VARCHAR(500)写入即报
        // SQLSTATE 1406 (Data too long for column 'file_url')。存量表ALTER为幂等操作。
        try {
            $pdo->exec("ALTER TABLE `game_loader_versions` MODIFY COLUMN `file_url` VARCHAR(1000) NOT NULL");
            $steps[] = '✓ game_loader_versions.file_url 已扩容为 VARCHAR(1000)';
        } catch (PDOException $e) {
            $steps[] = '- game_loader_versions.file_url 扩容失败: ' . $e->getMessage();
        }

        // 4. 修改 adverts 表 position 字段（从ENUM改成VARCHAR，支持自定义位置如"网关"、"M2授权页面"）
        try {
            $pdo->exec("ALTER TABLE `adverts` MODIFY COLUMN `position` VARCHAR(50) NOT NULL DEFAULT 'banner_top'");
            $steps[] = '✓ adverts 表 position 字段改为 VARCHAR(50)，支持自定义广告位置';
        } catch (PDOException $e) {
            $steps[] = '- adverts position 字段修改失败: ' . $e->getMessage();
        }

        // ===== v1.3 新增 =====

        // 5. signatures.type 从ENUM改为VARCHAR(30), 完整支持window_md5/blacklist等导入类型
        try {
            $colInfo = $pdo->query("SHOW COLUMNS FROM `signatures` LIKE 'type'")->fetch();
            if ($colInfo && stripos($colInfo['Type'], 'enum') === 0) {
                $pdo->exec("ALTER TABLE `signatures` MODIFY COLUMN `type` VARCHAR(30) NOT NULL DEFAULT 'process'");
                $steps[] = '✓ signatures 表 type 字段改为 VARCHAR(30)，支持全部特征类型';
            } else {
                $steps[] = '- signatures type 字段已是 VARCHAR，跳过';
            }
        } catch (PDOException $e) {
            $steps[] = '- signatures type 字段修改失败: ' . $e->getMessage();
        }

        // 6. server_nodes.machine_code 扩容(32→64, 与cdk_keys.bound_machine一致)
        try {
            $pdo->exec("ALTER TABLE `server_nodes` MODIFY COLUMN `machine_code` VARCHAR(64) DEFAULT NULL");
            $steps[] = '✓ server_nodes 表 machine_code 字段扩容为 VARCHAR(64)';
        } catch (PDOException $e) {
            $steps[] = '- server_nodes machine_code 字段修改失败: ' . $e->getMessage();
        }

        // 7. server_nodes 增加 self_destruct 列(后台下发"网关自毁"指令) —— 不存在才 ALTER
        try {
            $stmt = $pdo->prepare("SHOW COLUMNS FROM `server_nodes` LIKE 'self_destruct'");
            $stmt->execute();
            if (!$stmt->fetch()) {
                $pdo->exec("ALTER TABLE `server_nodes` ADD COLUMN `self_destruct` TINYINT NOT NULL DEFAULT 0");
                $steps[] = '✓ server_nodes 表增加 self_destruct 自毁标记列';
            } else {
                $steps[] = '- server_nodes self_destruct 列已存在，跳过';
            }
        } catch (PDOException $e) {
            $steps[] = '- server_nodes self_destruct 列处理失败: ' . $e->getMessage();
        }

        // ===== v3 新增 =====

        // 8. signatures 增加 category/remark/source 管理字段 —— 不存在才 ALTER
        foreach (['category' => "VARCHAR(32) NOT NULL DEFAULT ''",
                  'remark'   => "VARCHAR(255) NOT NULL DEFAULT ''",
                  'source'   => "VARCHAR(32) NOT NULL DEFAULT ''"] as $col => $ddl) {
            try {
                // 注意: 部分MySQL不支持 "SHOW COLUMNS ... LIKE ?" 占位符(会报 near '?'), 必须内联字面量
                $stmt = $pdo->query("SHOW COLUMNS FROM `signatures` LIKE " . $pdo->quote($col));
                if (!$stmt->fetch()) {
                    $pdo->exec("ALTER TABLE `signatures` ADD COLUMN `$col` $ddl");
                    $steps[] = "✓ signatures 表增加 $col 列";
                } else {
                    $steps[] = "- signatures $col 列已存在，跳过";
                }
            } catch (PDOException $e) {
                $steps[] = "- signatures $col 列处理失败: " . $e->getMessage();
            }
        }
        try {
            $hasIdx = $pdo->query("SHOW INDEX FROM `signatures` WHERE Key_name = 'idx_type'")->fetch();
            if (!$hasIdx) {
                $pdo->exec("ALTER TABLE `signatures` ADD INDEX `idx_type` (`type`)");
                $steps[] = '✓ signatures 表增加 idx_type 索引';
            }
        } catch (PDOException $e) {
            $steps[] = '- signatures idx_type 索引处理失败: ' . $e->getMessage();
        }

        // 9. 新建进程白名单表(封挂网关采集候选前过滤)
        try {
            $pdo->exec("CREATE TABLE IF NOT EXISTS `process_whitelist` (
                `id` INT AUTO_INCREMENT PRIMARY KEY,
                `name` VARCHAR(255) NOT NULL DEFAULT '',
                `md5` CHAR(32) NOT NULL DEFAULT '',
                `path` VARCHAR(255) NOT NULL DEFAULT '',
                `window_class` VARCHAR(128) NOT NULL DEFAULT '',
                `window_title` VARCHAR(255) NOT NULL DEFAULT '',
                `window_md5_utf8` CHAR(32) NOT NULL DEFAULT '',
                `window_md5_gbk` CHAR(32) NOT NULL DEFAULT '',
                `note` VARCHAR(255) NOT NULL DEFAULT '',
                `enabled` TINYINT(1) DEFAULT 1,
                `created_at` DATETIME DEFAULT CURRENT_TIMESTAMP,
                INDEX `idx_name` (`name`),
                INDEX `idx_md5` (`md5`),
                INDEX `idx_enabled` (`enabled`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
            foreach (array('window_class'    => "VARCHAR(128) NOT NULL DEFAULT ''",
                           'window_title'    => "VARCHAR(255) NOT NULL DEFAULT ''",
                           'window_md5_utf8' => "CHAR(32) NOT NULL DEFAULT ''",
                           'window_md5_gbk'  => "CHAR(32) NOT NULL DEFAULT ''") as $c => $d) {
                try { $pdo->exec("ALTER TABLE `process_whitelist` ADD COLUMN `{$c}` {$d}"); } catch (PDOException $e) {}
            }
            $steps[] = '✓ process_whitelist 进程白名单表就绪(含窗口维度)';
        } catch (PDOException $e) {
            $steps[] = '- process_whitelist 建表失败: ' . $e->getMessage();
        }

        $msg = '升级完成！请删除 upgrade.php 文件';
        $msgType = 'success';
    } catch (PDOException $e) {
        $msg = '升级失败: ' . $e->getMessage();
        $msgType = 'error';
    }
}
?>
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>其实版本授权 - 升级</title>
<style>
*{margin:0;padding:0;box-sizing:border-box}
body{font-family:"Microsoft YaHei",sans-serif;background:#f0f2f5;display:flex;justify-content:center;align-items:center;min-height:100vh}
.box{background:#fff;border-radius:8px;box-shadow:0 2px 12px rgba(0,0,0,.1);padding:40px;width:560px}
h1{font-size:22px;color:#333;margin-bottom:8px;text-align:center}
.sub{color:#999;font-size:13px;text-align:center;margin-bottom:24px}
.info{background:#f8f9fa;border-radius:6px;padding:16px;margin-bottom:20px;font-size:13px;color:#555;line-height:1.8}
.btn{display:block;width:100%;padding:12px;background:#1890ff;color:#fff;border:none;border-radius:6px;font-size:15px;cursor:pointer;margin-top:16px}
.btn:hover{background:#40a9ff}
.msg{padding:12px 16px;border-radius:6px;margin-bottom:16px;font-size:14px}
.msg.success{background:#f6ffed;color:#52c41a;border:1px solid #b7eb8f}
.msg.error{background:#fff2f0;color:#ff4d4f;border:1px solid #ffccc7}
.step{padding:4px 0;font-size:13px;color:#555}
.warn{color:#faad14;font-size:12px;margin-top:12px;text-align:center}
</style>
</head>
<body>
<div class="box">
    <h1>其实版本授权网关</h1>
    <p class="sub">升级向导 v1.2 → v1.3</p>
    <?php if ($msg): ?>
    <div class="msg <?php echo $msgType; ?>"><?php echo h($msg); ?></div>
    <?php endif; ?>
    <?php if (!empty($steps)): ?>
    <div class="info">
        <?php foreach ($steps as $s): ?>
        <div class="step"><?php echo h($s); ?></div>
        <?php endforeach; ?>
    </div>
    <?php endif; ?>
    <div class="info">
        <div><b>本次升级内容：</b></div>
        <div>1. CDK支持绑定机器码（生成时输入服主机器码）</div>
        <div>2. 新增激活日志表，记录每次验证的IP/机器码/时间</div>
        <div>3. 新增统计页面，查看CDK使用情况</div>
        <div>4. 修复adverts表position字段（ENUM→VARCHAR），支持自定义广告位置</div>
        <div>5. 【v1.3】signatures.type 改为 VARCHAR(30)，支持全部特征类型导入</div>
        <div>6. 【v1.3】server_nodes.machine_code 扩容至64位（与CDK绑定机器码一致）</div>
        <div>7. 【v1.3】安全加固：CSRF防护/角色权限/API限流/登录防爆破（覆盖文件后自动生效）</div>
    </div>
    <form method="post">
        <button type="submit" class="btn">执行升级</button>
    </form>
    <p class="warn" style="color:#ff4d4f">⚠ 升级完成后务必删除 upgrade.php！</p>
</div>
</body>
</html>
