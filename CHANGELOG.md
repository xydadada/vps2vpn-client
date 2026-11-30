# Changelog

## vps2vpn releases

Copied from the GitHub Release notes of each published version. Upstream FlClash history follows below.

### v1.0.36 (2026-11-30)

1.0.36 是一次安全和稳定性更新，界面基本不变。
- 安装更新时，安装包从核对签名到启动全程被锁住，别的程序没法在中间替换或改动它。
- 日志、诊断和反馈里记得更少：核心通信日志只记元数据，事件和连接诊断里的链接、账号和密码会被遮住。
- 核心崩溃后在限定次数内自动恢复；选择退出后不再继续启动。
- 分享链接保留 TLS 和账号信息；会丢信息的 XHTTP 链接会被拒绝。
- 节点状态、AI 检测结果、未读回复只属于当前订阅，切换订阅后不会串到别的订阅。
- 一批稳定性修复：恢复备份失败时保留回滚文件，下载的脚本和图标有大小上限，配置里不合法的端口会被拒绝，大字体下提示仍然看得清。

1.0.36 is a security and stability update; the look stays the same.
- When an update is installed, the installer is held from its signature check until it starts, so nothing else can swap or change it in between.
- Logs, diagnostics and feedback record less: core traffic logs keep only metadata, and links, account names and passwords in events and connection diagnostics are masked.
- After a core crash the app recovers on its own within a limited number of tries, and it stops starting up once you choose to quit.
- Share links keep their TLS and account details; XHTTP links that would lose information are refused.
- Node status, AI check results and unread replies belong to the current subscription and no longer carry over when you switch.
- Stability fixes: a failed restore keeps its rollback files, downloaded scripts and icons have a size limit, invalid ports in a config are refused, and notices stay readable with large text.

### v1.0.35 (2026-11-29)

1.0.35 是一次安全和隐私更新，界面不变。
- 安装更新前会再核对一次安装包和签名，被改过、不是普通文件的安装包会被拒绝。
- 一键反馈、日志里不再出现密码、带账号密码的链接和认证信息；坏掉的设置、下载失败的资源也不会把内容或链接写进日志。
- 拒绝异常的配置文件（例如层层展开的超大 YAML）和异常数据，避免卡死或崩溃。
- 备份大到恢复不了时不再写出，并提示原因。
- 出口 IP 检测排除更多非公网 IPv6 地址。

1.0.35 is a security and privacy update; the look does not change.
- Before installing an update, the installer and its signature are checked once more; a changed file or anything that is not a plain file is refused.
- Feedback and logs no longer contain passwords, links with credentials or auth headers; a damaged setting or a failed download no longer writes its contents or link to the log.
- Malformed config files (such as a YAML whose aliases expand without end) and malformed data are refused instead of hanging or crashing.
- A backup too large to restore is not written, and the app says why.
- The exit-IP check skips more non-public IPv6 ranges.

### v1.0.34 (2026-11-27)

#### 中文

- 节点页：节点名完整显示，正在使用的节点有标记，可以用小菜单排序；倍率写成「5×」；分组太多时改成一行横向滚动；英文界面下节点名和分组名显示英文。
- 对话框和提示：每个按钮写明点了会做什么；提示条放在页面标题下面，可以点「×」关掉；本机被移出账号后，连接按钮变灰，并提示「复制求助信息」。
- 检测页：标题直接写有几个问题，每个问题单独一行；网站测速和服务检测的数值对齐。
- 设置页：版本号放到「关于」里，二维码收进图标里，一行一个图标。
- 文案统一：桌面端统一写「点击」，按钮名用「」括起来，同一个意思只用一个词。
- 从 1.0.27 升级时，保留你之前对「接管其他代理软件」的选择。

#### English

- Nodes: names show in full, the node in use is marked, and a small menu sorts the list; rates read "5×"; many groups scroll as one row; in English, node and group names are in English.
- Dialogs and notices: every button says what it does; notices sit under the page title and close with "×"; when this device is removed from the account, Connect is greyed out and the notice offers to copy a note for the account owner.
- Check: the heading gives the number of issues and lists each on its own line; site and service results line up.
- Settings: the version moved under About, the QR code sits behind an icon, and each row has one icon.
- Wording: one word per idea throughout, "click" on a computer, and button names in quotes.
- Updating from 1.0.27 keeps your earlier choice about taking over other proxy apps.

### v1.0.33 (2026-11-25)

#### 中文

- 首页标题不再来回跳：智能线路刚连上、还在挑线路的那几秒，标题保持显示上一个出口国家，不会在国家和线路名之间闪；真的换到另一个国家时立刻显示新国家。
- 窄窗口下，页面最底下的内容不再被浮动的底部导航栏挡住。
- 标题栏和页面背景连成一片；宽窗口下，左侧边栏的磨砂玻璃一直延伸到窗口顶边。

#### English

- The Home title no longer flickers: while the smart line settles in its first seconds, the title keeps the last exit country instead of jumping between the country and the line's name, and a real switch to another country shows at once.
- In a narrow window, the bottom of each page is no longer hidden behind the floating tab bar.
- The title bar now blends into the page background, and in a wide window the sidebar's frosted glass reaches the top edge of the window.

### v1.0.32 (2026-11-25)

修复 1.0.31 页面背景满是雪花噪点的问题（背景颗粒改回原本的淡淡一层）。以下是 1.0.31 带来的改动：智能线路默认只在 1 倍及以下计费的节点里挑，低倍率都连不上才用高倍率并在首页写明；服务器维护或拥挤时自动避开，节点列表标出"维护中""拥挤"；服务端改了订阅（端口、服务器、规则）会立刻自动更新；账户卡显示按面板时区算的到期日和流量重置日；线路没响应时先查本机：没联网或需要登录网页（酒店、机场 Wi‑Fi）会直接说明；新增「反馈问题」，检测结果和日志打码后发给管理员，断网时先保存、联网后自动发；新增「设备管理」，可查看和移除用这个账号的设备，或一键踢掉其他所有设备并换新链接；第一次连接前会先问要不要关闭其他代理软件；更新从 GitHub 检查和下载；虚拟网卡模式要等网页真正能打开才显示已连接；节点显示国旗和计费倍率，可单独重测；新增主题色、网络诊断和出口检测。

Fixes the page background of 1.0.31, which was covered in static; the grain is back to the faint film it was meant to be. Everything 1.0.31 brought: The smart line now picks among nodes billed at 1x or less and uses dearer ones only when none answers, saying so on Home. Servers under maintenance or crowded are avoided and marked in the node list. A subscription the server changed (ports, servers, rules) is fetched at once. The account card shows the expiry and data-reset days as the panel counts them. When the line stops answering, the app first checks this computer: no network, or a Wi-Fi login page, is said plainly. New: Feedback sends a note with the masked check results and log to the admin, saved and sent later when offline. New: Devices lists the devices on the account, removes one, or signs out every other device by moving to a new link. The first connect asks before closing other proxy apps. Updates are checked and fetched from GitHub. TUN mode says connected only once a page loads. Nodes show flags and billing rates and can be retested one at a time. Adds theme colours, a step-by-step network check and an exit report.

### v1.0.28 (2026-11-23)

Pre-release for the automated installer check. Not for users.

### v1.0.27 (2026-11-23)

**修复**

- 系统代理：断开或退出时，把系统代理还给原来的设置（比如公司代理、或者另一个代理软件正在用的代理），不再一律改成"不用代理"。原来的代理已经不在运行时，仍改回直连，不会指向一个打不开的地址。连接期间别人改过的设置不去动它。
- 连接中如果后台核心意外退出，应用会在约 2 秒后自动把它拉起来并恢复连接，不用再手动点"连接"（5 分钟内最多自动恢复 3 次，反复崩溃时就停下，不会一直重启）。

`*.sig`：安装包的更新签名。

---

**Fixes**

- System proxy: disconnecting or quitting now gives the system proxy back to what it was before (a company proxy, or another proxy app that is still running) instead of always switching it to "no proxy". A local proxy that is no longer running is still replaced with direct, and a setting someone changed while connected is left alone.
- If the background core stops unexpectedly while connected, the app starts it again after about 2 seconds and reconnects, without a click (at most 3 times in 5 minutes, so a core that keeps crashing stays down).

`*.sig`: update signatures for the installers.

### v1.0.26 (2026-11-23)

**修复**

- "智能线路"现在按订阅给出的线路顺序来：面板打开"TCP 优先"时，先用 Reality 线路，不再总是先用 Hysteria2/TUIC。
- 自动更新：直连和改走代理的两次下载之间不会再插进另一个下载；链接或文件名不对时直接放弃，不会白白再试一次。
- 安卓：开关 VPN 的几个步骤一次只做一件，快速开关时不会再出现"VPN 开着但代理没在跑"这类状态错乱。
- Linux：在桌面设置里关掉开机自启后，应用里的"开机自启"开关会正确显示为关闭。

**安全**

- Windows：后台服务核对连接方身份时，确认的一定是发起连接的那个进程，不会被刚好拿到同一个进程号的其他程序冒充。
- Windows：如果无法给本地通信管道设置"只允许本人和系统账户"的权限，应用会拒绝创建这个管道，而不是退回默认权限。

`*.sig`：安装包的更新签名。

---

**Fixes**

- The smart line follows the line order the subscription gives: with "TCP first" on in the panel, Reality lines are tried first instead of always Hysteria2/TUIC.
- Updates: no other download can slip in between the direct try and the retry through the proxy, and a bad link or file name is not retried.
- Android: the steps that turn the VPN on and off run one at a time, so toggling quickly no longer leaves the VPN on with the proxy stopped, or the other way round.
- Linux: after autostart is turned off in the desktop's settings, "Launch at startup" in the app shows it as off.

**Security**

- Windows: the background service checks the account of the very process that made the connection, so a program that happens to get the same process ID cannot pass for it.
- Windows: if the local pipe cannot be limited to you and the system account, the app does not create it, rather than falling back to the default permissions.

`*.sig`: update signatures for the installers.

### v1.0.25 (2026-11-23)

**修复**

- 连接时自动接管里的"清理失效的系统代理"在 Windows 上一直没有生效（每次都静默失败），现在可以正常清理。
- 订阅里的到期时间如果异常大，总览页和设置页不会再崩溃。
- 有额度上限、但额度全部分给了下级的账号，总览页会显示剩余 0 B，不再把这张卡片藏起来。
- 自动更新：直连下载失败时，会在已连接的情况下改走本机代理再试一次，面板只能通过 VPN 访问时也能更新。签名不对的安装包仍然直接拒绝。
- 流量用完被降速的账号，设置页的账号卡片显示黄色"已降速"和当前限速，不再显示绿色"正常"。
- 安卓上不再显示只对电脑有用的开关（自动接管、开机自启、终端代理、关闭窗口时留在托盘）。

`*.sig`：安装包的更新签名。

---

**Fixes**

- "Clear stale proxies", part of Take over on Connect, never worked on Windows (it failed silently every time); it now clears them.
- An out-of-range expiry date in the subscription no longer crashes the overview and Settings.
- A capped plan whose data has all been shared out shows 0 B left on the overview, instead of hiding the tile.
- Updates: when the direct download fails while connected, it is tried again through the local proxy, so the app can update when the panel is reachable only over the VPN. An installer with a bad signature is still rejected outright.
- A plan slowed down after using up its data shows a yellow "Slowed down" with the speed it is held to on the account card, instead of a green "Active".
- Android no longer shows switches that only matter on a computer (take over, launch at startup, terminal proxy, keep running in tray).

`*.sig`: update signatures for the installers.

### v1.0.24 (2026-11-23)

**改进**

- 首次使用时的免责声明不用再手动输入声明原文：全文照常显示、可以滚动，在页面底部勾选"我已阅读并理解此声明"后，"同意"按钮才能点。勾选框固定在底部，手机小屏上也不用滚动就能看到。已经同意过的用户不会再被问一次。

**安全**

- 应用和核心之间的本地通信管道，现在只允许当前登录的用户和系统账户（用于虚拟网卡模式）连接，其他账户和低权限进程连不上。

`*.sig`：安装包的更新签名。

---

**Improvements**

- The first-run disclaimer no longer asks you to type its statement. The full text stays on screen and scrolls; tick "I have read and understand this statement" at the bottom of the page, and "Agree" becomes available. The checkbox stays pinned at the bottom, so it is in view without scrolling, even on a small phone. Anyone who has already agreed is not asked again.

**Security**

- The local pipe between the app and its core now admits only the signed-in user and the system account (used for the virtual adapter mode); other accounts and low-integrity processes cannot connect.

`*.sig`: update signatures for the installers.

### v1.0.23 (2026-11-22)

**修复**

- 简洁模式下，如果之前在高级模式里把"虚拟网卡"和"系统代理"都关了，现在会自动重新打开系统代理，不会再出现显示已连接、实际什么都没接管的情况。
- 节点名里的国家识别更准了："AI JP"、"AI-SG-01" 这类名字能认出国家；英文里的 in、my、id 不会再被当成印度、马来西亚、印尼。
- 网页上的"在 vps2vpn 应用中打开"只接受网址，其他类型的链接会被忽略。
- 窄屏布局避开了系统状态栏和手势条。
- 自动化测试用的导入入口只接受本机地址。

`*.sig`：安装包的更新签名。

---

**Fixes**

- In simple mode, if the virtual adapter and the system proxy were both turned off in advanced mode, the system proxy is turned back on, so the app no longer shows connected while taking over nothing.
- Countries are read from node names more reliably: "AI JP" and "AI-SG-01" name their country, and the English words in, my and id are no longer taken for India, Malaysia and Indonesia.
- "Open in the vps2vpn app" links from the web page are accepted only when they carry a web address.
- The narrow layout keeps clear of the status bar and the gesture bar.
- The automated test's import hook accepts only an address on this PC.

`*.sig`: update signatures for the installers.

### v1.0.22 (2026-11-22)

**修复**

- 从会员中心地址栏复制的订阅链接如果结尾带 `#…`（例如 `#invites`），现在也能正常导入。
- 检查端口是否被占用时也会看 IPv6 本机地址，避免和只监听 `[::1]` 的程序抢同一个端口。
- 修正了几处界面圆角和文字样式，使源码检查全部通过。

`*.sig`：安装包的更新签名。

---

**Fixes**

- A subscription link copied from the member centre's address bar with a trailing `#…` (such as `#invites`) now imports.
- The port check also looks at the IPv6 loopback, so vps2vpn no longer shares a port with a program that listens only on `[::1]`.
- A few corners and text styles now follow the app's design rules, so every source check passes.

`*.sig`: update signatures for the installers.

### v1.0.20 (2026-11-22)

**全新界面**

- 新配色：更干净的中性灰，绿色、黄色、红色只用来表示连接状态，一眼就能看出是否正常。
- 概览页：状态标签、连接按钮的光环和窗口背景的柔光，都会跟着连接状态变色；大标题显示你连到了哪里，旁边带国家代码；延迟按快慢上色；剩余流量改成圆环。
- 动画：按钮按下有弹簧回弹；切换页面时卡片依次浮现。
- 侧边栏和底部导航栏改成毛玻璃。
- 节点页：每个节点带国家代码和信号格，延迟按快慢上色。
- 字体：中文改用思源黑体，英文和数字改用 Inter。
- 所有第三方许可证统一放在安装目录的 data/legal 里。

`*.sig`：安装包的更新签名。

---

**A new look**

- New palette: clean neutral greys; green, amber and red mean only the connection's state, so you can tell at a glance.
- Overview: the status capsule, the connect button's ring and the light behind the window all take the state's colour; the headline says where you are, with the country code beside it; latency is coloured by speed; data left is a ring.
- Motion: buttons spring back when pressed; a page's cards arrive one after another.
- The sidebar and the bottom bar are frosted glass.
- Nodes: each node has its country code and signal bars, with latency coloured by speed.
- Fonts: Noto Sans SC for Chinese, Inter for Latin letters and figures.
- All third-party licences are together in data/legal in the install folder.

`*.sig`: update signatures for the installers.

### v1.0.19 (2026-11-22)

**修复**

- 从浏览器地址栏复制的会员中心地址（末尾带“/”）现在也能直接“从剪贴板导入”，会自动换成订阅链接；以前会导入失败。

**改进**

- 节点页不再出现“策略组”这样的术语：自动选择的线路会写“这条线路会自动挑选节点，不需要手动切换”。
- 设置里“局域网兼容模式”的说明改成大白话：什么时候该打开，打开后有什么代价。

`*.sig`：安装包的更新签名。

---

**Fixes**

- The member centre address copied from the browser's address bar (ending in "/") now works with "From clipboard"; it is turned into the subscription link. It used to fail to import.

**Improvements**

- Nodes no longer says "policy group": a line that picks by itself reads "This line picks a node by itself; nothing to switch".
- The LAN compatibility setting says in plain words when to turn it on and what it costs.

`*.sig`: update signatures for the installers.

### v1.0.18 (2026-11-22)

**新功能**

- 设置里的账户卡片新增「打开会员中心」按钮，在浏览器里打开面板的会员页，可以申请加流量、邀请朋友。只有 vps2vpn 订阅才显示；流量用完或已到期时，它会显示为醒目的主按钮。

**改进**

- 左下角的连接状态和概览页保持一致：账户被停用时直接写原因（比如“流量已用完”），线路没有响应时写“线路无响应”，不再一律显示“已连接”。
- 节点页的排序按钮写明当前的排序方式：“排序：延迟从低到高”或“排序：订阅原顺序”，点一下切换。

`*.sig`：安装包的更新签名。

---

**New**

- The account card in Settings has an "Open member centre" button. It opens the panel's member page in the browser, where you can ask for more data or invite a friend. It shows only for vps2vpn subscriptions, and becomes the main button when the data is used up or the account has expired.

**Improvements**

- The connection status at the bottom of the sidebar now agrees with Overview: when the account is off it says why (for example "Data used up"), and when the line does not answer it reads "Line not responding", instead of always "Connected".
- The sort button on Nodes names the current order, "Sort: fastest first" or "Sort: as subscribed"; a tap switches it.

`*.sig`: update signatures for the installers.

### v1.0.16 (2026-11-22)

**改进**

- 账户被停用（流量用完、到期、设备过多、被管理员停用）或订阅链接已被更换时，概览页会直接写出原因和该怎么办，不再显示“准备就绪”或“已连接”。
- 已连接但当前线路没有响应时，概览页显示“线路无响应”，并提示到「节点」换一条或到「检测」查看原因，不再写“流量正经由你的服务器加密传输”。
- 已连接时的说明更准确：规则模式下是“境外流量经由你的服务器，国内网站直连”，全局模式下是“全部流量”。
- 概览页的剩余流量和到期时间改用面板的实时数据，和设置里的账户卡片保持一致；到期当天显示“今天到期”，不再显示“还剩 0 天”。
- 设置里的账户卡片在账户停用时，会告诉你下一步该做什么。
- 导入订阅的提示改为“复制管理员发给你的链接”（以前写的是成员用不到的“部署工具”）。

`*.sig`：安装包的更新签名。

---

**Improvements**

- When the account is off (data used up, expired, too many devices, turned off by the owner) or its link was replaced, Overview now says why and what to do, instead of "Ready" or "Connected".
- When the connected line does not answer, Overview reads "Line not responding" and points to Nodes and Check, instead of "Traffic is encrypted through your server".
- The connected text now says what goes through your server: traffic abroad in rule mode (local sites go direct), all traffic in global mode.
- The data-left and expiry tile on Overview uses the panel's live numbers, so it agrees with the account card in Settings; the last day reads "Expires today", never "0 days left".
- The account card in Settings says what to do when the account is off.
- The import hint asks for the link the owner gave you; it used to mention the deploy tool, which members never see.

`*.sig`: update signatures for the installers.

### v1.0.15 (2026-11-22)

**修复**

- 关闭"接管"时，如果 7890 等端口已被其他程序占用（例如开着 FlClash 或 Clash Verge），以前 vps2vpn 会因为监听不上端口而无法连接；现在会自动换到一个空闲端口。这只改 vps2vpn 自己的设置，不影响其他软件。
- 连接期间，如果 FlClash、Clash Verge 等代理软件被它们的守护进程、服务模式或开机自启重新拉起，vps2vpn 会再关闭一次；如果还是反复出现，就不再和它来回争抢，而是提示你在那个软件里关闭这些功能。
- 如果有其他程序一直在抢系统代理（包括 vps2vpn 不认识的机场客户端），提示里会写出是哪个程序。
- 能识别的代理软件更多了：Clash Verge 的服务模式、Clash Party、Sparkle、GUI.for.Clash、Throne 以及直接运行的 mihomo 内核。

`*.sig`：安装包的更新签名。

---

**Fixes**

- With the takeover off, a port such as 7890 that another app already held (FlClash or Clash Verge, for example) left vps2vpn unable to connect, since it could not listen there; it now moves to a free port. Only vps2vpn's own setting changes.
- While connected, a proxy app that its watchdog, service mode or autostart starts again is closed once more; if it keeps coming back, vps2vpn stops fighting it and tells you to turn those off in that app.
- When another program keeps taking the system proxy, including an airport client vps2vpn does not know, the notice names it.
- More proxy apps are recognised: Clash Verge's service mode, Clash Party, Sparkle, GUI.for.Clash, Throne and a bare mihomo core.

`*.sig`: update signatures for the installers.

### v1.0.14 (2026-11-22)

1.0.13 没有正式发布，它的修复都包含在这一版里。

**安全修复**

- 以 SYSTEM 权限运行的后台服务（helper）只从系统目录加载 DLL，不再从安装目录加载，防止 DLL 被替换。现在它把 C 运行库静态链接进来，没有安装 VC++ 运行库的电脑上也能正常启动，TUN 和服务模式不受影响。
- 内核不再开启 TLS、unix 套接字和命名管道这三种控制接口，即使订阅配置里写了也一样（后两种不校验密钥，App 也用不到它们）。
- 面板固定的下载地址，只对面板自己的主机和端口生效。
- 内核与 App 之间的消息解析失败时，日志只记录大小，不再记录内容，订阅密钥和节点密码不会进日志。
- dwrite.dll、tasklist、taskkill 和 reg 都改为从系统目录调用。
- 规则集下载最大 64 MiB。
- Linux 安装程序只从 /usr/bin 和 /bin 调用 id 和 systemctl。

**修复**

- 内核停止后，不再把 TUN 报告为已开启；Android 上只有 TUN 真正建立后才报告为已开启。
- 关闭系统代理后，本地服务不再继续下发旧的 PAC 脚本。
- 出口 IP 检测不再把 NAT64 地址当作公网出口。
- 同一版本的更新正在下载时，后台检查不会用掉它唯一一次重试，手动下载失败后可以再次重试。
- 安装程序能正确结束以 SYSTEM 身份运行的 App 进程。

`*.sig`：安装包的更新签名。

---

1.0.13 was never released; its fixes are part of this version.

**Security fixes**

- The background service (helper), which runs as SYSTEM, loads its DLLs from the system directory only, never from the install directory, so a DLL there cannot be swapped in. It now links the C runtime statically, so it also starts on PCs without the VC++ runtime installed, and TUN and service mode keep working.
- The Core no longer opens a TLS, unix socket or named pipe controller, even when a subscription asks for one (the last two do not check the secret, and the app uses none of them).
- Download pins set by the panel apply only to the panel's own host and port.
- When a message between the app and the Core fails to parse, the log records its size, not its content, so subscription keys and proxy passwords stay out of the log.
- dwrite.dll, tasklist, taskkill and reg are run from the system directory.
- Rule-set downloads are capped at 64 MiB.
- The Linux installer runs id and systemctl from /usr/bin and /bin only.

**Fixes**

- A stopped Core no longer reports its TUN as up; on Android the TUN counts as up only once it is actually running.
- Turning the system proxy off stops the local server handing out the old PAC script.
- The exit IP check no longer takes a NAT64 address for a public exit.
- A download of the same version under way no longer uses up the background check's one retry, so a failed manual download can be retried.
- The installer stops app processes running as SYSTEM correctly.

`*.sig`: update signatures for the installers.

### v1.0.12 (2026-11-22)

**安全修复**

- 以管理员（Windows 上为 SYSTEM）权限运行的内核，会在应用数据目录下的 `responses` 文件夹里写入和清理临时文件。以前如果这个文件夹被换成指向别处的链接（Windows 上任何用户都能创建的目录联接也算），内核会把文件写到链接指向的目录，启动时还会删除那里的所有文件。现在内核只在真正的 `responses` 文件夹里读写，遇到链接一律拒绝，清理时只删除链接本身，不碰它指向的内容。
- 一个超大的回复（超过 64 MiB）如果没能写入临时文件，以前会让 App 与内核的连接断开；现在内核会返回一条明确的错误。

**修复**

- 订阅链接刚添加、首次下载还没完成时修改了地址：以前较慢的首次下载会用旧地址的内容覆盖新订阅，还会把地址改回旧的。现在首次下载与该订阅的其他更新排队进行，修改后的地址和内容会保留。

`*.sig`：安装包的更新签名。

---

**Security fixes**

- The Core, when it runs elevated (as SYSTEM on Windows), writes and clears temporary files in the `responses` folder of the app's data directory. If that folder was replaced with a link to somewhere else (on Windows, a directory junction any user can create counts), the Core wrote its files into the link's target and, at startup, deleted every file there. The Core now reads and writes only in a real `responses` folder, refuses any link, and when clearing removes a link itself, never what it points to.
- A very large reply (over 64 MiB) that could not be written to a temporary file used to drop the connection between the app and the Core; the Core now answers with a clear error instead.

**Fixes**

- Changing the address of a subscription that was just added, while its first download was still running: the slower first download used to write the old address's content over the new subscription and put the old address back. The first download now waits its turn with the subscription's other updates, so the changed address and its content are kept.

`*.sig`: update signatures for the installers.

### v1.0.11 (2026-11-22)

**修复**

- 连接不再“假连接”：如果配置在启动时被内核拒绝（例如订阅内容有误），内核会改用一个没有任何代理的内置配置。以前之后再点“连接”，App 会显示已连接，但所有流量实际都直连、没有走代理，而且没有任何提示。现在点“连接”会先重新应用配置；内核仍然拒绝时，连接失败并显示内核给出的原因，不会开始接管流量。
- 启动时自动连接遇到被拒绝的配置，也能正确识别为“配置被拒绝”，之后的连接按上面的方式处理。
- Hysteria2 分享链接：使用“用户名:密码”认证的节点，导出的链接现在保留冒号原样（`user:secret@`）。以前冒号被编码成 `%3A`，用 mihomo（Clash Meta）等客户端导入后认证会失败。

`*.sig`：安装包的更新签名。

---

**Fixes**

- No more "connected" with nothing proxied: when the Core rejects the config at startup (for example a broken subscription), it falls back to a built-in config with no proxies. Pressing Connect afterwards used to show the app as connected while all traffic went direct, unproxied, with no warning. Connect now applies the config again first; if the Core still rejects it, the connect fails with the Core's reason and no traffic is taken over.
- Connecting automatically at startup now recognises a rejected config as one, so the connect that follows is handled the same way.
- Hysteria2 share links: for a node with "username:password" authentication, the exported link now keeps the colon as it is (`user:secret@`). It used to be encoded as `%3A`, and importing the link into mihomo (Clash Meta) and similar clients then failed to authenticate.

`*.sig`: update signatures for the installers.

### v1.0.10 (2026-11-22)

**修复**

线路与切换
- 自动切换线路现在监视所有备用（fallback）组，而不只是 App 自己加的两个。面板有多台服务器时，AI 网站走的是面板自带的分服务器备用组；以前其中一个协议断了，AI 对话会一直卡住，直到连接超时。
- 线路抖动期间（30 秒冷却内）被推迟的切换，会在冷却结束后补上：如果线路仍然不通，冷却期内建立在它上面的连接会被关闭，不再一直挂在坏线路上。
- “智能线路”现在加在第一个以代理为首选的选择组里，不会再加进以“直连”开头的“国内”组。
- 带区域标识的 IPv6 地址（如 `fe80::1%eth0`）不再被当成公网出口 IP。

应用更新
- 下载被中途截断（收到的字节少于声明的大小）会当作普通下载失败、稍后重试，不再被误判为“安装包被篡改”而在本次运行中拒绝。
- 建立下载连接有超时，不会无限等待。
- 下载失败时，已经验证好的更新会被保留，不会被清掉。
- 另一个版本的下载进行中，不再占用这个版本的那一次自动尝试。
- 打不开下载文件夹不再把“下载成功”变成“下载失败”。
- Windows 上覆盖旧安装包时，如果杀毒软件正在扫描占用文件，会稍等重试。
- 面板的证书指纹只用于面板自己域名上的安装包。

面板连接
- 线路报告先直连面板，直连不通时再经由本机代理发送，和获取账户信息一样。
- 本机代理的用户名和密码按原样发送；以前带特殊字符的凭据在访问本机混合端口时会失败。
- 订阅里带有面板自身的证书指纹（`x-vps2vpn-pin`，需要服务端 0.2.13），所以只有 REALITY 线路、或账户已停用时，也能连上使用自签证书的面板；指纹读取失败不再被记成“没有指纹”。

Windows
- 启动时清理残留系统代理的步骤，不会再清掉本程序刚设置的代理（以前在内核就绪前点“连接”可能被它清掉）。
- 从睡眠唤醒只重置一次网络；以前两个唤醒事件可能相隔很久先后到达，导致网络被重置两次。
- TUN 自检进行中关闭 TUN 或断开连接，自检结束后不再切换协议栈；断开连接会重置自检。
- 等待 UAC 授权期间修改的设置，在授权后按最新的设置生效，而不是授权框弹出时的设置。

`*.sig`：安装包的更新签名。

---

**Fixes**

Lines and failover
- The line watch now follows every fallback group, not only the two the app adds. With several servers on the panel, AI sites go through the panel's own per-server fallback group; before, when one of its protocols died, an AI chat hung until the connection timed out.
- A switch held back by the 30-second cooldown while a line flaps is made once the cooldown ends: if the line is still down, connections opened on it in the meantime are closed instead of staying on the dead line.
- The smart line is added to the first select group whose first choice is a proxy, never to a "domestic" group that starts with DIRECT.
- A zoned IPv6 address (such as `fe80::1%eth0`) no longer counts as a public exit IP.

App updates
- A download cut short (fewer bytes than announced) is an ordinary failed download that is tried again, not a "tampered" installer refused for the rest of the run.
- Opening the download has a timeout.
- A failed download keeps an update that was already verified instead of clearing it.
- A download of another version in progress no longer uses up this version's automatic try.
- Failing to open the download folder no longer turns a successful download into "download failed".
- On Windows, replacing an older installer is retried briefly when an antivirus scan holds the file.
- The panel's certificate pins are only used for installers on the panel's own host.

Panel connection
- Line reports go to the panel directly first and, when it cannot be reached directly, through the app's own proxy, like the account fetch.
- Local proxy credentials are sent as typed; credentials with special characters used to fail against the app's own mixed port.
- The subscription carries the panel's own certificate pin (`x-vps2vpn-pin`, server 0.2.13 or later), so a REALITY-only or disabled account can still reach a panel with a self-signed certificate; a pin read that failed is no longer remembered as "no pins".

Windows
- The startup cleanup of stale system proxies no longer clears a proxy this app has just set (pressing Connect before the Core was ready could lose it).
- Waking from sleep resets the network once; the two wake events can arrive far apart and used to reset it twice.
- Turning TUN off or disconnecting while the TUN self-check runs no longer switches the network stack afterwards; disconnecting resets the check.
- Settings changed while the UAC prompt is open take effect as they are after it, not as they were when it opened.

`*.sig`: update signatures for the installers.

### v1.0.9 (2026-11-21)

**Updates install themselves**
- The app asks your panel for a newer version shortly after it starts and then every 6 hours (Settings → "Check for updates", on by default). The installed Windows app and the Android app download a newer version in the background, check its release signature and that it is newer, and then offer it with one tap: "Install & restart" on the Settings card, on the dashboard, or in the notice that says it is ready. On Windows it installs silently and opens vps2vpn again. Android still shows its own install prompt, which an app cannot skip.
- The portable Windows copy keeps the manual download (signature-checked as before).
- An update the app fetched by itself is tried once per version: a broken or unsigned file on the panel is not downloaded over and over. "Update" on the Settings card tries again.

**For panel owners**
- vps2vpn server 0.2.11 fetches the newest signed client from GitHub into its client folder by itself (every 6 hours; Settings → app updates, on by default), so nothing has to be copied by hand any more. On an older panel, copy the installers and their `.sig` files into `/var/lib/vps2vpn/client` as before.


**Fixes**
- When the panel has no installer for your platform, "Open download page" opens the release page in the browser; the app never treats a web page, or another platform's installer, as an update (#67).
- Restoring a backup: an entry that unpacks to more than the size the archive declares is refused as it is written, so a damaged or crafted backup cannot fill the disk (#66).
- Local proxy authentication: a username or password with `@`, `%`, `:` or other punctuation now works for the app's own requests, HTTPS included (#64).
- Cancelling an update download while its checksum is being checked now really cancels it.

`*.sig`: update signatures for the installers.

### v1.0.8 (2026-11-21)

**Updates are signed**
- An in-app update is kept only when it carries the vps2vpn release key's signature (`<installer>.sig`, Ed25519) and is newer than the installed version. A panel or mirror that was tampered with can no longer hand out a different installer, nor an older one. An unsigned, badly signed or older file is refused with a message saying which; the "open it in the browser instead" fallback is gone.
- Panel owners: copy the `.sig` files from this release next to the installers in the panel's client folder (`/var/lib/vps2vpn/client`). vps2vpn server 0.2.9+ serves them and warns about installers without one.
- Downloads are hashed while they stream, written with backpressure (a slow disk no longer queues the whole installer in memory), and the last verified installer stays in place while a retry is still downloading.

**Connection**
- Smart failover: a reloaded or recreated group no longer inherits the previous group's line cooldown, so connections on a line that just died are closed straight away again (#61).
- AI routing: a profile's own `DOMAIN-WILDCARD` rule deeper under an AI domain (such as `*.chat.openai.com`) keeps its own policy instead of being overridden by the injected AI rules (#58).

**Backups**
- WebDAV backup uploads and downloads stream from and to disk (at most 512 MiB) instead of holding the whole archive in memory; a truncated or interrupted download no longer replaces the existing backup (#55).

**Reliability**
- The Go race test no longer fails intermittently when a DNS lookup from an earlier test is still running (#60).

`*.sig`: update signatures. Put them next to the installers in the panel's client folder.

### v1.0.7 (2026-11-21)

**Subscriptions**
- Reads the subscription's `profile-title` (also `base64:`), `announce`, `profile-web-page-url` and `support-url` headers: the panel's name for a new profile, its notice on the Home and Me pages and in the profile details, and "My page" / "Contact support" links that open outside the app after a confirmation.
- `profile-update-interval` no longer overrides an update interval you set yourself; 0, negative or garbage values are ignored instead of becoming 1 hour.
- Usage figures above 2^53 bytes and absurd expiry dates no longer break the profile card.

**Connection**
- Android: after moving between Wi-Fi and mobile data the smart groups check their lines at once, as on desktop, instead of staying on a line the new network cannot reach until the next interval.
- The line watch releases groups that went away and survives a panic in the core instead of stopping.
- Deep links: a cancelled link stream closes cleanly and link errors no longer carry the link itself.

**Reliability**
- The whole test suite passes on Windows (5299 tests); MITM module staging files are no longer swept while still being written.

`vps2vpn-1.0.7-windows-amd64-setup.exe.sig` / `.zip.sig`: update signatures. Put them next to the installers in the panel's client folder; from 1.0.8 the app only installs updates that carry one.

### v1.0.6 (2026-11-21)

安全加固更新，处理了最新一轮审查 PR（#46、#49、#51）和问题 #52。建议所有用户升级。

#### 下载

| 文件 | 说明 |
|---|---|
| `vps2vpn-1.0.6-windows-amd64-setup.exe` | **推荐**，Windows 10 / 11 64 位安装包 |
| `vps2vpn-1.0.6-windows-amd64-portable.zip` | 免安装版 |
| `SHA256SUMS.txt` | 文件校验值 |

#### 修复

- **订阅和下载有大小上限（32 MiB）**：边下载边计数，经代理和直连重试都受限；声明的长度超限直接拒绝；gzip/zlib 压缩的订阅解压后也受同样限制（防“压缩炸弹”耗尽内存）。超限时显示本地化提示“订阅内容过大”。自定义配置“从 URL 导入”和 MITM 模块资源下载也用同样的上限。
- **WebDAV 备份更安全**：被重定向到其他服务器时，那边返回的 Digest 认证挑战不会被采纳，也不会改动现有的登录状态；创建目录（MKCOL）、上传和下载遇到跨站重定向直接失败，不会把别的服务器的回应当成备份成功。

#### 已验证

- 静态分析零问题；Dart 单元测试通过（仅剩已知的、只在开发机 Windows 路径下出现的旧失败，不影响功能）。
- 在全新 Windows 环境自动测试安装、自动接管、端口切换和干净卸载。

---

Security hardening update covering review PRs #46 #49 #51 and issue #52: subscription and file downloads are capped at 32 MiB while streaming (on both the proxied route and the direct retry, including a declared oversized length) and after gzip/zlib inflation, with a localized "subscription too large" message; custom-config URL import and MITM resources use the same cap; WebDAV ignores Digest challenges from a redirected foreign origin and refuses cross-origin redirects for MKCOL, PUT and GET. Recommended for all users.

### v1.0.5 (2026-11-20)

第五轮更新：重点是**断线后自动恢复**和 **TUN 更稳**，思路参考了 Clash Verge、Hiddify 等成熟客户端的做法。建议所有用户升级。

#### 下载

| 文件 | 说明 |
|---|---|
| `vps2vpn-1.0.5-windows-amd64-setup.exe` | **推荐**，Windows 10 / 11 64 位安装包 |
| `vps2vpn-1.0.5-windows-amd64-portable.zip` | 免安装版 |
| `SHA256SUMS.txt` | 文件校验值 |

#### 新功能与改进

- **线路掉线后旧连接立刻切走**：智能线路（⚡）或 AI 线路（🤖）里的某条线路挂掉后，挂在它上面的连接会被关闭并重新建立到新线路，不用再等它们自己超时（同一线路 30 秒内只处理一次）。
- **切换模式（规则 / 全局 / 直连）时关闭旧连接**，新模式马上对所有应用生效。
- **睡眠唤醒或换网络（Wi-Fi ↔ 有线 / 热点）后自动重置网络**：核心重建连接并重新测速，线路监控随后复查；短时间内多次变化只会重置一次。
- **订阅更新更可靠**：经代理拉取失败（网络错误、5xx、407、408）时自动直连重试一次；返回空内容的订阅不会覆盖现有配置；自动更新连续失败时按 20 分钟起、最长 6 小时逐步退避，第二次失败才提示。
- **Windows TUN 默认开启严格路由**（防止流量绕过 TUN 泄漏）；如果你的局域网设备访问受影响，可在“我的”里打开新的 **局域网兼容模式**。已手动设置过的用户保持原设置。
- **TUN 自检**：开启 TUN 后检查网卡是否真正工作，不行就自动改用 gVisor 协议栈重试一次。
- **每次启动都清理残留的系统代理**，上次异常退出后不会再出现“没开代理却上不了网”。

#### 修复

- MITM 模块：连续添加 / 更新模块时，清理任务可能误删正在写入的临时文件，导致保存失败。
- MITM 的 DNS 服务器格式校验恢复正常（IPv4:端口、带方括号的 IPv6 等）。
- 原子写入改用随机临时文件名，并发写入互不干扰；悬空的符号链接也能正确清理。
- 面板时间戳与流量数字遇到异常值时不再显示错误。

#### 已验证

- 静态分析零问题；Go、Rust 与 Dart 单元测试通过（仅剩已知的、只在开发机 Windows 路径下出现的旧失败，不影响功能）。
- 在全新 Windows 环境自动测试安装、自动接管、端口切换和干净卸载。
- 真机的 TUN、睡眠唤醒恢复尚未在多种网络环境下人工验收，遇到问题请反馈。

---

Fifth update, focused on recovery and TUN stability. Connections on a smart/AI line that goes down are closed so they reconnect on the new line; a mode switch closes old connections; the core resets the network after sleep/resume or a default-network change; subscription fetches retry directly once on network errors, 5xx, 407 or 408, refuse empty bodies, and back off auto-update failures from 20 min up to 6 h; Windows TUN now uses strict-route by default (with a LAN compatibility switch) and self-checks, falling back to gVisor once; a stale system proxy is cleared at every launch. Also fixes a MITM module save race and the MITM DNS server validation. Recommended for all users.

### v1.0.4 (2026-11-20)

第四轮安全与稳定性更新，包含未单独发布的 1.0.3 全部内容。根据一份综合审计（53 项已确认问题）和后续审查 PR 修复。建议所有用户升级。

#### 下载

| 文件 | 说明 |
|---|---|
| `vps2vpn-1.0.4-windows-amd64-setup.exe` | **推荐**，Windows 10 / 11 64 位安装包 |
| `vps2vpn-1.0.4-windows-amd64-portable.zip` | 免安装版 |
| `SHA256SUMS.txt` | 文件校验值 |

#### 主要修复

- **配置生成失败时不再推送空配置**：以前在开着 TUN 时会让所有流量变成直连；现在保持当前正在运行的配置。
- **核心更新被拒绝时保留现有路由与 TLS 设置**；Mihomo 控制器和回退竞速补丁在构建前校验哈希后再应用。
- **分享链接不再悄悄放宽或丢掉证书校验**：TUIC、VLESS、VMess 链接若无法完整表达“跳过证书验证”、证书固定、自定义校验名或双向 TLS，就拒绝导出，而不是导出一个行为不同的链接。
- **接管其他代理软件更安全**：只结束扫描到的进程 PID，不会误杀同名或子进程；取消后立即停止。
- **出口 IP 检测更可靠**：只接受各服务商正确格式的回应，排除保留 / 特殊用途地址。
- **应用自身的请求不走代理**：所有回环地址（127.0.0.0/8、::1、localhost 及带结尾点的写法）都直连。
- **更新下载**：用面板的固定证书下载；临时文件名唯一；有 8 分钟总时限；拒绝空文件；替换旧文件时不会先删掉它。
- **IPv6 线路也会被监控和上报**，上报的地址在所有平台上统一为标准 IPv6 写法。
- 局域网 IP 显示跳过链路本地（169.254.x.x、fe80::）等不可达地址。
- 私有文件（配置、IPC）权限改为 0600；以管理员身份运行时仍归属真实用户。
- PAC 服务遇到非 ASCII 目标不会崩溃；Windows 上“复制终端代理命令”生成正确的 PowerShell 语句；系统代理部分设置成功时状态正确。

#### 已验证

- 客户端 Go 与 Dart 单元测试通过（仅剩已知的、只在开发机 Windows 路径下出现的旧失败，不影响功能）。
- 在全新 Windows 环境自动测试 21 项全部通过，包括安装、自动接管、端口切换和干净卸载。

---

Fourth security and stability update, including everything from the unpublished 1.0.3. A failed profile no longer pushes an empty config (which sent all TUN traffic direct); share links refuse to export when they would drop TLS verification settings; takeover kills only scanned PIDs; loopback traffic always bypasses the proxy; update downloads have an absolute deadline and reject empty files; IPv6 lines are monitored. Recommended for all users.

### v1.0.2 (2026-11-20)

第三轮安全与稳定性更新。根据又一份独立审计，修复了 38 组问题，其中有几个是 1.0.1 带进来的回归。建议所有用户升级。

#### 下载

| 文件 | 说明 |
|---|---|
| `vps2vpn-1.0.2-windows-amd64-setup.exe` | **推荐**，Windows 10 / 11 64 位安装包 |
| `vps2vpn-1.0.2-windows-amd64-portable.zip` | 免安装版 |
| `SHA256SUMS.txt` | 文件校验值 |

#### 主要修复

- **自签名服务器的账户功能恢复正常**：使用和订阅里 Hysteria2/TUIC 相同的证书固定。1.0.1 在这种服务器上读不到账户信息。
- **AI 专线不会再被普通规则意外关闭**：比如 `GEOSITE,cn,DIRECT` 这类规则。
- **配置生成更可靠**：不再原地改动 YAML 锚点；能防住 YAML 别名“炸弹”。
- **后台服务与 PAC 服务加固**：
  - PAC 服务真正限制了并发数，并能应对慢速连接攻击；
  - 修复 Windows 上没有起作用的文件锁；
  - 自启动项正确加上引号。
- **备份 / WebDAV 安全**：修复路径穿越、压缩包炸弹，以及凭据经明文 HTTP 发送。
- **新版本下载链接必须是 HTTPS。**
- **安装器以完整路径调用系统程序。**
- “关于”页不再提供 FlClash 自己的更新和频道。

#### 已验证

在全新 Windows 环境自动测试 21 项全部通过，包括安装、自动接管、端口切换和干净卸载。

---

Third security and stability update: 38 groups of fixes from another independent audit, including regressions introduced in 1.0.1. Self-signed panels work again, and the AI line no longer switches off. Recommended for all users.

### v1.0.1 (2026-11-20)

安全与稳定性更新。根据两份独立代码审计，修复了 50 多个问题。建议所有用户升级。

#### 下载

| 文件 | 说明 |
|---|---|
| `vps2vpn-1.0.1-windows-amd64-setup.exe` | **推荐**，Windows 10 / 11 64 位安装包 |
| `vps2vpn-1.0.1-windows-amd64-portable.zip` | 免安装版 |
| `SHA256SUMS.txt` | 文件校验值 |

#### 主要修复

**接管与系统代理**
- 断开连接后，系统代理不会再被意外重新打开。
- 关掉“自动接管”后，不再覆盖其他软件的代理设置。
- 不会把正在使用的代理误当成残留清掉。

**安全**
- 后台服务只信任安装在受保护目录里的程序。
- 订阅链接里的凭据不再写进日志。
- 依赖库已更新，修复了已知的安全公告。

**面板功能**
- 账户信息改为只走 HTTPS。
- 自签名服务器不会再误报“订阅链接已更换”。
- 多台服务器的线路故障分别上报，互不覆盖。
- 账户信息每 5 分钟自动刷新。

**智能线路**
- 备用服务器也按“同一台服务器先换协议”排序，出口 IP 更稳定。
- AI 规则识别更准，并补充了 clau.de、sora.com、notebooklm 等域名。

**界面**
- 到期天数和延迟显示修正。
- CMD 终端代理命令修正。
- 按钮支持键盘操作。

#### 已验证

在全新 Windows 环境自动测试 20 项全部通过，包括安装、自动接管、端口切换和干净卸载。

---

Security and stability update. Fixes 50+ issues found by two independent code audits. Recommended for all users.

### v1.0.0 (2026-11-20)

vps2vpn 客户端第一个正式版：把你自己的 VPS 变成一条好用的私人 VPN。

#### 下载

| 文件 | 说明 |
|---|---|
| `vps2vpn-1.0.0-windows-amd64-setup.exe` | **推荐**，Windows 10 / 11 64 位安装包 |
| `vps2vpn-1.0.0-windows-amd64-portable.zip` | 免安装版，解压即用 |
| `SHA256SUMS.txt` | 文件校验值 |

> 安装包暂未做代码签名，Windows 可能提示“未知发布者”。点“更多信息 → 仍要运行”即可。

#### 主要功能

- **简洁模式**：概览 / 节点 / 检测 / 设置四个页面，深浅两套主题；高级模式可打开完整 Clash 功能。
- **智能线路**：同一台服务器的多种协议（REALITY / Hysteria2 / TUIC）之间自动切换，出口 IP 不变。
- **AI 专线**：Claude、ChatGPT、Gemini 固定走主服务器。
- **一键接管**：连接时自动关闭其他代理软件，端口被占自动换，清理失效的系统代理（设置里可关）。
- **配合 vps2vpn 服务端**：账户流量与到期、服务器视角的 AI 可用性、线路故障自动上报、新版本提醒。
- **干净卸载**：清掉残留的系统代理，只删除 vps2vpn 自己的数据。

#### 已验证

- 在全新的 Windows 环境里自动跑完：安装 → 自动关闭冒充的 Clash Verge → 7890 端口被占时改用 17890 → 卸载干净、系统代理已清除、其他软件的数据不受影响。
- 对接服务端测试面板：账户、AI、更新三张卡片显示正确，线路上报成功。

#### 已知限制

- 目前只有 Windows 版。
- 虚拟网卡模式需要管理员授权（首次会弹 UAC）。

---

First stable release of the vps2vpn Windows client. It turns your own VPS into a simple private VPN: smart protocol failover on one server, an AI line pinned to the main server, one-click takeover of other proxy apps, panel features with the vps2vpn server, and a clean uninstall. Built on FlClash and mihomo; licensed under GPL-3.0.
## Upstream FlClash

## v0.9.4 (2026-11-19)

**Features**

- **dashboard** One status button gathers core, update and resource states, with counts, download progress and new card icons (a89b339)
- **rules** Added rules can go to named custom exits; a profile's script and added rules run together and open from the extend page (c8b34f2)
- **proxy** PAC mode for the desktop system proxy; new Windows installs bypass <local>; GTK apps on KDE Plasma follow the proxy (7633c3c)
- **dns** respect-rules, hosts and cache-algorithm in the DNS overrides; macOS system DNS through tun.dns-mode native (ca2693a)
- **logs** Open a log on a phone to select and copy it (c85bf3a)
- **resources** Geo resources update automatically by default (1b2ea11)
- **desktop** Impeller on Windows and Intel Macs; the Apple Silicon download no longer carries Intel code (848583d)
- Update the core to mihomo v1.19.34, with editor completion for its new keys (e57e5ac)

**Bug Fixes**

- **core** A start that fails or a lost Core says why; a mixed port of 0 is replaced; the mixed port opens without a profile (8298573)
- **config** Process rules match by default; picked override keys are written as set, empty included (044f5b5)
- **android** WireGuard, Hysteria2 and TUIC reconnect after a network change; core sockets opened before the VPN are protected (b13cf52)
- **dashboard** Service and exit IP checks no longer fail while the proxy starts, stops or changes network (408aaa9)
- **core** HTTPUpgrade share links no longer import as WebSocket (47824d4)
- **connections** App icons show whenever the app is known and keep their place while loading (5c5964f)
- **desktop** macOS tray windows stay on the current Space; windows use the target display's scale; AppImage without a bundled libstdc++; cleaner deb removal; the Windows installer only stops its own processes (c620dc9)
- **ui** Pages open at the top and on the selected profile; sheets open from sheets as pages; the editor shows its spinner and grows its sheet; calmer success and warning colors; remote icons hold their size (b08bcd9)

**Performance**

- **connections** Connections rank and sort off the UI thread; proxy and group icons use less memory (19fb1b0)

## v0.9.3 (2026-11-04)

**Features**

- **connections** Merged requests and connections; quick edit lists (52b975f)
- **ui** iOS 27 transitions, press and text selection; smoother pages (bb47f2c)
- **update** Download and install updates in the app (b8f84b3)
- **core** One delay test timeout; VPN crash and startup fixes (2a5a42c)

**Bug Fixes**

- **core** Auto-select leaves an unusable first node at once (7d5db7e)
- **access** Keep selections a filter hides (63aaf6d)

## v0.9.2 (2026-10-24)

**Features**

- **access** Access control state shown in a bar at the bottom (e8aac17)
- **config** Optional general overrides; settings apply sooner (5d6552d)
- **dashboard** IP quality cached for 3 days; simpler Android dashboard (8176cce)
- Update the core to mihomo v1.19.33 (0817c3b)
- **tray** Colored tray status icons; monochrome option on macOS (bbfafde)
- **desktop** Sidebar blur; Windows fixes; keeps system proxies FlClash didn't set (6928521)
- **profiles** Profile QR codes, phone-to-TV links, more proxy fields (eaaf3e3)
- **proxies** Add proxies to local proxies; adjustable delay test timeout (0f9f89c)
- **theme** Higher-contrast dark mode and a refreshed app icon (a4fc067)
- **ui** iOS-style docked search and menus; bar buttons lift on hover (0d98a9d)
- **ui** iOS-style switches, stretchy sheets, menus and long-press reordering (ae902ed)
- **ui** Pages scroll under the Android navigation bar (4837fb3)
- **core** Clear the DNS cache by hand or on network change (09e7e56)

**Bug Fixes**

- **android** Opening the app no longer reloads a running VPN (99b3381)

**Performance**

- **editor** Smoother editor for large files and in sheets (7035edd)

## v0.9.1 (2026-10-17)

**Breaking Changes**

- **network** Desktop TUN keys follow the profile unless picked; changed values carry over (cb08088)

**Features**

- **l10n** French, Spanish and Korean translations (f43755c)
- **android** No more Firebase analytics or crash reporting (bc72bba)
- **network** Per-key desktop TUN settings; system proxy and tray fixes (cb08088)
- **theme** Redesigned theme colors and color styles (5eafd7a)
- **dashboard** A redesigned dashboard around the current exit (9bd258f)
- **profiles** Profile-detail resources and include-all in custom groups (0bac500)
- **proxies** Proxy groups as cards, group tabs as chips (2ea52fd)
- **views** Sortable tables for connections, requests and DNS (da6fb0a)
- **ui** Optional two-tier Liquid Glass and slide-to-pick menus (7c9627f)
- **ui** iOS-style surfaces, alerts and sheets; clearer TV focus (9bd2286)

**Bug Fixes**

- **ui** Fix pasting and Chinese input in text fields (5607f70)
- **core** Large profiles no longer crash; downloads trust core CAs (5984c16)

**Performance**

- **android** Smoother Android UI while the proxy is busy (2201c19)

## v0.9.0 (2026-10-14)

**Breaking Changes**

- **views** DNS and NTP override toggles are removed; picked keys apply to every profile (491fae1)
- **database** Custom overwrites are removed; rebuild them as custom profiles (1677024)

**Features**

- **views** Per-key DNS, NTP, sniffer and TUN settings (491fae1)
- **profiles** Custom profiles (3abda78)
- **ui** Stacked sheets, context menus and a sort mode (8c43053)
- **providers** DNS, Hosts and ports apply without a restart (532ebf0)
- **android** Launcher shortcuts and one-step on-demand access (d3fa225)
- **core** Share link import and mrs rule sets (2fa2f7f)

**Bug Fixes**

- **database** Unreadable settings no longer block startup or restores (1677024)
- **desktop** Windows and Linux desktop fixes (94a25f4)
- **core,helper** The elevated Core only answers its owner (d780cb8)

## v0.8.99 (2026-10-03)

**Features**

- **editor** Editor word wrap and snippets (e131675)
- **dashboard** More dashboard cards (e62afb7)
- **views** Hide timed-out nodes and search every list (8378c70)
- **ui** Sidebar, floating dock and drag to go back (841d603)
- **ui** New app glyphs, empty states and theme page (ee6a497)
- **overwrite** Invalid override warnings and rule presets (46fb7fe)
- **config** DNS query log and per-key DNS/NTP overrides (a390a42)
- **core** Proxied service checks and outbound IP risk (8068e68)
- **platform** Tray hotkeys, node delays and a delay test (1e97716)

**Bug Fixes**

- **core** A changed resource link is now used by the next sync and by auto update (ff23f30)
- **core** DNS lookups no longer fail on networks that report no DNS servers (e55f6d1)
- **proxies** Smaller icons in icon-only group headers (786a6ab)
- **core,android** Push notifications reconnect in Doze (1e9955d)
- **backup,database** Restores never apply halfway (bee8f24)

## v0.8.98 (2026-09-14)

**Bug Fixes**

- **resources** Refresh the geo file size and time after an update finishes (c5bf5bd)
- **core** Keep the core running while Windows sleeps with the app suspended (60f371a)

## v0.8.97 (2026-09-10)

**Features**

- **ui** Rework the app UI and refresh the localization (26cfbaf)
- **app** Rework the app layer and window handling, and add proxy authentication (aaf934c)
- **desktop** Rework the desktop runners, packaging, and native build (c0fcbc0)
- **android** Rework the Android VPN service and lifecycle handling (ae29f38)
- **plugins** Rework the desktop plugins and add the Helper service and Rust bridge (adf715f)
- **core** Rework the core IPC and process lifecycle (c6eaa0a)

<!-- changelog:frozen -->
<!-- Entries below predate the structured pipeline. Their wording is kept as written; only the heading and list style were normalized. -->

## v0.8.96 (2026-08-17)

- Optimize commented policy
- Fix whole group delay test failing on Windows
- Optimize package icon loading and connections polling

## v0.8.95 (2026-08-14)

- Optimize core service
- Optimize Android TV launcher icon
- Optimize back navigation
- Optimize more details
- Fix some issues
- Optimize app layout
- Optimize focus control
- Adjust android process

## v0.8.94 (2026-07-11)

- Fix macos performance issue
- Support custom global-ua
- Update core
- Optimize some details
- Fix linux silent launching not working

## v0.8.93 (2026-05-29)

- Support custom overwrite
- Support run on demand
- Optimize windows ipc
- Optimize windows arm64
- Optimize build
- Optimize some details
- Update core

## v0.8.92 (2026-02-02)

- Add sqlite store
- Optimize android quick action
- Optimize backup and restore
- Optimize more details

## v0.8.91 (2025-12-12)

- Fix windows some issues
- Optimize overwrite handle
- Optimize access control page
- Optimize some details

## v0.8.90 (2025-10-08)

- Fix android tile service
- Support append system DNS
- Fix some issues
- Update changelog

## v0.8.89 (2025-09-27)

- Fix some issues
- Optimize Windows service mode
- Update core
- Update changelog

## v0.8.88 (2025-09-23)

- Add android separates the core process
- Support core status check and force restart
- Optimize proxies page and access page
- Update flutter and pub dependencies
- Update go version
- Optimize more details
- Update changelog

## v0.8.87 (2025-07-29)

- Optimize desktop view
- Optimize logs, requests, connection pages
- Optimize windows tray auto hide
- Optimize some details
- Update core
- Update changelog

## v0.8.86 (2025-06-15)

- Fix windows tun issues
- Optimize android get system dns
- Optimize more details
- Update changelog

## v0.8.85 (2025-06-07)

- Support override script
- Support proxies search
- Support svg display
- Optimize config persistence
- Add some scenes auto close connections
- Update core
- Optimize more details

## v0.8.84 (2025-05-01)

- Fix windows service verify issues
- Update changelog

## v0.8.83 (2025-05-01)

- Add windows server mode start process verify
- Add linux deb dependencies
- Add backup recovery strategy select
- Support custom text scaling
- Optimize the display of different text scale
- Optimize windows setup experience
- Optimize startTun performance
- Optimize android tv experience
- Optimize default option
- Optimize computed text size
- Optimize hyperOS freeform window
- Add developer mode
- Update core
- Optimize more details
- Add issues template
- Update changelog

## v0.8.82 (2025-04-18)

- Optimize android vpn performance
- Add custom primary color and color scheme
- Add linux nad windows arm release
- Optimize requests and logs page
- Fix map input page delete issues
- Update changelog

## v0.8.81 (2025-04-08)

- Add rule override
- Update core
- Optimize more details
- Update changelog

## v0.8.80 (2025-03-10)

- Optimize dashboard performance
- Fix some issues
- Fix unselected proxy group delay issues
- Fix asn url issues
- Update changelog

## v0.8.79 (2025-03-07)

- Fix tab delay view issues
- Fix tray action issues
- Fix get profile redirect client ua issues
- Fix proxy card delay view issues
- Add Russian, Japanese adaptation
- Fix some issues
- Update changelog

## v0.8.78 (2025-03-05)

- Fix list form input view issues
- Fix traffic view issues
- Update changelog

## v0.8.77 (2025-03-05)

- Optimize performance
- Update core
- Optimize core stability
- Fix linux tun authority check error
- Fix some issues
- Fix scroll physics error
- Update changelog

## v0.8.75 (2025-02-09)

- Add windows storage corruption detection
- Fix core crash caused by windows resource manager restart
- Optimize logs, requests, access to pages
- Fix macos bypass domain issues
- Update changelog

## v0.8.74 (2025-02-03)

- Fix some issues
- Update changelog

## v0.8.73 (2025-02-02)

- Update popup menu
- Add file editor
- Fix android service issues
- Optimize desktop background performance
- Optimize android main process performance
- Optimize delay test
- Optimize vpn protect
- Update changelog

## v0.8.72 (2025-01-10)

- Update core
- Fix some issues
- Update changelog

## v0.8.71 (2025-01-09)

- Remake dashboard
- Optimize theme
- Optimize more details
- Update flutter version
- Update changelog

## v0.8.70 (2024-12-09)

- Support better window position memory
- Add windows arm64 and linux arm64 build script
- Optimize some details

## v0.8.69 (2024-12-06)

- Remake desktop
- Optimize change proxy
- Optimize network check
- Fix fallback issues
- Optimize lots of details
- Update change.yaml
- Fix android tile issues
- Fix windows tray issues
- Support setting bypassDomain
- Update flutter version
- Fix android service issues
- Fix macos dock exit button issues
- Add route address setting
- Optimize provider view
- Update changelog
- Update CHANGELOG.md

## v0.8.67 (2024-11-09)

- Add android shortcuts
- Fix init params issues
- Fix dynamic color issues
- Optimize navigator animate
- Optimize window init
- Optimize fab
- Optimize save

## v0.8.66 (2024-10-26)

- Fix the collapse issues
- Add fontFamily options

## v0.8.65 (2024-10-26)

- Update core version
- Update flutter version
- Optimize ip check
- Optimize url-test

## v0.8.64 (2024-10-12)

- Update release message
- Init auto gen changelog
- Fix windows tray issues
- Fix urltest issues
- Add auto changelog
- Fix windows admin auto launch issues
- Add android vpn options
- Support proxies icon configuration
- Optimize android immersion display
- Fix some issues
- Optimize ip detection
- Support android vpn ipv6 inbound switch
- Support log export
- Optimize more details
- Fix android system dns issues
- Optimize dns default option
- Fix some issues
- Update readme

## v0.8.60 (2024-09-17)

- Fix build error2
- Fix build error
- Support desktop hotkey
- Support android ipv6 inbound
- Support android system dns
- fix some bugs

## v0.8.59 (2024-09-09)

- Fix delete profile error

## v0.8.58 (2024-09-08)

- Fix submit error 2
- Fix submit error
- Optimize DNS strategy
- Fix the problem that the tray is not displayed in some cases
- Optimize tray
- Update core
- Fix some error

## v0.8.57 (2024-09-02)

- Fix tun update issues
- Add DNS override
- Fixed some bugs
- Optimize more detail
- Add Hosts override

## v0.8.56 (2024-08-26)

- fix android tip error
- fix windows auto launch error

## v0.8.55 (2024-08-25)

- Fix windows tray issues
- Optimize windows logic
- Optimize app logic
- Support windows administrator auto launch
- Support android close vpn

## v0.8.53 (2024-08-15)

- Change flutter version
- Support profiles sort
- Support windows country flags display
- Optimize proxies page and profiles page columns

## v0.8.52 (2024-08-11)

- Update flutter version
- Update version
- Update timeout time
- Update access control page
- Fix bug

## v0.8.51 (2024-08-05)

- Optimize provider page
- Optimize delay test
- Support local backup and recovery
- Fix android tile service issues

## v0.8.49 (2024-07-31)

- Fix linux core build error
- Add proxy-only traffic statistics
- Update core
- Optimize more details
- Merge pull request #140 from txyyh/main
- 添加自建 F-Droid 仓库相关 workflow
- Rename readme fingerprint
- Rename workflow deploy repo name
- Add download guide to README
- Add push release files to fdroid-repo

## v0.8.48 (2024-07-25)

- Optimize proxies page
- Fix ua issues
- Optimize more details

## v0.8.47 (2024-07-22)

- Fix windows build error

## v0.8.46 (2024-07-22)

- Update app icon
- Fix desktop backup error
- Optimize request ua
- Change android icon
- Optimize dashboard

## v0.8.44 (2024-07-18)

- Remove request validate certificate
- Sync core

## v0.8.43 (2024-07-18)

- Fix windows error

## v0.8.42 (2024-07-18)

- Fix setup.dart error
- Fix android system proxy not effective
- Add macos arm64

## v0.8.41 (2024-07-17)

- Optimize proxies page
- Support mouse drag scroll
- Adjust desktop ui
- Revert "Fix android vpn issues"
- This reverts commit 891977408e6938e2acd74e9b9adb959c48c79988.

## v0.8.40 (2024-07-15)

- Fix android vpn issues
- Fix android vpn issues
- Rollback partial modification

## v0.8.39 (2024-07-15)

- Fix the problem that ui can't be synchronized when android vpn is occupied by an external
- Override default socksPort,port

## v0.8.38 (2024-07-14)

- Fix fab issues

## v0.8.37 (2024-07-14)

- Update version
- Fix the problem that vpn cannot be started in some cases
- Fix the problem that geodata url does not take effect

## v0.8.36 (2024-07-13)

- Update ua
- Fix change outbound mode without check ip issues
- Separate android ui and vpn
- Fix url validate issues 2
- Add android hidden from the recent task
- Add geoip file
- Support modify geoData URL

## v0.8.35 (2024-07-07)

- Fix url validate issues
- Fix check ip performance problem
- Optimize resources page

## v0.8.34 (2024-07-04)

- Add ua selector
- Support modify test url
- Optimize android proxy
- Fix the error that async proxy provider could not selected the proxy

## v0.8.33 (2024-07-01)

- Fix android proxy error
- Fix submit error
- Add windows tun
- Optimize android proxy
- Optimize change profile
- Update application ua
- Optimize delay test

## v0.8.32 (2024-06-28)

- Fix android repeated request notification issues

## v0.8.31 (2024-06-28)

- Fix memory overflow issues

## v0.8.30 (2024-06-27)

- Optimize proxies expansion panel 2
- Fix android scan qrcode error

## v0.8.29 (2024-06-27)

- Optimize proxies expansion panel
- Fix text error

## v0.8.28 (2024-06-26)

- Optimize proxy
- Optimize delayed sorting performance
- Add expansion panel proxies page
- Support to adjust the proxy card size
- Support to adjust proxies columns number
- Fix autoRun show issues
- Fix Android 10 issues
- Optimize ip show

## v0.8.26 (2024-06-22)

- Add intranet IP display
- Add connections page
- Add search in connections, requests
- Add keyword search in connections, requests, logs
- Add basic viewing editing capabilities
- Optimize update profile

## v0.8.25 (2024-06-19)

- Update version
- Fix the problem of excessive memory usage in traffic usage.
- Add lightBlue theme color
- Fix start unable to update profile issues
- Fix flashback caused by process

## v0.8.23 (2024-06-16)

- Add build version
- Optimize quick start
- Update system default option

## v0.8.22 (2024-06-16)

- Update build.yml
- Fix android vpn close issues
- Add requests page
- Fix checkUpdate dark mode style error
- Fix quickStart error open app
- Add memory proxies tab index
- Support hidden group
- Optimize logs
- Fix externalController hot load error

## v0.8.21 (2024-06-13)

- Add tcp concurrent switch
- Add system proxy switch
- Add geodata loader switch
- Add external controller switch
- Add auto gc on trim memory
- Fix android notification error

## v0.8.20 (2024-06-12)

- Fix ipv6 error
- Fix android udp direct error
- Add ipv6 switch
- Add access all selected button
- Remove android low version splash

## v0.8.19 (2024-06-10)

- Update version
- Add allowBypass
- Fix Android only pick .text file issues

## v0.8.18 (2024-06-09)

- Fix search issues

## v0.8.17 (2024-06-09)

- Fix LoadBalance, Relay load error
- Fix build.yml4
- Fix build.yml3
- Fix build.yml2
- Fix build.yml
- Add search function at access control
- Fix the issues with the profile add button to cover the edit button
- Adapt LoadBalance and Relay
- Add arm
- Fix android notification icon error

## v0.8.16 (2024-06-08)

- Add one-click update all profiles
- Add expire show

## v0.8.15 (2024-06-06)

- Temp remove tun mode
- Remove macos in workflow
- Change go version

## v0.8.14 (2024-06-06)

- Update Version
- Fix tun unable to open

## v0.8.13 (2024-06-06)

- Optimize delay test2
- Optimize delay test
- Add check ip
- add check ip request

## v0.8.12 (2024-06-06)

- Fix the problem that the download of remote resources failed after GeodataMode was turned on, which caused the
  application to flash back.
- Fix edit profile error
- Fix quickStart change proxy error
- Fix core version

## v0.8.10 (2024-06-05)

- Fix core version

## v0.8.9 (2024-06-05)

- Update file_picker
- Add resources page
- Optimize more detail
- Add access selected sorted
- Fix notification duplicate creation issue
- Fix AccessControl click issue

## v0.8.7 (2024-05-31)

- Fix Workflow
- Fix Linux unable to open
- Update README.md 3
- Create LICENSE
- Update README.md 2
- Update README.md
- Optimize workFlow

## v0.8.6 (2024-05-31)

- optimize checkUpdate

## v0.8.5 (2024-05-30)

- Fix submit error

## v0.8.4 (2024-05-30)

- add WebDAV
- add Auto check updates
- Optimize more details
- optimize delayTest

## v0.8.2 (2024-05-15)

- upgrade flutter version

## v0.8.1 (2024-05-15)

- Update kernel
- Add import profile via QR code image

## v0.8.0 (2024-05-11)

- Add compatibility mode and adapt clash scheme.

## v0.7.14 (2024-05-07)

- update Version
- Reconstruction application proxy logic

## v0.7.13 (2024-05-06)

- Fix Tab destroy error

## v0.7.12 (2024-05-06)

- Optimize repeat healthcheck

## v0.7.11 (2024-05-06)

- Optimize Direct mode ui

## v0.7.10 (2024-05-06)

- Optimize Healthcheck
- Remove proxies position animation, improve performance
- Add Telegram Link
- Update healthcheck policy
- New Check URLTest
- Fix the problem of invalid auto-selection

## v0.7.8 (2024-05-05)

- New Async UpdateConfig
- add changeProfileDebounce
- Update Workflow
- Fix ChangeProfile block
- Fix Release Message Error

## v0.7.7 (2024-05-04)

- Update Selector 2

## v0.7.6 (2024-05-04)

- Update Version
- Fix Proxies Select Error

## v0.7.5 (2024-05-03)

- Fix the problem that the proxy group is empty in global mode.
- Fix the problem that the proxy group is empty in global mode.

## v0.7.4 (2024-05-03)

- Add ProxyProvider2

## v0.7.3 (2024-05-03)

- Add ProxyProvider
- Update Version
- Update ProxyGroup Sort
- Fix Android quickStart VpnService some problems

## v0.7.1 (2024-05-01)

- Update version
- Set Android notification low importance
- Fix the issue that VpnService can't be closed correctly in special cases
- Fix the problem that TileService is not destroyed correctly in some cases
- Adjust tab animation defaults
- Add Telegram in README_zh_CN.md
- Add Telegram

## v0.7.0 (2024-04-30)

- update mobile_scanner
- Initial commit
