<?php
/**
 * 其实版本授权 - PHP总网关 配置文件
 * 部署时请修改以下数据库配置
 */

// ========== 数据库配置 ==========
define('DB_HOST', '127.0.0.1');
define('DB_PORT', 3306);
define('DB_NAME', 'qishi_gateway');
define('DB_USER', 'root');
define('DB_PASS', 'your_password');
define('DB_CHARSET', 'utf8mb4');

// ========== 加密配置 ==========
// v1.5: R1混合信封(无共享传输密钥, 旧TRANSFER_KEY/XOR通道已彻底移除)。
// 请求/响应均用客户端随机生成的32字节会话密钥做 AES-256-CBC 加密,
// 会话密钥用本站RSA公钥(嵌入客户端)做 OAEP 加密传输, 私钥见 AUTH_SIGN_KEYDIR。

// ========== 安全配置 ==========
// API请求时间戳偏差容忍(秒), 0=不校验; 请求JSON中带 ts 字段时启用(防重放), 不带则兼容放行
define('API_TS_TOLERANCE', 300);
// 单IP每分钟API请求上限, 0=不限制
define('API_RATE_LIMIT', 120);
// Session有效期(秒)
define('SESSION_LIFETIME', 7200);
// API明文调试模式: true 时可用 ?debug=1 获取明文JSON响应(仅测试用, 生产必须为 false!)
define('API_DEBUG', false);
// API跨域许可来源: * 全放开(默认), 或指定如 https://gw.example.com
define('API_ALLOWED_ORIGIN', '*');
// 是否信任代理头(X-Forwarded-For/X-Real-IP). 默认false, 只用REMOTE_ADDR, 堵住伪造XFF绕限流/防爆破
define('TRUST_PROXY', false);
// 登录防爆破: 连续失败 N 次后锁定该IP
define('LOGIN_MAX_FAILS', 5);
define('LOGIN_LOCK_SECONDS', 900); // 锁定15分钟
// 运行时数据目录(限流计数/登录失败计数), 默认系统临时目录, 需可写
define('RUNTIME_DIR', sys_get_temp_dir() . '/qishi_gateway_runtime');

// ========== 签名与密钥派生 (v1.4, 不依赖HTTPS/证书/域名) ==========
// RSA-2048 密钥对: 私钥只存本服务器, 公钥嵌进 Delphi 插件(公钥泄露无害)。
// 用于给 verify/gateway_verify 的激活结果签名 —— 服主逆向出 DLL 里的一切
// 也伪造不了"激活成功", 同时终结本地时钟回拨和过期时间篡改。
// 私钥目录(.htaccess 已拦截 .pem/.key; Nginx 务必按 README 拦截!)
define('AUTH_SIGN_KEYDIR', __DIR__ . '/keys');
// 首次访问后台密钥页时自动生成密钥对; 也可手工放 private.pem / public.pem
// HKDF 根密钥(每客户密钥派生用): 首次调用时自动生成并写入 keys/hkdf_root.key
// 泄露影响: 可推导所有 customer_key → 建议定期轮换(轮换=换文件+重发插件)
define('AUTH_HKDF_ROOT_FILE', 'hkdf_root.key');   // 相对 AUTH_SIGN_KEYDIR
// 请求 HMAC 防重放: nonce 记录保留秒数
define('API_NONCE_TTL', 600);

// ========== 业务配置 ==========
// 默认管理员用户名(install.php的输入框默认值)
define('DEFAULT_ADMIN_USER', 'admin');
// [v1.3已废弃] 初始密码改为安装时人工设定或随机生成, 不再使用固定默认密码
// define('DEFAULT_ADMIN_PASS', 'admin123');
// CDK默认有效期(天), 生成CDK时的默认值
define('DEFAULT_CDK_DAYS', 30);
// ========== candidate feature safe-detection (v2.1.6) ==========
// MalwareBazaar(abuse.ch): free, no key, auto-enabled (set ENABLE_MB_LOOKUP false to disable)
// VirusTotal: put your API key here (free quota ~4/min, 500/day); leave '' to skip VT
// 【安全整改】原 VirusTotal API Key 为明文硬编码, 已清空。
// 部署时填入自己的 VT key(免费额度约 4次/分, 500次/天); 留空则自动跳过 VT 查询。
define('VT_API_KEY', '');
define('ENABLE_MB_LOOKUP', true);

// ========== 错误显示 ==========
ini_set('display_errors', 0);
ini_set('log_errors', 1);
error_reporting(E_ALL);
// ========== 会话加固 ==========
ini_set('session.use_strict_mode', 1);
ini_set('session.cookie_httponly', 1);
ini_set('session.cookie_samesite', 'Lax');
ini_set('session.gc_maxlifetime', SESSION_LIFETIME);

// ========== 时区 ==========
date_default_timezone_set('Asia/Shanghai');

// ========== 公共函数 ==========

/**
 * 获取PDO数据库连接
 */
function db() {
    static $pdo = null;
    if ($pdo === null) {
        $dsn = sprintf('mysql:host=%s;port=%d;dbname=%s;charset=%s',
            DB_HOST, DB_PORT, DB_NAME, DB_CHARSET);
        try {
            $pdo = new PDO($dsn, DB_USER, DB_PASS, [
                PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
                PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
                PDO::ATTR_EMULATE_PREPARES => false,
            ]);
        } catch (PDOException $e) {
            http_response_code(500);
            die('数据库连接失败: ' . htmlspecialchars($e->getMessage()));
        }
    }
    return $pdo;
}

/**
 * v1.5 R1混合信封解密请求(替代旧XOR/TRANSFER_KEY):
 *   data = 'R1:' + base64( IV(16B) + AES-256-CBC(K, JSON) ) + "\n" + base64( RSA-OAEP(K) )
 * K 为客户端随机生成的32字节会话密钥, 用本站公钥(客户端嵌入)OAEP加密,
 * 只有持有私钥的本服务端能还原 —— 两端无任何共享对称密钥。
 * 解密成功后把K存入 $GLOBALS['__session_key'], api_output 用它加密响应。
 * 失败返回 null。
 */
function decrypt_request($encoded) {
    $GLOBALS['__session_key'] = null;
    $encoded = (string)$encoded;
    if (strpos($encoded, 'R1:') !== 0) return null;
    $body = substr($encoded, 3);
    $nl = strpos($body, "\n");
    if ($nl === false) return null;
    $aesPart = base64_decode(substr($body, 0, $nl), true);
    $rsaPart = base64_decode(substr($body, $nl + 1), true);
    if ($aesPart === false || $rsaPart === false) return null;
    if (strlen($rsaPart) < 128 || strlen($aesPart) <= 16) return null;
    $key = auth_sign_private();
    if ($key === false) return null;
    $k = '';
    if (!openssl_private_decrypt($rsaPart, $k, $key, OPENSSL_PKCS1_OAEP_PADDING)) return null;
    if (strlen($k) !== 32) return null;
    $iv = substr($aesPart, 0, 16);
    $ct = substr($aesPart, 16);
    $plain = openssl_decrypt($ct, 'aes-256-cbc', $k, OPENSSL_RAW_DATA, $iv);
    if ($plain === false) return null;
    $GLOBALS['__session_key'] = $k;
    return $plain;
}

/**
 * 输出加密API响应
 * v1.4: 请求带有效auth块时, 响应末尾追加一行HMAC(base64信封的校验值),
 * 新客户端解密前先验; 旧客户端请求无auth, 响应保持纯base64兼容
 */
function api_utf8_sanitize(&$item) {
    if (is_array($item)) {
        array_walk($item, 'api_utf8_sanitize');
    } elseif (is_string($item)) {
        $clean = mb_convert_encoding($item, 'UTF-8', 'UTF-8');
        if ($clean === '' && $item !== '') {
            // mb_convert丢光=整体坏: 逐字节降级为'?'
            $clean = iconv('UTF-8', 'UTF-8//IGNORE', $item);
            if ($clean === false) $clean = '';
        }
        $item = $clean;
    }
}

function api_output($data) {
    header('Content-Type: text/plain; charset=utf-8');
    // v1.0.9 终极防御: 先递归清洗整个响应数组(任何字段的坏UTF-8都会被
    // mb_convert丢掉/替换), json_encode永远成功, 杜绝200空响应体事故
    api_utf8_sanitize($data);
    $json = json_encode($data, JSON_UNESCAPED_UNICODE);
    if ($json === false) {
        error_log('[api_output] json_encode failed even after sanitize: ' . json_last_error_msg() . ' data=' . var_export($data, true));
        $json = json_encode(['code' => 1, 'msg' => 'Response serialize failed'], JSON_UNESCAPED_UNICODE);
    }
    // v1.5: 响应用本次请求的R1会话密钥加密; 无会话密钥(坏信封/fatal兜底)
    // 无法加密, 返回400明文错误让客户端按失败处理
    $k = isset($GLOBALS['__session_key']) ? $GLOBALS['__session_key'] : null;
    if (!is_string($k) || strlen($k) !== 32) {
        if (!headers_sent()) http_response_code(400);
        echo json_encode(['code' => 1, 'msg' => 'bad R1 envelope'], JSON_UNESCAPED_UNICODE);
        exit;
    }
    $iv = random_bytes(16);
    $ct = openssl_encrypt($json, 'aes-256-cbc', $k, OPENSSL_RAW_DATA, $iv);
    if ($ct === false) {
        if (!headers_sent()) http_response_code(500);
        echo json_encode(['code' => 1, 'msg' => 'response encrypt failed'], JSON_UNESCAPED_UNICODE);
        exit;
    }
    $envelope = 'R1:' . base64_encode($iv . $ct);
    // v1.4: 请求带有效auth块时, 响应末尾追加一行HMAC(R1信封的校验值),
    // 新客户端解密前先验
    if (!empty($GLOBALS['__resp_hmac_key'])) {
        $envelope .= "\n" . hash_hmac('sha256', $envelope, $GLOBALS['__resp_hmac_key']);
    }
    echo $envelope;
    exit;
}

/**
 * 输出明文JSON响应(调试用)
 */
function api_output_plain($data) {
    header('Content-Type: application/json; charset=utf-8');
    echo json_encode($data, JSON_UNESCAPED_UNICODE);
    exit;
}

/**
 * 获取客户端真实IP
 * TRUST_PROXY=false(默认)时只用 REMOTE_ADDR, 不信任 XFF/X-Real-IP, 防止伪造绕过限流/防爆破
 */
function client_ip() {
    if (TRUST_PROXY) {
        if (!empty($_SERVER['HTTP_X_FORWARDED_FOR'])) {
            $ips = explode(',', $_SERVER['HTTP_X_FORWARDED_FOR']);
            return trim($ips[0]);
        }
        if (!empty($_SERVER['HTTP_X_REAL_IP'])) {
            return $_SERVER['HTTP_X_REAL_IP'];
        }
    }
    return $_SERVER['REMOTE_ADDR'] ?? '0.0.0.0';
}

/**
 * 生成随机CDK
 */
function generate_cdk($prefix = 'QS') {
    $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    $parts = [];
    for ($p = 0; $p < 4; $p++) {
        $part = '';
        for ($i = 0; $i < 4; $i++) {
            $part .= $chars[random_int(0, strlen($chars) - 1)];
        }
        $parts[] = $part;
    }
    return $prefix . '-' . implode('-', $parts);
}

/**
 * 记录操作日志
 */
function write_op_log($adminId, $action, $target = '', $detail = '') {
    try {
        $stmt = db()->prepare(
            'INSERT INTO operation_logs (admin_id, action, target, detail, ip, created_at)
             VALUES (?, ?, ?, ?, ?, NOW())'
        );
        $stmt->execute([$adminId, $action, $target, $detail, client_ip()]);
    } catch (Exception $e) {
        // 日志失败不影响主流程
    }
}

/**
 * 轻量CDK校验(无绑定副作用): 检查CDK是否存在、状态正常、未过期
 * 返回 [ok=>bool, cdk_id=>int, msg=>string]
 */
function validate_cdk($cdk) {
    $cdk = trim((string)$cdk);
    if ($cdk === '') {
        return ['ok' => false, 'cdk_id' => 0, 'msg' => 'CDK不能为空'];
    }
    try {
        $stmt = db()->prepare('SELECT id, status, expire_time FROM cdk_keys WHERE cdk = ? LIMIT 1');
        $stmt->execute([$cdk]);
        $row = $stmt->fetch();
        if (!$row) {
            return ['ok' => false, 'cdk_id' => 0, 'msg' => 'CDK不存在'];
        }
        if ($row['status'] === 'disabled') {
            return ['ok' => false, 'cdk_id' => (int)$row['id'], 'msg' => 'CDK已被禁用'];
        }
        if ($row['status'] === 'expired' || strtotime($row['expire_time']) < time()) {
            return ['ok' => false, 'cdk_id' => (int)$row['id'], 'msg' => 'CDK已过期'];
        }
        return ['ok' => true, 'cdk_id' => (int)$row['id'], 'msg' => ''];
    } catch (Exception $e) {
        error_log('[validate_cdk] ' . $e->getMessage());
        return ['ok' => false, 'cdk_id' => 0, 'msg' => '校验服务异常'];
    }
}

/**
 * 检查管理员登录状态
 */
function check_admin_login() {
    if (session_status() === PHP_SESSION_NONE) {
        session_start();
    }
    if (empty($_SESSION['admin_id'])) {
        header('Location: login.php');
        exit;
    }
    // 续期
    $_SESSION['last_activity'] = time();
    return $_SESSION;
}

/**
 * HTML转义
 */
function h($str) {
    return htmlspecialchars($str ?? '', ENT_QUOTES, 'UTF-8');
}

// ====================================================================
// 安全函数库: 权限校验 / CSRF / API限流 / 登录防爆破 (v1.3新增)
// ====================================================================

/**
 * 角色权限校验: 未登录跳转登录页, 已登录但角色不足则拒绝
 * 用法: require_role('superadmin'); 或 require_role(['superadmin','operator']);
 */
function require_role($roles) {
    if (session_status() === PHP_SESSION_NONE) {
        session_start();
    }
    if (empty($_SESSION['admin_id'])) {
        header('Location: login.php');
        exit;
    }
    $role = $_SESSION['admin_role'] ?? 'operator';
    if (!in_array($role, (array)$roles, true)) {
        http_response_code(403);
        $need = is_array($roles) ? implode(' 或 ', $roles) : $roles;
        $roleName = $role === 'superadmin' ? '超级管理员' : '运营';
        die('<!DOCTYPE html><meta charset="utf-8"><body style="font-family:Microsoft YaHei;text-align:center;padding-top:80px">'
            . '<h2 style="color:#ff4d4f">403 权限不足</h2>'
            . '<p>该操作需要【' . h($need === 'superadmin' ? '超级管理员' : $need) . '】权限, 您当前角色: ' . $roleName . '</p>'
            . '<p><a href="index.php">返回仪表盘</a></p></body>');
    }
    return true;
}

/**
 * 获取(必要时生成)当前会话的CSRF Token
 */
function csrf_token() {
    if (session_status() === PHP_SESSION_NONE) {
        session_start();
    }
    if (empty($_SESSION['csrf_token'])) {
        $_SESSION['csrf_token'] = bin2hex(random_bytes(32));
    }
    return $_SESSION['csrf_token'];
}

/**
 * 校验POST请求携带的CSRF Token (时序安全比较)
 */
function csrf_verify() {
    if (session_status() === PHP_SESSION_NONE) {
        session_start();
    }
    $token = $_POST['csrf_token'] ?? '';
    return is_string($token) && $token !== ''
        && hash_equals($_SESSION['csrf_token'] ?? '', $token);
}

/**
 * 确保运行时目录存在并返回其路径
 */
function runtime_dir() {
    $dir = RUNTIME_DIR;
    if (!is_dir($dir)) {
        @mkdir($dir, 0750, true);
    }
    return $dir;
}

/**
 * API限流: 固定窗口计数(按IP, 每个窗口秒数重置)
 * v1.4.1: 读改写全程 LOCK_EX, 修复并发下计数丢失/超发的竞态
 * v2.0.1: fail-open收紧 —— 计数文件打不开时改为fail-close(拒绝)。
 * 旧版放行: runtime目录不可写(RUNTIME_DIR配错/磁盘满/被攻击者chmod)时
 * 限流整体失效且无告警, 登录防爆破同步失效。限流是安全机制不是业务
 * 功能, 故障时宁可拒绝服务也不静默失去防护。
 * @return bool true=允许放行, false=已超限
 */
function rate_limit_allow($ip, $limit, $windowSec = 60) {
    if ($limit <= 0 || $ip === '' || $ip === '0.0.0.0') {
        return true;
    }
    $file = runtime_dir() . '/rl_' . md5($ip) . '.json';
    $now = time();
    $fh = @fopen($file, 'c+');
    if ($fh === false) {
        error_log('[rate_limit] counter file not writable, failing closed: ' . $file);
        return false;   // v2.0.1: fail-close(原为放行)
    }
    @flock($fh, LOCK_EX);
    $data = json_decode((string)stream_get_contents($fh), true);
    if (!is_array($data) || empty($data['win']) || $now - $data['win'] >= $windowSec) {
        $data = ['win' => $now, 'cnt' => 0];
    }
    $data['cnt']++;
    $cnt = $data['cnt'];
    ftruncate($fh, 0);
    rewind($fh);
    fwrite($fh, json_encode($data));
    fflush($fh);
    @flock($fh, LOCK_UN);
    fclose($fh);

    // 低概率顺带清理过期计数文件, 防止目录膨胀
    if (random_int(1, 200) === 1) {
        foreach (glob(runtime_dir() . '/rl_*.json') ?: [] as $f) {
            if ($now - @filemtime($f) > 3600) @unlink($f);
        }
    }
    return $cnt <= $limit;
}

/**
 * 登录防爆破: 查询IP剩余锁定秒数(0=未锁定)
 */
function login_fail_remaining($ip) {
    $file = runtime_dir() . '/lf_' . md5($ip) . '.json';
    $data = @json_decode((string)@file_get_contents($file), true);
    if (!is_array($data) || empty($data['fails'])) {
        return 0;
    }
    if ((time() - ($data['ts'] ?? 0)) >= LOGIN_LOCK_SECONDS) {
        @unlink($file); // 锁定期已过, 自动解锁
        return 0;
    }
    if ($data['fails'] >= LOGIN_MAX_FAILS) {
        return LOGIN_LOCK_SECONDS - (time() - $data['ts']);
    }
    return 0;
}

/**
 * 登录防爆破: 记录一次失败
 * v1.4.1: 读改写全程 LOCK_EX, 与剩余锁定秒数判断共享同一把锁
 */
function login_fail_record($ip) {
    $file = runtime_dir() . '/lf_' . md5($ip) . '.json';
    $fh = @fopen($file, 'c+');
    if ($fh === false) {
        return;   // 计数文件打不开: 放弃本次记录(不影响主流程)
    }
    @flock($fh, LOCK_EX);
    $data = json_decode((string)stream_get_contents($fh), true);
    if (!is_array($data) || (time() - ($data['ts'] ?? 0)) >= LOGIN_LOCK_SECONDS) {
        $data = ['fails' => 0, 'ts' => time()];
    }
    $data['fails'] = ($data['fails'] ?? 0) + 1;
    $data['ts'] = time();
    ftruncate($fh, 0);
    rewind($fh);
    fwrite($fh, json_encode($data));
    fflush($fh);
    @flock($fh, LOCK_UN);
    fclose($fh);
}

/**
 * 登录防爆破: 登录成功后清零
 */
function login_fail_clear($ip) {
    @unlink(runtime_dir() . '/lf_' . md5($ip) . '.json');
}

/**
 * 特征库当前最大版本号 / 版本自增
 * (v1.4.1 从 admin/signatures.php 上移到公共库, 供候选审核页复用)
 */
function get_max_version() {
    try {
        $v = db()->query('SELECT MAX(version) AS v FROM signatures')->fetch()['v'];
        return intval($v ?: 0);
    } catch (Exception $e) { return 0; }
}

function bump_version() {
    $newVer = get_max_version() + 1;
    db()->exec("UPDATE signatures SET version = {$newVer} WHERE version < {$newVer}");
    return $newVer;
}

// ====================================================================
// 签名/密钥派生/请求HMAC 函数库 (v1.4, 与 Delphi uCrypto.pas 配套)
// ====================================================================

/**
 * 返回密钥目录路径(AUTH_SIGN_KEYDIR, 网站目录下的 keys/)。
 * v1.4.3: 不再回退运行时目录(/tmp)。目录缺失且创建失败时返回 '',
 * 调用方(auth_sign_private/auth_pubkey_manifest/auth_hkdf_root)据此 fail-close。
 */
function auth_keys_dir() {
    static $cached = null;
    if ($cached !== null) return $cached;
    $dir = AUTH_SIGN_KEYDIR;
    if (!is_dir($dir)) {
        @mkdir($dir, 0700, true);
    }
    // v1.4.3 安全修复: 彻底移除 /tmp 回退。密钥落在临时目录会被系统清理丢失,
    // 且与网站目录形成双钥分叉(split-brain), 属历史事故路径。
    // 目录缺失(建不出来)=环境严重异常, 返回 '' 由调用方 fail-close(拒绝签名类操作)。
    if (!is_dir($dir)) {
        error_log('[auth_keys] FATAL keys dir missing and cannot be created: ' . $dir);
        return '';
    }
    $cached = $dir;
    return $cached;
}

/**
 * 获取私钥(仅目录中无 private.pem 时才生成)。返回 openssl key resource/string。
 * 首次生成: private.pem(0600) + public.pem + pubkey_cng.b64(供嵌入Delphi)
 * v1.4.3 安全修复: private.pem 存在但读取失败时【绝不重新生成】——
 *   读取失败只可能是权限/磁盘/文件损坏, 重生成等于无声替换全网信任根,
 *   且不会同步 pubkeys.json, 客户端将全部验签失败。改为 fail-close 返回 false。
 */
function auth_sign_private() {
    $dir = auth_keys_dir();
    if ($dir === '') {
        error_log('[auth_sign] keys dir unavailable, signing disabled');
        return false;
    }
    $privFile = $dir . '/private.pem';
    if (is_file($privFile)) {
        $key = openssl_pkey_get_private('file://' . $privFile);
        if ($key !== false) return $key;
        error_log('[auth_sign] FATAL private.pem exists but unreadable: ' . $privFile
            . ' openssl=' . openssl_error_string() . ' -- refusing to regenerate');
        return false;
    }
    // 仅"文件不存在"才允许首次生成, 且必须确认目录可写
    if (!is_writable($dir)) {
        error_log('[auth_sign] keys dir not writable, skip first-time generation: ' . $dir);
        return false;
    }
    $key = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
    if ($key === false) {
        error_log('[auth_sign] openssl_pkey_new failed: ' . openssl_error_string());
        return false;
    }
    if (!openssl_pkey_export_to_file($key, $privFile)) {
        // 落盘失败不得返回内存钥: 那会用一把没落到磁盘、与公钥文件不匹配的一次性钥签名
        error_log('[auth_sign] export_to_file failed: ' . openssl_error_string());
        return false;
    }
    @chmod($privFile, 0600);
    openssl_pkey_export($key, $pubRaw);
    file_put_contents($dir . '/public.pem', $pubRaw);
    // 导出 CNG blob(供 uCrypto.pas 直接嵌入): 2字节n长度(BE) + n + e
    $details = openssl_pkey_get_details($key);
    if (!empty($details['rsa']['n']) && !empty($details['rsa']['e'])) {
        $n = ltrim($details['rsa']['n'], "\x00");
        $blob = pack('n', strlen($n)) . $n . $details['rsa']['e'];
        file_put_contents($dir . '/pubkey_cng.b64', base64_encode($blob));
    }
    return $key;
}

/**
 * 对字符串做 RSA-SHA256 签名, 返回 base64 签名。失败返回 ''
 */
function auth_rsa_sign($data) {
    $key = auth_sign_private();
    if ($key === false) return '';
    $sig = '';
    if (!openssl_sign($data, $sig, $key, OPENSSL_ALGO_SHA256)) {
        error_log('[auth_sign] openssl_sign failed: ' . openssl_error_string());
        return '';
    }
    return base64_encode($sig);
}

/**
 * 公钥清单(manifest): 密钥链自动更新的数据源。
 * keys[i] = {id, blob, sig} —— blob 为该钥公钥CNG导出, sig 为"上一把私钥"
 * 对 'PK1'."\n".id."\n".blob 的签名(id=1 根钥无sig, 客户端编译时嵌入)。
 * 客户端沿链条逐级验签即可自动信任新钥, 无需手工分发公钥文件。
 */
function auth_pubkey_manifest() {
    $dir = auth_keys_dir();
    if ($dir === '') return ['active_id' => 0, 'keys' => []];
    $f = $dir . '/pubkeys.json';
    if (is_file($f)) {
        $m = json_decode((string)@file_get_contents($f), true);
        if (is_array($m) && !empty($m['keys'])) return $m;
    }
    // 兜底: 首次生成密钥对后构建 id=1 清单(v1.4.3: 目录不可用时不再隐式触发生成)
    auth_sign_private();
    $blob = trim((string)@file_get_contents($dir . '/pubkey_cng.b64'));
    if ($blob === '') return ['active_id' => 0, 'keys' => []];
    $m = ['active_id' => 1, 'keys' => [['id' => 1, 'blob' => $blob]]];
    @file_put_contents($dir . '/pubkeys.json', json_encode($m));
    return $m;
}

/**
 * HKDF 根密钥(64 hex chars)。文件不存在时用 CSPRNG 生成并落盘。
 * v1.4.3: keys 目录不可用时返回 false(调用方必须判空),
 *   否则会每请求随机生成一个落盘失败的根 → customer_key 每次都变 → 全线 HMAC 校验崩溃。
 */
function auth_hkdf_root() {
    $dir = auth_keys_dir();
    if ($dir === '') {
        error_log('[auth_hkdf] keys dir unavailable, hkdf root disabled');
        return false;
    }
    $file = $dir . '/' . AUTH_HKDF_ROOT_FILE;
    if (is_file($file)) {
        $root = trim((string)@file_get_contents($file));
        if (preg_match('/^[0-9a-f]{64}$/', $root)) return $root;
    }
    if (!is_writable($dir)) {
        error_log('[auth_hkdf] keys dir not writable, cannot persist hkdf root: ' . $dir);
        return false;
    }
    $root = bin2hex(random_bytes(32));
    if (@file_put_contents($file, $root . "\n") === false) {
        error_log('[auth_hkdf] failed to persist hkdf root: ' . $file);
        return false;
    }
    @chmod($file, 0600);
    return $root;
}

if (!function_exists('hash_hkdf')) {
    // PHP<7.1.2 无 hash_hkdf: RFC5869 兼容垫片(与Delphi DeriveCustomerKey逐字节一致)
    // 无此函数时 verify 激活成功路径 fatal -> HTTP200空响应, M2插件表现为"网络不可达"
    function hash_hkdf($algo, $key, $length = 32, $info = '', $salt = '') {
        if ($salt === '') $salt = str_repeat("\0", strlen(hash($algo, '', true)));
        $prk = hash_hmac($algo, $key, $salt, true);
        $okm = ''; $t = ''; $i = 1;
        while (strlen($okm) < $length) {
            $t = hash_hmac($algo, $t . $info . chr($i), $prk, true);
            $okm .= $t; $i++;
        }
        return substr($okm, 0, $length);
    }
}
/**
 * 每客户独立密钥: customer_key = hex(HKDF-SHA256(root, salt='qs-auth-v1', info=cdk))
 * 客户端(Delphi)把本函数返回值当hex字符串原样存储并作为HMAC密钥(UTF8字节)。
 * v2.0.2修复: hash_hkdf返回32字节原始二进制, 直接塞JSON会被api_utf8_sanitize
 * 清洗成'?'(客户端Length<>64永不入库), 且服务端HMAC密钥与客户端不一致。
 * 包一层bin2hex后: 'ck'字段=64位hex可安全过JSON, 双方HMAC密钥严格一致。
 */
function auth_customer_key($cdk) {
    // v1.4.3: fail-close。root 不可用时返回 ''(而非 false/抛异常):
    //   - 'ck' 字段为空串 -> 客户端 Length<>64 拒绝
    //   - 响应/请求 HMAC 以空串为密钥 -> 与客户端真实密钥必不匹配 -> 拒绝
    //   - 全部调用点无需类型改动, 无 TypeError
    $root = auth_hkdf_root();
    if (!is_string($root) || strlen($root) !== 64) return '';
    return bin2hex(hash_hkdf('sha256', hex2bin($root), 32, 'qs-auth-v1', (string)$cdk));
}

/**
 * 校验请求自带的 HMAC 鉴权块。
 * 客户端在加密JSON里附带 auth: {ts, nonce, sig};
 *   sig = hash_hmac('sha256', ts."\n".nonce."\n".cdk."\n".machine, customer_key)
 * (规范化字段与 Delphi uAuthCore 严格一致; 不覆盖密文本身——XOR信封可变形,
 *  覆盖无意义; 完整性由 ts+nonce 防重放 + 响应RSA签名保证)
 * 返回: true=验过 / false=缺失或不对(调用方决定放行旧客户端还是拒绝)
 */
function auth_verify_request_hmac(array $req, $cdk) {
    if (empty($req['auth']) || !is_array($req['auth'])) return false;
    $ts     = $req['auth']['ts'] ?? '';
    $nonce  = $req['auth']['nonce'] ?? '';
    $sig    = $req['auth']['sig'] ?? '';
    $machine = (string)($req['machine'] ?? '');
    if (!preg_match('/^\d{1,12}$/', (string)$ts)) return false;
    if (!preg_match('/^[0-9a-fA-F]{16,64}$/', (string)$nonce)) return false;
    if (!preg_match('/^[0-9a-f]{64}$/', (string)$sig)) return false;
    if (abs(time() - intval($ts)) > API_TS_TOLERANCE) return false;
    $expect = hash_hmac('sha256', $ts . "\n" . $nonce . "\n" . (string)$cdk . "\n" . $machine,
                        auth_customer_key($cdk));
    if (!hash_equals($expect, $sig)) return false;
    // nonce 防重放: 同一 nonce 只允许出现一次(TTL内)
    try {
        db()->prepare('CREATE TABLE IF NOT EXISTS api_nonces (
            nonce VARCHAR(64) NOT NULL PRIMARY KEY,
            created_at INT NOT NULL
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4')
          ->execute();
        $stmt = db()->prepare('INSERT IGNORE INTO api_nonces (nonce, created_at) VALUES (?, ?)');
        $stmt->execute([$nonce, time()]);
        if ($stmt->rowCount() === 0) return false;  // 已存在 => 重放
        // 低概率清理过期 nonce
        if (random_int(1, 100) === 1) {
            db()->prepare('DELETE FROM api_nonces WHERE created_at < ?')
                ->execute([time() - API_NONCE_TTL]);
        }
    } catch (Exception $e) {
        error_log('[auth_verify_request_hmac] nonce store: ' . $e->getMessage());
        return false;  // nonce 存储异常时从严拒绝
    }
    return true;
}
