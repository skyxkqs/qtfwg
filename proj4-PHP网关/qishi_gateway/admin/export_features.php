<?php
/**
 * 特征库XML导出
 * 将当前数据库中的特征规则导出为 features.xml 格式，可用于备份或迁移
 * v1.3: 增加登录校验(原版本可被任意访客直接导出特征库)
 */
require_once __DIR__ . '/../config.php';

// 登录校验(XML流式输出, 不能引入会输出HTML的_header.php)
if (session_status() === PHP_SESSION_NONE) {
    session_start();
}
if (empty($_SESSION['admin_id'])) {
    http_response_code(403);
    header('Content-Type: text/plain; charset=utf-8');
    die('403 未登录或会话已过期');
}

// 数据库type → XML kind 的反向映射
$typeToKind = [
    'process'    => 'processName',
    'file_hash'  => 'fileMd5',
    'window'     => 'controlTitle',
    'window_md5' => 'windowMd5',
    'blacklist'  => 'blacklist',
    'memory'     => 'memorySig',
];

// 读取所有启用的特征
$stmt = db()->query('SELECT id, name, type, pattern, action, category, remark, source, enabled, version FROM signatures ORDER BY id');
$rules = $stmt->fetchAll();
write_op_log($_SESSION['admin_id'], 'export_signatures', '', '导出特征库XML(' . count($rules) . '条)');

// 生成XML
$savedUtc = gmdate('Y-m-d\TH:i:s.u\Z');
$maxVer = (int)db()->query('SELECT COALESCE(MAX(version),0) FROM signatures')->fetchColumn();

header('Content-Type: application/xml; charset=utf-8');
header('Content-Disposition: attachment; filename="features_export_' . date('Ymd_His') . '.xml"');
header('Cache-Control: no-cache, must-revalidate');

echo '<?xml version="1.0" encoding="utf-8"?>' . "\n";
echo '<featureRules version="3" builtInVersion="qishi-export-v' . $maxVer . '" savedUtc="' . $savedUtc . '">' . "\n";

foreach ($rules as $rule) {
    $kind = $typeToKind[$rule['type']] ?? $rule['type'];
    $id = 'exp-' . str_pad($rule['id'], 4, '0', STR_PAD_LEFT);
    $x = function ($v) { return htmlspecialchars((string)$v, ENT_XML1, 'UTF-8'); };
    $action   = $rule['action']   !== '' ? $rule['action']   : 'kick';
    $category = $rule['category'] ?? '';
    $source   = $rule['source']   ?? '';
    $remark   = $rule['remark']   ?? '';
    $enabled = $rule['enabled'] ? 'true' : 'false';
    echo '  <rule id="' . $id . '" name="' . $x($rule['name']) . '" kind="' . $x($kind) . '"'
       . ' action="' . $x($action) . '" category="' . $x($category) . '" source="' . $x($source) . '"'
       . ' remark="' . $x($remark) . '" enabled="' . $enabled . '">' . $x($rule['pattern']) . '</rule>' . "\n";
}

echo '</featureRules>' . "\n";
exit;
