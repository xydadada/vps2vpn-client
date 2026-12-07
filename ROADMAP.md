# 功能计划（还没做的）

> **已冻结（2026-12-04）**：用户说客户端「就这样吧」，不主动加新功能。本页只作参考，用户点名要做某一项时再看。

2026-11-23 用户定的功能范围里，已经发布的（出口检测、Claude 环境检查、网络诊断、一键反馈、设备管理、节点状态、AI 节点推荐、网站测试、二维码、断开所有连接、系统代理守护等）已从这里删掉，记录在 `HISTORY.md` 和各版本的 GitHub Release 说明里。

**排期**：按服务端 `docs/goals.md` 的优先级，下面这些排在 1.0.35 和界面细节打磨之后。原则不变：**能用就行，不求严谨**，结果只写结论。做完一项就从这里删掉，并在 `STATUS.md` 里记一笔。

## 一、第一期剩下的

- **服务可用性扩充**：在 `core/service_check.go` 加探测、在 `assets/images/services/` 加图标。AI：Claude API（`api.anthropic.com`）、Perplexity、Grok、Copilot；其他：Instagram、X、PayPal、Steam。
- **真实测速**：用 Cloudflare 的 `speed.cloudflare.com/__down?bytes=` 和 `__up`，经由当前节点测下载、上传。只显示两个数字和一句结论。
- **规则测试**：输入网址或 IP，显示命中哪条规则、走哪个节点。用户说过「不是很想搞」又要过，**做之前先问用户**。
- **自定义延迟测试网址**：节点页可选测延迟用的网址（预设 gstatic generate_204、Cloudflare、Apple captive，也能手填），选择要保存。
- **流量排行**：按应用列出实时流量。服务端开关已有（`api/me` 的 `features.traffic_rank`，0.2.36 起）；客户端读到 `true` 才显示，读不到默认不显示。

## 二、第二期剩下的（2026-11-23 用户说「都可以加上」）

- 托盘显示网速、网速悬浮窗。
- 轻量模式：关窗口时连界面一起退出，只留核心。
- 按 Wi‑Fi 自动切换：连到家里的 Wi‑Fi 自动断开或切直连。
- 本机流量统计图：按天、按月。
- 广告 / 恶意网站拦截：一个开关，用现成规则集。
- WARP 叠加出口、抗封锁选项（TLS 分片等）：改动大，**先写评估给用户看过再做**。
- 有空再做：断线自动重连并通知、断网保护（kill switch）、流量快用完或快到期提醒、按应用分流、「这个网站走代理 / 直连」输入框。

## 三、不做的

浏览器指纹、WebRTC 泄漏、国内外 DNS 解析对比、路由追踪（traceroute / MTR）、节点端口检测。

## 四、可以借鉴的做法（2026-11-23 读过源码，接口都实测过；只借方法，不抄代码）

参考的项目：lmc999/RegionRestrictionCheck（流媒体/AI 解锁脚本）、xykt/IPQuality（IP 体检脚本）、jason5ng32/MyIP（ipcheck.ing，MIT）、clash-verge-rev。只借方法（查哪个网址、看哪个字段），不抄代码。
- **可以顺手加的检测**（同上，都是一个请求就能判断）：
  - Google 搜索要不要验证码：`https://www.google.com/search?q=curl` 返回里有 `unusual traffic from` 就说明 IP 被 Google 当成可疑；
  - Apple 地区：`https://gspe1-ssl.ls.apple.com/pep/gcc` 直接返回国家代码；
  - YouTube CDN：`https://redirector.googlevideo.com/report_mapping` 显示分配到哪个机房；
  - 其他：Google Play 地区、Steam 货币、维基百科能否编辑、Reddit。
- **真实测速**（MyIP 的方法）：下载用 `https://speed.cloudflare.com/__down?bytes=25000000`，上传向 `https://speed.cloudflare.com/__up` POST 数据，各测两三次取中间值。`https://speed.cloudflare.com/cdn-cgi/trace` 的 `colo=` 显示测速机房。MyIP 用 4×50MB 下载、4×15MB 上传，我们用小一点，省流量。
- **规则测试**：对用户输入的网址发一个请求，然后在核心的连接列表里找这个域名，读出它命中的规则和走的节点链。
- **自定义延迟测试网址**（clash-verge-rev 的做法）：
  - 设置里有一个全局"默认延迟测试网址"（`default_latency_test`）；
  - 节点页每个分组的标题栏有一个输入框，可以临时换成别的网址，留空就用全局的；
