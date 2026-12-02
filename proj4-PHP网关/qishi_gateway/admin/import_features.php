<?php
/**
 * 特征库XML导入
 * 支持导入谛听/旭诺等反挂的 features.xml 格式
 * 映射: processName→process, fileMd5→file_hash, controlTitle→window, windowMd5→window_md5, blacklist→blacklist, memorySig→memory
 * v1.3: "清空后导入"模式仅超级管理员可用
 */
require_once __DIR__ . '/../config.php';
require_once __DIR__ . '/_header.php';

$msg = '';
$msgType = '';
$results = [];

if ($_SERVER['REQUEST_METHOD'] === 'POST' && isset($_FILES['xmlfile'])) {
    if ($_FILES['xmlfile']['error'] !== UPLOAD_ERR_OK) {
        $msg = '文件上传失败: ' . $_FILES['xmlfile']['error'];
        $msgType = 'error';
    } else {
        $xmlContent = file_get_contents($_FILES['xmlfile']['tmp_name']);
        // v2.0.1: XXE防护 —— LIBXML_NONET禁外部网络实体加载。
        // 注意不传LIBXML_NOENT(展开实体是XXE的入口); 现代libxml(>=2.9)默认
        // 禁外部实体, 此处显式声明做防御纵深, 兼容旧版libxml。
        $xmlOpts = defined('LIBXML_NONET') ? LIBXML_NONET : 0;
        $xml = @simplexml_load_string($xmlContent, 'SimpleXMLElement', $xmlOpts);
        if ($xml === false) {
            $msg = 'XML解析失败，请检查文件格式';
            $msgType = 'error';
        } else {
            $pdo = db();

            // v3.1: 导入前快照现有"处理动作"。旧版导出的XML不含action属性, 直接清空导入会把
            // 已改好的"警告/封号"动作重置回"踢下线"。先按(type+特征值)记住旧动作, 文件未带
            // action属性时沿用旧动作, 从而保证"清空后导入"不会丢动作。
            $prevActions = [];
            try {
                foreach ($pdo->query('SELECT type, pattern, action FROM signatures') as $pr) {
                    $prevActions[$pr['type'] . "\x00" . $pr['pattern']] = $pr['action'];
                }
            } catch (PDOException $e) { }

            // 清空当前库后导入(仅超级管理员可勾选此模式)
            $clearBefore = isset($_POST['clear_before']) && $_POST['clear_before'] === '1';
            if ($clearBefore) {
                require_role('superadmin');
                $pdo->exec('TRUNCATE TABLE signatures');
            }

            // 自动修复：确保type字段ENUM包含blacklist
            try {
                $colInfo = $pdo->query("SHOW COLUMNS FROM signatures LIKE 'type'")->fetch();
                if ($colInfo && stripos($colInfo['Type'], 'enum') === 0) {
                    $enumStr = $colInfo['Type'];
                    if (strpos($enumStr, "'blacklist'") === false) {
                        $newEnum = rtrim($enumStr, ')') . ",'blacklist')";
                        $pdo->exec("ALTER TABLE signatures MODIFY COLUMN type $newEnum");
                    }
                }
            } catch (PDOException $e) {
                // 忽略表结构修复错误
            }

            // v3: 确保 action 字段 ENUM 包含 warn (旧库可能只有 kick/ban, 否则 warn 会被丢成空)
            try {
                $acInfo = $pdo->query("SHOW COLUMNS FROM signatures LIKE 'action'")->fetch();
                if ($acInfo && stripos($acInfo['Type'], 'enum') === 0
                    && strpos($acInfo['Type'], "'warn'") === false) {
                    $pdo->exec("ALTER TABLE signatures MODIFY COLUMN action "
                        . rtrim($acInfo['Type'], ')') . ",'warn')");
                }
            } catch (PDOException $e) {
                // 忽略
            }

            // 获取当前最大version
            $maxVer = (int)$pdo->query('SELECT COALESCE(MAX(version),0) FROM signatures')->fetchColumn();
            $newVer = $maxVer + 1;

            $kindMap = [
                'processName' => 'process',
                'fileMd5'     => 'file_hash',
                'controlTitle'=> 'window',
                'windowMd5'   => 'window_md5',
                'blacklist'   => 'blacklist',
                'memorySig'   => 'memory',
            ];

            $inserted = 0;
            $skipped = 0;
            $duplicates = 0;
            $typeCount = [];
            $lastError = '';
            $errorSamples = [];

            $stmt = $pdo->prepare('INSERT INTO signatures (name, type, pattern, action, category, remark, source, enabled, version) VALUES (?,?,?,?,?,?,?,?,?)');
            $checkStmt = $pdo->prepare('SELECT id FROM signatures WHERE name = ? AND type = ? AND pattern = ?');
            // v3: 文件里显式带 action 的规则, 若已存在 -> 只更新其动作(不新增, 不动其它字段)
            $updActionStmt = $pdo->prepare('UPDATE signatures SET action = ? WHERE id = ?');
            $updated = 0;

            foreach ($xml->rule as $rule) {
                $id = (string)$rule['id'];
                $name = (string)$rule['name'];
                $kind = (string)$rule['kind'];
                $enabled = ((string)$rule['enabled'] === 'true') ? 1 : 0;
                $pattern = trim((string)$rule);

                // v3: 读取新增属性(action/category/source/remark), 缺省兼容旧v2文件
                $hasAction = isset($rule['action']);
                $action = strtolower(trim((string)$rule['action']));
                if (!in_array($action, ['kick', 'ban', 'warn'], true)) { $action = 'kick'; $hasAction = false; }
                $category = mb_substr(trim((string)$rule['category']), 0, 32, 'UTF-8');
                $source   = mb_substr(trim((string)$rule['source']), 0, 32, 'UTF-8');
                $remark   = mb_substr(trim((string)$rule['remark']), 0, 255, 'UTF-8');

                if ($pattern === '' || $name === '') {
                    $skipped++;
                    continue;
                }

                $type = $kindMap[$kind] ?? 'process';

                // fileMd5类型的pattern是MD5，转小写
                if ($type === 'file_hash') {
                    $pattern = strtolower($pattern);
                }

                // v3.1: 文件未显式带 action -> 沿用导入前库中的动作(若有), 否则保持默认踢下线
                if (!$hasAction) {
                    $prev = $prevActions[$type . "\x00" . $pattern] ?? '';
                    if (in_array($prev, ['kick', 'ban', 'warn'], true)) {
                        $action = $prev;
                    }
                }

                // 已存在相同(name,type,pattern): 若文件显式带 action -> 更新其动作; 否则计为重复跳过
                $checkStmt->execute([$name, $type, $pattern]);
                $existId = $checkStmt->fetchColumn();
                if ($existId) {
                    if ($hasAction) {
                        try { $updActionStmt->execute([$action, $existId]); $updated++; }
                        catch (PDOException $e) { $duplicates++; }
                    } else {
                        $duplicates++;
                    }
                    continue;
                }

                try {
                    $stmt->execute([$name, $type, $pattern, $action, $category, $remark, $source, $enabled, $newVer]);
                    $inserted++;
                    $typeCount[$type] = ($typeCount[$type] ?? 0) + 1;
                } catch (PDOException $e) {
                    $skipped++;
                    $lastError = $e->getMessage();
                    if (count($errorSamples) < 5) {
                        $errorSamples[] = "[$type] name=$name pattern=$pattern => " . $e->getMessage();
                    }
                }
            }

            $msg = "导入完成！新增 {$inserted} 条，更新动作 {$updated} 条，重复跳过 {$duplicates} 条，异常跳过 {$skipped} 条，特征库版本升至 v{$newVer}";
            if ($lastError) {
                $msg .= " | 最后错误: " . substr($lastError, 0, 200);
            }
            $msgType = 'success';
            $results = [
                'inserted' => $inserted,
                'skipped' => $duplicates + $skipped,
                'duplicates' => $duplicates,
                'errors' => $skipped,
                'version' => $newVer,
                'typeCount' => $typeCount,
                'lastError' => $lastError,
                'errorSamples' => $errorSamples,
            ];
        }
    }
}

// 读取当前特征库统计
$sigStats = db()->query('SELECT type, COUNT(*) as cnt FROM signatures GROUP BY type')->fetchAll();
$totalSig = (int)db()->query('SELECT COUNT(*) FROM signatures')->fetchColumn();
$maxVer = (int)db()->query('SELECT COALESCE(MAX(version),0) FROM signatures')->fetchColumn();
?>

<div class="page-header">
    <h1>导入特征库</h1>
    <p class="page-desc">支持导入谛听/旭诺等反挂的 features.xml 格式，自动映射类型并增量入库</p>
</div>

<?php if ($msg): ?>
<div class="alert alert-<?php echo $msgType; ?>"><?php echo h($msg); ?></div>
<?php endif; ?>

<?php if (!empty($results)): ?>
<div class="card" style="margin-bottom:20px">
    <h3 style="margin-bottom:12px">导入结果</h3>
    <div style="display:grid;grid-template-columns:repeat(4,1fr);gap:12px;margin-bottom:16px">
        <div style="background:#f6ffed;padding:16px;border-radius:6px;text-align:center">
            <div style="font-size:24px;font-weight:bold;color:#52c41a"><?php echo $results['inserted']; ?></div>
            <div style="font-size:12px;color:#999">成功导入</div>
        </div>
        <div style="background:#fff2f0;padding:16px;border-radius:6px;text-align:center">
            <div style="font-size:24px;font-weight:bold;color:#ff4d4f"><?php echo $results['skipped']; ?></div>
            <div style="font-size:12px;color:#999">跳过</div>
        </div>
        <div style="background:#e6f7ff;padding:16px;border-radius:6px;text-align:center">
            <div style="font-size:24px;font-weight:bold;color:#1890ff">v<?php echo $results['version']; ?></div>
            <div style="font-size:12px;color:#999">新版本号</div>
        </div>
        <div style="background:#fff7e6;padding:16px;border-radius:6px;text-align:center">
            <div style="font-size:24px;font-weight:bold;color:#fa8c16"><?php echo count($results['typeCount']); ?></div>
            <div style="font-size:12px;color:#999">类型数</div>
        </div>
    </div>
    <table class="data-table">
        <thead><tr><th>类型</th><th>数量</th></tr></thead>
        <tbody>
            <?php foreach ($results['typeCount'] as $t => $c): ?>
            <tr><td><?php echo h($t); ?></td><td><?php echo $c; ?></td></tr>
            <?php endforeach; ?>
        </tbody>
    </table>
    <?php if (!empty($results['errorSamples'])): ?>
    <div style="margin-top:16px;padding:12px;background:#fff2f0;border:1px solid #ffccc7;border-radius:6px">
        <h4 style="color:#cf1322;margin-bottom:8px">异常详情（前5条）</h4>
        <ul style="font-size:12px;color:#666;line-height:1.8;padding-left:16px;word-break:break-all">
            <?php foreach ($results['errorSamples'] as $err): ?>
            <li><?php echo h($err); ?></li>
            <?php endforeach; ?>
        </ul>
    </div>
    <?php endif; ?>
</div>
<?php endif; ?>

<div class="card">
    <h3 style="margin-bottom:16px">上传XML文件</h3>
    <form method="post" enctype="multipart/form-data">
        <div style="border:2px dashed #d9d9d9;border-radius:8px;padding:40px;text-align:center;margin-bottom:16px">
            <input type="file" name="xmlfile" accept=".xml" required style="font-size:14px">
            <p style="color:#999;font-size:13px;margin-top:12px">选择 features.xml 文件，最大 10MB</p>
        </div>
        <div style="margin-bottom:16px">
            <label style="font-size:14px;cursor:pointer;color:#d4380d">
                <input type="checkbox" name="clear_before" value="1" style="margin-right:6px">
                清空当前特征库后导入（修复旧数据类型错误时勾选）
            </label>
        </div>
        <button type="submit" class="btn btn-primary" style="padding:10px 32px">开始导入</button>
        <a href="signatures.php" class="btn" style="margin-left:12px">返回特征库</a>
    </form>
</div>

<div class="card" style="margin-top:20px">
    <h3 style="margin-bottom:12px">当前特征库概况</h3>
    <div style="display:flex;gap:24px;margin-bottom:16px;font-size:14px">
        <div>总规则数: <b><?php echo $totalSig; ?></b></div>
        <div>当前版本: <b>v<?php echo $maxVer; ?></b></div>
    </div>
    <table class="data-table">
        <thead><tr><th>类型</th><th>数量</th><th>说明</th></tr></thead>
        <tbody>
            <?php
            $typeDesc = [
                'process'    => '进程名匹配',
                'window'     => '窗口标题子串匹配',
                'window_md5' => '窗口标题MD5精确匹配',
                'file_hash'  => '文件MD5匹配',
                'blacklist'  => '黑名单关键词匹配',
                'memory'     => '内存特征码匹配',
            ];
            foreach ($sigStats as $s):
            ?>
            <tr>
                <td><?php echo h($s['type']); ?></td>
                <td><?php echo $s['cnt']; ?></td>
                <td style="color:#999;font-size:13px"><?php echo $typeDesc[$s['type']] ?? ''; ?></td>
            </tr>
            <?php endforeach; ?>
            <?php if (empty($sigStats)): ?>
            <tr><td colspan="3" style="text-align:center;color:#999;padding:24px">暂无特征数据</td></tr>
            <?php endif; ?>
        </tbody>
    </table>
</div>

<div class="card" style="margin-top:20px;background:#fffbe6;border-color:#ffe58f">
    <h4 style="color:#d48806;margin-bottom:8px">类型映射说明</h4>
    <ul style="font-size:13px;color:#666;line-height:2;padding-left:20px">
        <li><b>processName</b> → process：进程名匹配</li>
        <li><b>controlTitle</b> → window：窗口标题子串匹配</li>
        <li><b>windowMd5</b> → window_md5：窗口标题MD5精确匹配</li>
        <li><b>blacklist</b> → blacklist：黑名单关键词匹配</li>
        <li><b>fileMd5</b> → file_hash：文件MD5匹配</li>
        <li><b>memorySig</b> → memory：内存特征码匹配</li>
        <li><b>blacklist</b> → process：黑名单进程</li>
    </ul>
    <p style="font-size:12px;color:#999;margin-top:8px">导入后封挂网关每5分钟自动同步增量特征，GameLoader每5分钟从封挂网关联拉取</p>
</div>

<?php require __DIR__ . '/_footer.php'; ?>
