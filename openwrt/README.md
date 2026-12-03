# 在 OpenWrt 上接入校园网自动认证

以下示例适用于路由器通过无线客户端接入 `ZJUWLAN`、用 DHCP 获取 IPv4，并已有可在路由器上执行的浙大网页登录脚本。示例让 OpenWrt 在上游接口就绪时检查，以及每五分钟补查校园会话。登录程序由你在路由器上配置。

## 1. 确认上游接口和登录程序

在 LuCI 的 **网络 → 无线** 中加入 `ZJUWLAN`，客户端网络使用 DHCP。示例将其逻辑接口命名为 `wwan`。若你的系统使用其他逻辑接口名，在下面的 hotplug 和 cron 中替换 `wwan`。可运行以下命令确认 `up` 为 `true` 且 `ipv4-address` 有值。

```sh
ifstatus wwan
```

路由器需要有 `curl`、CA 证书和正确的系统时间。OpenWrt 25.12 及更新版使用 `apk add curl ca-bundle`，用 `opkg` 的版本可在更新软件包索引后运行 `opkg install curl ca-bundle`。参见 [OpenWrt APK 指南](https://openwrt.org/docs/guide-user/additional-software/apk)。

示例调用 `/root/zju-web-auth.sh`，约定它可在无交互、零参数时向校方门户登录，并能从仅 root 可读的本机配置读取账号。若你原有脚本使用其他路径，可修改 `zju-campus-check.sh` 的 `login`。使用旧版 Bash 脚本时，还需按它自己的说明准备 Bash 和 OpenSSL 等依赖。

旧版脚本若原来从位置参数读取用户名和密码，可以改为在脚本内部读取 `/root/zju-web-auth.conf`。例如以下片段放在 Bash 登录脚本的参数读取位置，随后沿用原有登录逻辑。

```sh
. /root/zju-web-auth.conf
username="${ZJU_USERNAME:?missing ZJU_USERNAME}"
password="${ZJU_PASSWORD:?missing ZJU_PASSWORD}"
```

先通过 `umask 077`、`touch /root/zju-web-auth.conf` 和 `chmod 600 /root/zju-web-auth.conf` 创建权限受限的文件，再用路由器上的编辑器录入。下面两个值是示意占位符。

```sh
ZJU_USERNAME='YOUR_CAMPUS_USERNAME'
ZJU_PASSWORD='YOUR_CAMPUS_PASSWORD'
```

若实际密码包含引号，按 shell 字符串规则转义。脚本和配置均留在路由器，仓库仅存放示例。先验证现有的登录脚本能独立执行，再启用后面的自动触发。

## 2. 安装检查和 Wi-Fi 重连触发

把本目录的 `zju-campus-check.sh` 和 `95-zju-campus-auth` 上传到路由器，例如放在 `/tmp`，然后运行以下命令。

```sh
mkdir -p /usr/local/sbin
cp /tmp/zju-campus-check.sh /usr/local/sbin/zju-campus-check.sh
chmod 755 /usr/local/sbin/zju-campus-check.sh
cp /tmp/95-zju-campus-auth /etc/hotplug.d/iface/95-zju-campus-auth
/usr/local/sbin/zju-campus-check.sh wwan
logread -e zju-campus-auth
```

当 `wwan` 在开机或重连后触发 `ifup` 时，[hotplug 示例](95-zju-campus-auth) 会运行检查脚本。检查会绑定到 `wwan` 的当前 IPv4。学校网关确认已在线时安静退出，报告未认证时才调用登录程序。已知 OpenWrt 状态异常可以从系统日志排查。参见 [OpenWrt 网络接口说明](https://openwrt.org/docs/guide-user/network/network_configuration)。

## 3. 加入五分钟巡检

用 `crontab -e` 编辑 root 的现有任务，追加一行并保留末尾换行。

```cron
*/5 * * * * /usr/local/sbin/zju-campus-check.sh wwan
```

```sh
/etc/init.d/cron enable
/etc/init.d/cron restart
```

校园会话到期时，Wi-Fi 接口可能仍保持连接，cron 用于覆盖这种掉认证。路由器示例在每次检查明确发现离线时尝试一次，下一轮 cron 仍可能重试。可以用 `logread -e zju-campus-auth` 查看记录。参见 [OpenWrt Cron 文档](https://openwrt.org/zh/docs/guide-user/base-system/cron)。

若校内域名解析失败，先用 `nslookup net.zju.edu.cn` 检查解析。校园 DNS 可能返回私网地址，若日志明确显示 dnsmasq 重绑定检查拦截，可在 LuCI 的 DHCP/DNS 设置中仅给 `net.zju.edu.cn` 配置例外。继续使用 HTTPS 校验。移除示例时，删去上述 cron 行、检查脚本和 hotplug 文件，再重启 cron。
