# 当前状态（客户端）

更新时间：2026-12-06（最后核对的 commit：`vps2vpn` 头 `53233a24`）。仓库：`xydadada/vps2vpn-client`，主分支 `vps2vpn`（上游 FlClash 的 `main` 不用来发布）。

远端在本机的 checkout 里叫 `private`，新克隆的仓库里叫 `origin`。

当前状态、待办和发版步骤只写在这里；规矩在 `AGENTS.md`，目标在服务端仓库的 `docs/goals.md`，做完的事和旧记录在 `HISTORY.md`。

**接手第一步**：先 `git log origin/vps2vpn` 和 `git ls-remote --heads origin`，和本页写的 commit、分支对一遍。对不上就说明本页过期了，先按仓库实际情况改本页，再干活。

## 1. 当前状态和待办（2026-12-06 核对）

只读这一节就能接着做。

### 现在的状态

- **Latest 是 v1.0.37**：tag 指向 `f63606a1`（2026-12-03 发布）。内容是 PR #285 #304 #305 #306 #308 #318 #319 #321（首启导入等 Core 初始化、#307 Windows DNS 与 home 锚定、#195 TUIC、#227 网络重置、反馈已读回执）。检查：构建 46877398196、e2e 47007710966、coexist 47007716445、harsh 47007722059 全绿，只有 users 一项失败；它在 47011617443 复测通过，v1.0.36 的对照 47011620227 也同样失败，判断为 CI 环境偶发。`e2e.yaml`、`coexist.yaml`、`harsh.yaml` 的默认 tag 已改成 v1.0.37。上一版 v1.0.36（`1a74a60a`）。
- **v1.0.37 之后还没发版的提交**（2026-12-06）：`vps2vpn` 上 v1.0.37 之后有 18 个提交（#320 #323 #325/#326 #327 #328 #331 #333 #329/#332 #335 #173/#336 #334 #337 #343 #344 #347 #348 #349 #351），`pubspec.yaml` 仍是 `1.0.37+2026120201`。下一版按第 2 节走。
- **开着的 PR**（2026-12-06）：#174（安卓发布签名指纹，外部）、#350（深链接不重复导入）、#352（CI：Dart 格式、覆盖率下限、脚本源码校验，草稿）。
- **测试服务器**：1.0.35 发版后客户端文件夹有没有用 `clientsync.sync` 同步过，这一页还没核对。下一次动它之前先在用户电脑上确认。
- 当前优先级（2026-11-29 定，见服务端 `docs/goals.md`）：1.0.35 已发，**回到 1.0.27 外观下的细节打磨**（`DESIGN.md`）。外部审查只接 P1。

- #276 #278 #279 已在 1.0.36 里。下面 P1 里有些项可能已经被它们做掉，动手前先看这几个 PR。

### 1.0.35 的提交

关 issue 时用下表左列的 SHA。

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

#110（脚本、图标集、模块的文本下载限长）已由 `dc928e5d` 用 `ResourceTooLargeException` 做完并关闭；旧的 `wip-110-text-cap` 分支被它取代，不再合，可以删。

### 进行中的分支（开工先登记，收工更新）

规则：开一个新分支前，在这张表里加一行（分支、谁在做、对应 issue、状态）；合入或判定不用后改状态，并在第 3 节标「可以删」。不在表里的分支一律当作外部提交，先审再说，不直接合。

| 分支 | 谁在做 | 对应 | 状态 |
|---|---|---|---|
| `claude/project-thread-z5ha00` | 维护者 | PR #350 | 深链接不重复导入，PR 开着 |
| `claude/project-thread-urc2p4` | 维护者 | PR #352 | verify 加覆盖率下限、脚本 lint、原生构建缓存；dependabot；PR 合入后可以删 |
| `ci/android-signer-identity-20261128` | 外部 AI | PR #174 | 安卓签名指纹，没审完；安卓 APK 暂停期间不急 |
| `claude/project-thread-0o52at` | 维护者 | 分支清理 | 2026-12-06 核对分支、更新本页；PR 合入后可以删 |
| `claude/project-thread-hxuhfr` | 维护者 | PR #353 | Windows 兼容：安装包放行 Windows 11 on Arm、Windows 10 以下拒装；现代待机唤醒后重置网络；PR 合入后可以删 |
| `claude/project-thread-kd68f1` | 维护者 | 界面流程 | PR #354（文案）已合入；第二轮：本地文件导入的忙碌状态和跳转、有订阅但没节点时的提示；PR 合入后可以删 |
| `claude/project-thread-cfbn4v` | 维护者 | PR #356 | #302 #303 #296 R-13：配置重载后旧连接的线路清理、不同域名不并成一台服务器、服务器之间只做故障转移、补齐 AI 域名；PR 合入后可以删 |
| `claude/project-thread-v7bbln` | 维护者 | PR #365 | 迁移兼容（旧 `/sub/` 链接、英文地名国旗、fallback 组 UDP 限速检测、节点页按服务器收起）已合入，可以删 |
| `claude/node-status-group-17965243247433` | 维护者 | 节点状态 | 服务器组卡片也显示维护/拥挤（#365 收起线路后的跟进）；PR 合入后可以删 |

2026-12-06 分支核对（`git cherry` 加 PR 状态）：约 140 个分支内容已经全部在 `vps2vpn` 里（头是祖先、每个提交都有等价补丁、或 squash 合入的 PR 头就是分支头），清单和 SHA 在项目文件 `branch-cleanup/` 里，等维护者执行删除。剩下的约 60 个有 `vps2vpn` 里没有的提交，见第 3 节，不直接删。

### 接下来（按顺序）

1. 关 PR 和 issue（另一个审 PR 的线程可能已经关了一部分，先看 GitHub）：#172 #157 #105 #108 #135 #90 #133 #109 #167 #101 #137 写明对应的提交后关闭；#168 留着（原生交接边界）。没处理的不要关。
2. 测试服务器：确认客户端文件夹是 1.0.35（先 backup 再 `clientsync.sync`，命令：`sudo PYTHONPATH=/usr/local/lib/vps2vpn/app /usr/bin/python3 -c "from vps2vpn import clientsync, db; print(clientsync.sync(db.settings()))"`）。只能在用户电脑上做。
3. 回到界面细节打磨（`DESIGN.md`、`.agents/vps2vpn.md`「怎么改界面」）。
4. 剩下的待办按优先级见下面的「分拣全文」（P1 → P2 → P3）。心跳 `ok:true`（`devices.dart`）和导入出错释放忙碌状态（#171 #214）已做。P1 里还没做的：#92 + C10-01（崩溃后恢复系统代理快照，同时仍清掉指向本机死端口的残留代理）；#159 发布前源码校验和 `--enforce-lockfile`；#158 分享链接；#91 #164/#174（安卓签名指纹）。2026-11-28 之后新增的 #173（只做调研）和 #175（failover 旧动作）还没看。
5. 服务端审计带来的两项客户端工作，**等服务端那边做完再做**：R-13 的客户端部分（防抖、延迟切回、换服务器时提示），以及「显示的延迟不是 ping」的文案。
6. #150（私下报告漏洞）是仓库设置，由用户决定。#74、#75 来自外部贡献者，先核实再回复。

### 分拣全文（2026-11-27 外部审查，PR #89–#157、issue 和两个离线补丁包）

#### P1：必做（安全、隐私、发布可信），1.0.35 已做完其中一部分（见上表）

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

#### P2：简洁模式正确性

- 设备和订阅：#104 #113 #114 #115 #116 #117 #98，以及 B/C 的“UUID 并发首次创建合并”“过期 scope 取消连接”。
- 诊断和反馈：#96 #97 #99 #118（长状态标签不出卡片，要先截图核对）。
- 生命周期：#102 #106 #131。#123（Android 生命周期串行化）风险大，需要真机，放到 Test Lab 配额恢复后再做。
- 界面：B/C 的“减少动态效果”和“大字号布局”。按现有外观改，要遵守帧预算并补截图，不重画首页。
- #93：macOS/Linux 断开时恢复连接前的设置。与 #92 同一类，等 #92 做完后再做。
- #130 #144 #149：迟到的写入覆盖新数据。核对后再定。

#### P3：上游高级模式、编辑器、文档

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
2. **推送前**：`git fetch private`，确认 `private/vps2vpn` 没有别人新推的提交，再推。每次推送都会触发 `verify.yaml`（源码检查：analyze、全部测试和覆盖率下限、lint 测试，Linux 和 Windows 上的 Rust 测试，脚本的 shellcheck、ruff 和钩子测试）。其他分支再推会取消正在跑的那次；`vps2vpn` 上正在跑的那次会跑完，中间排队的只留最新一次（2026-12-06 起，以前连续合并会让 `vps2vpn` 一直跑不完）。`vps2vpn.yaml`、`android.yaml`、`e2e.yaml`、`coexist.yaml` 都只能手动触发，推送不会取消它们。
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

2026-12-06 核对。1.0.34 的页面分支（`ui-*`、`copy-fixes`、`upgrade-legend`、`p1-1035`）、`audit-shots`、`c17-pipe-acl`、`audit7`、`c32-autostart-hidden`，以及合入过的 `claude/*`、`fix/*`、`test/*`、`ui/*`，内容都已经在 `vps2vpn` 里，可以删，清单在项目文件 `branch-cleanup/`。

下面这些分支还有 `vps2vpn` 里没有的提交，不直接删也不直接合：

| 分支 | 情况 | 建议 |
|---|---|---|
| `wip-110-text-cap` | 被 `dc928e5d`（#110）取代 | 可以删 |
| `fix/heartbeat-receipt` | 三个提交：#110 的旧版、心跳回执、导入失败释放按钮；心跳 `ok:true` 已在 `devices.dart`，导入部分对应的 #171 #214 已关 | 可以删 |
| `audit/2026112*-*`（约 35 个）、`audit/2026-11-2*`、`audit/v1.0.3-*`、`audit/v1.0.4-*` 等 | 外部审查 PR，审完后由维护者重写合入或判定不用，PR 都已关闭 | 判定不用，可以删；`audit/*` 不要直接合 |
| `fix/account-dialog-target-20261128`（#182）、`fix/import-operation-receipts`（#235）、`docs/handoff-baseline-status`（#271）、`ext/2026-11-30-smart-pass-rule`（#286） | PR 关闭没合 | 判定不用，可以删 |
| `testlab-thirdparty` | 13 个提交：Test Lab 上跑 Hiddify、Karing（服务端 C-5），没有 PR | 安卓暂停期间保留 |
| `disclaimer-checkbox-wip`、`design-tokens` | 2026-11-29 已判定并入或不用 | 可以删 |
