# 擎天反挂系统 (qtfwg)

适用于 LF 传奇引擎的封挂插件、智能挂机插件、智能刷怪程序。

M2 引擎反作弊与授权体系，包含 PHP 授权网关、Delphi 插件、封挂网关与配套工具。

## 项目结构

| 目录 | 产物 | 说明 |
|---|---|---|
| `proj1-完整M2插件` | `qsqtfg.dll` | M2 引擎授权 + 反作弊 + 命令钩子（Win64） |
| `proj10-挂机配套M2` | `qtzngj.dll` | 挂机配套 M2 插件（Win64） |
| `proj2-混淆工具` | `CmdObfuscator.exe` | 脚本命令混淆 / 反混淆 |
| `proj3-特征码提取工具` | `FeatureGenerator.exe` | 样本特征码提取 |
| `proj4-PHP网关` | PHP 站点 | 授权网关 + 管理后台 |
| `proj5-客户端插件` | `AntiCheatPlug_template.dll` | 客户端反作弊插件 + 挂机模块 |
| `proj6-封挂网关` | `AntiCheatService.exe` | 本机封挂服务端 |
| `proj11-中转网关` | `RelayGateway.exe` | 国内中转反向代理 |
| `SpawnTool-智能刷怪` | `SpawnTool.exe` | LF 刷怪配置生成器 |
| `开发文档` | Markdown | 架构、IP、密钥、混淆、部署文档 |

## 文档入口

从 [`开发文档/00-项目总览.md`](开发文档/00-项目总览.md) 开始读。

- [IP 与网络配置说明书](开发文档/01-IP与网络配置说明书.md)
- [密钥与 IP 配置说明](开发文档/02-密钥与IP配置说明.md)
- [命令混淆说明](开发文档/03-命令混淆说明.md)
- [部署与运维手册](开发文档/04-部署与运维手册.md)

## 编译环境

- Delphi RAD Studio 20.0（10.3 Rio）：`dcc32.exe` / `dcc64.exe` / `brcc32.exe`
- PHP 8.0+（openssl、pdo_mysql、curl、mbstring）
- MySQL 5.7+ / MariaDB 10.3+

资源文件由 `.rc` 用 `brcc32` 重新生成；`proj1/qsqtfg.res` 与 `proj10/qtzngj.res` 无对应 `.rc`，已入库，请勿删。

## ⚠️ 部署前必读

源码中的密钥与地址**已全部脱敏为占位值**，直接编译可以过，但功能不可用：

1. **公钥为空** → `EMBED_PUBKEY_B64` 在 3 个 `uCrypto.pas` 中均为空串，激活响应不验签（任何人可伪造激活）。上线前必须填入。
2. **IP 全是 127.0.0.1** → 授权网关、中转地址需改回真实地址。
3. **第三方 Key 为空** → VT / AI / 威胁情报 / cron_token 需自行申请填入。
4. **命令混淆密钥已换新** → 旧混淆脚本无法还原，需用新工具重新混淆。

详细步骤见 `开发文档/02-密钥与IP配置说明.md` 与 `开发文档/01-IP与网络配置说明书.md`。

## 密钥安全

- 私钥（`private.pem`）**只保存在 PHP 服务器**，绝不入库
- 本仓库 `.gitignore` 已排除 `*.pem` / `*.key` / `keys/` / `*.ini` / `*.log`
- 如发现密钥曾被提交，需轮换密钥并清理 Git 历史

## 许可

私有项目，未经授权请勿分发。
