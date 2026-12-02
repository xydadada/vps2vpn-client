# Core 的文件访问边界（#177）

Windows 上 TUN 模式由 Helper 服务（LocalSystem）启动 Core，所以 Core 也以 SYSTEM 运行。能连上 Core 的进程只有安装 owner 本人和 SYSTEM（管道 DACL + 中等完整性，C-17；连接方复查，C9-04/C9-05），但连上之后，凡是“按路径读文件”的方法过去用的都是 SYSTEM 的权限。本页记录每个碰文件的方法现在的边界。

## 谁能连、能做什么、用谁的权限

| Core 方法 | 文件对象 | 路径从哪来 | 现在的边界 |
|---|---|---|---|
| `readConfig` `validateConfig` `decryptConfig` `getProfileBase` `getProfileOutbounds` `convertProxies` `dumpRuleSet`，`setupConfig`/`buildProfile` 的 `base.path` | 读 | GUI 传的路径 | **只能读 home 目录下的文件**（`home_files.go`）：路径必须是 home 之下的绝对路径，经 `os.Root` 打开，`..`、绝对符号链接、指向 home 外的链接或 junction 在打开时就被拒绝。home 外的路径返回 `path is outside the Core home directory` |
| 运行配置 `config.yaml`、spill 响应 `responses/` | 写 | Core 自己拼 | 固定在 home 下；spill 目录已有“不跟随链接”的检查 |
| `compileRuleSet` | 读写 | 规则集**名字**，不是路径 | `ruleSetCachePath` 只接受安全文件名；临时文件新建、不穿过已有链接 |
| `clearEffect` | 删除 | profile ID（int64） | 只能删 `home/profiles/providers/<数字>` |
| mihomo 自己的 provider、geo、cache.db | 读写 | 配置里的 `path:` | mihomo 要求在 home 下（`IsSafePath`）；不经 `os.Root`，链接可以带出去，见下面“没做的” |

GUI 侧配合：`validateConfigWithData` 的临时文件改放到数据目录（`appPath.coreTempFilePath`），不再放系统临时目录。其他传给 Core 的路径（订阅文件、它旁边的 `.tmp`、provider 缓存）本来就在数据目录下。

## home 目录绑定到调用者（#307）

home 目录由 GUI 在 init 时指定。Windows 上 Helper 以 LocalSystem 启动 Core，并通过环境变量 `VPS2VPN_CORE_OWNER_SID` 把服务的所有者 SID 交给它。有这个变量时，`handleInit` 先调用 `anchorHome`（`home_anchor_windows.go`），下面任何一条不满足就拒绝 init（Core 不设 home，所有按路径的读取继续被拒）：

- 用不跟随末端 reparse point 的方式打开目录，必须是普通目录，不能是链接或 junction；
- 目录的最终路径（`GetFinalPathNameByHandle`）必须等于请求的路径，所以路径上任何一级有 junction 或链接都会被发现；
- 目录所有者必须是调用者，或者 Administrators（以管理员身份运行过一次时建出来的目录）；
- 目录必须在调用者的用户配置文件目录（注册表 ProfileList 里的 `ProfileImagePath`，同样取最终路径）之下。

通过后 Core 一直持有这个目录句柄，不给 `FILE_SHARE_DELETE`，所以 Core 运行期间，这个目录和它上面的各级目录都不能被改名或换掉。app 自己启动的 Core（不经 Helper）没有这个变量，本来就以用户身份运行，不检查。

## 没做的，和原因

1. **mihomo 内部的文件读写**不经 `os.Root`。要改得改 mihomo 本身，或者做 RFC 里的方案一/二（Core 降为用户权限、只留一个最小的 TUN/路由 broker；或数据操作在用户 token 下进行）。这是架构改动，留给单独的 issue。
2. 同用户进程本来就能读写这个用户自己的文件，所以本页的边界针对的是“借 SYSTEM 权限读到用户本来读不到的东西”，不是同用户进程之间的隔离。
