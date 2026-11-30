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

## 没做的，和原因

1. **home 目录本身由 GUI 指定。** 一个同用户进程可以连上 Core，把 home 设成别的目录，再读那里的文件。要堵住，需要 Helper 把调用者 SID 交给 Core，Core 核对 home 目录的所有者（还要处理以管理员身份运行过一次、目录所有者变成 Administrators 的情况）。这一步要在 Windows 实机上验，没有 Windows 环境不做，以免把所有用户的 TUN 弄坏。
2. **mihomo 内部的文件读写**不经 `os.Root`。要改得改 mihomo 本身，或者做 RFC 里的方案一/二（Core 降为用户权限、只留一个最小的 TUN/路由 broker；或数据操作在用户 token 下进行）。这是架构改动，留给单独的 issue。
3. 同用户进程本来就能读写这个用户自己的文件，所以本页的边界针对的是“借 SYSTEM 权限读到用户本来读不到的东西”，不是同用户进程之间的隔离。
