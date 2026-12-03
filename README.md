# 浙大校园网自动认证

通过 Windows 任务计划程序维持 `ZJUWLAN` 的网页认证。开机和 Wi-Fi 重连时检查，运行期间每五分钟补查一次。校园网网关确认在线时只读取状态，确认掉认证时尝试一次登录。

仓库也提供 [OpenWrt 部署指南和示例](openwrt/README.md)，适合已有校园网登录脚本的路由器。

## Windows 安装

需要 Windows 自带的 PowerShell 5.1、`curl.exe` 和管理员权限。已在 Windows 11 的 `ZJUWLAN` 上验证在线检查。

1. 在仓库点击 **Code → Download ZIP**，解压整个目录。在 Windows 网络设置中连接 `ZJUWLAN` 并开启自动连接。
2. 双击 `Setup.cmd`，批准管理员权限请求，在本机控制台输入校园网账号和密码。密码输入时隐藏，由 Windows DPAPI 加密保存在本机。
3. 出现 `Installed and started ZJU-CampusAuth` 后按 Enter。双击 `Status.cmd` 查看运行状态。

修改校园网密码或升级版本时，运行新版目录中的 `Setup.cmd`。要卸载，运行 `Remove.cmd`。计划任务叫 `ZJU-CampusAuth`，默认安装目录为 `C:\Program Files\ZJU-CampusAuth`。

## Windows 运行行为

| 场景 | 行为 |
| --- | --- |
| 开机 | 系统任务约 20 秒后检查，可在登录桌面之前运行 |
| 重新连上 `ZJUWLAN` | 收到 Wi-Fi 接入事件后约 8 秒检查，等待 IPv4 就绪 |
| Wi-Fi 一直连着，但校园网认证到期 | 每五分钟补查。网关明确返回未认证才登录 |
| 已在线 | 保留现有会话，程序只读在线状态 |
| 电脑睡眠或关机 | 活跃后继续。任务不会主动唤醒电脑 |

五分钟巡检已经覆盖原先独立每日检查的用途，发布版只有开机、重连和五分钟巡检。每次巡检为短时进程。机器没接入 `ZJUWLAN` 或网关暂时不可达时，程序等待后续检查。

| 日志 | 含义 |
| --- | --- |
| `Online (Online)` | 学校网关确认了本机在线 |
| `LoginResult Accepted` | 网关接受本次认证或报告本机已在线 |
| `LoginResult Rejected` | 网关拒绝认证。同一次掉线不会反复尝试，重新接入、重启或重新安装后可再次尝试 |
| `Unavailable (Unavailable)` | 暂时无法确认网关状态，后续继续只读检查 |

## 目录结构

| 路径 | 用途 |
| --- | --- |
| `Setup.cmd`、`Status.cmd`、`Remove.cmd` | 安装、查看状态和卸载 |
| `Install.ps1` | 注册 Windows 计划任务与保存本机凭据 |
| `CampusAuth.ps1`、`Srun.cs` | 检查会话、控制重试和计算网页登录参数 |
| [`openwrt/`](openwrt/) | 路由器的巡检包装、hotplug 和 cron 部署示例 |
| [`REPORT.md`](REPORT.md)、[`LOG.md`](LOG.md) | 实现说明、验证范围和变更记录 |

校园网登录和账号申领说明见 [浙江大学信息技术中心](https://itc.zju.edu.cn/90690/list.htm)。
