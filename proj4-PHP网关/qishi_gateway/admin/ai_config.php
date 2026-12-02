<?php
/**
 * AI 进程识别配置 (v2.2.6+) — 仅被 admin/candidate_review.php / ai_cron.php require, 禁止直接访问
 *
 * 上游: 自建 workbuddy2api 网关(OpenAI 兼容) 2026-09-24 起, 替代智谱官方(晚高峰429堵死+思考模型吃token)
 * 模型: glm-5.1 (实测 3-8s 无思考判断准; glm-5.3-flash 思考3000+字超时且吃光max_tokens 弃用)
 * 网关支持模型: /v1/models 共16个(auto/glm-5.3/glm-5.1/deepseek-v4.1-flash/kimi-k2.6/minimax-m3等)
 * 换 key / 换模型只改本文件, 无需动其它代码。
 */
if (!defined('QS_ADMIN_AI')) { http_response_code(403); exit('Forbidden'); }

return [
    // 【安全整改】AI 服务 key 已清空, 部署时填入你自己的网关 key
    'key'     => '',
    // 【安全整改】原为公网 IP, 已统一改为本机回环地址; 部署时改成实际网关地址
    'url'     => 'http://127.0.0.1:7863/v1/chat/completions',
    'model'   => 'glm-5.1',
    'timeout' => 60,   // 单次调用超时(秒)
    // AI 定时自动扫描(宝塔计划任务 curl 调用 ai_cron.php?token=此值): 谁拿到 token 谁能烧你的免费额度, 勿外泄
    // 【安全整改】cron_token 已清空; 必须自行生成随机串填入, 否则 ai_cron.php 会直接 403 拒绝
    'cron_token' => '',
    // ---- 威胁情报反查(喂给 AI 当材料, 2026-09-25): 都留空则情报环节自动跳过, AI 照旧 ----
    // 微步在线(主力·免费版"文件检测API"300次/天): x.threatbook.com 注册 → 个人中心"我的key";
    // 配额耗尽/失败自动回落 MB, 无需人工干预
    // 【安全整改】原明文 key 已清空
    'threatbook_key' => '',
    // MalwareBazaar(abuse.ch, 回落保险·免费无硬限额): bazaar.abuse.ch 注册 → 账户页拿 Auth-Key
    'mb_auth_key' => '',
];
