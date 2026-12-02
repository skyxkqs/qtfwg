# 如何把本项目上传到 GitHub

> 面向：第一次用 Git / GitHub 的人
> 当前状态：本地已 `git init` 完成，`.gitignore` 与 `README.md` 已就绪，**还没提交、没推送**。

---

## 零、先理解三件事

GitHub 仓库 = **本地 Git 仓库** + **远程托管**。

```
你电脑的文件夹          本地 Git 仓库              GitHub
E:\擎天反挂项目代码  →  .git（记录历史）  →  github.com/你/仓库名
```

三个命令做完 90% 的事：

| 命令 | 作用 | 类比 |
|---|---|---|
| `git add` | 把改动放进暂存区 | 把文件放进待寄的箱子 |
| `git commit` | 在本地生成一个版本快照 | 给箱子贴上封条、编号 |
| `git push` | 把本地快照传到 GitHub | 把箱子寄出去 |

---

## 一、准备 GitHub 账号与仓库

### 1.1 注册

https://github.com/signup

### 1.2 新建仓库

1. 右上角 `+` → **New repository**
2. 填写：
   - **Repository name**：如 `qishi-anticheat`（只能英文、数字、`-`、`_`）
   - **Description**：项目简述（可留空）
   - **Private** ← **强烈建议选私有**（见第四节说明）
3. **不要勾选** 下面三项：
   - ❌ Add a README file
   - ❌ Add .gitignore
   - ❌ Choose a license

   > 因为本地已有这些文件，勾了会造成冲突。

4. 点 **Create repository**
5. 创建后页面会显示仓库地址，形如：
   ```
   https://github.com/你的用户名/qishi-anticheat.git
   ```
   这个地址后面要用。

---

## 二、配置 Git 身份（只需一次）

Git 每次提交都要记录「谁提交的」。用你 GitHub 账号绑定的邮箱最规范。

```bash
# 在 E:\擎天反挂项目代码 下执行（全局配置，只做一次）
git config --global user.name "你的GitHub用户名"
git config --global user.email "你的GitHub邮箱"
```

验证：

```bash
git config --global --list
```

> **邮箱必须与 GitHub 账号一致**，否则 GitHub 上不显示你的头像和贡献记录。
> 不想暴露真实邮箱？GitHub 提供隐私邮箱：设置 → Emails → 勾选 "Keep my email addresses private"，会给你一个 `xxx@users.noreply.github.com` 地址，用它即可。

---

## 三、认证方式（决定 push 能不能成功）

GitHub 从 2021 年起**不再接受账号密码**。三种方式，按推荐排序：

### 方式 A：Personal Access Token（最简单，推荐新手）

1. GitHub → 右上角头像 → **Settings**
2. 左侧最下 → **Developer settings**
3. **Personal access tokens** → **Tokens (classic)** → **Generate new token (classic)**
4. 填写：
   - Note：`本地推送用`
   - Expiration：90 天（或按需）
   - Scopes：勾选 **`repo`**（全选 repo 下的子项）
5. **Generate token** → 复制生成的 `ghp_xxxxxxx`

> ⚠ 这个 token **只显示一次**，关掉页面就再也看不到。立即保存到密码管理器。

**push 时怎么用**：
```
Username: 你的GitHub用户名
Password: 粘贴刚才的 ghp_xxxxxxx   ← 不是账号密码！
```

**不想每次输入**（Windows）：
```bash
git config --global credential.helper manager
```
第一次输入后由 Windows 凭据管理器记住。

### 方式 B：SSH Key（一次配置永久免密）

```bash
# 1. 生成密钥（一路回车即可）
ssh-keygen -t ed25519 -C "你的GitHub邮箱"

# 2. 查看公钥并复制全部内容
cat ~/.ssh/id_ed25519.pub

# 3. GitHub → Settings → SSH and GPG keys → New SSH key
#    粘贴上面的内容 → Add SSH key

# 4. 测试
ssh -T git@github.com
# 出现 "Hi 用户名! You've successfully authenticated" 即成功
```

用 SSH 时仓库地址要换成：
```
git@github.com:你的用户名/仓库名.git
```

### 方式 C：GitHub Desktop（纯图形界面）

不想碰命令行就装 https://desktop.github.com/ ，登录后 `File → Add local repository` 指向本项目目录即可。

---

## 四、上传（核心步骤）

### 4.1 先确认要传什么

在项目目录执行：

```bash
cd /e/擎天反挂项目代码

# 看当前状态
git status

# 预览「会被加入」的文件（重要！先看再提交）
git add -A --dry-run
```

**检查清单**——出现以下内容立刻停止：

- [ ] 有 `*.pem` / `*.key` / `private.pem`
- [ ] 有 `*.exe` / `*.dll` / `*.dcu`
- [ ] 有 `data/` 下的运行期文件
- [ ] 有 `*.ini`（可能含真实网关地址）
- [ ] 有 `*.log`

本项目的 `.gitignore` 已排除这些。若仍出现，说明 `.gitignore` 规则没覆盖到，需要补充。

### 4.2 提交

```bash
# 1. 加入暂存区
git add -A

# 2. 确认暂存内容
git status

# 3. 提交（引号内是提交说明）
git commit -m "初始提交：源码 + 开发文档（密钥与IP已脱敏）"
```

提交成功后，`git log` 能看到一条记录。

### 4.3 关联远程仓库

```bash
# 把 HTTPS 地址换成你自己的
git remote add origin https://github.com/你的用户名/仓库名.git

# 确认绑定成功
git remote -v
```

### 4.4 推送

```bash
# 把本地 master/main 推到远程，并建立追踪关系
git branch -M main
git push -u origin main
```

- `git branch -M main`：把默认分支改名为 `main`（GitHub 现在的约定）
- `-u`：建立追踪，以后直接 `git push` 即可

**首次 push 会要求认证**，按第三节填 token 或走 SSH。

成功后会输出：
```
 * [new branch]      main -> main
branch 'main' set up to track 'origin/main'.
```

刷新 GitHub 页面就能看到文件了。

---

## 五、之后怎么用

### 改了代码想更新

```bash
git status                  # 看改了什么
git add -A                  # 或 git add 具体文件
git commit -m "修复：xxx"    # 写清楚改了什么
git push                    # 传到 GitHub
```

### 只传部分文件

```bash
git add proj1-完整M2插件/uAuthCore.pas proj2-混淆工具/MainUnit.pas
git commit -m "同步 proj1/proj2 命令混淆密钥"
git push
```

### 从 GitHub 拉取别人的改动

```bash
git pull
```

### 提交说明怎么写

```
<类型>: <简短描述>

类型可选：
  feat     新功能
  fix      修复
  docs     文档
  refactor 重构
  chore    杂项（改配置、删文件）
```

例：`fix: proj1 三线路地址改为 127.0.0.1 占位`

---

## 六、必须注意的安全问题

### 6.1 为什么建议选 Private

本项目包含反作弊与授权体系的完整实现。**公开仓库等于把设计思路、协议格式、防护逻辑全部送人**，即使密钥已脱敏，攻击者仍可据此寻找绕过点。

> 如果确实要开源，至少先做：移除 `proj6` 的判定逻辑细节、移除 `proj4` 的完整后台实现、脱敏所有版本号与接口路径。

### 6.2 密钥一旦推上去就收不回来了

Git 记录的是历史。就算你后来 `git rm` 了密钥文件再提交一次，**旧的那次提交里仍然完整保存着密钥**，任何人 `git log` 都能翻出来。

处理流程（如果已经误推）：

```bash
# 1. 立即轮换密钥（最重要！先止血）
#    - 重新生成 RSA 密钥对
#    - 重新申请 VT / AI / 威胁情报 key

# 2. 从历史中彻底清除（需要 git-filter-repo）
pip install git-filter-repo
git filter-repo --path keys/ --path '*.pem' --invert-paths

# 3. 强制推送
git push --force --all
```

> 第 2 步会重写全部历史，团队协作时务必先通知所有人重新克隆。

### 6.3 本项目的敏感点清单

| 文件/目录 | 风险 | `.gitignore` 是否已排除 |
|---|---|---|
| `proj4/qishi_gateway/keys/` | 私钥 | ✅ |
| `proj4/config.php` | 数据库密码 | ✅ 已确认为占位值 `your_password` |
| `proj6/gateway/data/` | 网关令牌 | ✅ |
| `proj11/RelayGateway.ini` | 真实网关地址 | ✅ |
| `proj6/*/AntiCheatService.ini` | 真实网关地址 | ✅ |
| `proj1/uCrypto.pas` | 公钥 | ⚠ 已清空为空串 ✅ |
| `proj4/admin/ai_config.php` | 第三方 key | ⚠ 已清空 ✅ |

> **`config.php` 已核查**：`DB_PASS` 当前为占位值 `your_password`，可安全上传。若你部署时改成了真实密码，**上传前务必改回占位值**。

---

## 七、常见问题

**Q：`git push` 报 `Authentication failed`**
A：用了账号密码。改用 Personal Access Token（第三节方式 A）。

**Q：报 `remote origin already exists`**
A：已经绑过远程。改地址用：
```bash
git remote set-url origin https://github.com/新地址.git
```

**Q：报 `failed to push some refs / Updates were rejected`**
A：远程有本地没有的提交（通常是建仓库时勾了 README）。解决：
```bash
git pull --rebase origin main
git push
```

**Q：中文文件名显示成乱码**
A：设一下编码：
```bash
git config --global core.quotepath false
```
项目里的中文目录名本身是正常的，只是 `git status` 显示转义。

**Q：想看某个文件改了什么**
```bash
git log -p -- 路径/文件.pas
```

**Q：上传后文件大小超限**
A：GitHub 单文件上限 100MB，仓库建议 <1GB。本项目约 5MB，没问题。若以后有大的 `.res` 或视频，用 Git LFS：
```bash
git lfs install
git lfs track "*.vsf"
```

**Q：想撤销还没提交的改动**
```bash
git checkout -- 文件名      # 撤销单个文件
git restore .               # 撤销全部（不可恢复！）
```

**Q：误 `git add` 了不该传的文件**
```bash
git reset HEAD 文件路径     # 移出暂存区，文件本身不删
```

---

## 八、本项目的推荐操作顺序

```bash
# 0. 打开终端进目录
cd /e/擎天反挂项目代码

# 1. 配置身份（只做一次）
git config --global user.name  "你的用户名"
git config --global user.email "你的邮箱"

# 2. 确认 .gitignore 生效
git add -A --dry-run | grep -iE "\.pem|\.key|\.exe|\.dll|\.dcu"
# 期望：无输出

# 3. 人工检查 config.php 的数据库密码
#    打开 proj4-PHP网关/qishi_gateway/config.php，确认 DB_PASS 是占位值

# 4. 提交
git add -A
git commit -m "初始提交：源码 + 开发文档（密钥与IP已脱敏）"

# 5. 关联远程
git remote add origin https://github.com/你的用户名/仓库名.git

# 6. 推送
git branch -M main
git push -u origin main
```

---

## 九、参考

- Git 官方文档：https://git-scm.com/book/zh/v2
- GitHub 快速入门：https://docs.github.com/zh/get-started/quickstart
- Token 创建：https://github.com/settings/tokens
- `.gitignore` 规则语法：https://git-scm.com/docs/gitignore
