<?php
/**
 * 候选特征审核 (v1.4.1)
 * 封挂网关在加速违规时自动收集"未命中特征库的进程"上报到此处,
 * 管理员人工确认后写入特征库(fileMd5规则), 走 bump_version 全网下发。
 * 仅超级管理员。
 */
require_once dirname(__DIR__) . '/config.php';

// 候选表懒建表
try {
    db()->exec("CREATE TABLE IF NOT EXISTS signature_candidates (
        id INT AUTO_INCREMENT PRIMARY KEY,
        md5 CHAR(32) NOT NULL,
        cand_key VARCHAR(64) NOT NULL DEFAULT '',
        name VARCHAR(255) NOT NULL DEFAULT '',
        cdk VARCHAR(64) NOT NULL DEFAULT '',
        first_server VARCHAR(64) DEFAULT '',
        first_character VARCHAR(64) DEFAULT '',
        first_machine VARCHAR(64) DEFAULT '',
        file_path VARCHAR(255) NOT NULL DEFAULT '',
        file_desc VARCHAR(128) NOT NULL DEFAULT '',
        file_company VARCHAR(128) NOT NULL DEFAULT '',
        window_title VARCHAR(255) NOT NULL DEFAULT '',
        type VARCHAR(30) NOT NULL DEFAULT '',
        pattern VARCHAR(255) NOT NULL DEFAULT '',
        window_class VARCHAR(128) NOT NULL DEFAULT '',
        window_size VARCHAR(32) NOT NULL DEFAULT '',
        window_md5_utf8 CHAR(32) NOT NULL DEFAULT '',
        window_md5_gbk CHAR(32) NOT NULL DEFAULT '',
        source VARCHAR(32) NOT NULL DEFAULT '',
        last_server VARCHAR(64) NOT NULL DEFAULT '',
        last_character VARCHAR(64) NOT NULL DEFAULT '',
        last_seen DATETIME NULL,
        hit_count INT NOT NULL DEFAULT 1,
        status ENUM('pending','approved','rejected') NOT NULL DEFAULT 'pending',
        sig_id INT NULL, reviewed_by INT NULL, reviewed_at DATETIME NULL,
        created_at DATETIME NOT NULL,
        det_source VARCHAR(16) NOT NULL DEFAULT '',
        det_label VARCHAR(255) NOT NULL DEFAULT '',
        det_updated_at DATETIME NULL,
        UNIQUE KEY uk_key (cand_key), KEY idx_md5 (md5), KEY idx_status (status), KEY idx_type (type), KEY idx_source (source)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
} catch (PDOException $e) {
}

// 兜底: 老库 status ENUM 可能没有 whitelisted(已加白), 补上(否则 UPDATE 会被存成空/报错)
try {
    $stInfo = db()->query("SHOW COLUMNS FROM signature_candidates LIKE 'status'")->fetch();
    if ($stInfo && stripos($stInfo['Type'], 'enum') === 0 && strpos($stInfo['Type'], "'whitelisted'") === false) {
        db()->exec("ALTER TABLE signature_candidates MODIFY COLUMN `status` " . rtrim($stInfo['Type'], ')') . ",'whitelisted') NOT NULL DEFAULT 'pending'");
    }
} catch (PDOException $e) {
}

// ---- 候选特征安全检测: 对接公开威胁情报库 (v2.1.6) ----
function http_req($url, $method = 'GET', $form = null, $headers = []) {
    if (function_exists('curl_init')) {
        $ch = curl_init($url);
        curl_setopt_array($ch, array(
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_TIMEOUT => 15,
            CURLOPT_SSL_VERIFYPEER => false,
            CURLOPT_SSL_VERIFYHOST => false,
        ));
        if ($method === 'POST' && $form !== null) {
            curl_setopt($ch, CURLOPT_POST, true);
            curl_setopt($ch, CURLOPT_POSTFIELDS, http_build_query($form));
        }
        if ($headers) curl_setopt($ch, CURLOPT_HTTPHEADER, $headers);
        $body = curl_exec($ch);
        curl_close($ch);
        return is_string($body) ? $body : '';
    }
    $http = array('method' => $method, 'timeout' => 15, 'ignore_errors' => true);
    if ($headers) $http['header'] = implode("\r\n", $headers);
    if ($method === 'POST' && $form !== null) $http['content'] = http_build_query($form);
    $ctx = stream_context_create(array('http' => $http, 'ssl' => array('verify_peer' => false, 'verify_peer_name' => false)));
    $r = @file_get_contents($url, false, $ctx);
    return $r === false ? '' : $r;
}
function cand_mb_lookup($md5) {
    global $AI;
    // abuse.ch 2024 起强制 Auth-Key(ai_config.php 的 mb_auth_key, 免费注册); 没配则裸查(现在会401, 无害跳过)
    $headers = array();
    $mbKey = is_array($AI) ? strval($AI['mb_auth_key'] ?? '') : '';
    if ($mbKey !== '') $headers[] = 'Auth-Key: ' . $mbKey;
    $raw = http_req('https://mb-api.abuse.ch/api/v1/', 'POST', array('query' => 'get_info', 'hash' => $md5), $headers);
    $j = @json_decode($raw, true);
    if (!is_array($j) || (($j['query_status'] ?? '') !== 'ok')) return array('found' => false, 'label' => '');
    if (!isset($j['data'][0])) return array('found' => false, 'label' => '');
    $d = $j['data'][0];
    $sig = strval($d['signature_name'] ?? '');
    return array('found' => true, 'label' => 'MB恶意: ' . ($sig !== '' ? $sig : substr($md5, 0, 12)));
}
function cand_vt_lookup($md5) {
    if (!defined('VT_API_KEY') || VT_API_KEY === '') return array('found' => false, 'label' => '');
    $raw = http_req('https://www.virustotal.com/api/v3/files/' . $md5, 'GET', null, array('x-apikey: ' . VT_API_KEY));
    $j = @json_decode($raw, true);
    if (!is_array($j) || !isset($j['data']['attributes']['last_analysis_stats'])) return array('found' => false, 'label' => '');
    $s = $j['data']['attributes']['last_analysis_stats'];
    $mal = intval($s['malicious'] ?? 0) + intval($s['suspicious'] ?? 0);
    $total = 0;
    foreach (array('malicious','suspicious','undetected','harmless','timeout','type-unsupported','failure') as $k) { $total += intval($s[$k] ?? 0); }
    if ($total <= 0) return array('found' => false, 'label' => '');
    return array('found' => true, 'label' => 'VT: ' . $mal . '/' . $total . ' 恶意');
}
/**
 * 微步在线多引擎反查(2026-09-24, 用户"让AI用情报反查"; 国内可达首选, VT境内被墙/MB需Auth-Key):
 * apikey 在 ai_config.php 的 threatbook_key(x.threatbook.com 注册免费)。命中返回 ok=true + 中文情报行。
 */
function cand_tb_lookup($md5) {
    global $AI;
    $tbKey = is_array($AI) ? strval($AI['threatbook_key'] ?? '') : '';
    if ($tbKey === '') return array('ok' => false, 'label' => '');
    $ch = curl_init('https://api.threatbook.cn/v3/file/report/multiengines?apikey=' . urlencode($tbKey) . '&resource=' . urlencode($md5));
    curl_setopt_array($ch, array(
        CURLOPT_RETURNTRANSFER => true, CURLOPT_TIMEOUT => 20,
        CURLOPT_SSL_VERIFYPEER => false, CURLOPT_SSL_VERIFYHOST => false,
    ));
    $body = curl_exec($ch);
    curl_close($ch);
    $j = @json_decode((string)$body, true);
    if (!is_array($j)) return array('ok' => false, 'label' => '');
    $rc = intval($j['response_code'] ?? -1);
    // response_code=4 = 微步明确"无此样本报告"(实测 2026-09-25): 属明确结论, 落库终身缓存省额度
    // (私编外挂多为未收录样本, 不缓存会每轮重查烧光 300次/天); 未来收录了想刷新就删 det_label 重跑
    if ($rc === 4) return array('ok' => true, 'label' => '微步:未收录(无分析报告)');
    if ($rc !== 0) return array('ok' => false, 'label' => '');
    $m = $j['data']['multiengines'] ?? null;
    if (!is_array($m) || !isset($m['threat_level'])) return array('ok' => false, 'label' => '');
    $lvMap = array('malicious' => '恶意', 'suspicious' => '可疑', 'clean' => '安全', 'unknown' => '未知');
    $lv = strval($m['threat_level']);
    $label = '微步:' . (isset($lvMap[$lv]) ? $lvMap[$lv] : $lv);
    if (isset($m['positives']) && isset($m['total'])) $label .= ' ' . intval($m['positives']) . '/' . intval($m['total']) . '引擎检出';
    $fam = strval($m['malware_family'] ?? '');
    if ($fam !== '') $label .= ' 家族:' . $fam;
    $typ = strval($m['malware_type'] ?? '');
    if ($typ !== '') $label .= ' 类型:' . $typ;
    return array('ok' => true, 'label' => $label, 'level' => $lv);
}
/**
 * 确保候选带情报(2026-09-25 额度策略, 用户"微步免费10次/天太少"):
 * det_label 为空时自动查威胁情报并落库, 返回 det_label 给 AI prompt 当材料。已有情报直接返回不再查询。
 * 顺序: 微步(权威, 免费版仅10次/天)→失败/额度尽自动回落 MalwareBazaar(免费无硬限额)→都没有返回空串
 * (查不到不等于安全, 不落"未发现威胁"; AI 走低置信路径)。
 */
function cand_ensure_intel($crow) {
    $label = strval($crow['det_label'] ?? '');
    if ($label !== '') return $label;
    $tb = cand_tb_lookup(strval($crow['md5']));
    if ($tb['ok']) {
        try {
            db()->prepare('UPDATE signature_candidates SET det_source = ?, det_label = ?, det_updated_at = NOW() WHERE id = ?')
                ->execute(['tb', $tb['label'], intval($crow['id'])]);
        } catch (PDOException $e) {}
        return $tb['label'];
    }
    $mb = cand_mb_lookup(strval($crow['md5']));
    if ($mb['found']) {
        try {
            db()->prepare('UPDATE signature_candidates SET det_source = ?, det_label = ?, det_updated_at = NOW() WHERE id = ?')
                ->execute(['mb', $mb['label'], intval($crow['id'])]);
        } catch (PDOException $e) {}
        return $mb['label'];
    }
    return '';
}

/**
 * 调智谱 GLM 生成进程中文解释 (v2.2.6+)。返回 [ok=>bool, text=>string, category=>string]
 * 免费档限1并发且高峰期常429: 仅重试1次(退避5s), 失败如实报错——调用方不写缓存
 * 类别协议: AI 第一行输出 "CATEGORY:类别"(正常软件/游戏工具/外挂嫌疑/未知), 解析失败兜底"未知"
 */
function ai_explain_process($md5, $name, $path, $desc, $company, $title, $intelLabel = '', $extra = array()) {
    global $AI;
    if (!is_array($AI) || strval($AI['key'] ?? '') === '') {
        return array('ok' => false, 'text' => 'AI未配置: 检查 admin/ai_config.php', 'category' => '');
    }
    // prompt 措辞经实测调优(2026-09-24, 与 ai_cron.php 同步): 强协议式表述; 解析侧带英文映射+兜底
    // prompt v2(2026-09-24 23:45, 用户反馈"识别没啥用": 三条正文说外挂类别却全判游戏工具):
    // ①四类判准写死+铁律"正文说外挂必须判外挂嫌疑, 不许降级游戏工具"; ②正文带风险:高/中/低;
    // ③无详情(老网关数据)提示置信度低。与 ai_cron.php 的 ai_explain_process_cron 保持同步
    $sys = "你是一个进程风险分类接口, 帮传奇游戏服务器管理员判断候选进程是否外挂。回复是给程序解析的, 必须严格遵守硬性协议:\n"
         . "第一行: CATEGORY:类别  (类别四选一, 中文词, 英文冒号), 判准如下——\n"
         . "外挂嫌疑 = 有作弊/注入/伪装特征: DLL注入、吸血/显图/变速/按键宏/脱机、随机名或仿系统名伪装、临时目录藏匿\n"
         . "游戏工具 = 与游戏相关但无作弊性(登录器/补丁/语音)\n"
         . "正常软件 = 常见正规软件; 未知 = 信息不足\n"
         . "窗口类名参考: Chrome_WidgetWin_1=Chrome浏览器, Progman/WorkerW/Shell_TrayWnd=Windows桌面或任务栏, Notepad=记事本, ConsoleWindowClass=控制台 → 多为正常软件; 外挂常自绘窗口、类名随机或伪装成系统名。\n"
         . "铁律: 正文判定为\"外挂/作弊/注入/伪装\"的, 类别必须选\"外挂嫌疑\", 不许降级成\"游戏工具\"。\n"
         . "威胁情报(MB/VT权威库反查)显示恶意或高检出率的, 类别必须判\"外挂嫌疑\"且风险高; "
         . "情报未发现威胁不代表安全(可能是新外挂), 仍需结合文件详情综合判断。\n"
         . "第二行起: 先写\"风险:高/中/低\", 再用不超过60字说判断依据。\n"
         . "信息不足(如只有进程名、无路径无描述)就直说\"仅凭名称, 置信度低\", 宁可\"未知\"也不许编造。不要 markdown、不要客套。";
    $lines = array('出现场景: 传奇游戏玩家电脑, 被反外挂网关在违规时采集', '进程名: ' . $name);
    if ($path !== '')    $lines[] = '文件路径: ' . $path;
    if ($desc !== '')    $lines[] = '文件描述: ' . $desc;
    if ($company !== '') $lines[] = '公司名: ' . $company;
    if ($title !== '')   $lines[] = '窗口标题: ' . $title;
    $xWc = strval($extra['window_class'] ?? '');
    if ($xWc !== '')     $lines[] = '窗口类名: ' . $xWc;
    $xWs = strval($extra['window_size'] ?? '');
    if ($xWs !== '')     $lines[] = '窗口尺寸: ' . $xWs;
    $xWm = strval($extra['window_md5_utf8'] ?? '');
    if ($xWm !== '')     $lines[] = '窗口标题MD5: ' . $xWm;
    $xType = strval($extra['type'] ?? '');
    if ($xType !== '')   $lines[] = '候选类型: ' . $xType;
    $xSrc = strval($extra['source'] ?? '');
    if ($xSrc !== '')    $lines[] = '采集来源: ' . $xSrc;
    $xHc = intval($extra['hit_count'] ?? 0);
    if ($xHc > 0)        $lines[] = '命中次数: ' . $xHc;
    $xSrv = strval($extra['first_server'] ?? '');
    if ($xSrv !== '')    $lines[] = '首次来源服: ' . $xSrv;
    if ($md5 !== '')     $lines[] = '文件MD5: ' . $md5;
    if ($path === '' && $desc === '' && $company === '' && $title === '') {
        $lines[] = '注: 该条只有进程名(老版网关数据, 无文件详情), 请按"置信度低"处理';
    }
    if ($intelLabel !== '') {
        $lines[] = '威胁情报(权威病毒库反查该文件MD5): ' . $intelLabel;
    }
    // user 末尾协议重申(实测关键: 遵从率↑且输出不再啰嗦, 3s 级返回; 与 ai_cron.php 同步)
    $user = implode("\n", $lines)
          . "\n请严格按协议回复: 第一行 CATEGORY:类别, 第二行起先写\"风险:高/中/低\"再写60字以内判断依据。";
    $payload = array(
        'model' => strval($AI['model']),
        'messages' => array(
            array('role' => 'system', 'content' => $sys),
            array('role' => 'user', 'content' => $user),
        ),
        'temperature' => 0.3,
        'max_tokens' => 1024,
        // 思考模型禁思考直出正文(智谱官方端有效; 走 workbuddy2api 网关被吞但无害保留)
        'thinking' => array('type' => 'disabled'),
    );
    $lastErr = '';
    foreach (array(0, 5000000) as $i => $delay) {   // 0s / 5s 退避
        if ($delay > 0) usleep($delay);
        $ch = curl_init(strval($AI['url']));
        curl_setopt_array($ch, array(
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_POST => true,
            CURLOPT_TIMEOUT => intval($AI['timeout']),
            CURLOPT_SSL_VERIFYPEER => false,
            CURLOPT_SSL_VERIFYHOST => false,
            CURLOPT_HTTPHEADER => array(
                'Content-Type: application/json',
                'Authorization: Bearer ' . strval($AI['key']),
            ),
            CURLOPT_POSTFIELDS => json_encode($payload, JSON_UNESCAPED_UNICODE),
        ));
        $body = curl_exec($ch);
        $err  = curl_error($ch);
        $code = intval(curl_getinfo($ch, CURLINFO_HTTP_CODE));
        curl_close($ch);
        $j = @json_decode((string)$body, true);
        $content = trim(strval($j['choices'][0]['message']['content'] ?? ''));
        if ($code === 200 && $content !== '') {
            // 兼容深度思考输出: 去掉 <think>...</think> 段(如有)
            $content = trim(preg_replace('/<think>.*?<\/think>/s', '', $content));
            // 解析 CATEGORY 行(协议: 第一行 CATEGORY:类别), 白名单校验;
            // 白名单外先做英文/别名映射(实测 glm-5.1 曾输出 Malware), 安全侧优先, 仍未命中兜底"未知"
            $category = '未知';
            if (preg_match('/^\s*CATEGORY\s*[:：]\s*([^\r\n]+)/m', $content, $m)) {
                $cat = trim($m[1]);
                if (in_array($cat, array('正常软件', '游戏工具', '外挂嫌疑', '未知'), true)) {
                    $category = $cat;
                } else {
                    $low = mb_strtolower($cat, 'UTF-8');
                    if (preg_match('/malware|trojan|virus|backdoor|cheat|hack|suspic|rat/', $low)) $category = '外挂嫌疑';
                    elseif (preg_match('/safe|benign|normal|legit|trusted|clean|system|办公|系统/', $low)) $category = '正常软件';
                    elseif (preg_match('/game|tool|util|游戏|工具|助手|引擎/', $low)) $category = '游戏工具';
                }
                $content = trim(preg_replace('/^\s*CATEGORY\s*[:：][^\r\n]*\r?\n?/m', '', $content));
            }
            if ($content !== '') {
                return array('ok' => true, 'text' => mb_substr($content, 0, 300, 'UTF-8'), 'category' => $category);
            }
        }
        if ($code === 429 || $code === 0 || $code >= 500) {
            $lastErr = $code === 429 ? '模型繁忙(429,高峰期限流)'
                     : ($code === 0 ? '网络错误: ' . $err : '服务异常(HTTP' . $code . ')');
            continue;   // 可重试
        }
        // 4xx(认证/参数): 重试无意义, 直接失败
        $lastErr = 'HTTP' . $code . ': ' . mb_substr(strval($j['error']['message'] ?? $body), 0, 120, 'UTF-8');
        break;
    }
    return array('ok' => false, 'text' => $lastErr !== '' ? $lastErr : '调用失败', 'category' => '');
}

try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN det_source VARCHAR(16) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN det_label VARCHAR(255) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN det_updated_at DATETIME NULL"); } catch (PDOException $e) {}
// v2.2.6 进程详情 4 列(与 api.php candidate_submit 同步; 列已存在时静默跳过)
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN file_path VARCHAR(255) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN file_desc VARCHAR(128) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN file_company VARCHAR(128) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN window_title VARCHAR(255) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
// v3: 候选统一模型(type + 上下文) 新列(列已存在时静默跳过)
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN type VARCHAR(30) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN pattern VARCHAR(255) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN window_class VARCHAR(128) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN window_size VARCHAR(32) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN window_md5_utf8 CHAR(32) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN window_md5_gbk CHAR(32) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN source VARCHAR(32) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN last_server VARCHAR(64) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN last_character VARCHAR(64) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN last_seen DATETIME NULL"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD INDEX idx_type (type)"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD INDEX idx_source (source)"); } catch (PDOException $e) {}
try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN cand_key VARCHAR(64) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}
// v3 唯一键迁移: uk_md5(md5) → uk_key(cand_key) (与 api.php 一致, 幂等)
try {
    if (db()->query("SHOW INDEX FROM signature_candidates WHERE Key_name = 'uk_md5'")->fetch()) {
        db()->exec("ALTER TABLE signature_candidates DROP INDEX uk_md5");
        db()->exec("ALTER TABLE signature_candidates ADD INDEX idx_md5 (md5)");
    }
    db()->exec("UPDATE signature_candidates SET cand_key = LOWER(md5) WHERE (cand_key = '' OR cand_key IS NULL) AND md5 <> ''");
    if (!db()->query("SHOW INDEX FROM signature_candidates WHERE Key_name = 'uk_key'")->fetch()) {
        db()->exec("ALTER TABLE signature_candidates ADD UNIQUE INDEX uk_key (cand_key)");
    }
} catch (PDOException $e) {}

// AI 识别缓存表(v2.2.6+): 以 md5 为 key, 一次调用终身缓存; 候选删除后缓存仍在
try {
    db()->exec("CREATE TABLE IF NOT EXISTS ai_process_cache (
        md5 CHAR(32) PRIMARY KEY,
        explanation VARCHAR(512) NOT NULL DEFAULT '',
        model VARCHAR(64) NOT NULL DEFAULT '',
        category VARCHAR(16) NOT NULL DEFAULT '',
        created_at DATETIME NOT NULL
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
} catch (PDOException $e) {
}
try { db()->exec("ALTER TABLE ai_process_cache ADD COLUMN category VARCHAR(16) NOT NULL DEFAULT ''"); } catch (PDOException $e) {}

define('QS_ADMIN_AI', 1);
// 漏传 ai_config.php 时页面仍可用(点AI识别会提示未配置), 不至于整页 fatal
$AI = is_file(__DIR__ . '/ai_config.php') ? require __DIR__ . '/ai_config.php' : null;

// ---- AJAX 单条识别端点 (v2.2.6+): 前端 JS 串行逐条调用, 每条即时返回 JSON 不刷新页面 ----
if ($_SERVER['REQUEST_METHOD'] === 'POST' && ($_POST['action'] ?? '') === 'ai_explain_ajax') {
    header('Content-Type: application/json; charset=utf-8');
    $resp = array('ok' => false, 'cached' => false, 'category' => '', 'text' => '', 'msg' => '');
    if (session_status() === PHP_SESSION_NONE) session_start();
    if (empty($_SESSION['admin_id'])) {
        $resp['msg'] = '未登录或会话过期, 刷新页面重试';
    } elseif (!csrf_verify()) {
        $resp['msg'] = 'CSRF 校验失败, 刷新页面后重试';
    } elseif (($_SESSION['admin_role'] ?? 'operator') !== 'superadmin') {
        $resp['msg'] = '需要超级管理员权限';
    } else {
        $id = intval($_POST['id'] ?? 0);
        try {
            $stmt = db()->prepare('SELECT * FROM signature_candidates WHERE id = ? LIMIT 1');
            $stmt->execute([$id]);
            $crow = $stmt->fetch();
            if (!$crow) {
                $resp['msg'] = '候选不存在';
            } else {
                // 无类别的旧缓存视为未识别 => 重调覆盖补分类
                $stmt = db()->prepare('SELECT explanation, category FROM ai_process_cache WHERE md5 = ? AND category <> \'\' LIMIT 1');
                $stmt->execute([$crow['md5']]);
                $cache = $stmt->fetch();
                if ($cache) {
                    $resp = array('ok' => true, 'cached' => true, 'category' => $cache['category'],
                                  'text' => $cache['explanation'], 'msg' => '',
                                  'input' => array('name' => $crow['name'], 'path' => strval($crow['file_path'] ?? ''),
                                      'desc' => strval($crow['file_desc'] ?? ''), 'company' => strval($crow['file_company'] ?? ''),
                                      'title' => strval($crow['window_title'] ?? '')));
                } else {
$r = ai_explain_process($crow['md5'], $crow['name'],
    strval($crow['file_path'] ?? ''), strval($crow['file_desc'] ?? ''),
    strval($crow['file_company'] ?? ''), strval($crow['window_title'] ?? ''),
    cand_ensure_intel($crow),
    array(
        'type' => strval($crow['type'] ?? ''),
        'window_class' => strval($crow['window_class'] ?? ''),
        'window_size' => strval($crow['window_size'] ?? ''),
        'window_md5_utf8' => strval($crow['window_md5_utf8'] ?? ''),
        'source' => strval($crow['source'] ?? ''),
        'hit_count' => intval($crow['hit_count'] ?? 0),
        'first_server' => strval($crow['first_server'] ?? '')
    ));
                    if ($r['ok']) {
                        db()->prepare('INSERT INTO ai_process_cache (md5, explanation, model, category, created_at)
                            VALUES (?, ?, ?, ?, NOW())
                            ON DUPLICATE KEY UPDATE explanation = VALUES(explanation), model = VALUES(model), category = VALUES(category)')
                            ->execute([$crow['md5'], $r['text'], strval($AI['model'] ?? ''), $r['category']]);
                        write_op_log($_SESSION['admin_id'], 'ai_explain_candidate', $crow['name'],
                            'AI识别[' . $r['category'] . ']: ' . $crow['md5'] . ' => ' . $r['text']);
                        $resp = array('ok' => true, 'cached' => false, 'category' => $r['category'],
                                      'text' => $r['text'], 'msg' => '',
                                      'input' => array('name' => $crow['name'], 'path' => strval($crow['file_path'] ?? ''),
                                          'desc' => strval($crow['file_desc'] ?? ''), 'company' => strval($crow['file_company'] ?? ''),
                                          'title' => strval($crow['window_title'] ?? '')));
                    } else {
                        $resp['msg'] = $r['text'];
                        $resp['input'] = array('name' => $crow['name'], 'path' => strval($crow['file_path'] ?? ''),
                            'desc' => strval($crow['file_desc'] ?? ''), 'company' => strval($crow['file_company'] ?? ''),
                            'title' => strval($crow['window_title'] ?? ''));
                    }
                }
            }
        } catch (Exception $e) {
            $resp['msg'] = '操作失败: ' . $e->getMessage();
        }
    }
    echo json_encode($resp, JSON_UNESCAPED_UNICODE);
    exit;
}

require_once __DIR__ . '/_header.php';

// 候选审核表列多(15列), 放宽容器宽度并支持横向滚动, 避免被裁切显示不全
echo '<style>.container{max-width:none}.cand-scroll{overflow-x:auto;-webkit-overflow-scrolling:touch;padding-bottom:4px}.cand-scroll>table{min-width:1120px}.cand-scroll>table td,.cand-scroll>table th{vertical-align:top;padding:9px 11px}.cand-scroll>table th{white-space:nowrap;font-size:12px}.clamp1{display:-webkit-box;-webkit-line-clamp:1;-webkit-box-orient:vertical;overflow:hidden;word-break:break-all}.clamp3{display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden;word-break:break-all}</style>';

$adminId = $_SESSION['admin_id'];

$msg = '';
$msgType = '';
$filter = $_GET['status'] ?? 'pending';
if (!in_array($filter, ['pending', 'approved', 'rejected', 'whitelisted', 'all'], true)) $filter = 'pending';

if ($_SERVER['REQUEST_METHOD'] === 'POST' && csrf_verify()) {
    $action = $_POST['action'] ?? '';
    $id = intval($_POST['id'] ?? 0);
    // 审核操作(通过/拒绝/删除)仅超级管理员; 普通管理员只能浏览
    if (in_array($action, ['approve', 'reject', 'whitelist', 'delete', 'bulk_delete', 'delete_all', 'detect', 'ai_explain', 'ai_bulk_explain'], true) && ($_SESSION['admin_role'] ?? 'operator') !== 'superadmin') {
        http_response_code(403);
        die('<!DOCTYPE html><meta charset="utf-8"><body style="font-family:Microsoft YaHei;text-align:center;padding-top:80px">'
            . '<h2 style="color:#ff4d4f">403 权限不足</h2>'
            . '<p>候选特征的审核操作需要【超级管理员】权限</p>'
            . '<p><a href="candidate_review.php">返回待审特征</a></p></body>');
    }
    try {
        if ($action === 'approve' && $id > 0) {
            $stmt = db()->prepare('SELECT * FROM signature_candidates WHERE id = ? LIMIT 1');
            $stmt->execute([$id]);
            $row = $stmt->fetch();
            if ($row && $row['status'] === 'pending') {
                // v3: 保留候选类型(不再硬编码 fileMd5); 旧候选(type为空)按 file_hash 处理
                $ctype = strtolower(trim(strval($row['type'] ?? '')));
                $cpattern = trim(strval($row['pattern'] ?? ''));
                // 归一化到特征库 type 词表(兼容 XML kind 名 / 大小写)
                $candTypeMap = [
                    'filemd5' => 'file_hash', 'file_hash' => 'file_hash',
                    'processname' => 'process', 'process' => 'process',
                    'controltitle' => 'window', 'window' => 'window',
                    'windowmd5' => 'window_md5', 'window_md5' => 'window_md5',
                    'blacklist' => 'blacklist',
                    'memorysig' => 'memory', 'memory' => 'memory',
                ];
                $ctype = $candTypeMap[$ctype] ?? ($ctype !== '' ? $ctype : 'file_hash');
                if ($cpattern === '') $cpattern = $row['md5'];

                // 动作/分类/备注: 审核页可选, 缺省 kick / 空
                $vAction = strtolower(trim($_POST['approve_action'] ?? 'kick'));
                if (!in_array($vAction, ['kick', 'ban', 'warn'], true)) $vAction = 'kick';
                $vCategory = mb_substr(trim($_POST['approve_category'] ?? ''), 0, 32, 'UTF-8');
                $vRemark   = mb_substr(trim($_POST['approve_remark'] ?? ''), 0, 255, 'UTF-8');
                $vSource   = mb_substr(trim(strval($row['source'] ?? '')), 0, 32, 'UTF-8');
                if ($vSource === '') $vSource = 'candidate';

                // v3.x: 通过时把候选"已收集到的特征"全部落库(去重), 不再只落触发那一条。
                //   进程名(process) / 文件哈希(file_hash) / 窗口标题(window) / 窗口MD5(window_md5)
                //   表单逐项勾选(默认全选); 老表单未提交相应字段时默认"加", 保持兼容。
                $rowsToInsert = array();
                $seenSig = array();
                $pushSig = function ($type, $pattern, $label) use (&$rowsToInsert, &$seenSig, $row) {
                    $type = strtolower(trim(strval($type)));
                    $pattern = trim(strval($pattern));
                    if ($type === '' || $pattern === '') return;
                    $k = $type . "\x01" . $pattern;
                    if (isset($seenSig[$k])) return;
                    $seenSig[$k] = true;
                    $rowsToInsert[] = array(
                        'name'    => '候选_' . $row['name'] . '_' . $label,
                        'type'    => $type,
                        'pattern' => $pattern,
                    );
                };
                $genWant = function ($key) {
                    if (!array_key_exists($key, $_POST)) return true;   // 表单未提供该字段 -> 默认生成
                    return intval($_POST[$key]) === 1;
                };

                // 1) 触发特征(候选自带 type/pattern) —— 始终入库
                $pushSig($ctype, $cpattern, mb_substr($cpattern, 0, 8, 'UTF-8'));
                // 2) 进程名(排除"窗口:xxx"这种非真实进程名)
                $candName = trim(strval($row['name'] ?? ''));
                if ($genWant('gen_process') && $candName !== '' && mb_substr($candName, 0, 3, 'UTF-8') !== '窗口:')
                    $pushSig('process', $candName, '进程名');
                // 3) 文件MD5
                $candMd5 = strtolower(preg_replace('/[^0-9a-fA-F]/', '', strval($row['md5'] ?? '')));
                if ($genWant('gen_filehash') && strlen($candMd5) === 32)
                    $pushSig('file_hash', $candMd5, '文件哈希');
                // 4) 窗口标题
                $candWin = trim(strval($row['window_title'] ?? ''));
                if ($genWant('gen_window') && $candWin !== '')
                    $pushSig('window', $candWin, '窗口标题');
                // 5) 窗口MD5(U8/GBK)
                if ($genWant('gen_window_md5')) {
                    $m5u = strtoupper(trim(strval($row['window_md5_utf8'] ?? '')));
                    $m5g = strtoupper(trim(strval($row['window_md5_gbk'] ?? '')));
                    if (strlen($m5u) === 32) $pushSig('window_md5', $m5u, '窗口MD5-U8');
                    if (strlen($m5g) === 32) $pushSig('window_md5', $m5g, '窗口MD5-GBK');
                }

                if (empty($rowsToInsert)) {
                    $msg = '该候选没有可用特征(类型/特征值缺失), 未入库';
                    $msgType = 'error';
                } else {
                $ins = db()->prepare(
                    'INSERT INTO signatures (name, type, pattern, action, category, remark, source, enabled) VALUES (?,?,?,?,?,?,?,1)');
                $sigId = 0;
                $insTypes = array();
                foreach ($rowsToInsert as $ri) {
                    $ins->execute([$ri['name'], $ri['type'], $ri['pattern'], $vAction, $vCategory, $vRemark, $vSource]);
                    if ($sigId === 0) $sigId = intval(db()->lastInsertId());
                    $insTypes[] = $ri['type'];
                }
                bump_version();
                db()->prepare(
                    'UPDATE signature_candidates SET status = "approved", sig_id = ?, reviewed_by = ?, reviewed_at = NOW() WHERE id = ?')
                    ->execute([$sigId, $adminId, $id]);
                write_op_log($adminId, 'approve_candidate', $row['name'],
                    '候选入库 共' . count($rowsToInsert) . '条 [' . implode(',', array_unique($insTypes)) . '] pattern=' . mb_substr($cpattern, 0, 40, 'UTF-8'));
                $msg = '已通过并写入特征库(' . count($rowsToInsert) . ' 条: ' . implode('+', array_unique($insTypes)) . ', 版本+1), 全网自动下发';
                $msgType = 'success';
                }
            } else {
                $msg = '候选不存在或已处理';
                $msgType = 'error';
            }
        } elseif ($action === 'reject' && $id > 0) {
            db()->prepare(
                'UPDATE signature_candidates SET status = "rejected", reviewed_by = ?, reviewed_at = NOW() WHERE id = ? AND status = "pending"')
                ->execute([$adminId, $id]);
            write_op_log($adminId, 'reject_candidate', '', '拒绝候选特征ID:' . $id);
            $msg = '已拒绝';
            $msgType = 'success';
        } elseif ($action === 'whitelist' && $id > 0) {
            // 通过白名单: 写入 process_whitelist(网关采集候选前过滤), 候选标记为"已加白", 不写入特征库
            $stmt = db()->prepare('SELECT * FROM signature_candidates WHERE id = ? LIMIT 1');
            $stmt->execute([$id]);
            $row = $stmt->fetch();
            if ($row && $row['status'] === 'pending') {
                $wName = mb_substr(trim(strval($row['name'] ?? '')), 0, 255, 'UTF-8');
                // v3.x: name 为"窗口:xxx"是窗口候选的伪名, 不当进程名(否则白名单存死数据)
                if (mb_substr($wName, 0, 3, 'UTF-8') === '窗口:') $wName = '';
                $wMd5  = strtolower(preg_replace('/[^0-9a-fA-F]/', '', strval($row['md5'] ?? '')));
                if (strlen($wMd5) !== 32) $wMd5 = '';
                $wPath = mb_substr(trim(strval($row['file_path'] ?? '')), 0, 255, 'UTF-8');
                // v3.x 窗口维度(网关窗口流按这些字段过滤)
                $wClass = mb_substr(trim(strval($row['window_class'] ?? '')), 0, 128, 'UTF-8');
                $wTitle = mb_substr(trim(strval($row['window_title'] ?? '')), 0, 255, 'UTF-8');
                $wmu = strtolower(preg_replace('/[^0-9a-fA-F]/', '', strval($row['window_md5_utf8'] ?? '')));
                if (strlen($wmu) !== 32) $wmu = '';
                $wmg = strtolower(preg_replace('/[^0-9a-fA-F]/', '', strval($row['window_md5_gbk'] ?? '')));
                if (strlen($wmg) !== 32) $wmg = '';
                if ($wName === '' && $wMd5 === '' && $wPath === '' && $wClass === '' && $wTitle === '' && $wmu === '' && $wmg === '') {
                    $msg = '候选缺少 进程名/MD5/路径/窗口信息, 无法加白';
                    $msgType = 'error';
                } else {
                    // 去重: 文件MD5 > 窗口MD5 > 进程名+路径 > 窗口类名+窗口名
                    $dup = false;
                    if ($wMd5 !== '') {
                        $q = db()->prepare('SELECT id FROM process_whitelist WHERE md5 = ? LIMIT 1');
                        $q->execute([$wMd5]);
                        $dup = (bool)$q->fetchColumn();
                    } elseif ($wmu !== '') {
                        $q = db()->prepare('SELECT id FROM process_whitelist WHERE window_md5_utf8 = ? LIMIT 1');
                        $q->execute([$wmu]);
                        $dup = (bool)$q->fetchColumn();
                    } elseif ($wName !== '') {
                        $q = db()->prepare('SELECT id FROM process_whitelist WHERE name = ? AND path = ? LIMIT 1');
                        $q->execute([$wName, $wPath]);
                        $dup = (bool)$q->fetchColumn();
                    } elseif ($wClass !== '' || $wTitle !== '') {
                        $q = db()->prepare('SELECT id FROM process_whitelist WHERE window_class = ? AND window_title = ? LIMIT 1');
                        $q->execute([$wClass, $wTitle]);
                        $dup = (bool)$q->fetchColumn();
                    }
                    if (!$dup) {
                        db()->prepare('INSERT INTO process_whitelist (name, md5, path, window_class, window_title, window_md5_utf8, window_md5_gbk, note, enabled, created_at) VALUES (?,?,?,?,?,?,?,?,1,NOW())')
                            ->execute([$wName, $wMd5, $wPath, $wClass, $wTitle, $wmu, $wmg, '候选审核加白']);
                        bump_version();
                    }
                    db()->prepare('UPDATE signature_candidates SET status = "whitelisted", reviewed_by = ?, reviewed_at = NOW() WHERE id = ?')
                        ->execute([$adminId, $id]);
                    write_op_log($adminId, 'whitelist_candidate', $wName, '加白 md5:' . $wMd5 . ' wclass:' . $wClass . ' wtitle:' . $wTitle);
                    $msg = $dup ? '已在白名单中, 候选已标记为"已加白"' : '已加入白名单(网关将过滤), 候选标记为"已加白"';
                    $msgType = 'success';
                }
            } else {
                $msg = '候选不存在或已处理';
                $msgType = 'error';
            }
        } elseif ($action === 'delete' && $id > 0) {
            db()->prepare('DELETE FROM signature_candidates WHERE id = ?')->execute([$id]);
            $msg = '已删除';
            $msgType = 'success';
        }
        elseif ($action === 'bulk_delete') {
            $ids = array_values(array_filter(array_map('intval', explode(',', (string)($_POST['ids'] ?? '')))));
            if ($ids) {
                $ph = implode(',', array_fill(0, count($ids), '?'));
                db()->prepare('DELETE FROM signature_candidates WHERE id IN (' . $ph . ')')->execute($ids);
                write_op_log($adminId, 'bulk_delete_candidate', '', '批量删除候选特征 ' . count($ids) . ' 条');
                $msg = '已删除选中 ' . count($ids) . ' 条';
                $msgType = 'success';
            }
        } elseif ($action === 'delete_all') {
            if ($filter !== 'all') {
                db()->prepare('DELETE FROM signature_candidates WHERE status = ?')->execute([$filter]);
            } else {
                db()->exec('DELETE FROM signature_candidates');
            }
            // 2026-09-30: 清空后重置自增ID。MySQL 的 DELETE 不会重置 AUTO_INCREMENT
            // (计数器只增不减, 所以清空后新记录仍从旧的最大值往后走, 如 6665 -> 6666)。
            // 只要删完表里一条不剩(不分状态), 就把计数器复位回 1;
            // 表非空则跳过 —— 那时 MySQL 也只会自动取 max(id)+1, 复位无意义。
            try {
                $leftCnt = intval(db()->query('SELECT COUNT(*) AS c FROM signature_candidates')->fetch()['c']);
                if ($leftCnt === 0) {
                    db()->exec('ALTER TABLE signature_candidates AUTO_INCREMENT = 1');
                }
            } catch (PDOException $e) {}
            write_op_log($adminId, 'delete_all_candidates', '', '删除全部候选特征(状态=' . $filter . ')');
            $msg = '已删除全部候选';
            $msgType = 'success';
        } elseif ($action === 'detect' && $id > 0) {
            $stmt = db()->prepare('SELECT md5 FROM signature_candidates WHERE id = ?');
            $stmt->execute([$id]);
            $crow = $stmt->fetch();
            if ($crow) {
                $label = ''; $src = '';
                $tb = cand_tb_lookup($crow['md5']);
                if ($tb['ok']) { $label = $tb['label']; $src = 'tb'; }
                if (!defined('ENABLE_MB_LOOKUP') || ENABLE_MB_LOOKUP) {
                    $mb = cand_mb_lookup($crow['md5']);
                    if ($mb['found']) { $label = $mb['label']; $src = 'mb'; }
                }
                if ($label === '') {
                    $vt = cand_vt_lookup($crow['md5']);
                    if ($vt['found']) { $label = $vt['label']; $src = 'vt'; }
                }
                if ($label === '') { $label = '未发现已知威胁'; $src = 'clean'; }
                db()->prepare('UPDATE signature_candidates SET det_source = ?, det_label = ?, det_updated_at = NOW() WHERE id = ?')
                    ->execute([$src, $label, $id]);
                write_op_log($adminId, 'detect_candidate', '', '候选特征安全检测: ' . $crow['md5'] . ' => ' . $label);
                $msg = '检测完成: ' . $label;
                $msgType = 'success';
            } else {
                $msg = '候选不存在';
                $msgType = 'error';
            }
        } elseif ($action === 'ai_explain' && $id > 0) {
            $stmt = db()->prepare('SELECT * FROM signature_candidates WHERE id = ? LIMIT 1');
            $stmt->execute([$id]);
            $crow = $stmt->fetch();
            if ($crow) {
                // 1) 先查终身缓存(命中即返回, 不再调AI); 无类别的旧缓存视为未识别 => 重调覆盖补分类
                $stmt = db()->prepare('SELECT explanation FROM ai_process_cache WHERE md5 = ? AND category <> \'\' LIMIT 1');
                $stmt->execute([$crow['md5']]);
                $cache = $stmt->fetch();
                if ($cache) {
                    $msg = 'AI识别(缓存): ' . $cache['explanation'];
                    $msgType = 'success';
                } else {
                    // 2) 缓存未命中 -> 调 GLM (喂 2.2.6 新上报的详情字段)
$r = ai_explain_process($crow['md5'], $crow['name'],
    strval($crow['file_path'] ?? ''), strval($crow['file_desc'] ?? ''),
    strval($crow['file_company'] ?? ''), strval($crow['window_title'] ?? ''),
    cand_ensure_intel($crow),
    array(
        'type' => strval($crow['type'] ?? ''),
        'window_class' => strval($crow['window_class'] ?? ''),
        'window_size' => strval($crow['window_size'] ?? ''),
        'window_md5_utf8' => strval($crow['window_md5_utf8'] ?? ''),
        'source' => strval($crow['source'] ?? ''),
        'hit_count' => intval($crow['hit_count'] ?? 0),
        'first_server' => strval($crow['first_server'] ?? '')
    ));
                    if ($r['ok']) {
                        // 3) 写缓存(一次调用终身缓存; ON DUPLICATE 兜底并发首见)
                        db()->prepare('INSERT INTO ai_process_cache (md5, explanation, model, category, created_at)
                            VALUES (?, ?, ?, ?, NOW())
                            ON DUPLICATE KEY UPDATE explanation = VALUES(explanation), model = VALUES(model), category = VALUES(category)')
                            ->execute([$crow['md5'], $r['text'], strval($AI['model'] ?? ''), $r['category']]);
                        write_op_log($adminId, 'ai_explain_candidate', $crow['name'],
                            'AI识别[' . $r['category'] . ']: ' . $crow['md5'] . ' => ' . $r['text']);
                        $msg = 'AI识别[' . $r['category'] . ']: ' . $r['text'];
                        $msgType = 'success';
                    } else {
                        $msg = 'AI识别失败(' . $r['text'] . ') — 失败不写缓存, 稍后可重试';
                        $msgType = 'error';
                    }
                }
            } else {
                $msg = '候选不存在';
                $msgType = 'error';
            }
        } elseif ($action === 'ai_bulk_explain') {
            $ids = array_values(array_filter(array_map('intval', explode(',', (string)($_POST['ids'] ?? '')))));
            if (!$ids) {
                $msg = '请先勾选要识别的候选';
                $msgType = 'error';
            } else {
                // 免费档限1并发: 服务端串行逐条; 一次最多30条防页面等待失控
                if (count($ids) > 30) $ids = array_slice($ids, 0, 30);
                @set_time_limit(0);
                $okCnt = 0; $skipCnt = 0; $failList = []; $okList = [];
                foreach ($ids as $bid) {
                    $stmt = db()->prepare('SELECT * FROM signature_candidates WHERE id = ? LIMIT 1');
                    $stmt->execute([$bid]);
                    $crow = $stmt->fetch();
                    if (!$crow) continue;
                    // 已识别过(终身缓存命中) => 跳过, 不重复消耗; 无类别的旧缓存视为未识别 => 重调覆盖补分类
                    $stmt = db()->prepare('SELECT explanation FROM ai_process_cache WHERE md5 = ? AND category <> \'\' LIMIT 1');
                    $stmt->execute([$crow['md5']]);
                    if ($stmt->fetch()) { $skipCnt++; continue; }
$r = ai_explain_process($crow['md5'], $crow['name'],
    strval($crow['file_path'] ?? ''), strval($crow['file_desc'] ?? ''),
    strval($crow['file_company'] ?? ''), strval($crow['window_title'] ?? ''),
    cand_ensure_intel($crow),
    array(
        'type' => strval($crow['type'] ?? ''),
        'window_class' => strval($crow['window_class'] ?? ''),
        'window_size' => strval($crow['window_size'] ?? ''),
        'window_md5_utf8' => strval($crow['window_md5_utf8'] ?? ''),
        'source' => strval($crow['source'] ?? ''),
        'hit_count' => intval($crow['hit_count'] ?? 0),
        'first_server' => strval($crow['first_server'] ?? '')
    ));
                    if ($r['ok']) {
                        db()->prepare('INSERT INTO ai_process_cache (md5, explanation, model, category, created_at)
                            VALUES (?, ?, ?, ?, NOW())
                            ON DUPLICATE KEY UPDATE explanation = VALUES(explanation), model = VALUES(model), category = VALUES(category)')
                            ->execute([$crow['md5'], $r['text'], strval($AI['model'] ?? ''), $r['category']]);
                        $okCnt++;
                        $okList[] = $crow['name'] . ' [' . $r['category'] . ']';
                    } else {
                        $failList[] = $crow['name'] . '(' . $r['text'] . ')';
                    }
                }
                write_op_log($adminId, 'ai_bulk_explain', '', '批量AI识别 ' . count($ids) . ' 条: 成功' . $okCnt . '/缓存跳过' . $skipCnt . '/失败' . count($failList));
                $msg = '批量AI识别完成: 成功 ' . $okCnt . ' / 缓存跳过 ' . $skipCnt . ' / 失败 ' . count($failList)
                    . ($okList ? '; ' . implode('; ', array_slice($okList, 0, 8)) . (count($okList) > 8 ? ' 等' : '') : '')
                    . ($failList ? '; 失败: ' . implode('; ', array_slice($failList, 0, 5)) . (count($failList) > 5 ? ' 等' : '') : '');
                $msgType = $okCnt > 0 || $skipCnt > 0 ? 'success' : 'error';
            }
        }
    } catch (Exception $e) {
        $msg = '操作失败: ' . $e->getMessage();
        $msgType = 'error';
    }
}

// v3.x: 候选类型别名归一 —— 网关上下行有两套类型名(旧: process/window/window_md5/file_hash;
//   新: processName/controlTitle/windowMd5/fileMd5), api.php 入库时统一 strtolower,
//   故库内可能出现 processname/controltitle/windowmd5/filemd5。筛选与显示两套都认。
$CAND_TYPE_ALIASES = array(
    'process'    => array('process', 'processname', 'process_name'),
    'window'     => array('window', 'controltitle', 'control_title'),
    'window_md5' => array('window_md5', 'windowmd5'),
    'file_hash'  => array('file_hash', 'filemd5', 'file_md5'),
    'blacklist'  => array('blacklist', 'black_list'),
    'memory'     => array('memory'),
);
$rows = [];
$total = 0;
$page = 1;
$pages = 1;
try {
    // AI 类别筛选(白名单; none=未识别过 AI 的行)
    $cat = $_GET['cat'] ?? '';
    if (!in_array($cat, array('正常软件', '游戏工具', '外挂嫌疑', '未知', 'none'), true)) $cat = '';
    // v3.x 精简: 一个统一关键字, 匹配 进程名/MD5/窗口名/路径/来源
    $kw = mb_substr(trim(strval($_GET['kw'] ?? '')), 0, 64);

    // LEFT JOIN AI 缓存表: 识别过的行内常显解释(md5 关联, 候选删除后缓存仍保留)
    $fromSql = ' FROM signature_candidates c
            LEFT JOIN ai_process_cache a ON a.md5 = c.md5';
    $conds = array();
    $params = array();
    if ($filter !== 'all') { $conds[] = 'c.status = ?'; $params[] = $filter; }
    if ($cat === 'none') { $conds[] = 'a.md5 IS NULL'; }
    elseif ($cat !== '') { $conds[] = 'a.category = ?'; $params[] = $cat; }
    if ($kw !== '') {
        $conds[] = '(c.name LIKE ? OR c.md5 LIKE ? OR c.window_title LIKE ? OR c.file_path LIKE ? OR c.source LIKE ?)';
        for ($qi = 0; $qi < 5; $qi++) $params[] = '%' . $kw . '%';
    }
    $whereSql = $conds ? (' WHERE ' . implode(' AND ', $conds)) : '';
    // v3.x 分页: 先取总数, 再按页取(每页 50)
    $perPage = 50;
    $cntStmt = db()->prepare('SELECT COUNT(*)' . $fromSql . $whereSql);
    $cntStmt->execute($params);
    $total = intval($cntStmt->fetchColumn());
    $pages = max(1, (int)ceil($total / $perPage));
    $page = max(1, intval($_GET['page'] ?? 1));
    if ($page > $pages) $page = $pages;
    $offset = ($page - 1) * $perPage;
    $stmt = db()->prepare('SELECT c.*, a.explanation AS ai_explanation, a.category AS ai_category, a.created_at AS ai_time'
        . $fromSql . $whereSql . ' ORDER BY c.hit_count DESC, c.id DESC LIMIT ' . $perPage . ' OFFSET ' . $offset);
    $stmt->execute($params);
    $rows = $stmt->fetchAll();
} catch (PDOException $e) {
}
?>

<?php if ($msg): ?>
<div class="alert alert-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<div class="card">
    <h2>候选特征审核</h2>
    <p style="color:#999;font-size:13px;margin-bottom:16px">
        封挂网关在<b>封速违规</b>时自动收集"未命中特征库的可疑进程"上报到这里。
        <b>通过</b>后写入特征库(fileMd5规则)并全网自动下发; 拿不准就先<b>拒绝</b>(留档)。
        判断辅助: 出现次数越多、跨玩家越多, 越可能是外挂; 只在单一玩家出现可能是正常软件。
    </p>
    <div class="toolbar">
        <?php foreach (['pending' => '待审核', 'approved' => '已通过', 'rejected' => '已拒绝', 'whitelisted' => '已加白', 'all' => '全部'] as $k => $label): ?>
        <a href="?status=<?php echo $k; ?>&cat=<?php echo urlencode($cat ?? ''); ?>&kw=<?php echo urlencode($kw); ?>" class="btn btn-sm <?php echo $filter === $k ? 'btn-primary' : 'btn-default'; ?>"><?php echo $label; ?></a>
        <?php endforeach; ?>
    </div>
    <form method="get" class="toolbar" style="margin-top:4px">
        <input type="hidden" name="status" value="<?php echo h($filter); ?>">
        <input type="text" name="kw" value="<?php echo h($kw); ?>" placeholder="搜索: 进程名 / MD5 / 窗口名 / 路径 / 来源" style="width:320px">
        <span style="color:#999;font-size:12px;align-self:center;margin-left:6px">AI类别:</span>
        <select name="cat">
            <?php foreach (['' => '全部', '外挂嫌疑' => '外挂嫌疑', '游戏工具' => '游戏工具', '正常软件' => '正常软件', '未知' => '未知', 'none' => '未识别'] as $k => $label): ?>
            <option value="<?php echo h($k); ?>" <?php echo ($cat ?? '') === $k ? 'selected' : ''; ?>><?php echo $label; ?></option>
            <?php endforeach; ?>
        </select>
        <button type="submit" class="btn btn-sm btn-default">搜索</button>
        <a href="?status=<?php echo urlencode($filter); ?>" class="btn btn-sm btn-default">重置</a>
    </form>
    <?php if (($adminRole ?? 'operator') === 'superadmin'): ?>
    <div class="toolbar" style="margin-top:8px">
        <label style="margin-right:8px;font-weight:normal">
            <input type="checkbox" id="chkAll" onclick="toggleAll(this)"> 全选
        </label>
        <form method="post" style="display:inline" onsubmit="return submitBulk(this)">
            <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
            <input type="hidden" name="action" value="bulk_delete">
            <input type="hidden" name="ids" id="bulk_ids" value="">
            <button type="submit" class="btn btn-sm btn-danger">删除选中(<span id="selCount">0</span>)</button>
        </form>
        <form method="post" style="display:inline-block;margin-left:8px"
              onsubmit="return confirm('确定删除【当前列表】的全部记录? 该操作不可恢复!')">
            <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
            <input type="hidden" name="action" value="delete_all">
            <button type="submit" class="btn btn-sm btn-danger">删除全部(当前列表)</button>
        </form>
        <button type="button" class="btn btn-sm btn-default" style="margin-left:8px" onclick="aiBulk(this)"
            title="对勾选的候选逐条调AI识别(免费档限1并发, 前端串行逐条, 每条完成当场显示; 已识别过的自动跳过不重复消耗; 一次最多30条)">&#129302; AI批量识别(<span id="aiSelCount">0</span>)</button>
    </div>
    <?php endif; ?>
    <div class="cand-scroll">
    <table>
        <thead>
            <tr>
                <th><input type="checkbox" id="chkAllTh" onclick="toggleAll(this)"></th>
                <th style="min-width:80px">ID / 类型 / 状态</th>
                <th>信息<span style="font-weight:normal;color:#999"> 进程名 / MD5 / 窗口名 / 窗口MD5 / 路径 / 来源统计 / AI</span></th>
                <th style="min-width:180px">操作</th>
            </tr>
        </thead>
        <tbody>
            <?php if (empty($rows)): ?>
            <tr><td colspan="4" class="empty">暂无记录</td></tr>
            <?php endif; ?>
            <?php foreach ($rows as $r): ?>
            <tr>
                <td><input type="checkbox" class="chk" value="<?php echo (int)$r['id']; ?>"></td>
                <td style="vertical-align:top">
                    <?php
                    $ctypeVal = strtolower(trim(strval($r['type'] ?? '')));
                    $ctypeMeta = [
                        'process'    => ['进程名', 'tag-cyan'],
                        'window'     => ['窗口标题', 'tag-orange'],
                        'window_md5' => ['窗口MD5', 'tag-purple'],
                        'blacklist'  => ['黑名单', 'tag-gray'],
                        'memory'     => ['内存特征', 'tag-red'],
                        'file_hash'  => ['文件哈希', 'tag-blue'],
                    ];
                    $ctypeCanon = '';
                    foreach ($CAND_TYPE_ALIASES as $ck => $cAv) {
                        if (in_array($ctypeVal, $cAv, true)) { $ctypeCanon = $ck; break; }
                    }
                    if ($ctypeCanon === '') $ctypeCanon = ($ctypeVal === '' ? 'file_hash' : $ctypeVal);
                    $cm = $ctypeMeta[$ctypeCanon] ?? [$ctypeVal, 'tag-gray'];
                    ?>
                    <div style="font-weight:bold;font-size:13px">#<?php echo (int)$r['id']; ?></div>
                    <div style="margin-top:5px"><span class="tag <?php echo $cm[1]; ?>"><?php echo h($cm[0]); ?></span></div>
                    <div style="margin-top:5px">
                    <?php if ($r['status'] === 'approved'): ?><span class="tag tag-green">已通过</span>
                    <?php elseif ($r['status'] === 'whitelisted'): ?><span class="tag tag-cyan">已加白</span>
                    <?php elseif ($r['status'] === 'rejected'): ?><span class="tag tag-gray">已拒绝</span>
                    <?php else: ?><span class="tag tag-orange">待审核</span><?php endif; ?>
                    </div>
                </td>
                <td style="word-break:break-all;vertical-align:top">
                    <?php
                    $cpat = strval($r['pattern'] ?? ''); if ($cpat === '') $cpat = strval($r['md5'] ?? '');
                    $tpName = trim(strval($r['name'] ?? ''));
                    $tpMd5  = strval($r['md5'] ?? '');
                    $tpWin  = trim(strval($r['window_title'] ?? ''));
                    $tpU    = strval($r['window_md5_utf8'] ?? '');
                    $tpG    = strval($r['window_md5_gbk'] ?? '');
                    if ($tpName === '') $tpName = ($cpat !== '' ? mb_substr($cpat, 0, 48, 'UTF-8') : '(-)');
                    $fp = strval($r['file_path'] ?? ''); $fd = strval($r['file_desc'] ?? ''); $fc = strval($r['file_company'] ?? '');
                    $wc = strval($r['window_class'] ?? ''); $ws = strval($r['window_size'] ?? '');
                    ?>
                    <div style="font-size:13px;font-weight:700;color:#111"><?php echo h($tpName); ?></div>
                    <div style="font-size:11px;color:#555;margin-top:4px">
                        <?php if ($tpMd5 !== ''): ?><span style="margin-right:14px">MD5: <code style="font-size:11px"><?php echo h($tpMd5); ?></code><a href="https://www.virustotal.com/gui/search/<?php echo h($tpMd5); ?>" target="_blank" style="font-size:10px;color:#1890ff;margin-left:3px">VT</a></span><?php endif; ?>
                        <?php if ($tpWin !== ''): ?><span style="margin-right:14px;color:#7a5b2a">窗口名: <?php echo h($tpWin); ?></span><?php endif; ?>
                        <?php if ($tpU !== ''): ?><span style="color:#7a5b2a">窗口MD5: <code style="font-size:11px"><?php echo h($tpU); ?></code><?php if ($tpG !== '' && strcasecmp($tpG, $tpU) !== 0): ?> / <code style="font-size:11px"><?php echo h($tpG); ?></code><?php endif; ?></span><?php endif; ?>
                    </div>
                    <div style="font-size:11px;color:#666;margin-top:4px">
                        <?php if ($fp !== ''): ?><div><b>路径:</b> <?php echo h($fp); ?></div><?php endif; ?>
                        <?php if ($fd !== '' || $fc !== ''): ?><div><b>描述:</b> <?php echo h($fd); ?><?php if ($fc !== ''): ?><?php echo $fd !== '' ? ' · ' : ''; ?><?php echo h($fc); ?><?php endif; ?></div><?php endif; ?>
                        <?php if ($wc !== '' || $ws !== ''): ?><div><b>窗口:</b> <?php echo h($wc); ?><?php if ($ws !== ''): ?> · <?php echo h($ws); ?><?php endif; ?></div><?php endif; ?>
                    </div>
                    <div style="font-size:11px;color:#888;margin-top:5px;border-top:1px dashed #eee;padding-top:5px">
                        <span class="tag tag-gray"><?php echo strval($r['source'] ?? '') !== '' ? h($r['source']) : '候选'; ?></span>
                        <span style="margin-left:8px"><?php echo h($r['first_server']); ?><?php if (strval($r['first_character'] ?? '') !== ''): ?> · <?php echo h($r['first_character']); ?><?php endif; ?></span>
                        <span style="margin-left:8px">次数 <b><?php echo (int)$r['hit_count']; ?></b></span>
                        <span style="margin-left:8px"><?php echo h($r['created_at']); ?><?php if (strval($r['last_seen'] ?? '') !== ''): ?> → <?php echo h($r['last_seen']); ?><?php endif; ?></span>
                    </div>
                    <div style="font-size:11px;margin-top:5px">
                        <?php if ($r['det_label'] !== ''): ?>
                        <span class="<?php echo in_array($r['det_source'] ?? '', array('mb','vt','tb'), true) ? 'tag tag-red' : 'tag tag-gray'; ?>"><?php echo h($r['det_label']); ?></span>
                        <?php endif; ?>
                    </div>
                    <div id="aicell_<?php echo (int)$r['id']; ?>" style="font-size:11px">
                        <?php if (trim(strval($r['ai_explanation'] ?? '')) !== ''): ?>
                        <?php $aiCat = strval($r['ai_category'] ?? '');
                        $catStyles = array('外挂嫌疑' => 'background:#fff1f0;color:#f5222d', '游戏工具' => 'background:#fff7e6;color:#fa8c16', '正常软件' => 'background:#f6ffed;color:#52c41a', '未知' => 'background:#f5f5f5;color:#8c8c8c'); ?>
                        <?php if ($aiCat !== '' && isset($catStyles[$aiCat])): ?><span style="display:inline-block;<?php echo $catStyles[$aiCat]; ?>;padding:0 5px;border-radius:3px;margin-right:4px"><?php echo h($aiCat); ?></span><?php endif; ?>
                        <span style="display:inline-block;background:#e6f4ff;color:#1890ff;padding:0 5px;border-radius:3px;margin-right:4px">AI</span><?php echo h($r['ai_explanation']); ?>
                        <?php endif; ?>
                    </div>
                </td>
                <td style="vertical-align:top">
                    <?php if (($adminRole ?? 'operator') !== 'superadmin'): ?>
                    <span style="color:#999;font-size:12px">仅浏览</span>
                    <?php else: ?>
                    <div style="display:flex;flex-direction:column;gap:6px;min-width:168px">
                        <div style="display:flex;gap:6px">
                            <form method="post" style="flex:1">
                                <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
                                <input type="hidden" name="action" value="detect">
                                <input type="hidden" name="id" value="<?php echo (int)$r['id']; ?>">
                                <button type="submit" class="btn btn-sm btn-default" style="width:100%">&#128269; 检测</button>
                            </form>
                            <button type="button" class="btn btn-sm btn-default" style="flex:1" onclick="aiOne(<?php echo (int)$r['id']; ?>, this)" title="调AI大模型解释该进程(按MD5终身缓存; 免费档高峰期可能繁忙, 失败不写缓存可重试)">&#129302; AI识别</button>
                        </div>
                        <?php if ($r['status'] === 'pending'): ?>
                        <form method="post" style="display:flex;flex-direction:column;gap:6px;padding:8px;border:1px solid #e8eef6;border-radius:8px;background:#f8fbff">
                            <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
                            <input type="hidden" name="action" value="approve">
                            <input type="hidden" name="id" value="<?php echo (int)$r['id']; ?>">
                            <div style="display:flex;gap:6px">
                                <select name="approve_action" style="flex:1;font-size:11px;padding:3px 4px" title="通过后的处理动作">
                                    <option value="kick">踢下线</option>
                                    <option value="warn">警告</option>
                                    <option value="ban">封号</option>
                                </select>
                                <input type="text" name="approve_category" maxlength="32" placeholder="分类" style="flex:1;min-width:0;font-size:11px;padding:3px 4px" title="家族分类(可空)">
                            </div>
                            <?php
                            // v3.x: 通过时"加齐"候选已收集到的特征; 逐项可勾选(默认全选)。
                            // 隐藏域(hidden 先于 checkbox 同名)保证未勾选时也提交 0。
                            $candNameF = trim(strval($r['name'] ?? ''));
                            $hasProc = ($candNameF !== '' && mb_substr($candNameF, 0, 3, 'UTF-8') !== '窗口:');
                            $hasFile = (strlen(preg_replace('/[^0-9a-fA-F]/', '', strval($r['md5'] ?? ''))) === 32);
                            $hasWin  = (trim(strval($r['window_title'] ?? '')) !== '');
                            $hasWm5  = (strlen(strval($r['window_md5_utf8'] ?? '')) === 32 || strlen(strval($r['window_md5_gbk'] ?? '')) === 32);
                            ?>
                            <?php if ($hasProc): ?>
                            <label style="font-size:11px;color:#666;display:flex;align-items:center;gap:4px" title="写入 process 规则(按进程名匹配)">
                                <input type="hidden" name="gen_process" value="0"><input type="checkbox" name="gen_process" value="1" checked> 进程名特征
                            </label>
                            <?php endif; ?>
                            <?php if ($hasFile): ?>
                            <label style="font-size:11px;color:#666;display:flex;align-items:center;gap:4px" title="写入 file_hash 规则(按文件MD5匹配)">
                                <input type="hidden" name="gen_filehash" value="0"><input type="checkbox" name="gen_filehash" value="1" checked> 文件哈希特征
                            </label>
                            <?php endif; ?>
                            <?php if ($hasWin): ?>
                            <label style="font-size:11px;color:#666;display:flex;align-items:center;gap:4px" title="写入 window 规则(按窗口标题匹配)">
                                <input type="hidden" name="gen_window" value="0"><input type="checkbox" name="gen_window" value="1" checked> 窗口标题特征
                            </label>
                            <?php endif; ?>
                            <?php if ($hasWm5): ?>
                            <label style="font-size:11px;color:#666;display:flex;align-items:center;gap:4px" title="写入 window_md5 规则(按窗口标题MD5匹配)">
                                <input type="hidden" name="gen_window_md5" value="0"><input type="checkbox" name="gen_window_md5" value="1" checked> 窗口MD5特征
                            </label>
                            <?php endif; ?>
                            <button type="submit" class="btn btn-sm btn-success" style="width:100%"
                                onclick="return confirm('确认将此候选加入特征库并全网下发?')">通过</button>
                        </form>
                        <div style="display:flex;gap:6px">
                            <form method="post" style="flex:1" onsubmit="return confirm('将此进程加入白名单? 之后同MD5/进程名将不再进入待审列表')">
                                <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
                                <input type="hidden" name="action" value="whitelist">
                                <input type="hidden" name="id" value="<?php echo (int)$r['id']; ?>">
                                <button type="submit" class="btn btn-sm btn-default" style="width:100%" title="加入进程白名单: 网关采集候选前会过滤掉它, 不再刷屏">通过白名单</button>
                            </form>
                            <form method="post" style="flex:1">
                                <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
                                <input type="hidden" name="action" value="reject">
                                <input type="hidden" name="id" value="<?php echo (int)$r['id']; ?>">
                                <button type="submit" class="btn btn-sm btn-warning" style="width:100%">拒绝</button>
                            </form>
                        </div>
                        <?php endif; ?>
                        <form method="post" onsubmit="return confirm('确定删除该候选记录?')">
                            <input type="hidden" name="csrf_token" value="<?php echo h(csrf_token()); ?>">
                            <input type="hidden" name="action" value="delete">
                            <input type="hidden" name="id" value="<?php echo (int)$r['id']; ?>">
                            <button type="submit" class="btn btn-sm btn-danger" style="width:100%">删除</button>
                        </form>
                    </div>
                    <?php endif; ?>
                </td>
            </tr>
            <?php endforeach; ?>
        </tbody>
    </table>
    </div>
    <div class="toolbar" style="justify-content:center;margin-top:12px;gap:10px">
        <?php $qbase = '?status=' . urlencode($filter) . '&cat=' . urlencode($cat ?? '') . '&kw=' . urlencode($kw); ?>
        <?php if ($page > 1): ?><a class="btn btn-sm btn-default" href="<?php echo $qbase; ?>&page=<?php echo $page - 1; ?>">‹ 上一页</a><?php endif; ?>
        <span style="color:#666;font-size:12px;align-self:center">第 <b><?php echo $page; ?></b> / <?php echo $pages; ?> 页 · 共 <b><?php echo $total; ?></b> 条（每页 50）</span>
        <?php if ($page < $pages): ?><a class="btn btn-sm btn-default" href="<?php echo $qbase; ?>&page=<?php echo $page + 1; ?>">下一页 ›</a><?php endif; ?>
        <?php if ($pages > 1): ?>
        <form method="get" style="display:inline-flex;gap:4px;align-items:center">
            <input type="hidden" name="status" value="<?php echo h($filter); ?>">
            <input type="hidden" name="cat" value="<?php echo h($cat ?? ''); ?>">
            <input type="hidden" name="kw" value="<?php echo h($kw); ?>">
            <input type="number" name="page" min="1" max="<?php echo $pages; ?>" value="<?php echo $page; ?>" style="width:64px;font-size:12px;padding:2px 4px">
            <button class="btn btn-sm btn-default">跳转</button>
        </form>
        <?php endif; ?>
    </div>
</div>

<!-- AI 识别 HUD 悬浮窗 (v2.2.6+): 实时显示发给 AI 的内容与返回结果, 标题栏可拖动 -->
<div id="aiHud" style="display:none; position:fixed; width:440px; max-height:72vh; min-height:180px; z-index:99999; background:rgba(13,23,40,0.96); border:1px solid rgba(56,189,248,0.4); border-radius:10px; box-shadow:0 8px 32px rgba(0,0,0,0.45); color:#d8e3f3; font-size:12px; line-height:1.55; overflow:hidden">
    <div id="aiHudBar" style="display:flex; align-items:center; gap:8px; padding:8px 12px; background:rgba(56,189,248,0.12); border-bottom:1px solid rgba(56,189,248,0.25); cursor:move; user-select:none">
        <span style="color:#38bdf8;font-weight:bold">&#129302; AI 识别监控</span>
        <span id="aiHudStat" style="color:#7dd3fc;font-size:11px"></span>
        <span style="flex:1"></span>
        <button type="button" onclick="aiHudClear()" style="background:none;border:1px solid rgba(148,163,184,0.4);color:#94a3b8;border-radius:4px;font-size:11px;padding:1px 6px;cursor:pointer">清空</button>
        <button type="button" onclick="aiHudHide()" style="background:none;border:1px solid rgba(148,163,184,0.4);color:#94a3b8;border-radius:4px;font-size:11px;padding:1px 6px;cursor:pointer">—</button>
    </div>
    <div id="aiHudBody" style="overflow-y:auto; max-height:calc(72vh - 40px); padding:8px 10px"></div>
</div>

<script>
function toggleAll(el) {
    var boxes = document.querySelectorAll('.chk');
    for (var i = 0; i < boxes.length; i++) { boxes[i].checked = el.checked; }
    updateSel();
}
function updateSel() {
    var n = document.querySelectorAll('.chk:checked').length;
    var s = document.getElementById('selCount');
    if (s) { s.textContent = n; }
    var a = document.getElementById('aiSelCount');
    if (a) { a.textContent = n; }
}
document.addEventListener('DOMContentLoaded', function () {
    var boxes = document.querySelectorAll('.chk');
    for (var i = 0; i < boxes.length; i++) { boxes[i].addEventListener('change', updateSel); }
});
function submitBulk(form) {
    var ids = [];
    var boxes = document.querySelectorAll('.chk:checked');
    for (var i = 0; i < boxes.length; i++) { ids.push(boxes[i].value); }
    if (!ids.length) { alert('请先勾选要删除的候选'); return false; }
    if (!confirm('删除选中的 ' + ids.length + ' 条候选? 不可恢复!')) { return false; }
    document.getElementById('bulk_ids').value = ids.join(',');
    return true;
}
function submitAiBulk(form) {
    var ids = [];
    var boxes = document.querySelectorAll('.chk:checked');
    for (var i = 0; i < boxes.length; i++) { ids.push(boxes[i].value); }
    if (!ids.length) { alert('请先勾选要删除的候选'); return false; }
    if (!confirm('删除选中的 ' + ids.length + ' 条候选? 不可恢复!')) { return false; }
    document.getElementById('bulk_ids').value = ids.join(',');
    return true;
}
// ---- AI 识别 AJAX (v2.2.6+): 页面不刷新, 每条完成当场显示 ----
var AI_CSRF = '<?php echo h(csrf_token()); ?>';
var AI_CAT_STYLE = {
    '外挂嫌疑': 'background:#fff1f0;color:#f5222d',
    '游戏工具': 'background:#fff7e6;color:#fa8c16',
    '正常软件': 'background:#f6ffed;color:#52c41a',
    '未知': 'background:#f5f5f5;color:#8c8c8c'
};
function aiEscapeHtml(s) {
    return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}
function aiAjax(id) {
    var fd = new FormData();
    fd.append('csrf_token', AI_CSRF);
    fd.append('action', 'ai_explain_ajax');
    fd.append('id', id);
    return fetch(location.pathname + location.search, { method: 'POST', body: fd })
        .then(function (r) { return r.json(); })
        .catch(function () { return { ok: false, msg: '网络错误' }; });
}
function aiUpdateCell(id, r) {
    var cell = document.getElementById('aicell_' + id);
    if (!cell || !r.ok) return;
    var cat = r.category && AI_CAT_STYLE[r.category]
        ? '<span style="display:inline-block;' + AI_CAT_STYLE[r.category] + ';font-size:11px;padding:0 5px;border-radius:3px;margin-right:4px" title="AI 自动分类">' + aiEscapeHtml(r.category) + '</span>'
        : '';
    cell.innerHTML = '<div style="margin-top:5px;padding-top:4px;border-top:1px dashed #ddd;max-width:260px">'
        + cat + '<span style="display:inline-block;background:#e6f4ff;color:#1890ff;font-size:11px;padding:0 5px;border-radius:3px;margin-right:4px" title="AI 大模型识别(按MD5终身缓存)">AI</span>'
        + aiEscapeHtml(r.text) + '<span style="color:#999;font-size:11px">&nbsp;刚刚</span></div>';
}
async function aiOne(id, btn) {
    var old = btn.innerHTML;
    btn.disabled = true; btn.innerHTML = '识别中...';
    aiHudShow();
    var seq = aiHudNextSeq();
    var pre = aiHudPrepend(seq);
    var r = await aiAjax(id);
    btn.disabled = false; btn.innerHTML = old;
    aiHudResult(seq, pre, r);
    if (r.ok) { aiUpdateCell(id, r); } else { alert('AI识别失败(' + r.msg + ') — 失败不写缓存, 可重试'); }
}
async function aiBulk(btn) {
    var ids = [];
    var boxes = document.querySelectorAll('.chk:checked');
    for (var i = 0; i < boxes.length; i++) { ids.push(parseInt(boxes[i].value, 10)); }
    if (!ids.length) { alert('请先勾选要AI识别的候选'); return; }
    if (ids.length > 30) { alert('一次最多识别 30 条(免费档限1并发, 串行太慢), 请分批勾选'); return; }
    if (!confirm('对选中的 ' + ids.length + ' 条执行AI识别?\n逐条识别, HUD 窗口实时显示对话与结果。\n已识别过的自动跳过(不重复消耗)。')) { return; }
    var old = btn.innerHTML;
    btn.disabled = true;
    aiHudShow();
    var ok = 0, skip = 0, fail = 0;
    for (var i = 0; i < ids.length; i++) {
        btn.innerHTML = '识别中 ' + (i + 1) + '/' + ids.length + ' (成功' + ok + '/跳过' + skip + '/失败' + fail + ')';
        aiHudStat('识别中 ' + (i + 1) + '/' + ids.length + ' · 成功 ' + ok + ' / 缓存 ' + skip + ' / 失败 ' + fail);
        var seq = aiHudNextSeq();
        var pre = aiHudPrepend(seq);
        var r = await aiAjax(ids[i]);
        aiHudResult(seq, pre, r);
        if (r.ok) { aiUpdateCell(ids[i], r); if (r.cached) { skip++; } else { ok++; } } else { fail++; }
    }
    btn.disabled = false; btn.innerHTML = old;
    aiHudStat('完成 · 新识别 ' + ok + ' / 缓存 ' + skip + ' / 失败 ' + fail);
    alert('批量AI识别完成: 新识别 ' + ok + ' / 缓存跳过 ' + skip + ' / 失败 ' + fail
        + (fail ? '\n失败条目多为高峰期限流(429), 稍后可重新勾选失败的那几条再试' : ''));
}
// ---- AI HUD 悬浮窗 (v2.2.6+): 显示发给 AI 的内容与返回结果, 可拖动 ----
var AI_HUD_SEQ = 0;
function aiHudShow() {
    var hud = document.getElementById('aiHud');
    if (!hud) { return; }
    hud.style.display = 'block';
    // 居中显示(用户拖动过则尊重手动位置)
    if (!hud.dataset.moved) {
        var w = hud.offsetWidth || 440;
        var h = hud.offsetHeight || 300;
        hud.style.left = Math.max(8, Math.round((window.innerWidth - w) / 2)) + 'px';
        hud.style.top = Math.max(8, Math.round((window.innerHeight - h) / 2)) + 'px';
        hud.style.right = 'auto';
        hud.style.bottom = 'auto';
    }
}
function aiHudHide() {
    var hud = document.getElementById('aiHud');
    if (hud) { hud.style.display = 'none'; }
}
function aiHudClear() {
    var body = document.getElementById('aiHudBody');
    if (body) { body.innerHTML = ''; }
    aiHudStat('');
}
function aiHudStat(s) {
    var el = document.getElementById('aiHudStat');
    if (el) { el.textContent = s; }
}
function aiHudNextSeq() { return ++AI_HUD_SEQ; }
function aiHudPrepend(seq) {
    var body = document.getElementById('aiHudBody');
    if (!body) { return null; }
    var div = document.createElement('div');
    div.id = 'aihud_' + seq;
    div.style.cssText = 'border-left:3px solid #38bdf8; background:rgba(255,255,255,0.04); border-radius:5px; padding:6px 8px; margin-bottom:6px';
    div.innerHTML = '<div style="color:#7dd3fc;font-weight:bold">&#9654; #' + seq + ' <span class="ai-hud-name">…</span></div>'
        + '<div class="ai-hud-detail" style="color:#94a3b8;font-size:11px;margin-top:2px"></div>'
        + '<div class="ai-hud-status" style="margin-top:3px;color:#facc15">&#8987; 识别中...</div>';
    body.insertBefore(div, body.firstChild);
    return div;
}
function aiHudFill(pre, input) {
    if (!pre) return;
    var name = pre.querySelector('.ai-hud-name');
    if (name) { name.textContent = (input && input.name) ? input.name : '(未知进程)'; }
    var det = pre.querySelector('.ai-hud-detail');
    if (det && input) {
        var lines = [];
        if (input.path) lines.push('路径: ' + input.path);
        if (input.desc) lines.push('描述: ' + input.desc);
        if (input.company) lines.push('公司: ' + input.company);
        if (input.title) lines.push('标题: ' + input.title);
        det.textContent = lines.length ? lines.join(' | ') : '(无详情: 老数据仅进程名, 待网关2.2.6上线)';
    }
}
function aiHudResult(seq, pre, r) {
    if (!pre) return;
    aiHudFill(pre, r.input);
    var st = pre.querySelector('.ai-hud-status');
    if (!st) return;
    if (r.ok) {
        var cacheTag = r.cached ? ' <span style="color:#38bdf8;font-size:10px">[缓存]</span>' : '';
        var catStyle = AI_CAT_STYLE[r.category] || 'background:#f5f5f5;color:#8c8c8c';
        pre.style.borderLeftColor = r.cached ? '#38bdf8' : '#4ade80';
        st.innerHTML = '<span style="display:inline-block;' + catStyle + ';font-size:10px;padding:0 5px;border-radius:3px;margin-right:4px">' + aiEscapeHtml(r.category || '未知') + '</span>'
            + '<span style="color:#4ade80">✔ ' + (r.cached ? '缓存返回' : 'AI 返回') + '</span>' + cacheTag
            + '<div style="color:#e2e8f0;margin-top:2px">' + aiEscapeHtml(r.text || '') + '</div>';
    } else {
        pre.style.borderLeftColor = '#f87171';
        st.innerHTML = '<span style="color:#f87171">✘ 失败: ' + aiEscapeHtml(r.msg || '未知错误') + '</span>';
    }
}
(function () {   // HUD 标题栏拖动
    var hud = document.getElementById('aiHud'), bar = document.getElementById('aiHudBar'), drag = null;
    if (!hud || !bar) return;
    bar.addEventListener('mousedown', function (e) {
        drag = { x: e.clientX - hud.offsetLeft, y: e.clientY - hud.offsetTop };
        hud.style.right = 'auto'; hud.style.bottom = 'auto';
        hud.dataset.moved = '1';
        e.preventDefault();
    });
    document.addEventListener('mousemove', function (e) {
        if (drag) { hud.style.left = (e.clientX - drag.x) + 'px'; hud.style.top = (e.clientY - drag.y) + 'px'; }
    });
    document.addEventListener('mouseup', function () { drag = null; });
})();
</script>
<?php require_once __DIR__ . '/_footer.php'; ?>
