<?php
/**
 * 其实版本授权 - API接口
 * 所有接口通过 POST data=<加密JSON> 调用, 响应为加密JSON
 * v1.5 加密方式: R1混合信封(与Delphi插件一致):
 *   data = 'R1:' + Base64(IV + AES256CBC(K, JSON)) + '\n' + Base64(RSA-OAEP(K))
 *   K 为客户端随机会话密钥, 用本站RSA公钥加密 —— 无共享传输密钥
 *
 * 支持的action:
 *   verify         - M2插件CDK验证
 *   gateway_verify - 封挂网关激活(CDK+IP绑定)
 *   signatures     - 特征库同步(增量)
 *   getnotice      - 获取公告
 *   getadverts     - 获取广告列表(按位置)
 *   loader_version - GameLoader模板版本查询(MD5热更)
 *
 * v1.3: 接入限流(API_RATE_LIMIT)/时间戳防重放(API_TS_TOLERANCE, 请求带ts字段时生效)
 *       /明文调试模式(config.php开启API_DEBUG后加?debug=1)/CORS可配置(API_ALLOWED_ORIGIN)
 * v1.5: XOR/TRANSFER_KEY通道移除; 无auth块仅放行无CDK心跳与verify/gateway_verify引导
 */
require_once __DIR__ . '/config.php';

// 跨域许可(见config.php API_ALLOWED_ORIGIN, 默认*全放开)
header('Access-Control-Allow-Origin: ' . API_ALLOWED_ORIGIN);
header('Access-Control-Allow-Methods: POST, GET');

// ========== API限流(单IP每分钟, 超限直接拒绝) ==========
if (!rate_limit_allow(client_ip(), API_RATE_LIMIT)) {
    http_response_code(429);
    respond(['code' => 1, 'msg' => '请求过于频繁, 请稍后再试']);
}

$action = $_GET['action'] ?? $_POST['action'] ?? '';
// ========== 解析请求数据 ==========
function parse_request() {
    // 正式模式: 读 data 参数, 解密
    $data = $_POST['data'] ?? '';
    if (empty($data)) {
        $raw = file_get_contents('php://input');
        parse_str($raw, $postData);
        $data = $postData['data'] ?? '';
    }
    if (empty($data)) return [];
    // 原样保存 data 串: HMAC 对它计算, 必须与客户端逐字节一致
    $GLOBALS['__req_data_b64'] = $data;
    $json = decrypt_request($data);
    if ($json === null) {
        // v1.5: 坏R1信封(旧XOR客户端/伪造请求) —— 400明文拒绝
        http_response_code(400);
        header('Content-Type: application/json; charset=utf-8');
        echo json_encode(['code' => 1, 'msg' => 'bad R1 envelope'], JSON_UNESCAPED_UNICODE);
        exit;
    }
    $req = json_decode($json, true) ?: [];

    // 时间戳防重放: ts 字段强制(unix秒), 偏差超容忍范围直接拒绝
    if (API_TS_TOLERANCE > 0) {
        if (!isset($req['ts']) || !is_numeric($req['ts'])) {
            respond(['code' => 1, 'msg' => '缺少时间戳参数']);
        }
        if (abs(time() - intval($req['ts'])) > API_TS_TOLERANCE) {
            respond(['code' => 1, 'msg' => '请求时间戳超出容忍范围']);
        }
    }
    return $req;
}

/**
 * 请求HMAC鉴权(v1.4): 请求JSON带 auth:{ts,nonce,sig} 的新客户端强制校验,
 * 验过则设置响应HMAC密钥(响应追加hmac行);
 * v1.5: 无auth块仅放行两类 —— 无CDK的心跳类请求 / verify|gateway_verify
 * 引导动作(首次激活尚无customer_key)。其余带CDK的请求一律要求HMAC鉴权,
 * 关闭旧客户端兼容后门(旧客户端已全部淘汰)。
 * sig = hash_hmac('sha256', ts."\n".nonce."\n".cdk."\n".machine, customer_key)
 */
function try_verify_auth(array $req) {
    global $action;
    $cdk = isset($req['cdk']) ? trim((string)$req['cdk']) : '';
    if (empty($req['auth'])) {
        if ($cdk === '') return true;                     // 无CDK心跳(getnotice/panel等)
        if ($action === 'verify' || $action === 'gateway_verify') {
            // v2.0.2: 激活引导放行, 但老客户端重新激活时本地已持有customer_key,
            // 其请求虽不带auth(激活对话框新实例), Delphi端仍按"发过auth"校验响应hmac,
            // 无hmac会报 auth downgrade rejected 拒激活。这里对有效CDK设置响应
            // hmac密钥, 首次激活(客户端无key)不校验hmac, 双向兼容。
            if ($cdk !== '' && validate_cdk($cdk)['ok']) {
                $GLOBALS['__resp_hmac_key'] = auth_customer_key($cdk);
            }
            return true;
        }
        return false;                                     // 其余带CDK请求: 必须带有效auth
    }
    if ($cdk === '') return false;
    if (auth_verify_request_hmac($req, $cdk)) {
        $GLOBALS['__resp_hmac_key'] = auth_customer_key($cdk);
        return true;
    }
    error_log('[try_verify_auth] hmac verify failed: cdk=' . $cdk . ' ip=' . client_ip());
    return false;
}

/**
 * 激活结果 RSA 签名(v1.4 核心): 网关持私钥, 插件用内嵌公钥验签。
 * canonical 串与 Delphi uAuthCore.BuildSigCanonical 严格对应:
 *   'QS1'#10 cdk #10 machine #10 expire_time #10 issued_at #10 ts
 * 公钥下发无密可签 —— 伪造"激活成功"/篡改过期时间/时钟回拨全部失效。
 */
function activation_signature($cdk, $machine, $expireTime, &$issuedAt, &$ts) {
    $issuedAt = date('Y-m-d H:i:s');
    $ts = time();
    $canonical = implode("\n", ['QS1', (string)$cdk, (string)$machine,
                                (string)$expireTime, $issuedAt, (string)$ts]);
    return auth_rsa_sign($canonical);
}

// ========== 响应输出 ==========
// 默认输出加密响应; config.php开启API_DEBUG后, 请求带 ?debug=1 输出明文JSON(仅测试用)
function respond($data) {
    if (API_DEBUG && ($_GET['debug'] ?? '') === '1') {
        api_output_plain($data);
    }
    api_output($data);
}

// v1.0.9 崩溃兜底: PHP fatal(如函数缺失/私钥文件损坏)时输出缓冲区已有header但无内容
// -> 客户端收到HTTP200空体, 误判为"网络不可达"。注册shutdown兜底,
// 崩溃时也吐出加密的错误信息, 客户端能看到真实原因。
register_shutdown_function(function () {
    $e = error_get_last();
    if ($e !== null && in_array($e['type'], [E_ERROR, E_PARSE, E_CORE_ERROR, E_COMPILE_ERROR], true)) {
        if (ob_get_length() === false || ob_get_length() === 0) {
            $msg = 'PHP内部错误: ' . $e['message'] . ' @ ' . basename($e['file']) . ':' . $e['line'];
            if (!headers_sent()) {
                api_output(['code' => 1, 'msg' => $msg]);
            } else {
                // v1.5: XOR已移除; 头已发出无法再加密, 直接明文JSON兜底
                echo json_encode(['code' => 1, 'msg' => $msg], JSON_UNESCAPED_UNICODE);
            }
        }
    }
});

// ========== 获取当前特征库最大版本号 ==========
function get_current_sig_version() {
    try {
        $stmt = db()->query('SELECT MAX(version) AS v FROM signatures');
        $row = $stmt->fetch();
        return intval($row['v'] ?? 0);
    } catch (Exception $e) {
        return 0;
    }
}

// ========== 记录服务器节点 ==========
function touch_server_node($cdkId, $ip, $machine, $nodeType, $sigVersion = 0) {
    try {
        // 1. 规范化node_type(表字段是ENUM('m2','gateway'))
        $nodeType = strtolower($nodeType);
        if (strpos($nodeType, 'm2') !== false) $nodeType = 'm2';
        if ($nodeType !== 'm2' && $nodeType !== 'gateway') $nodeType = 'gateway';

        // 2. cdkId可能是字符串CDK,需要转换为整数id(表字段cdk_id是INT)
        $realCdkId = null;
        if (!empty($cdkId)) {
            if (is_numeric($cdkId)) {
                $realCdkId = intval($cdkId);
            } else {
                // 是CDK字符串,查询cdk_keys表获取整数id
                $stmt = db()->prepare('SELECT id FROM cdk_keys WHERE cdk = ? LIMIT 1');
                $stmt->execute([$cdkId]);
                $cdkRow = $stmt->fetch();
                if ($cdkRow) $realCdkId = intval($cdkRow['id']);
            }
        }

        // 3. 查找已有节点:有cdk用cdk+node_type,无cdk用node_type+server_ip
        if ($realCdkId !== null) {
            $stmt = db()->prepare(
                'SELECT id FROM server_nodes WHERE cdk_id = ? AND node_type = ? LIMIT 1'
            );
            $stmt->execute([$realCdkId, $nodeType]);
        } else {
            $stmt = db()->prepare(
                'SELECT id FROM server_nodes WHERE node_type = ? AND server_ip = ? LIMIT 1'
            );
            $stmt->execute([$nodeType, $ip]);
        }
        $row = $stmt->fetch();

        if ($row) {
            $stmt = db()->prepare(
                'UPDATE server_nodes SET server_ip = ?, machine_code = ?, sig_version = ?,
                 last_seen = NOW(), status = "online" WHERE id = ?'
            );
            $stmt->execute([$ip, $machine, $sigVersion, $row['id']]);
        } else {
            $stmt = db()->prepare(
                'INSERT INTO server_nodes (cdk_id, server_ip, machine_code, node_type, sig_version, last_seen, status, created_at)
                 VALUES (?, ?, ?, ?, ?, NOW(), "online", NOW())'
            );
            $stmt->execute([$realCdkId, $ip, $machine, $nodeType, $sigVersion]);
        }
    } catch (Exception $e) {
        // 节点记录失败不影响主流程,但记录错误便于排查
        error_log('[touch_server_node] Error: ' . $e->getMessage() . ' | cdk=' . $cdkId . ' ip=' . $ip . ' type=' . $nodeType);
    }
}

// ========== 节点上报门控(防伪造污染后台监控) ==========
// cdk 非空时必须先过 validate_cdk 轻量校验(无副作用, 不写激活日志/不绑定机器码),
// 验不过就不上报节点; machine_code/sig_version 一律限长/取整, 不信任客户端自报。
// 注意: 这里不能用 verify_cdk_core —— 它有副作用(绑定机器码/activate_count+1/写日志),
// 公告广告每几分钟拉一次, 会把激活日志刷爆。
function touch_node_gated($cdkId, $clientIp, $machineCode, $nodeType, $sigVer) {
    $cdkId = trim((string)$cdkId);
    $realCdkId = 0;
    if ($cdkId !== '') {
        $chk = validate_cdk($cdkId);
        if (!$chk['ok']) {
            error_log('[touch_node_gated] invalid cdk, skip node report: cdk=' . $cdkId . ' ip=' . $clientIp);
            return;
        }
        $realCdkId = intval($chk['cdk_id']);
    }
    $machineCode = mb_substr(trim((string)$machineCode), 0, 64);
    $sigVer = intval($sigVer);
    touch_server_node($realCdkId, $clientIp, $machineCode, $nodeType, $sigVer);
}

// ========== 记录激活日志 ==========
function log_activation($cdkId, $cdk, $ip, $machine, $nodeType, $result, $failReason = '') {
    try {
        $stmt = db()->prepare(
            'INSERT INTO cdk_activation_logs (cdk_id, cdk, ip, machine_code, node_type, result, fail_reason, created_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, NOW())'
        );
        $stmt->execute([$cdkId, $cdk, $ip, $machine, $nodeType, $result, $failReason]);
    } catch (Exception $e) {
        // 日志记录失败不影响主流程
    }
}

// ========== 通用CDK验证逻辑 ==========
function verify_cdk_core($cdk, $machine, $ip, $nodeType, $bindIp = false) {
    if (empty($cdk)) {
        log_activation(0, $cdk, $ip, $machine, $nodeType, 'failed', 'CDK为空');
        return ['code' => 1, 'msg' => 'CDK不能为空'];
    }

    try {
        $stmt = db()->prepare('SELECT * FROM cdk_keys WHERE cdk = ? LIMIT 1');
        $stmt->execute([$cdk]);
        $row = $stmt->fetch();

        if (!$row) {
            log_activation(0, $cdk, $ip, $machine, $nodeType, 'failed', 'CDK不存在');
            return ['code' => 1, 'msg' => 'CDK不存在'];
        }

        // 检查状态
        if ($row['status'] === 'disabled') {
            log_activation($row['id'], $cdk, $ip, $machine, $nodeType, 'failed', 'CDK已禁用');
            return ['code' => 1, 'msg' => 'CDK已被禁用'];
        }

        // 检查过期
        $expireTime = strtotime($row['expire_time']);
        if ($expireTime < time()) {
            // 更新状态为过期
            db()->prepare('UPDATE cdk_keys SET status = "expired" WHERE id = ?')
                ->execute([$row['id']]);
            log_activation($row['id'], $cdk, $ip, $machine, $nodeType, 'failed', 'CDK已过期');
            return ['code' => 1, 'msg' => 'CDK已过期'];
        }

        // IP绑定检查
        if ($bindIp && !empty($row['bound_ip'])) {
            if ($row['bound_ip'] !== $ip) {
                log_activation($row['id'], $cdk, $ip, $machine, $nodeType, 'failed', 'IP不匹配');
                return ['code' => 1, 'msg' => 'CDK已绑定其他IP, 无法在此服务器使用'];
            }
        }

        // 机器码检查(如果已绑定)
        if (!empty($row['bound_machine']) && !empty($machine)) {
            if ($row['bound_machine'] !== $machine) {
                log_activation($row['id'], $cdk, $ip, $machine, $nodeType, 'failed', '机器码不匹配');
                return ['code' => 1, 'msg' => 'CDK已绑定其他机器码'];
            }
        }

        // 首次激活: 绑定IP和机器码(全部使用参数绑定, 避免SQL拼接)
        $updateData = [];
        $updateParams = [];
        if ($bindIp && empty($row['bound_ip']) && !empty($ip)) {
            $updateData[] = 'bound_ip = ?';
            $updateParams[] = $ip;
        }
        if (empty($row['bound_machine']) && !empty($machine)) {
            $updateData[] = 'bound_machine = ?';
            $updateParams[] = $machine;
        }
        if ($row['status'] === 'unused') {
            $updateData[] = 'status = "active"';
            $updateData[] = 'first_activate_time = NOW()';
            $updateData[] = 'first_activate_ip = ?';
            $updateParams[] = $ip;
        }
        $updateData[] = 'last_verify = NOW()';
        $updateData[] = 'activate_count = activate_count + 1';

        if (!empty($updateData)) {
            $updateParams[] = intval($row['id']);
            db()->prepare('UPDATE cdk_keys SET ' . implode(', ', $updateData) . ' WHERE id = ?')
                ->execute($updateParams);
        }

        // 记录激活日志
        log_activation($row['id'], $cdk, $ip, $machine, $nodeType, 'success');
        // 记录服务器节点
        $sigVer = get_current_sig_version();
        touch_server_node($row['id'], $ip, $machine, $nodeType, $sigVer);

        // v1.4: 激活结果私钥签名(M2插件本地授权的信任根) + 每客户HMAC密钥下发
        $issuedAt = ''; $ts = 0;
        $rsasig = activation_signature($cdk, $machine, $row['expire_time'], $issuedAt, $ts);

        // v1.0.9 响应字段UTF-8清洗: DB里的expire_time等字段若含非法UTF-8字节
        // (GBK乱码/不可见字符), json_encode直接false -> 200空响应体(本次事故根因)
        $expireClean = mb_convert_encoding((string)$row['expire_time'], 'UTF-8', 'UTF-8');
        if ($expireClean === '' || !preg_match('/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/', $expireClean)) {
            // 时间格式异常: 用DB解析出的时间戳重建标准格式, 杜绝坏字符进响应
            $expireClean = date('Y-m-d H:i:s', $expireTime);
        }

        return [
            'code'        => 0,
            'cdk'         => (string)$cdk,
            'machine'     => (string)$machine,
            'expire_time' => $expireClean,
            'issued_at'   => $issuedAt,
            'ts'          => $ts,
            'sig'         => $rsasig,
            'ck'          => auth_customer_key($cdk),
            'sig_version' => $sigVer,
            'msg'         => '验证通过',
        ];

    } catch (PDOException $e) {
        error_log('[verify_cdk_core] ' . $e->getMessage() . ' | cdk=' . $cdk . ' ip=' . $ip);
        log_activation(0, $cdk, $ip, $machine, $nodeType, 'failed', '数据库错误');
        return ['code' => 1, 'msg' => '服务异常, 请稍后重试'];
    }
}

// ========== 封挂网关激活逻辑 ==========
// 规则: 网关必须使用"已被M2插件激活过"的CDK, 且网关所在IP必须与该CDK
// 的M2服务器IP一致(即M2与网关部署在同一台服务器), 才允许激活。
// 跨服部署(网关单独一台机器): 在网关机器上额外激活一个M2 CDK即可,
// 该CDK的m2节点IP=网关机器IP, 网关用它激活时IP校验自然通过。
// 注意: 不检查网关机器码 —— bound_machine 归M2插件所有, M2与网关的
// 机器码生成算法不同, 不可比较。网关机器码仅记录到 server_nodes 供后台查看。
function gateway_verify_core($cdk, $machine, $ip) {
    if (empty($cdk)) {
        log_activation(0, $cdk, $ip, $machine, 'gateway', 'failed', 'CDK为空');
        return ['code' => 1, 'msg' => 'CDK不能为空'];
    }

    try {
        $stmt = db()->prepare('SELECT * FROM cdk_keys WHERE cdk = ? LIMIT 1');
        $stmt->execute([$cdk]);
        $row = $stmt->fetch();

        // 授权类拒绝一律 code=2: 网关端据此停服/拒绝启动
        if (!$row) {
            log_activation(0, $cdk, $ip, $machine, 'gateway', 'failed', 'CDK不存在');
            return ['code' => 2, 'msg' => 'CDK不存在'];
        }
        if ($row['status'] === 'disabled') {
            log_activation($row['id'], $cdk, $ip, $machine, 'gateway', 'failed', 'CDK已禁用');
            return ['code' => 2, 'msg' => 'CDK已被禁用'];
        }
        $expireTime = strtotime($row['expire_time']);
        if ($expireTime < time()) {
            db()->prepare('UPDATE cdk_keys SET status = "expired" WHERE id = ?')
                ->execute([$row['id']]);
            log_activation($row['id'], $cdk, $ip, $machine, 'gateway', 'failed', 'CDK已过期');
            return ['code' => 2, 'msg' => 'CDK已过期'];
        }

        // 1. 该CDK必须已被M2插件激活过(存在对应的m2节点记录)
        $stmt = db()->prepare(
            "SELECT server_ip FROM server_nodes WHERE cdk_id = ? AND node_type = 'm2'
             ORDER BY last_seen DESC LIMIT 1"
        );
        $stmt->execute([$row['id']]);
        $m2node = $stmt->fetch();
        if (!$m2node) {
            log_activation($row['id'], $cdk, $ip, $machine, 'gateway', 'failed', 'CDK未被M2插件激活');
            return ['code' => 1, 'msg' => '该CDK尚未被M2插件激活, 请先在M2服务器上激活'];
        }

        // 2. 网关IP必须与M2服务器IP一致(同一台服务器;
        //    跨服部署时在网关机器上额外激活一个M2 CDK, 该CDK的m2节点IP即网关IP)
        $m2ip = $m2node['server_ip'] ?? '';
        if ($m2ip === '' || $m2ip !== $ip) {
            log_activation($row['id'], $cdk, $ip, $machine, 'gateway', 'failed', '网关IP与M2服务器IP不一致');
            return ['code' => 1, 'msg' => '该CDK绑定的M2服务器IP与当前网关IP不一致, 无法激活'];
        }

        // 3. 激活通过: 只刷新验证时间/次数, 不改动M2绑定的机器码
        db()->prepare('UPDATE cdk_keys SET last_verify = NOW(), activate_count = activate_count + 1 WHERE id = ?')
            ->execute([$row['id']]);
        log_activation($row['id'], $cdk, $ip, $machine, 'gateway', 'success');
        $sigVer = get_current_sig_version();
        touch_server_node($row['id'], $ip, $machine, 'gateway', $sigVer);

        // v1.4: 激活结果私钥签名(封挂网关同样可校验) + 每客户HMAC密钥下发
        $issuedAt = ''; $ts = 0;
        $rsasig = activation_signature($cdk, $machine, $row['expire_time'], $issuedAt, $ts);

        return [
            'code'        => 0,
            'cdk'         => (string)$cdk,
            'machine'     => (string)$machine,
            'expire_time' => $row['expire_time'],
            'issued_at'   => $issuedAt,
            'ts'          => $ts,
            'sig'         => $rsasig,
            'ck'          => auth_customer_key($cdk),
            'sig_version' => $sigVer,
            'msg'         => '验证通过',
        ];

    } catch (PDOException $e) {
        error_log('[gateway_verify_core] ' . $e->getMessage() . ' | cdk=' . $cdk . ' ip=' . $ip);
        log_activation(0, $cdk, $ip, $machine, 'gateway', 'failed', '数据库错误');
        return ['code' => 1, 'msg' => '服务异常, 请稍后重试'];
    }
}

// ========== 路由分发 ==========
switch ($action) {

    // ---- M2插件CDK验证 ----
    case 'verify':
        try {
            $req = parse_request();
            if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
            $cdk     = $req['cdk'] ?? '';
            $machine = $req['machine'] ?? '';
            // IP一律使用REMOTE_ADDR, 不再信任客户端自报client_ip
            $ip      = $_SERVER['REMOTE_ADDR'] ?? client_ip();
            $result  = verify_cdk_core($cdk, $machine, $ip, 'm2', false);
            respond($result);
        } catch (Throwable $te) {
            // v1.0.9: PHP8的TypeError/Error不继承Exception, 原catch(Exception)接不住
            error_log('[verify] Throwable: ' . $te->getMessage() . ' @ ' . $te->getFile() . ':' . $te->getLine());
            respond(['code' => 1, 'msg' => 'verify内部错误: ' . $te->getMessage()]);
        }
        break;

    // ---- 封挂网关激活(复用M2插件CDK, 网关IP须与M2服务器IP一致) ----
    case 'gateway_verify':
        $req = parse_request();
        if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
        $cdk     = $req['cdk'] ?? '';
        $machine = $req['machine'] ?? '';
        // IP一律使用REMOTE_ADDR(网关所在服务器真实IP), 不信任客户端自报
        $ip      = $_SERVER['REMOTE_ADDR'] ?? client_ip();
        $result  = gateway_verify_core($cdk, $machine, $ip);
        respond($result);
        break;

    // ---- 特征库同步(增量) ----
    case 'signatures':
        $req = parse_request();
        if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
        // CDK鉴权: 查cdk_keys, 状态正常且未过期才放行, 未授权返回code=2
        $cdk = $req['cdk'] ?? '';
        $cdkCheck = validate_cdk($cdk);
        if (!$cdkCheck['ok']) {
            respond(['code' => 2, 'msg' => '未授权: ' . $cdkCheck['msg']]);
        }
        $clientVersion = intval($req['version'] ?? 0);
        $currentVersion = get_current_sig_version();

        try {
            if ($clientVersion >= $currentVersion) {
                // 已是最新
                respond([
                    'code'    => 0,
                    'version' => $currentVersion,
                    'updated' => false,
                    'count'   => 0,
                    'signatures' => [],
                ]);
            }

            // 拉取启用的特征
            $stmt = db()->query(
                'SELECT id, name, type, pattern, action, version
                 FROM signatures WHERE enabled = 1 ORDER BY id'
            );
            $list = $stmt->fetchAll();

            // v2.1 特征库全量加密下发(强制, 无明文回退):
            // K=SHA256('QS-FEAT'.机器码.CDK), AES-256-CBC, 响应 enc=base64(IV+密文)。
            // 机器码/CDK 缺失或加密失败 => 不下发特征库(置空), 杜绝明文旁路;
            // 非本CDK无法派生K => 解不出特征库。所有网关(含旧版)只能拿到密文。
            $K = '';
            if (!empty($req['machine'] ?? '') && !empty($cdk)) {
                $K = hash('sha256', 'QS-FEAT' . $req['machine'] . $cdk, true);
            }
            $enc = '';
            if ($K !== '') {
                $iv = random_bytes(16);
                $plainJson = json_encode(['signatures' => $list], JSON_UNESCAPED_UNICODE);
                $cipher = openssl_encrypt($plainJson, 'aes-256-cbc', $K, OPENSSL_RAW_DATA, $iv);
                if ($cipher !== false) {
                    $enc = base64_encode($iv . $cipher);
                }
            }
            if ($enc !== '') {
                respond([
                    'code'    => 0,
                    'version' => $currentVersion,
                    'updated' => true,
                    'count'   => count($list),
                    'enc'     => $enc,
                ]);
            } else {
                // 无法加密下发(缺 machine/cdk 或失败): 返回空, 不泄露明文
                respond([
                    'code'    => 0,
                    'version' => $currentVersion,
                    'updated' => false,
                    'count'   => 0,
                    'signatures' => [],
                ]);
            }
        } catch (PDOException $e) {
            error_log('[api:signatures] ' . $e->getMessage());
            respond(['code' => 1, 'msg' => '服务异常, 请稍后重试']);
        }
        break;

    // ---- 进程白名单 (v3: 网关同步, 采集候选前过滤正常软件) ----
    case 'process_whitelist':
        $req = parse_request();
        if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
        $wlCdk = validate_cdk($req['cdk'] ?? '');
        if (!$wlCdk['ok']) {
            respond(['code' => 2, 'msg' => '未授权: ' . $wlCdk['msg']]);
        }
        try {
            $stmt = db()->query(
                "SELECT * FROM process_whitelist
                 WHERE enabled = 1 ORDER BY id"
            );
            $wl = $stmt->fetchAll();
            respond(['code' => 0, 'count' => count($wl), 'whitelist' => $wl]);
        } catch (PDOException $e) {
            error_log('[api:process_whitelist] ' . $e->getMessage());
            respond(['code' => 1, 'msg' => '服务异常, 请稍后重试']);
        }
        break;

    // ---- 获取公告 ----
    case 'getnotice':
        // 记录M2插件节点存活状态(请求公告时顺便上报)
        // 直接用REMOTE_ADDR(M2插件所在服务器IP),不依赖加密数据解析
        $clientIp = $_SERVER['REMOTE_ADDR'] ?? '';
        $req = parse_request();
        if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
        $machineCode = $req['machine_code'] ?? ($req['machine'] ?? '');
        $cdkId = $req['cdk'] ?? '';
        $nodeType = $req['node_type'] ?? 'm2_plugin';
        $sigVer = $req['sig_version'] ?? 0;
        // 只要有IP就上报(M2插件请求公告时一定有IP); cdk非空时先校验
        if (!empty($clientIp)) {
            touch_node_gated($cdkId, $clientIp, $machineCode, $nodeType, $sigVer);
        }
        // 优先从adverts表读取popup位置,没有则从旧notices表读取(兼容)
        $noticeText = '';
        try {
            $stmt = db()->query("SELECT content FROM adverts WHERE position = 'popup' AND enabled = 1 ORDER BY sort_order, id LIMIT 1");
            $row = $stmt->fetch();
            if ($row && !empty($row['content'])) {
                $noticeText = $row['content'];
            }
        } catch (PDOException $e) {
            // adverts表可能不存在,忽略
        }
        // 如果adverts没有popup,从旧notices表读取
        if ($noticeText === '') {
            try {
                $stmt = db()->query('SELECT content FROM notices WHERE enabled = 1 LIMIT 1');
                $row = $stmt->fetch();
                if ($row) {
                    $noticeText = $row['content'] ?? '';
                }
            } catch (PDOException $e) {
                // notices表可能不存在,忽略
            }
        }
        respond([
            'code'   => 0,
            'notice' => $noticeText,
        ]);
        break;

    // ---- 获取广告列表 (按位置筛选,支持有效期) ----
    case 'getadverts':
        $position = $_GET['position'] ?? $_POST['position'] ?? '';
        // 记录服务器节点存活状态(封挂网关请求广告时顺便上报)
        // 直接用REMOTE_ADDR(封挂网关IP),不依赖加密数据解析(避免解密失败导致不上报)
        $clientIp = $_SERVER['REMOTE_ADDR'] ?? '';
        $req = parse_request();
        if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
        $machineCode = $req['machine_code'] ?? ($req['machine'] ?? '');
        $cdkId = $req['cdk'] ?? '';
        $nodeType = $req['node_type'] ?? 'gateway';
        $sigVer = $req['sig_version'] ?? 0;
        // 只要有IP就上报(封挂网关请求广告时一定有IP); cdk非空时先校验
        if (!empty($clientIp)) {
            touch_node_gated($cdkId, $clientIp, $machineCode, $nodeType, $sigVer);
        }
        // ---- 自毁指令: 后台对该机器码下发"封挂网关自毁", 命中则随响应下发签名指令 ----
        $selfDestruct = '';
        if (!empty($machineCode)) {
            try {
                $sdStmt = db()->prepare('SELECT self_destruct FROM server_nodes WHERE machine_code = ? ORDER BY id DESC LIMIT 1');
                $sdStmt->execute([$machineCode]);
                $sdRow = $sdStmt->fetch();
                if ($sdRow && intval($sdRow['self_destruct']) === 1) {
                    $payload = 'SD1' . "\n" . $machineCode . "\n" . time();
                    $selfDestruct = $payload . "\n" . auth_rsa_sign($payload);
                }
            } catch (Exception $e) { /* self_destruct 列缺失等, 忽略 */ }
        }
        try {
            $sql = 'SELECT id, position, content FROM adverts WHERE enabled = 1';
            $params = [];
            if ($position) {
                $sql .= ' AND position = ?';
                $params[] = $position;
            }
            $sql .= ' ORDER BY sort_order ASC, id ASC';
            $stmt = db()->prepare($sql);
            $stmt->execute($params);
            $adverts = $stmt->fetchAll(PDO::FETCH_ASSOC);
            $resp = [
                'code'    => 0,
                'count'   => count($adverts),
                'adverts' => $adverts,
            ];
            if ($selfDestruct !== '') $resp['self_destruct'] = $selfDestruct;
            respond($resp);
        } catch (PDOException $e) {
            $resp = ['code' => 0, 'count' => 0, 'adverts' => []];
            if ($selfDestruct !== '') $resp['self_destruct'] = $selfDestruct;
            respond($resp);
        }
        break;

    // ---- M2插件面板广告批量拉取 (一次返回5条, 免多次HTTP请求) ----
    // 返回字段: popup(大公告) / hl(高亮标题) / p1~p3(功能点1-3)
    case 'getm2panel':
        $clientIp = $_SERVER['REMOTE_ADDR'] ?? '';
        $req = parse_request();
        if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
        $machineCode = $req['machine_code'] ?? ($req['machine'] ?? '');
        $cdkId = $req['cdk'] ?? '';
        $nodeType = $req['node_type'] ?? 'm2_plugin';
        $sigVer = $req['sig_version'] ?? 0;
        if (!empty($clientIp)) {
            touch_node_gated($cdkId, $clientIp, $machineCode, $nodeType, $sigVer);
        }
        // ---- 自毁指令: 后台对该机器码下发"封挂网关自毁", 命中则随响应下发签名指令 ----
        $selfDestruct = '';
        if (!empty($machineCode)) {
            try {
                $sdStmt = db()->prepare('SELECT self_destruct FROM server_nodes WHERE machine_code = ? ORDER BY id DESC LIMIT 1');
                $sdStmt->execute([$machineCode]);
                $sdRow = $sdStmt->fetch();
                if ($sdRow && intval($sdRow['self_destruct']) === 1) {
                    $payload = 'SD1' . "\n" . $machineCode . "\n" . time();
                    $selfDestruct = $payload . "\n" . auth_rsa_sign($payload);
                }
            } catch (Exception $e) { /* self_destruct 列缺失等, 忽略 */ }
        }
        $positions = ['popup', 'm2_panel_hl', 'm2_panel_1', 'm2_panel_2', 'm2_panel_3', 'm2_panel_4', 'm2_panel_5', 'm2_panel_6'];
        $out = [
            'popup' => '',
            'hl'    => '',
            'p1'    => '',
            'p2'    => '',
            'p3'    => '',
            'p4'    => '',
            'p5'    => '',
            'p6'    => '',
        ];
        try {
            $placeholders = implode(',', array_fill(0, count($positions), '?'));
            $stmt = db()->prepare(
                "SELECT position, content FROM adverts
                 WHERE enabled = 1 AND position IN ($placeholders)
                 ORDER BY sort_order ASC, id ASC"
            );
            $stmt->execute($positions);
            $rows = $stmt->fetchAll(PDO::FETCH_ASSOC);
            $found = [];  // 每个位置只取第1条(即sort_order最小的)
            foreach ($rows as $r) {
                $pos = $r['position'] ?? '';
                if (isset($found[$pos])) continue;
                $found[$pos] = true;
                $c = trim(strval($r['content'] ?? ''));
                if ($c === '') continue;
                switch ($pos) {
                    case 'popup':       $out['popup'] = $c; break;
                    case 'm2_panel_hl': $out['hl']    = $c; break;
                    case 'm2_panel_1':  $out['p1']    = $c; break;
                    case 'm2_panel_2':  $out['p2']    = $c; break;
                    case 'm2_panel_3':  $out['p3']    = $c; break;
                    case 'm2_panel_4':  $out['p4']    = $c; break;
                    case 'm2_panel_5':  $out['p5']    = $c; break;
                    case 'm2_panel_6':  $out['p6']    = $c; break;
                }
            }
            // 如果 popup 位置没有配置, 回退到旧 notices 表(保持和 getnotice 一致的兼容)
            if ($out['popup'] === '') {
                try {
                    $stmt2 = db()->query('SELECT content FROM notices WHERE enabled = 1 LIMIT 1');
                    $row2 = $stmt2->fetch();
                    if ($row2 && !empty($row2['content'])) {
                        $out['popup'] = trim(strval($row2['content']));
                    }
                } catch (PDOException $e) { /* 忽略 */ }
            }
            $resp = [
                'code' => 0,
                'popup' => $out['popup'],
                'hl'    => $out['hl'],
                'p1'    => $out['p1'],
                'p2'    => $out['p2'],
                'p3'    => $out['p3'],
                'p4'    => $out['p4'],
                'p5'    => $out['p5'],
                'p6'    => $out['p6'],
            ];
            if ($selfDestruct !== '') $resp['self_destruct'] = $selfDestruct;
            respond($resp);
        } catch (PDOException $e) {
            error_log('[api:getm2panel] ' . $e->getMessage());
            $resp = [
                'code' => 0,
                'popup' => $out['popup'],
                'hl'    => $out['hl'],
                'p1'    => $out['p1'],
                'p2'    => $out['p2'],
                'p3'    => $out['p3'],
                'p4'    => $out['p4'],
                'p5'    => $out['p5'],
                'p6'    => $out['p6'],
            ];
            if ($selfDestruct !== '') $resp['self_destruct'] = $selfDestruct;
            respond($resp);
        }
        break;

    // ---- 封挂网关批量广告拉取 (一次返回7条, Delphi网关/v1/gw/m2panel?bulk=1 调用) ----
    // 返回字段:
    //   封挂网关UI专用: banner_top(顶部横幅,多条拼接换行) / gw_sidebar(右侧栏,5卡片每行标题|正文)
    //   M2插件面板: popup(大公告) / hl(高亮标题) / p1~p3(功能点1-3)
    case 'getgwpanel':
        $clientIp = $_SERVER['REMOTE_ADDR'] ?? '';
        $req = parse_request();
        if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
        $machineCode = $req['machine_code'] ?? ($req['machine'] ?? '');
        $cdkId = $req['cdk'] ?? '';
        $nodeType = $req['node_type'] ?? 'gateway';
        $sigVer = $req['sig_version'] ?? 0;
        if (!empty($clientIp)) {
            touch_node_gated($cdkId, $clientIp, $machineCode, $nodeType, $sigVer);
        }
        // ---- 自毁指令: 后台对该机器码下发"封挂网关自毁", 命中则随响应下发签名指令 ----
        $selfDestruct = '';
        if (!empty($machineCode)) {
            try {
                $sdStmt = db()->prepare('SELECT self_destruct FROM server_nodes WHERE machine_code = ? ORDER BY id DESC LIMIT 1');
                $sdStmt->execute([$machineCode]);
                $sdRow = $sdStmt->fetch();
                if ($sdRow && intval($sdRow['self_destruct']) === 1) {
                    $payload = 'SD1' . "\n" . $machineCode . "\n" . time();
                    $selfDestruct = $payload . "\n" . auth_rsa_sign($payload);
                }
            } catch (Exception $e) { /* self_destruct 列缺失等, 忽略 */ }
        }
        $gwPositions = ['banner_top', 'gw_sidebar'];
        $m2Positions = ['popup', 'm2_panel_hl', 'm2_panel_1', 'm2_panel_2', 'm2_panel_3', 'm2_panel_4', 'm2_panel_5', 'm2_panel_6'];
        $allPositions = array_merge($gwPositions, $m2Positions);
        $out = [
            'banner_top' => '',
            'gw_sidebar' => '',
            'popup' => '',
            'hl'    => '',
            'p1'    => '',
            'p2'    => '',
            'p3'    => '',
            'p4'    => '',
            'p5'    => '',
            'p6'    => '',
        ];
        try {
            $placeholders = implode(',', array_fill(0, count($allPositions), '?'));
            $stmt = db()->prepare(
                "SELECT position, content FROM adverts
                 WHERE enabled = 1 AND position IN ($placeholders)
                 ORDER BY position ASC, sort_order ASC, id ASC"
            );
            $stmt->execute($allPositions);
            $rows = $stmt->fetchAll(PDO::FETCH_ASSOC);

            // 1. Gateway positions (banner_top / gw_sidebar): collect ALL advert contents, join with separators
            $gwAgg = [
                'banner_top' => [],
                'gw_sidebar' => [],
            ];
            // 2. M2 positions (popup/hl/p1~p3): only take the 1st per position (same as getm2panel)
            $m2Found = [];

            foreach ($rows as $r) {
                $pos = $r['position'] ?? '';
                $c = trim(strval($r['content'] ?? ''));
                if ($c === '') continue;

                if (in_array($pos, $gwPositions, true)) {
                    $gwAgg[$pos][] = $c;
                } elseif (in_array($pos, $m2Positions, true)) {
                    if (isset($m2Found[$pos])) continue;  // only first entry
                    $m2Found[$pos] = true;
                    switch ($pos) {
                        case 'popup':        $out['popup'] = $c; break;
                        case 'm2_panel_hl':  $out['hl']    = $c; break;
                        case 'm2_panel_1':   $out['p1']    = $c; break;
                        case 'm2_panel_2':   $out['p2']    = $c; break;
                        case 'm2_panel_3':   $out['p3']    = $c; break;
                        case 'm2_panel_4':   $out['p4']    = $c; break;
                        case 'm2_panel_5':   $out['p5']    = $c; break;
                        case 'm2_panel_6':   $out['p6']    = $c; break;
                    }
                }
            }

            // Join gateway aggregated multi-line contents with separators
            if (!empty($gwAgg['banner_top'])) {
                $out['banner_top'] = implode("\n", $gwAgg['banner_top']);
            }
            if (!empty($gwAgg['gw_sidebar'])) {
                $out['gw_sidebar'] = implode("\n\n", $gwAgg['gw_sidebar']);
            }

            // Compat fallback: popup empty -> fall back to old notices table (same as getm2panel)
            if ($out['popup'] === '') {
                try {
                    $stmt2 = db()->query('SELECT content FROM notices WHERE enabled = 1 LIMIT 1');
                    $row2 = $stmt2->fetch();
                    if ($row2 && !empty($row2['content'])) {
                        $out['popup'] = trim(strval($row2['content']));
                    }
                } catch (PDOException $e) { /* ignore */ }
            }

            $resp = [
                'code'       => 0,
                'banner_top' => $out['banner_top'],
                'gw_sidebar' => $out['gw_sidebar'],
                'popup'      => $out['popup'],
                'hl'         => $out['hl'],
                'p1'         => $out['p1'],
                'p2'         => $out['p2'],
                'p3'         => $out['p3'],
                'p4'         => $out['p4'],
                'p5'         => $out['p5'],
                'p6'         => $out['p6'],
            ];
            if ($selfDestruct !== '') $resp['self_destruct'] = $selfDestruct;
            respond($resp);
        } catch (PDOException $e) {
            error_log('[api:getgwpanel] ' . $e->getMessage());
            $resp = [
                'code'       => 0,
                'banner_top' => $out['banner_top'],
                'gw_sidebar' => $out['gw_sidebar'],
                'popup'      => $out['popup'],
                'hl'         => $out['hl'],
                'p1'         => $out['p1'],
                'p2'         => $out['p2'],
                'p3'         => $out['p3'],
                'p4'         => $out['p4'],
                'p5'         => $out['p5'],
                'p6'         => $out['p6'],
            ];
            if ($selfDestruct !== '') $resp['self_destruct'] = $selfDestruct;
            respond($resp);
        }
        break;

    // ---- GameLoader版本查询 (封挂网关封装前调用, 对比MD5决定是否热更) ----
    // v2.0: 响应带RSA签名(canonical 'UP1\nloader\nversion\nmd5\nsize', 与
    // update_check同款UP1规范) —— 模板DLL会被原样打进所有分发的客户端插件,
    // 是最高信任交付; 客户端验签通过才使用, 中间人换DLL=大面积种马被堵死
    case 'loader_version':
        $req = parse_request();
        if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
        // CDK鉴权: 查cdk_keys, 状态正常且未过期才放行, 未授权返回code=2
        $cdk = $req['cdk'] ?? '';
        $cdkCheck = validate_cdk($cdk);
        if (!$cdkCheck['ok']) {
            respond(['code' => 2, 'msg' => '未授权: ' . $cdkCheck['msg']]);
        }
        try {
            $stmt = db()->query('SELECT version, file_url, md5, file_size, release_note FROM game_loader_versions WHERE enabled = 1 ORDER BY id DESC LIMIT 1');
            $row = $stmt->fetch();
            if ($row) {
                $canonical = implode("\n", ['UP1', 'loader',
                    (string)$row['version'], $row['md5'], (string)(int)$row['file_size']]);
                respond([
                    'code'        => 0,
                    'version'     => $row['version'],
                    'file_url'    => $row['file_url'],
                    'md5'         => $row['md5'],
                    'file_size'   => (int)$row['file_size'],
                    'release_note'=> $row['release_note'] ?? '',
                    'sig'         => auth_rsa_sign($canonical),
                ]);
            } else {
                respond([
                    'code'    => 0,
                    'version' => '',
                    'md5'     => '',
                    'file_url'=> '',
                ]);
            }
        } catch (PDOException $e) {
            error_log('[api:loader_version] ' . $e->getMessage());
            respond(['code' => 1, 'msg' => '服务异常, 请稍后重试']);
        }
        break;

    // ---- 公钥链同步(v1.4.1, 公开信息, 无需CDK) ----
    // 客户端带已信任的最新公钥版本号, 返回比它新的所有公钥。
    // 每把新公钥由"上一把私钥"交叉签名, 客户端沿信任链(根=编译嵌入的id=1)自动接受,
    // 因此轮换私钥后无需给客户分发任何公钥文件。
    case 'pubkey_sync':
        $req = parse_request();
        // v2.0.5: 与update_check同款补漏 —— 网关持customer_key调用时须验auth,
        // 否则响应无HMAC行被网关防降级拒绝, 公钥轮换静默失效
        if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
        $known = intval($req['version'] ?? 0);
        $manifest = auth_pubkey_manifest();
        $out = [];
        foreach ($manifest['keys'] as $k) {
            if (intval($k['id']) > $known)
                $out[] = $k;
        }
        respond([
            'code'       => 0,
            'active_id'  => intval($manifest['active_id']),
            'keys'       => $out,
        ]);
        break;

    // ---- 客户端程序在线更新检查 (gateway=封挂网关exe / m2plugin=M2插件dll) ----
    // 与loader_version同款 version+MD5 热更流程, 但更新包必须带RSA签名:
    // 更新会被替换成可执行文件, 是最高信任交付, 中间人替换更新包=种马。
    // canonical: 'UP1'"\n"product"\n"version"\n"md5"\n"size, 客户端验签通过才安装。
    case 'update_check':
        $req = parse_request();
        // v2.0.5修复: 补上try_verify_auth —— 此前只validate_cdk不验auth块,
        // 网关持customer_key发auth请求后响应无HMAC行, 被网关按防降级拒绝
        // (auth downgrade rejected), 升级检查永远失败
        if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
        $cdkCheck = validate_cdk($req['cdk'] ?? '');
        if (!$cdkCheck['ok']) {
            respond(['code' => 2, 'msg' => '未授权: ' . $cdkCheck['msg']]);
        }
        $product = strtolower(trim($req['product'] ?? ''));
        if (!in_array($product, ['gateway', 'm2plugin'], true)) {
            respond(['code' => 1, 'msg' => 'product 参数错误']);
        }
        $current = intval($req['version'] ?? 0);
        try {
            $stmt = db()->prepare(
                'SELECT version, file_url, md5, file_size, release_note, force_update FROM client_updates
                 WHERE product = ? AND enabled = 1 ORDER BY version DESC LIMIT 1');
            $stmt->execute([$product]);
            $row = $stmt->fetch();
            if (!$row || intval($row['version']) <= $current) {
                respond(['code' => 0, 'has_update' => false]);
            }
            $md5 = strtolower(trim($row['md5']));
            $size = intval($row['file_size']);
            $version = intval($row['version']);
            $canonical = implode("\n", ['UP1', $product, (string)$version, $md5, (string)$size]);
            respond([
                'code'        => 0,
                'has_update'  => true,
                'product'     => $product,
                'version'     => $version,
                'file_url'    => $row['file_url'],
                'md5'         => $md5,
                'file_size'   => $size,
                'release_note'=> $row['release_note'] ?? '',
                'force'       => !empty($row['force_update']),
                'sig'         => auth_rsa_sign($canonical),
            ]);
        } catch (PDOException $e) {
            error_log('[api:update_check] ' . $e->getMessage());
            respond(['code' => 1, 'msg' => '服务异常, 请稍后重试']);
        }
        break;

    // ---- 候选特征提交 (v1.4.1: 封挂网关在加速违规时自动收集上报) ----
    // 网关把"未命中特征库的进程"作为候选上报, 管理员在后台「候选审核」人工确认
    // 后写入特征库, 走既有 bump_version 闭环全网下发。
    // 防线: CDK验证 + 每CDK每日上限 + MD5唯一去重聚合 + 人工审核(不自动生效)。
    case 'candidate_submit':
        $req = parse_request();
        if (!try_verify_auth($req)) respond(['code' => 1, 'msg' => 'auth failed']);
        $cdkCheck = validate_cdk($req['cdk'] ?? '');
        if (!$cdkCheck['ok']) {
            respond(['code' => 2, 'msg' => '未授权: ' . $cdkCheck['msg']]);
        }
        $machine   = mb_substr(trim((string)($req['machine'] ?? '')), 0, 64);
        $server    = mb_substr(trim((string)($req['server'] ?? '')), 0, 64);
        $character = mb_substr(trim((string)($req['character'] ?? '')), 0, 64);
        $cdk       = mb_substr(trim((string)($req['cdk'] ?? '')), 0, 64);
        $cands = $req['candidates'] ?? [];
        if (!is_array($cands) || count($cands) === 0 || count($cands) > 50) {
            respond(['code' => 1, 'msg' => 'candidates empty or too many']);
        }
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
                UNIQUE KEY uk_key (cand_key),
                KEY idx_md5 (md5),
                KEY idx_status (status),
                KEY idx_type (type),
                KEY idx_source (source),
                KEY idx_cdk_time (cdk, created_at)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
            // 老表补列(列已存在时静默跳过, 与 candidate_review.php 迁移模式一致)
            foreach ([
                "file_path VARCHAR(255) NOT NULL DEFAULT ''",
                "file_desc VARCHAR(128) NOT NULL DEFAULT ''",
                "file_company VARCHAR(128) NOT NULL DEFAULT ''",
                "window_title VARCHAR(255) NOT NULL DEFAULT ''",
                "cand_key VARCHAR(64) NOT NULL DEFAULT ''",
                "type VARCHAR(30) NOT NULL DEFAULT ''",
                "pattern VARCHAR(255) NOT NULL DEFAULT ''",
                "window_class VARCHAR(128) NOT NULL DEFAULT ''",
                "window_size VARCHAR(32) NOT NULL DEFAULT ''",
                "window_md5_utf8 CHAR(32) NOT NULL DEFAULT ''",
                "window_md5_gbk CHAR(32) NOT NULL DEFAULT ''",
                "source VARCHAR(32) NOT NULL DEFAULT ''",
                "last_server VARCHAR(64) NOT NULL DEFAULT ''",
                "last_character VARCHAR(64) NOT NULL DEFAULT ''",
                "last_seen DATETIME NULL",
                "det_source VARCHAR(16) NOT NULL DEFAULT ''",
                "det_label VARCHAR(255) NOT NULL DEFAULT ''",
                "det_updated_at DATETIME NULL",
            ] as $ddl) {
                if (preg_match('/^(\w+)/', $ddl, $mm)) {
                    try { db()->exec("ALTER TABLE signature_candidates ADD COLUMN `" . $mm[1] . "` " . $ddl); } catch (PDOException $e) {}
                }
            }
            // v3 唯一键迁移: 老的 uk_md5(md5) → uk_key(cand_key), 支持"窗口等无文件MD5"的候选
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
            $stmt = db()->prepare(
                'SELECT COUNT(*) AS c FROM signature_candidates WHERE cdk = ? AND created_at >= CURDATE()');
            $stmt->execute([$cdk]);
            if (intval($stmt->fetch()['c']) > 100000) {
                respond(['code' => 1, 'msg' => '该CDK今日候选提交已达上限']);
            }
            // v2.2.6: 携带进程详情(路径/文件描述/公司名/窗口标题); 老网关不带这些键 → ?? '' 兼容。
            // 聚合策略(2026-09-30 改): 同 MD5 重复上报时,
            //   - hit_count 照常累加
            //   - 详情列"仅当原值为空时"才用新值填充(IF(col='' , VALUES(col), col))
            //     → 老记录(升级前上报、详情为空)能被后续上报补全;
            //     → 已有详情的记录保持首见值, 不被覆盖(维持"首见为准"的取证语义)。
            $ins = db()->prepare(
                'INSERT INTO signature_candidates
                   (md5, cand_key, type, pattern, name, cdk, first_server, first_character, first_machine,
                    file_path, file_desc, file_company, window_title,
                    window_class, window_size, window_md5_utf8, window_md5_gbk, source,
                    last_server, last_character, last_seen, hit_count, status, created_at)
                 VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,NOW(),1,"pending",NOW())
                 ON DUPLICATE KEY UPDATE
                   hit_count      = hit_count + 1,
                   last_server    = VALUES(last_server),
                   last_character = VALUES(last_character),
                   last_seen      = NOW(),
                   file_path    = IF(file_path    = \'\', VALUES(file_path),    file_path),
                   file_desc    = IF(file_desc    = \'\', VALUES(file_desc),    file_desc),
                   file_company = IF(file_company = \'\', VALUES(file_company), file_company),
                   window_title = IF(window_title = \'\', VALUES(window_title), window_title),
                   window_class = IF(window_class = \'\', VALUES(window_class), window_class),
                   window_size  = IF(window_size  = \'\', VALUES(window_size),  window_size),
                   window_md5_utf8 = IF(window_md5_utf8 = \'\', VALUES(window_md5_utf8), window_md5_utf8),
                   window_md5_gbk  = IF(window_md5_gbk  = \'\', VALUES(window_md5_gbk),  window_md5_gbk)');
            $received = 0; $accepted = 0;
            foreach ($cands as $c) {
                if (!is_array($c)) continue;
                $received++;
                $md5 = strtolower(preg_replace('/[^0-9a-f]/', '', strval($c['md5'] ?? '')));
                if (strlen($md5) !== 32) $md5 = '';
                $name = mb_substr(trim(strval($c['name'] ?? '')), 0, 255);
                $sv   = mb_substr(trim(strval($c['server'] ?? '')), 0, 64);
                $chr  = mb_substr(trim(strval($c['character'] ?? '')), 0, 64);
                $fpath = mb_substr(trim(strval($c['path'] ?? '')), 0, 255);
                $fdesc = mb_substr(trim(strval($c['desc'] ?? '')), 0, 128);
                $fcomp = mb_substr(trim(strval($c['company'] ?? '')), 0, 128);
                $wtitle = mb_substr(trim(strval($c['title'] ?? '')), 0, 255);
                // v3: 统一候选模型(任意 type + 上下文)
                $ctype  = strtolower(mb_substr(trim(strval($c['type'] ?? '')), 0, 30));
                $pat    = mb_substr(trim(strval($c['pattern'] ?? '')), 0, 255);
                $wclass = mb_substr(trim(strval($c['window_class'] ?? '')), 0, 128);
                $wsize  = mb_substr(trim(strval($c['window_size'] ?? '')), 0, 32);
                $wmu    = strtolower(preg_replace('/[^0-9a-f]/', '', strval($c['window_md5_utf8'] ?? '')));
                if (strlen($wmu) !== 32) $wmu = '';
                $wmg    = strtolower(preg_replace('/[^0-9a-f]/', '', strval($c['window_md5_gbk'] ?? '')));
                if (strlen($wmg) !== 32) $wmg = '';
                $src    = mb_substr(trim(strval($c['source'] ?? '')), 0, 32);
                // 候选唯一键: 文件MD5 → 窗口标题MD5 → 合成键(type|pattern)
                $key = $md5;
                if ($key === '' && $wmu !== '') $key = $wmu;
                if ($key === '' && $pat !== '') $key = md5(($ctype !== '' ? $ctype : 'pattern') . '|' . $pat);
                if ($key === '') continue;
                // v2.0修复: 占位符须与列数一致(原漏传$machine → 候选上报100%静默失败)
                $ins->execute([$md5, $key, $ctype, $pat, $name, $cdk, $sv, $chr, $machine,
                    $fpath, $fdesc, $fcomp, $wtitle, $wclass, $wsize, $wmu, $wmg, $src, $sv, $chr]);
                $accepted++;
            }
            respond(['code' => 0, 'received' => $received, 'accepted' => $accepted]);
        } catch (PDOException $e) {
            error_log('[api:candidate_submit] ' . $e->getMessage());
            respond(['code' => 1, 'msg' => '服务异常, 请稍后重试']);
        }
        break;

    // ---- 未知action ----
    default:
        respond([
            'code' => 1,
            'msg'  => '未知的action: ' . $action,
            'actions' => ['verify', 'gateway_verify', 'signatures', 'getnotice', 'getadverts', 'getm2panel', 'getgwpanel', 'loader_version', 'pubkey_sync', 'update_check', 'candidate_submit'],
        ]);
        break;
}
