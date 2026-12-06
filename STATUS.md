# 当前状态（客户端）

更新时间：2026-12-06（最后核对的 commit：`vps2vpn` 头 `c1338a4d`）。仓库：`xydadada/vps2vpn-client`，主分支 `vps2vpn`（上游 FlClash 的 `main` 不用来发布）。

远端在本机的 checkout 里叫 `private`，新克隆的仓库里叫 `origin`。

当前状态和发版步骤只写在这里，待办在 GitHub issue 里；规矩在 `AGENTS.md`，目标在服务端仓库的 `docs/goals.md`，做完的事和旧记录在 `HISTORY.md`。

**接手第一步**：先 `git log origin/vps2vpn` 和 `git ls-remote --heads origin`，和本页写的 commit 对一遍，再看一眼开着的 issue 和 PR。对不上就说明本页过期了，先按仓库实际情况改本页，再干活。

## 1. 当前状态（2026-12-06 核对）

本节只写事实和指针；**待办全部在 GitHub issue 里**，这里不再抄一遍。两个 AI 同时在干活，怎么协作见 `AGENTS.md`「Several AIs at once」。

- **Latest 是 v1.0.37**（tag `f63606a1`，2026-12-03）。`vps2vpn` 上它之后有 28 个提交没发，其中包括迁移兼容 #365 #366（旧 `/sub/` 链接当 vps2vpn 处理、英文地名国旗、fallback 组的 UDP 限速检测、节点页按服务器收起、维护状态显示在服务器卡片上）。`pubspec.yaml` 是 `1.0.38+2026120601`（#360）；中英文发版说明在 `release-notes/v1.0.38.md`，构建和转正按第 2 节。
- **1.0.38 发版前要先做完**：#368（Windows TUN 检查写进 CI，替代 #335 之后要求的手测；不在开发者电脑上装发布版）、#367（`harsh.yaml` 的 `users` 场景经常失败）。让云端能转正、不靠用户电脑：#369（服务端对应 xydadada/vps2vpn#405）。
- **开着的 PR**：#350（深链接不重复导入，等用户打字说「合并」，别的 AI 不要合）、#357（dependabot）、#360（版本 1.0.38）、#361（自签名面板的订阅经钉证书的 HTTPS 导入，服务端契约见服务端 `docs/phase2-api.md`）、#362（智能线路换到别的服务器后留在那台，直到它也断）、#363（Windows 性能：首页不再每秒重建、守护不再起子进程）、#174（安卓签名指纹，安卓暂停，按 xydadada/vps2vpn#406 关掉）。
- **开着的 issue**：#367 #368 #369；#206（剩下的只有结构化测速结果）；#173（只做调研）。
- 当前优先级（服务端 `docs/goals.md`）：2026-12-04 用户说客户端「就这样吧」，**不主动加新功能**，只修 bug 和发版。用户 12-05 迁到 vps2vpn 的旧系统还有人用旧订阅，客户端要兼容（服务端 #402 的验收里有客户端这一项）。
- **安卓 APK**：仍暂停（2026-11-23 用户定），记录在 `HISTORY.md`。
- 以前的状态、1.0.35 提交表、2026-11-27 外部审查分拣全文、分支清单：2026-12-06 移到 `HISTORY.md` 最后一节。还有效的条目要先开成 issue 再做。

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
   - `tun`：在 Windows runner 上开 TUN（Helper 以 SYSTEM 运行 Core，不设代理的请求经 vps2vpn 出去），并验证特权 Core 拒绝不在它旁边的伪造 IPC 宿主（#368，取代 #335 之后要求的手测）。
   - `gate` 这个 job 要求 install（`e2e`）、`legend`、`upgrade`、`tun` 四个都跑过并且成功。任何一个被跳过都算失败。gate 不绿不能转正。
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

## 3. 分支

不再手写分支表（2026-12-06）：每个分支都要有 PR，没有 PR、3 天没动的分支当作废弃。已经合进 `vps2vpn` 的旧分支统一清理，见 xydadada/vps2vpn#406。以前的分支表在 `HISTORY.md` 最后一节。
