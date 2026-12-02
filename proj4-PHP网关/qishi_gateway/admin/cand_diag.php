<?php
/**
 * 候选特征「进程详情」链路诊断工具
 * ------------------------------------------------------------
 * 用途: 一次性看清 signature_candidates 表里到底有没有详情,
 *       按天区分「新记录」和「老记录」, 直接判定断点在网关还是数据聚合。
 *
 * 部署: 上传到 后台 admin/ 目录 (与 candidate_review.php 同级)
 * 访问: https://你的域名/admin/cand_diag.php?token=canddiag2026
 * 用完请删除本文件 (token 可自行修改下方常量)
 */
require_once dirname(__DIR__) . '/config.php';

define('DIAG_TOKEN', 'canddiag2026');
if (($_GET['token'] ?? '') !== DIAG_TOKEN) {
    http_response_code(403);
    die('403 Forbidden: token 不匹配');
}
if (!function_exists('h')) {
    function h($s) { return htmlspecialchars(strval($s), ENT_QUOTES, 'UTF-8'); }
}

header('Content-Type: text/html; charset=utf-8');
?>
<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>候选详情诊断</title>
<style>
body{font-family:Microsoft YaHei,sans-serif;margin:24px;background:#f5f7fa;color:#333;line-height:1.6}
h2{font-size:18px;margin:0 0 4px} h3{font-size:15px;margin:0 0 10px}
table{border-collapse:collapse;background:#fff;font-size:13px;margin-top:8px;width:100%}
th,td{border:1px solid #e3e6ea;padding:6px 10px;text-align:left;vertical-align:top}
th{background:#fafbfc;font-weight:600;white-space:nowrap}
.ok{color:#16a34a;font-weight:600}.bad{color:#dc2626;font-weight:600}.warn{color:#d97706;font-weight:600}
.box{background:#fff;padding:14px 18px;border-radius:8px;border:1px solid #e5e7eb;margin-top:14px}
code{background:#f3f4f6;padding:1px 5px;border-radius:3px;font-family:Consolas,monospace;font-size:12px}
.muted{color:#8b93a1;font-size:12px}
</style></head><body>
<h2>候选特征「进程详情」链路诊断</h2>
<div class="muted">生成时间: <?php echo date('Y-m-d H:i:s'); ?> &nbsp;|&nbsp; 库: <?php echo h(DB_NAME); ?></div>
<?php
$need = ['file_path' => '路径', 'file_desc' => '描述', 'file_company' => '公司', 'window_title' => '标题'];
$DETEXP = "(file_path<>'' OR file_desc<>'' OR file_company<>'' OR window_title<>'')";

try {
    /* ---------- 1. 表结构 ---------- */
    $cols = [];
    foreach (db()->query("SHOW COLUMNS FROM signature_candidates") as $c) $cols[] = $c['Field'];
    echo '<div class="box"><h3>1. 表结构 (4 个详情列是否已迁移)</h3>';
    $miss = [];
    foreach ($need as $n => $label) {
        if (in_array($n, $cols, true)) echo "<span class='ok'>✔ 存在</span> &nbsp;<code>$n</code>（$label）<br>";
        else { echo "<span class='bad'>✘ 缺失</span> &nbsp;<code>$n</code>（$label）← 迁移没跑, 需访问一次 candidate_review.php</span><br>"; $miss[] = $n; }
    }
    echo '</div>';
    if ($miss) { echo '<div class="box bad">致命: 详情列不存在, 数据无处可落。先打开一次 candidate_review.php 让迁移执行。</div>'; die('</body></html>'); }

    /* ---------- 2. 总量 ---------- */
    $tot     = (int)db()->query("SELECT COUNT(*) c FROM signature_candidates")->fetch()['c'];
    $withDet = (int)db()->query("SELECT COUNT(*) c FROM signature_candidates WHERE $DETEXP")->fetch()['c'];
    echo '<div class="box"><h3>2. 详情覆盖总览</h3>';
    echo "总候选 <b>$tot</b> 条 &nbsp;｜&nbsp; 有详情 <b class='ok'>$withDet</b> 条 &nbsp;｜&nbsp; 无详情 <b class='bad'>" . ($tot - $withDet) . "</b> 条<br>";
    echo '</div>';

    /* ---------- 3. 按天 (关键) ---------- */
    $days = db()->query("SELECT DATE(created_at) d, COUNT(*) total,
        SUM(CASE WHEN $DETEXP THEN 1 ELSE 0 END) wd
        FROM signature_candidates GROUP BY DATE(created_at) ORDER BY d DESC LIMIT 21")->fetchAll();
    echo '<div class="box"><h3>3. 按天新增 —— 看「新记录」到底有没有详情</h3>';
    echo '<table><tr><th>日期</th><th>新增</th><th>有详情</th><th>无详情</th><th>判定</th></tr>';
    foreach ($days as $r) {
        $t = (int)$r['total']; $w = (int)$r['wd']; $n = $t - $w;
        $v = $w > 0 ? "<span class='ok'>详情已落库 (网关在传)</span>"
                    : "<span class='bad'>全部无详情 (网关/客户端未带详情)</span>";
        echo "<tr><td>" . h($r['d']) . "</td><td>$t</td><td class='ok'>$w</td><td class='bad'>$n</td><td>$v</td></tr>";
    }
    echo '</table></div>';

    /* ---------- 4. 最近 20 条 ---------- */
    $rows = db()->query("SELECT id,name,md5,first_server,hit_count,created_at,
        file_path,file_desc,file_company,window_title
        FROM signature_candidates ORDER BY id DESC LIMIT 20")->fetchAll();
    echo '<div class="box"><h3>4. 最近 20 条明细</h3><table>';
    echo '<tr><th>ID</th><th>进程名</th><th>MD5</th><th>来源服</th><th>次数</th><th>首次发现</th><th>路径</th><th>描述</th><th>公司</th><th>标题</th></tr>';
    foreach ($rows as $r) {
        $cell = function ($k) use ($r) { return $r[$k] !== '' ? h($r[$k]) : "<span class='bad'>空</span>"; };
        echo '<tr><td>' . (int)$r['id'] . '</td><td>' . h($r['name']) . '</td>'
           . '<td style="font-family:monospace;font-size:11px">' . h($r['md5']) . '</td>'
           . '<td>' . h($r['first_server']) . '</td><td>' . (int)$r['hit_count'] . '</td>'
           . '<td>' . h($r['created_at']) . '</td>'
           . '<td>' . $cell('file_path') . '</td><td>' . $cell('file_desc') . '</td>'
           . '<td>' . $cell('file_company') . '</td><td>' . $cell('window_title') . '</td></tr>';
    }
    echo '</table></div>';

    /* ---------- 5. 结论 ---------- */
    $r3 = db()->query("SELECT COUNT(*) t, SUM(CASE WHEN $DETEXP THEN 1 ELSE 0 END) w
        FROM signature_candidates WHERE created_at >= DATE_SUB(NOW(), INTERVAL 3 DAY)")->fetch();
    $r3t = (int)$r3['t']; $r3w = (int)($r3['w'] ?? 0);
    $last = db()->query("SELECT MAX(created_at) m FROM signature_candidates")->fetch()['m'];

    echo '<div class="box"><h3>5. 诊断结论</h3>';
    echo "最近 3 天新增: <b>$r3t</b> 条, 其中有详情 <b>$r3w</b> 条<br>";
    echo "最后一条候选时间: <b>" . h($last ?? '无') . "</b><br><br>";
    if ($r3t === 0) {
        echo "<span class='warn'>▶ 近 3 天没有任何新候选上报。</span><br>"
           . "可能: ① 网关未在运行 / 未触发进程列表拉取; ② 判定为「已命中特征库」被跳过; ③ 网关 candidate_submit 失败(看网关日志 <code>[CAND]</code> 行)。";
    } elseif ($r3w === 0) {
        echo "<span class='bad'>▶ 近 3 天新记录【全部无详情】—— 断点在网关或客户端。</span><br>"
           . "排查: ① 网关是否为 2.2.6+ 版本(旧网关只报 4 段 md5|name|server|character); "
           . "② 玩家客户端插件是否为 2.2.6+(旧客户端只报 Name|MD5, 无详情段); "
           . "③ 部署顺序是否反了(新客户端 + 老网关 → MD5 校验失败, 上报静默失效)。";
    } else {
        $rate = round($r3w / max(1, $r3t) * 100);
        echo "<span class='ok'>▶ 近 3 天新记录有详情（$rate% 覆盖）—— 网关链路正常。</span><br>"
           . "老记录显示「老数据/无详情」是<b>设计使然</b>: 同 MD5 二次上报只累加 hit_count, 不覆盖首见详情"
           . "（<code>ON DUPLICATE KEY UPDATE hit_count=hit_count+1</code>）。<br>"
           . "若要给老记录补详情: 需删掉该条候选让其按新 MD5 重新上报, 或改聚合策略。";
    }
    echo '</div>';
} catch (Throwable $e) {
    echo '<div class="box bad">诊断执行异常: ' . h($e->getMessage()) . '</div>';
}
?>
</body></html>
