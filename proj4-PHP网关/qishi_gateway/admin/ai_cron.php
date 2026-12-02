<?php
/**
 * AI 定时自动扫描候选特征 (v2.2.6+)
 * 由宝塔计划任务 curl 调用(建议每 30 分钟一次), 自动给"未识别"的候选跑 AI 识别并写终身缓存,
 * 单次调用内循环清到空: 全部识别完 / 触达单次上限(cap) / 连续失败熔断 三者之一才停。
 * 防滥用: URL 必须 ?token= 与 ai_config.php 的 cron_token 一致(hash_equals); flock 防重入。
 * 用法: curl -s "https://站点/admin/ai_cron.php?token=xxx&limit=20&cap=200"
 * 返回: JSON {scanned, ok, fail, done, items:[{name, category, ok, msg}]}
 *       done=true 表示未识别列表已全清(下次触发前无新条目时 scanned=0)
 */
require_once dirname(__DIR__) . '/config.php';

header('Content-Type: application/json; charset=utf-8');

if (!defined('QS_ADMIN_AI')) define('QS_ADMIN_AI', 1);
$AI = is_file(__DIR__ . '/ai_config.php') ? require __DIR__ . '/ai_config.php' : null;

function cron_out($arr) { echo json_encode($arr, JSON_UNESCAPED_UNICODE); exit; }

// 1) token 校验(时序安全比较)
$token = strval($_GET['token'] ?? '');
if (!is_array($AI) || strval($AI['cron_token'] ?? '') === ''
    || !hash_equals(strval($AI['cron_token']), $token)) {
    http_response_code(403);
    cron_out(array('error' => 'token 无效'));
}

// 2) flock 防重入(上一轮还没跑完时直接退出, 免费档 1 并发也不允许重入)
$lockFile = runtime_dir() . '/ai_cron.lock';
$fh = @fopen($lockFile, 'c');
if ($fh === false) cron_out(array('error' => '锁文件不可写: ' . $lockFile));
if (!@flock($fh, LOCK_EX | LOCK_NB)) {
    @fclose($fh);
    cron_out(array('error' => '上一轮扫描仍在进行中, 本次跳过'));
}

// 3) 扫描未识别候选(无类别的旧缓存也视为未识别; 优先高频命中)
//    limit=每批条数, cap=单次调用总上限; 30 分钟一次的节奏下默认单次最多清 200 条
$limit = intval($_GET['limit'] ?? 20);
if ($limit < 1 || $limit > 50) $limit = 20;
$cap = intval($_GET['cap'] ?? 200);
if ($cap < 1 || $cap > 500) $cap = 200;
@set_time_limit(0);

$scanned = 0; $ok = 0; $fail = 0; $items = array();
$done = true; $capHit = false; $consecFail = 0;
$failedMd5s = array(); // 本轮已失败的不再重试(失败不写缓存, 不排除会死循环重复识别同一条)
try {
    while (true) {
        if ($scanned >= $cap) { $done = false; $capHit = true; break; }
        $sql = 'SELECT c.* FROM signature_candidates c
            LEFT JOIN ai_process_cache a ON a.md5 = c.md5 AND a.category <> \'\'
            WHERE a.md5 IS NULL';
        $params = array();
        if ($failedMd5s) {
            $sql .= ' AND c.md5 NOT IN (' . implode(',', array_fill(0, count($failedMd5s), '?')) . ')';
            $params = $failedMd5s;
        }
        $sql .= ' ORDER BY c.hit_count DESC, c.id DESC LIMIT ' . $limit;
        $stmt = db()->prepare($sql);
        $stmt->execute($params);
        $rows = $stmt->fetchAll();
        if (count($rows) === 0) break; // 未识别列表已全清

        foreach ($rows as $crow) {
            $scanned++;
        $r = ai_explain_process_cron($crow['md5'], $crow['name'],
            strval($crow['file_path'] ?? ''), strval($crow['file_desc'] ?? ''),
            strval($crow['file_company'] ?? ''), strval($crow['window_title'] ?? ''),
            cron_ensure_intel($crow),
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
                $ok++;
                $consecFail = 0;
                $items[] = array('name' => $crow['name'], 'category' => $r['category'], 'ok' => true, 'msg' => $r['text']);
            } else {
                $fail++;
                $consecFail++;
                $failedMd5s[] = $crow['md5'];
                $items[] = array('name' => $crow['name'], 'category' => '', 'ok' => false, 'msg' => $r['text']);
            }
        }
        // 连续 5 条失败(晚高峰 429 堵死/额度耗尽): 停下等下一个 30 分钟周期再战, 不空转烧时间
        if ($consecFail >= 5) { $done = false; break; }
    }
    if ($scanned > 0) {
        write_op_log(0, 'ai_cron_scan', '', 'AI定时扫描 ' . $scanned . ' 条: 成功' . $ok . '/失败' . $fail
            . ($done ? '/全清' : ($capHit ? '/触达cap上限' : '/连续失败中断, 下轮续扫')));
    }
} catch (Exception $e) {
    @flock($fh, LOCK_UN); @fclose($fh);
    cron_out(array('error' => '扫描异常: ' . $e->getMessage(), 'scanned' => $scanned, 'ok' => $ok, 'fail' => $fail));
}

@flock($fh, LOCK_UN); @fclose($fh);
cron_out(array('scanned' => $scanned, 'ok' => $ok, 'fail' => $fail, 'done' => $done, 'items' => $items));

/**
 * cron 版 AI 调用(与 candidate_review.php 的 ai_explain_process 同逻辑;
 * 独立一份避免 require 整个审核页牵出 session/HTML 依赖)
 */
/**
 * cron 版情报补查(2026-09-25 额度策略; 与 candidate_review.php 的 cand_ensure_intel 同逻辑):
 * det_label 为空时: 微步(免费10次/天, threatbook_key)→失败/额度尽回落 MalwareBazaar(免费无硬限额, mb_auth_key)
 * →都没有返回空串(AI走低置信路径)——查不到不等于安全, 不落"未发现威胁"。已有情报直接返回。
 * cron 文件无 http_req, 用 cron_http_get 自带实现。
 */
function cron_tb_lookup($md5) {
    global $AI;
    $tbKey = is_array($AI) ? strval($AI['threatbook_key'] ?? '') : '';
    if ($tbKey === '') return array('ok' => false, 'label' => '');
    $raw = cron_http_get('https://api.threatbook.cn/v3/file/report/multiengines?apikey=' . urlencode($tbKey) . '&resource=' . urlencode($md5));
    $j = @json_decode($raw, true);
    if (!is_array($j)) return array('ok' => false, 'label' => '');
    $rc = intval($j['response_code'] ?? -1);
    // response_code=4 = 微步明确"无此样本报告": 属明确结论, 落库终身缓存省额度(与 candidate_review.php 同步)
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
function cron_mb_lookup($md5) {
    global $AI;
    $mbKey = is_array($AI) ? strval($AI['mb_auth_key'] ?? '') : '';
    if ($mbKey === '') return array('found' => false, 'label' => '');
    $raw = cron_http_get('https://mb-api.abuse.ch/api/v1/',
        'query=get_info&hash=' . urlencode($md5), 'Auth-Key: ' . $mbKey);
    $j = @json_decode($raw, true);
    if (!is_array($j) || ($j['query_status'] ?? '') !== 'ok' || !isset($j['data'][0])) return array('found' => false, 'label' => '');
    $sig = strval($j['data'][0]['signature_name'] ?? '');
    return array('found' => true, 'label' => 'MB恶意: ' . ($sig !== '' ? $sig : substr($md5, 0, 12)));
}
function cron_ensure_intel($crow) {
    $label = strval($crow['det_label'] ?? '');
    if ($label !== '') return $label;
    $tb = cron_tb_lookup(strval($crow['md5']));
    if ($tb['ok']) {
        try {
            db()->prepare('UPDATE signature_candidates SET det_source = ?, det_label = ?, det_updated_at = NOW() WHERE id = ?')
                ->execute(['tb', $tb['label'], intval($crow['id'])]);
        } catch (Exception $e) {}
        return $tb['label'];
    }
    $mb = cron_mb_lookup(strval($crow['md5']));
    if ($mb['found']) {
        try {
            db()->prepare('UPDATE signature_candidates SET det_source = ?, det_label = ?, det_updated_at = NOW() WHERE id = ?')
                ->execute(['mb', $mb['label'], intval($crow['id'])]);
        } catch (Exception $e) {}
        return $mb['label'];
    }
    return '';
}
function cron_http_get($url, $postBody = '', $header = '') {
    $ch = curl_init($url);
    $opt = array(
        CURLOPT_RETURNTRANSFER => true,
        CURLOPT_TIMEOUT => 20,
        CURLOPT_SSL_VERIFYPEER => false,
        CURLOPT_SSL_VERIFYHOST => false,
    );
    if ($postBody !== '') $opt[CURLOPT_POSTFIELDS] = $postBody;
    if ($header !== '') $opt[CURLOPT_HTTPHEADER] = array($header);
    curl_setopt_array($ch, $opt);
    $body = curl_exec($ch);
    curl_close($ch);
    return $body === false ? '' : strval($body);
}

function ai_explain_process_cron($md5, $name, $path, $desc, $company, $title, $intelLabel = '', $extra = array()) {
    global $AI;
    // prompt 措辞经实测调优(2026-09-24): 强协议式表述格式遵从率最高; 但上游模型仍可能输出
    // 英文类别(Malware等)或偶发忘写协议行 → 解析侧必须带映射+兜底, 不能依赖 100% 守格式
    // prompt v2(2026-09-24 23:45, 用户反馈"识别没啥用": 三条正文说外挂类别却全判游戏工具):
    // ①四类判准写死+铁律"正文说外挂必须判外挂嫌疑, 不许降级游戏工具"; ②正文带风险:高/中/低;
    // ③无详情(老网关数据)提示置信度低。与 candidate_review.php 的 ai_explain_process 保持同步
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
    // user 末尾协议重申(实测关键: 遵从率↑且输出不再啰嗦, 3s 级返回)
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
        // GLM-4.7-Flash 是思考模型: 默认先输出 reasoning_content(思考过程)再输出 content,
        // 思考会把小 max_tokens 吃光(finish_reason=length, content 空) → 禁用思考直出正文
        'thinking' => array('type' => 'disabled'),
    );
    $lastErr = '';
    foreach (array(0, 5000000) as $delay) {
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
            $content = trim(preg_replace('/<think>.*?<\/think>/s', '', $content));
            $category = '未知';
            if (preg_match('/^\s*CATEGORY\s*[:：]\s*([^\r\n]+)/m', $content, $m)) {
                $cat = trim($m[1]);
                if (in_array($cat, array('正常软件', '游戏工具', '外挂嫌疑', '未知'), true)) {
                    $category = $cat;
                } else {
                    // 上游网关模型可能输出英文类别(实测 glm-5.1 曾输出 Malware): 按常见词映射, 安全侧优先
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
            $lastErr = $code === 429 ? '模型繁忙(429)' : ($code === 0 ? '网络错误: ' . $err : '服务异常(HTTP' . $code . ')');
            continue;
        }
        $lastErr = 'HTTP' . $code . ': ' . mb_substr(strval($j['error']['message'] ?? $body), 0, 120, 'UTF-8');
        break;
    }
    return array('ok' => false, 'text' => $lastErr !== '' ? $lastErr : '调用失败', 'category' => '');
}
