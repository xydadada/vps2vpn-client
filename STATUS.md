# 当前状态（客户端）

更新时间：2026-11-29（最后核对的 commit：`vps2vpn` 头 `0923bf1`）。仓库：`xydadada/vps2vpn-client`，主分支 `vps2vpn`（上游 FlClash 的 `main` 不用来发布）。

远端在本机的 checkout 里叫 `private`，新克隆的仓库里叫 `origin`。

当前状态、待办和发版步骤只写在这里；规矩在 `AGENTS.md`，目标在服务端仓库的 `docs/goals.md`，做完的事和旧记录在 `HISTORY.md`。

**接手第一步**：先 `git log origin/vps2vpn` 和 `git ls-remote --heads origin`，和本页写的 commit、分支对一遍。对不上就说明本页过期了，先按仓库实际情况改本页，再干活。

## 1. 当前状态和待办（2026-11-29）

只读这一节就能接着做。

### 现在的状态

- **Latest 是 v1.0.34**：tag 指向 `33f3dfbd84d3a0d8c7ceb43d64016fb3f56ac122`（2026-11-28 转正）。构建 45991088384，verify 45990858662，e2e gate 45993180507（install、legend 从真实 v1.0.27、upgrade 从 v1.0.33 全绿），coexist 45993187304，harsh 45993194233。SHA256SUMS 对，exe 和 zip 的 `.sig` 用服务端 `clientsync.signature_ok` 验过，加载标志 19 个文件 0 问题。
- **测试服务器**：2026-11-28 先 `sudo vps2vpn backup`（`backups/vps2vpn-20261128.json`），再跑 `clientsync.sync`，客户端文件夹现在是 1.0.34，`setup.exe` 的 sha256 和发布一致（`74e50273…be6f`）。
- **1.0.35 的修复已经合进 `vps2vpn`，但还没发版**：2026-11-28 15:13（美东）`p1-1035` 快进合入，`vps2vpn` 头现在是 `0923bf1`。`pubspec.yaml` 仍是 1.0.34，没有 `chore: version 1.0.35`。合入后的 verify 结果这次没核对，发版前先看。
- 当前优先级（2026-11-29 定，见 `.agents/vps2vpn.md`）：**先把这批修复发成 1.0.35，再回到界面细节打磨**。外部审查只接 P1。

### 1.0.35 已合入的提交

rebase 之后 SHA 变了，关 issue 时用下表左列的新 SHA。

| 提交 | 原 SHA | 内容 | 对应 |
|---|---|---|---|
| `40c03d0` | `12de9cb6` | 安全模式构建跳过 runner 启动时清理残留代理（CMake 从 `DART_DEFINES` 读 `SAFE_MODE=true`） | #101，替代 #172 |
| `498ee3e` | `75b99893` | Test Lab 摘要和截屏标签里，XML 转义过的订阅链接也遮住；verify 的 dart job 跑 `.github/testlab/summary_test.py` | 替代 #157 |
| `5c07e5f` | `11bdc9a3` | 反馈里遮住带引号的密码、链接里的账号密码、Authorization 头 | 替代 #105 |
| `409d521` | `c05d39aa` | 坏掉的偏好设置只记 `FormatException(原因)`，不记内容 | 替代 #108 |
| `ca755a0` | `5a06f3c0` | MITM 资源下载失败的日志不写链接 | 替代 #135 |
| `863d39d` | `1bb6c9eb` | 出口 IP 探测拒绝更多保留 IPv6 段（3fff::/20、100::/64、100:0:0:1::/64、5f00::/16） | 替代 #90 |
| `332f259` | `a733b9a5` | Protobuf 长度接近 2^63 时当成二进制，不再崩 | 替代 #133 |
| `8e7b473` | `816dd9a7` | 所有 YAML 读取共用一个转换，超过 100 万个值或 256 层就拒绝（别名炸弹） | #137 |
| `1c09dbf` | `cc249bf5` | 备份超过恢复上限（2000 个文件或 256 MB）时不写，提示原因；新增文案 `backupTooLarge` | 替代 #109 |
| `0923bf1` | `2dcd54bd` | **P0**：点「安装」时在 isolate 里重读安装包和 `.sig`，对同一份字节算 SHA256 和大小再验 Ed25519；链接、文件夹、改过的文件都拒绝并删掉；`.sig` 先写 `.sig.part` 再改名 | 替代 #167；#168 的原生交接部分没做 |

另有 `wip-110-text-cap`（一个提交）：脚本、图标集、模块的文本下载限 32 MiB，超限报 `DownloadTooLargeException`。**没进 CI，没合**，对应 #110。

### 进行中的分支（开工先登记，收工更新）

规则：开一个新分支前，在这张表里加一行（分支、谁在做、对应 issue、状态）；合入或判定不用后改状态，并在第 3 节标「可以删」。不在表里的分支一律当作外部提交，先审再说，不直接合。

| 分支 | 谁在做 | 对应 | 状态 |
|---|---|---|---|
| `wip-110-text-cap` | 维护者 | #110 | 写好，没进 CI |
| 2026-11-28 新出现的约 50 个 `fix/*`、`ci/*`、`test/*`、`security/*`、`ui/*`、`docs/*` 分支（如 `fix/heartbeat-receipt`、`ci/require-source-verification-20261128`） | 未登记（多半是外部 AI） | 未知 | 没审。按下面「分拣全文」的优先级逐个核对，P1 以外的先不处理 |

### 接下来（按顺序）

1. 看 `vps2vpn` 头 `0923bf1` 的 verify 是否全绿（挂了先修）。`0923bf1` 只在失败时弹一个对话框，不改界面，不用截图。
2. 单独提交 `chore: version 1.0.35`；按第 2 节发：`vps2vpn.yaml` → `e2e.yaml`（gate 含 legend）→ `coexist.yaml` → `harsh.yaml` → 自己验 SHA256、`.sig`、加载标志 → 转 Latest → 改工作流默认 tag → 测试服务器先 backup 再 `clientsync.sync`（命令：`sudo PYTHONPATH=/usr/local/lib/vps2vpn/app /usr/bin/python3 -c "from vps2vpn import clientsync, db; print(clientsync.sync(db.settings()))"`）。测试服务器只能在用户电脑上操作（见 `AGENTS.md`）。
3. 关 PR 和 issue：#172 #157 #105 #108 #135 #90 #133 #109 #167 写明替代它的提交（用上表的新 SHA）后关闭；#101 #137 发版后关；#168 留着（原生交接边界）。没处理的不要关。
4. 剩下的待办按优先级见下面的「分拣全文」（P1 → P2 → P3）。P1 里还没做的：#92 + C10-01（崩溃后恢复系统代理快照，同时仍清掉指向本机死端口的残留代理）；B/C 包的心跳 `ok:true`、导入出错释放忙碌状态；#159 发布前源码校验和 `--enforce-lockfile`；#110（见上面的 wip 分支）；#158 分享链接；#91 #164/#174（安卓签名指纹）。2026-11-28 之后新增的 #173（只做调研）和 #175（failover 旧动作）还没看。
5. 1.0.35 发完后回到界面细节打磨（`.agents/vps2vpn.md`「怎么改界面」）。
6. 服务端审计带来的两项客户端工作，**等服务端那边做完再做**：R-13 的客户端部分（防抖、延迟切回、换服务器时提示），以及「显示的延迟不是 ping」的文案。
7. #150（私下报告漏洞）是仓库设置，由用户决定。#74、#75 来自外部贡献者，先核实再回复。

### 分拣全文（2026-11-27 外部审查，PR #89–#157、issue 和两个离线补丁包）

#### P1：1.0.35 必做（安全、隐私、发布可信）

| 来源 | 内容 | 处理 |
|---|---|---|
| #92 | Windows 崩溃后丢失连接前的 WinINet 快照 | 把快照持久化到磁盘，重启后按快照恢复。和 C10-01（清理死端口残留代理）合并考虑：没有快照时仍要清掉指向本机死端口的代理，不能直接变成 no-op（B/C 包的“无快照即不动”与此冲突，不照搬） |
| #101 | SAFE_MODE 下 runner 在 Flutter 初始化前就调用 `flclash_clear_stale_proxy` | `windows/runner/main.cpp` 的 `ClearStaleProxyInBackground()` 在安全模式下跳过 |
| B/C | 安装前复验：isolate 里流式 SHA256 加 Ed25519，拒绝符号链接和非普通文件 | 重写进 `update_file.dart`，点「安装」时再验一次磁盘上的字节。不动公钥和签名语句 |
| B/C | `.sig` 先写临时文件再改名 | 同上 |
| B/C | 心跳回复必须有 `ok:true` 和布尔 `revoked` | `devices.dart`，畸形 200 不再恢复设备 |
| B/C | 导入或剪贴板出错后释放忙碌状态，保留输入，不把含 token 的原始异常放到界面 | `clipboard_import.dart`、`panel.dart` |
| B/C | Windows/Android 发布先过源码校验；`pub get --enforce-lockfile` | workflow 修改 |
| #157 | Test Lab 诊断里对 XML 转义过的订阅链接也脱敏 | 必做（订阅链接不得进日志） |
| #105 #108 #135 | 反馈里遮住引号内的密码和认证头；坏配置内容不进日志；MITM 下载日志不写私有 URL | 隐私，重写并加测试 |
| #91 #90 #133 #137 #109 #110 | 分享链接不悄悄改 TLS 策略；探测排除非公网 IPv6；Protobuf 长度溢出；YAML 别名展开上限；备份恢复上限；脚本和图标下载限长 | 输入边界，逐个核对后重写 |

#### P2：简洁模式正确性（1.0.35 尽量做，做不完顺延）

- 设备和订阅：#104 #113 #114 #115 #116 #117 #98，以及 B/C 的“UUID 并发首次创建合并”“过期 scope 取消连接”。
- 诊断和反馈：#96 #97 #99 #118（长状态标签不出卡片，要先截图核对）。
- 生命周期：#102 #106 #131。#123（Android 生命周期串行化）风险大，需要真机，放到 Test Lab 配额恢复后再做。
- 界面：B/C 的“减少动态效果”和“大字号布局”。按现有外观改，要遵守帧预算并补截图，不重画首页。
- #93：macOS/Linux 断开时恢复连接前的设置。与 #92 同一类，等 #92 做完后再做。
- #130 #144 #149：迟到的写入覆盖新数据。核对后再定。

#### P3：上游高级模式、编辑器、文档（不阻塞 1.0.35）

#89 #94 #95 #107 #111 #112 #119 #120 #121 #124 #125 #132 #134 #136 #138–#143 #145–#147 #151–#153 #156；文档类 #100 #126 #127 #128 #148 #154 #155；issue #122 #129。
#152 改了 Test Lab driver 的权限，合并前要确认没有放宽到不需要的范围。

#### 不采纳

- B 包的 `tool/restore_source_assets.py` 和 `source_assets.json`：字体已经在仓库里，不需要。
- `SOURCE_REVIEW.md`、`docs/review-2026-11-26.md`：内容并进 STATUS，不另开文件。
- 发布前缀 `rs-` 和 `dev-`：先确认这些前缀真的存在再处理，不按包里的说法直接改。
- #150（私下报告漏洞的渠道）：交给用户决定。

### 其他待办

- **安卓正式 APK（暂停，2026-11-23 用户定）**：模拟器上连上 VPN 约 1 秒后整机冻住（排查记录在 `HISTORY.md`）。真机测试走 Firebase Test Lab，配额恢复后还欠一次真机运行。testlab 测试账号要在服务端开启，并更新 secret `TESTLAB_SUB_URL`（这个值不能出现在日志里）。真机全部通过之前，APK 不转正，服务端也先不配 `files.android`。
- **`users` 场景**：还剩「第二个账户有自己的端口」，看 `users.ps1` 的端口归属诊断结果再判断。
- **C-12**：macOS 网络监听和唤醒监听是桩实现。不发 macOS 版，暂缓。
- **功能计划**见 `ROADMAP.md`；界面打磨见 `DESIGN.md`。
- **清理**：删掉下面「旧分支」里标了可以删的分支；清掉不用的 arb 文案（`disclaimerAcknowledgeTitle`、`disclaimerAcknowledgeTip`）。

### 合并的规矩

- 一次合一个：分支上 `git fetch private && git rebase private/vps2vpn`，推分支（`--force-with-lease`），等分支 verify 绿，`git push private <分支>:vps2vpn` 快进，等 `vps2vpn` verify 绿再合下一个。
- 动到界面的改动要用 `screenshots.yaml` 拍改前改后（中英、深浅、宽、默认、最窄、legend 形状），外观以 1.0.27 为准（`.agents/vps2vpn.md`）。

## 2. 构建、签名、发布流程（Windows）

1. **改版本号**：`pubspec.yaml` 里 `version: 1.0.N+YYYYMMDDNN`，单独一个提交 `chore: version 1.0.N`。
2. **推送前**：`git fetch private`，确认 `private/vps2vpn` 没有别人新推的提交，再推。每次推送都会触发 `verify.yaml`（源码检查：analyze、全部测试、lint 测试，Linux 和 Windows 上的 Rust 测试）。**同一分支再推会取消正在跑的那次**，所以发布用的那次源码检查跑完之前不要往 `vps2vpn` 推。`vps2vpn.yaml`、`android.yaml`、`e2e.yaml`、`coexist.yaml` 都只能手动触发，推送不会取消它们。
3. **构建并发预发布**：
   ```
   gh workflow run vps2vpn.yaml --ref vps2vpn -f publish=true
   ```
   会生成预发布 `test-<版本>`（同名的 `test-*` 预发布会被这次替换掉；同名的不是预发布就停下，`v*` 正式版任何时候都不能删），带安装包、便携 zip、每个文件的 `.sig`、`SHA256SUMS.txt`。签名私钥只在 GitHub secret `UPDATE_SIGNING_KEY` 里用。构建日志里要看到 `Core controller patch applied and verified`（Mihomo 补丁，见 `HISTORY.md` 审计 C8-02）。
4. **独立校验**（下载到一个新的空目录，Python 一律用 `-I`）：
   - `sha256sum -c SHA256SUMS.txt`
   - 用服务端仓库的 `vps2vpn.clientsync.signature_ok(name, sha256, size, sig)` 逐个验 `.exe` / `.zip` 的 `.sig`，只读服务端代码，`python -I -B`。
   - `python -I -B tool/check_load_flags.py <便携 zip>`，要 0 个问题。
5. **安装器、legend 升级、应用内升级（`e2e.yaml`，最后的 gate）**：
   ```
   gh workflow run e2e.yaml --ref vps2vpn -f tag=test-<新版本>
   ```
   - `from` 默认 `latest`：从当前 Latest 走应用内更新升级到新版本。
   - `legend` 默认 `v1.0.27`：从真实的 v1.0.27 手动运行新安装包升级，订阅用 legend 形状的数据，并确认测试用的假发布永远不会被当成可安装的版本。用户还在用 1.0.27，这一项不能跳过。
   - `gate` 这个 job 要求 install（`e2e`）、`legend`、`upgrade` 三个都跑过并且成功。任何一个被跳过都算失败。gate 不绿不能转正。
   - 以前的升级测试（`-f from=v<上一版>`）现在就是这里的 `upgrade`。

6. **共存测试**（和 FlClash、Clash Verge 共存、接管、重启、TUN、两次同时启动、卸载）：
   ```
   gh workflow run coexist.yaml --ref vps2vpn -f tag=test-<新版本> -f rounds=3
   ```
   要求没有 FAIL（1.0.27 时 94 项）。之后再跑一遍 `harsh.yaml`（`gh workflow run harsh.yaml --ref vps2vpn -f tag=<tag>`，`scenarios` 留默认就是全部；各场景说明在 `HISTORY.md`）。
7. **转正**：gate 全绿、共存和 harsh 都通过后
   ```
   gh release edit test-<版本> --tag v<版本> --target <commit> --title v<版本> --prerelease=false --latest --notes-file <说明文件>
   ```
   说明写中英文两段，面向用户写，不写内部编号。转正后把 `e2e.yaml`、`coexist.yaml` 里 `tag` 的默认值改成新版本。
8. **告诉服务端**：版本号、commit、各次运行号，服务端会自己再验一次签名。

每次发布的检查清单：源码检查通过 → SHA256 对 → 所有 `.sig` 用服务端校验器验过 → 加载标志 0 问题 → 升级测试全过 → 共存测试全过（含 TUN）→ 发布资产里每个文件都有 `.sig`。

安装包不做代码签名（用户决定不买证书），只有更新签名 `.sig`。

## 3. 旧分支

1.0.34 的页面分支（2026-11-27）。每页截图由 `screenshots.yaml` 生成，审图要求见 `.agents/vps2vpn.md`。新开的分支登记在第 1 节的「进行中的分支」表里。2026-11-29 核对：除 `ui-home` 外，下表分支的头都已经是 `vps2vpn` 的祖先。

| 分支 | 内容 | 状态 |
|---|---|---|
| `ui-home` | 首页细节、速度曲线 | 已合入（rebase 后合的，分支头不是 `vps2vpn` 的祖先；删前确认没有遗漏的提交） |
| `ui-dialogs` | 对话框写明按钮的动作；错误提示放在页面标题下面；设备被移除后电源键变灰，提示「复制求助信息」 | 已合入 1.0.34，可以删 |
| `ui-nodes` | 节点卡片、倍率写法、分组超过两行改成横向滚动、英文节点名 | 已合入 1.0.34，可以删 |
| `ui-check` | 检测卡标题只写问题数，每个问题各占一行；结果胶囊用完整宽度 | 已合入 1.0.34，可以删 |
| `ui-settings` | 设置页：版本放到「关于」，二维码放进图标，一行一个图标 | 已合入 1.0.34，可以删 |
| `copy-fixes` | 剩下的文案：点击、「」引号 | 已合入 1.0.34，可以删 |
| `upgrade-legend` | `e2e.yaml` 的 gate、legend 升级测试、`test-*` 预发布的替换规则 | 已合入 1.0.34，可以删 |
| `p1-1035` | 1.0.35 的修复（第 1 节） | 已合入 `vps2vpn`，可以删 |

`audit-shots`、`design-tokens`，以及 `c17-pipe-acl`、`disclaimer-checkbox-wip`、`audit7`、`c32-autostart-hidden`、`cpr*`、`pr*` 这些旧分支，内容已经并入或者判定不用，可以删。`audit/*` 不要直接合。
