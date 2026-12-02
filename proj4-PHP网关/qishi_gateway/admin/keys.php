<?php
/**
 * 签名密钥管理 (v1.4)
 * 生成/查看/下载/轮换 RSA-2048 授权签名密钥对 —— 私钥仅存本服务器, 公钥嵌入 Delphi 插件。
 * 公钥泄露无害(只能验签不能签发), 私钥泄露 = 授权体系失守, 务必妥善保管。
 */
require_once dirname(__DIR__) . '/config.php';

// 下载 license_pub.key: 必须在输出任何HTML之前处理
if ($_SERVER['REQUEST_METHOD'] === 'POST' && ($_POST['action'] ?? '') === 'download') {
    check_admin_login();
    require_role('superadmin');
    $pub = trim((string)@file_get_contents(auth_keys_dir() . '/pubkey_cng.b64'));
    if ($pub !== '') {
        header('Content-Type: application/octet-stream');
        header('Content-Disposition: attachment; filename="license_pub.key"');
        echo $pub;
        exit;
    }
    // 没有公钥可下载时落回正常页面并提示
    $_SESSION['keys_msg'] = '尚未生成密钥对, 无法下载';
    $_SESSION['keys_msg_type'] = 'error';
}

require_once __DIR__ . '/_header.php';

$adminId = $_SESSION['admin_id'];
require_role('superadmin');

$msg = $_SESSION['keys_msg'] ?? '';
$msgType = $_SESSION['keys_msg_type'] ?? '';
unset($_SESSION['keys_msg'], $_SESSION['keys_msg_type']);

if ($_SERVER['REQUEST_METHOD'] === 'POST' && csrf_verify()) {
    if (($_POST['action'] ?? '') === 'generate') {
        if (auth_sign_private() !== false && is_file(auth_keys_dir() . '/pubkey_cng.b64')) {
            $msg = '密钥对已生成';
            $msgType = 'success';
            write_op_log($adminId, 'generate_keys', '', '生成授权签名密钥对');
        } else {
            $err = openssl_error_string() ?: '未知错误';
            $msg = '生成失败: keys目录不可写 或 openssl_pkey_new缺少配置(' . h($err) . ')。详见下方环境诊断与PHP错误日志';
            $msgType = 'error';
        }
    }
    if (($_POST['action'] ?? '') === 'rotate') {
        // 轮换流程: 生成新密钥对 -> 用"上一把私钥"给新公钥交叉签名(密钥链)
        // -> 归档旧文件 -> 更新清单 pubkeys.json。客户端经 pubkey_sync 沿链自动信任。
        $dir = auth_keys_dir();
        $manifest = auth_pubkey_manifest();
        $privFile = $dir . '/private.pem';
        $newId = intval($manifest['active_id']) + 1;
        $oldPriv = false;
        if (is_file($privFile))
            $oldPriv = openssl_pkey_get_private('file://' . $privFile);

        $newKey = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
        if ($newKey === false) {
            $msg = '生成新密钥失败: ' . openssl_error_string();
            $msgType = 'error';
        } else {
            $details = openssl_pkey_get_details($newKey);
            $n = ltrim($details['rsa']['n'], "\x00");
            $blob = base64_encode(pack('n', strlen($n)) . $n . $details['rsa']['e']);
            $sig = '';
            if ($oldPriv !== false)
                openssl_sign('PK1' . "\n" . $newId . "\n" . $blob, $sig, $oldPriv, OPENSSL_ALGO_SHA256);
            openssl_pkey_export($newKey, $newPrivPem);
            // 归档旧文件
            $ts = date('Ymd_His');
            foreach (['private.pem', 'public.pem', 'pubkey_cng.b64'] as $f) {
                if (is_file($dir . '/' . $f))
                    @rename($dir . '/' . $f, $dir . '/' . $f . '.' . $ts . '.bak');
            }
            // 写入新密钥对
            file_put_contents($privFile, $newPrivPem);
            @chmod($privFile, 0600);
            file_put_contents($dir . '/public.pem', $details['key']);
            file_put_contents($dir . '/pubkey_cng.b64', $blob);
            // 更新公钥清单
            $manifest['active_id'] = $newId;
            $manifest['keys'][] = ['id' => $newId, 'blob' => $blob, 'sig' => base64_encode($sig)];
            @file_put_contents($dir . '/pubkeys.json', json_encode($manifest));
            $msg = '已轮换到公钥 #' . $newId . '(旧钥已备份)。客户端将通过 pubkey_sync 自动获取新公钥。';
            $msgType = 'success';
            write_op_log($adminId, 'rotate_sign_keys', '', '轮换授权签名密钥到 #' . $newId);
        }
    }
}

$dir = auth_keys_dir();
$privFile = $dir . '/private.pem';
$pubB64   = '';
if (is_file($dir . '/pubkey_cng.b64')) {
    $pubB64 = trim((string)@file_get_contents($dir . '/pubkey_cng.b64'));
}
if ($pubB64 === '' && auth_sign_private() !== false) {
    $pubB64 = trim((string)@file_get_contents($dir . '/pubkey_cng.b64'));
}
$created = is_file($privFile) ? date('Y-m-d H:i:s', filemtime($privFile)) : '(未生成)';

// 环境诊断: 生成失败时按这里逐项排查
$diag = [
    'openssl 扩展'    => extension_loaded('openssl') ? '正常' : '未加载(无法生成密钥, 需在php.ini启用)',
    '密钥目录'        => $dir . (is_writable($dir) ? '(可写)' : '(不可写)'),
    'private.pem'     => is_file($dir . '/private.pem') ? '已生成' : '未生成',
    'pubkey_cng.b64'  => is_file($dir . '/pubkey_cng.b64') ? '已生成' : '未生成',
];
?>

<?php if ($msg): ?>
<div class="alert alert-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<style>
/* keys.php 专属排版 */
.keys-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:14px;margin-bottom:18px}
.keys-cell{background:linear-gradient(180deg,#f8fbff,#fff);border:1px solid #e6f0ff;border-radius:var(--radius-sm);padding:16px 18px;display:flex;flex-direction:column;gap:6px}
.keys-cell .k{color:var(--text-muted);font-size:12px;letter-spacing:.5px}
.keys-cell .v{font-size:15px;font-weight:600;color:var(--text)}
.keys-blob{background:#0f172a;color:#a5d6ff;border-radius:var(--radius-sm);padding:16px 18px;
  font-family:Consolas,Menlo,monospace;font-size:12px;line-height:1.7;word-break:break-all;white-space:pre-wrap;
  margin-bottom:18px;position:relative;border:1px solid #1e293b}
.keys-blob .blob-label{color:#64748b;font-size:11px;letter-spacing:1px;margin-bottom:8px;display:block}
.diag-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:10px}
.diag-item{display:flex;justify-content:space-between;align-items:center;gap:10px;padding:11px 14px;
  background:#fafbfc;border:1px solid var(--border);border-radius:var(--radius-sm)}
.diag-item .k{font-size:13px;color:var(--text-secondary);font-weight:500;white-space:nowrap}
.keys-actions{display:flex;gap:12px;flex-wrap:wrap;margin-top:20px;padding-top:18px;border-top:1px dashed var(--border)}
.keys-steps{counter-reset:step;padding:4px 0}
.keys-steps li{list-style:none;position:relative;padding:10px 0 10px 44px;color:var(--text-secondary);font-size:13.5px;line-height:1.8}
.keys-steps li::before{counter-increment:step;content:counter(step);position:absolute;left:0;top:8px;
  width:28px;height:28px;border-radius:50%;display:flex;align-items:center;justify-content:center;
  font-size:13px;font-weight:700;color:var(--primary);background:var(--primary-light);border:1px solid #91d5ff}
.keys-steps li b{color:var(--text)}
.keys-steps li:last-child::before{color:var(--text-muted);background:#f8fafc;border-color:var(--border-color)}
</style>

<div class="card">
    <h2>授权签名密钥 (RSA-2048)
        <span class="actions"><?php echo $pubB64 !== '' ? '<span class="tag tag-green">已生成</span>' : '<span class="tag tag-gray">未生成</span>'; ?></span>
    </h2>
    <p style="color:var(--text-muted);font-size:13px;margin-bottom:18px">
        M2插件 / 封挂网关用内嵌公钥验证激活结果的签名，无需 HTTPS、无需域名、无需备案证书。
        私钥文件在下方「环境诊断 - 密钥目录」所示位置（权限 0600）。
        <b style="color:var(--danger)">私钥绝不能泄露</b> —— 泄露 = 任何人可伪造激活。
    </p>

    <div class="keys-grid">
        <div class="keys-cell">
            <span class="k">状态</span>
            <span class="v"><?php echo $pubB64 !== '' ? '<span class="tag tag-green">已生成</span>' : '<span class="tag tag-gray">未生成</span>'; ?></span>
        </div>
        <div class="keys-cell">
            <span class="k">生成时间</span>
            <span class="v" style="font-size:14px"><?php echo h($created); ?></span>
        </div>
        <div class="keys-cell">
            <span class="k">算法 / 用途</span>
            <span class="v" style="font-size:14px">RSA-2048 / SHA256 签名</span>
        </div>
    </div>

    <div class="keys-blob">
        <span class="blob-label">PUBLIC KEY BLOB (base64, 嵌入插件)</span><?php echo h($pubB64 !== '' ? $pubB64 : '(尚未生成)'); ?>
    </div>

    <h3 style="margin:4px 0 12px;font-size:14px;color:var(--text)">环境诊断</h3>
    <div class="diag-grid">
        <?php foreach ($diag as $k => $v): ?>
        <div class="diag-item">
            <span class="k"><?php echo h($k); ?></span>
            <?php echo (strpos($v, '!') !== false || $v === '未生成' || $v === '不存在(生成时自动创建)') ? '<span class="tag tag-orange">' . h($v) . '</span>' : '<span class="tag tag-green">' . h($v) . '</span>'; ?>
        </div>
        <?php endforeach; ?>
    </div>

    <div class="keys-actions">
        <form method="post">
            <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
            <input type="hidden" name="action" value="generate">
            <button type="submit" class="btn btn-primary" <?php echo $pubB64 !== '' ? 'disabled' : ''; ?>>生成密钥对</button>
        </form>
        <form method="post">
            <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
            <input type="hidden" name="action" value="download">
            <button type="submit" class="btn btn-default" <?php echo $pubB64 === '' ? 'disabled' : ''; ?>>下载 license_pub.key</button>
        </form>
        <form method="post"
              onsubmit="return confirm('轮换将生成新密钥对。客户端会经 pubkey_sync 自动同步新公钥, M2插件无需重新激活(信任集累积, 旧授权文件仍有效)。确定继续?')">
            <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
            <input type="hidden" name="action" value="rotate">
            <button type="submit" class="btn btn-warning" <?php echo $pubB64 === '' ? 'disabled' : ''; ?>>轮换密钥</button>
        </form>
    </div>
</div>

<div class="card">
    <h2>如何把公钥嵌进插件</h2>
    <ol class="keys-steps">
        <li>复制上面的「公钥 Blob」（一段 base64）。</li>
        <li>粘贴到 Delphi 工程 <code>uCrypto.pas</code> 的常量 <code>EMBED_PUBKEY_B64</code>。</li>
        <li>重新编译 qsqtfg.dll / AntiCheatService 并分发。<b>到此为止即可</b> —— 之后轮换密钥，客户端会经 pubkey_sync 自动同步新公钥，无需再发任何文件。</li>
        <li>（可选/应急）license_pub.key 文件：放 DLL 同目录可临时覆盖嵌入公钥，仅用于调试或密钥链异常时的应急兜底，正式发布不需要。</li>
    </ol>
</div>

<?php require_once __DIR__ . '/_footer.php'; ?>
