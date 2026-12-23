# campus-login

大连海洋大学校园网（锐捷 ePortal）OpenWrt 自动登录脚本，加固版。

把仓库放到 GitHub 后，在路由器上拉取压缩包、解压、进入目录执行 `sh install.sh` 即可。

## 固件与网络环境

### 固件

本项目使用的 OpenWrt 固件来自 [ZqinKing/wrt_release](https://github.com/ZqinKing/wrt_release)。

相比其他一些 OpenWrt 固件，该固件在**无线中继**模式下可以正确获取到校园网 DHCP 分配的 IP（`172.22.x.x`）。只有路由器自己拿到了校园网地址，脚本才能探测到门户劫持页并提取登录参数；其他固件在中继模式下可能拿不到校园网 IP，表现为脚本提示“未找到门户跳转 URL”。

### 无线中继

- 将无线中继接口作为 WAN（或确保默认路由走中继接口），确认路由器已拿到 `172.22.x.x` 地址：

  ```sh
  ifstatus wan
  ```

- 手机/电脑连接路由器自己的 Wi-Fi，不要直接连校园网 SSID，否则会占用账号名额。

### DNS 设置（建议）

建议把路由器 DNS 设置为校园内部 DNS。校园网 DHCP 下发的 DNS 为 `210.30.64.6`。

LuCI 路径：**网络 → 接口 → WAN → 编辑 → 高级设置**，取消勾选“使用对端通告的 DNS 服务器”，在“使用自定义 DNS 服务器”中填入 `210.30.64.6`，保存并应用。

命令行方式（假设 WAN 逻辑接口名为 `wan`，无线中继场景请按实际接口名替换）：

```sh
uci set network.wan.peerdns='0'
uci set network.wan.dns='210.30.64.6'
uci commit network
/etc/init.d/network restart
```

另外，建议在 DNS 设置里把门户域名 `net.dlou.edu.cn` 映射到 `172.16.204.77`，避免 DNS 解析异常时无法访问门户：

- LuCI：**网络 → DHCP/DNS → 主机名映射（Hostnames）**，添加主机名 `net.dlou.edu.cn`，IP 填 `172.16.204.77`，保存并应用。
- 或直接写入 `/etc/hosts`：

  ```sh
  echo '172.16.204.77 net.dlou.edu.cn' >> /etc/hosts
  /etc/init.d/dnsmasq restart
  ```

两项可以同时配置：WAN 使用校园 DNS，`net.dlou.edu.cn` 再做静态映射兜底。以上 DNS 与门户 IP 仅适用于大连海洋大学校园网。

## 仓库结构

```
.
├── README.md
├── install.sh                      安装脚本（在路由器上执行这个）
├── uninstall.sh                    卸载脚本（交互确认，可加 -y）
└── files/
    ├── campus-login.sh             主程序（不含任何学号/密码）
    ├── credentials.sh              凭据读取模块
    ├── campus-login-ctl            维护工具（状态/日志/下线/改密/卸载）
    ├── campus-login.config         默认配置（仅非敏感项）
    ├── campus-login.init           procd 服务
    └── 99-campus-login.hotplug     WAN 口 ifup 触发登录
```

## 路由器安装

> 以下命令把 `<你的用户名>/<仓库名>` 换成你的 GitHub 地址；默认分支按 `main` 写，若是 `master` 请自行替换。在路由器上以 root 执行。

### 方式一：下载 tar.gz（推荐，无需安装 git）

```sh
curl -L -o /tmp/campus-login.tar.gz https://github.com/<你的用户名>/<仓库名>/archive/refs/heads/main.tar.gz
cd /tmp && tar -xzf campus-login.tar.gz
cd campus-login-main
sh install.sh
```

如果路由器没有 `curl`，把第一条换成 `wget -O /tmp/campus-login.tar.gz <上面的链接>`；也可以先在电脑下载，再 `scp` 到路由器 `/tmp/`。

### 方式二：git clone（路由器已装 git 时）

```sh
git clone https://github.com/<你的用户名>/<仓库名>.git /tmp/campus-login
cd /tmp/campus-login
sh install.sh
```

### 非交互安装

```sh
CAMPUS_USERNAME=你的学号 CAMPUS_PASSWORD=你的密码 sh install.sh
```

安装脚本会提示输入学号和密码（密码不回显），不支持把密码写在命令行参数里。

## 安装后文件位置

| 路径 | 权限 | 说明 |
|---|---|---|
| `/usr/bin/campus-login.sh` | 755 | 主程序 |
| `/usr/bin/campus-login-ctl` | 755 | 维护工具 |
| `/usr/lib/campus-login/credentials.sh` | 644 | 凭据读取模块 |
| `/etc/campus-login/credentials` | 600（目录 700） | 凭据：`username=...` / `password=...` |
| `/etc/config/campus-login` | 644 | 非敏感配置 |
| `/etc/init.d/campus-login` | 755 | 开机自启守护 |
| `/etc/hotplug.d/iface/99-campus-login` | 644 | WAN 口重连触发登录 |

运行时状态文件：`/tmp/campus-login.userindex`（600，保存 `userIndex` 供下线使用）、`/tmp/campus-login.log`、`/tmp/campus-login.cookies`。

## 维护命令

安装后可直接使用 `campus-login-ctl`（在任意目录执行）：

```sh
campus-login-ctl status      # 在线状态 + 守护进程 + 开机自启
campus-login-ctl log         # 实时看日志（Ctrl-C 退出）
campus-login-ctl login       # 手动登录一次
campus-login-ctl logout      # 账号下线（停止守护、关闭自启并注销会话）
campus-login-ctl online      # 重新上线（开启开机自启并启动守护）
campus-login-ctl restart     # 重启守护（改配置后）
campus-login-ctl stop        # 停止守护
campus-login-ctl start       # 启动守护
campus-login-ctl enable      # 开启开机自启
campus-login-ctl disable     # 关闭开机自启
campus-login-ctl passwd      # 交互修改学号/密码并自动重启
campus-login-ctl uninstall   # 卸载（会二次确认）
campus-login-ctl help        # 帮助
```

### 账号下线说明

`campus-login-ctl logout`（别名 `offline`）会：

1. 先停止守护进程并关闭开机自启，避免刚下线又被自动登录；
2. 使用登录时保存在 `/tmp/campus-login.userindex` 的 `userIndex` 调用门户 `InterFace.do?method=logout` 注销；
3. 没有会话文件时，尝试通过 `redirectortosuccess.jsp` 获取 `userIndex`，仍失败则按账号密码注销该账号的在线会话。

下线后路由器不再自动登录；需要恢复时执行：

```sh
campus-login-ctl online
```

`online`（别名 `up`）会重新开启开机自启并启动守护，守护启动后会自动登录。

也可以使用原始命令：

```sh
tail -f /tmp/campus-login.log          # 看日志
sh /usr/bin/campus-login.sh check      # 检查在线状态
sh /usr/bin/campus-login.sh login      # 手动登录一次
sh /usr/bin/campus-login.sh logout     # 手动注销当前会话
/etc/init.d/campus-login restart       # 重启守护
reboot                                 # 重启路由器验证自启
```

改密码也可以重新进入仓库目录执行 `sh install.sh`，只更新凭据，不动其它配置。

## 配置说明

编辑 `/etc/config/campus-login` 后执行 `/etc/init.d/campus-login restart` 生效：

- `enabled`：1 启用 / 0 禁用
- `check_interval`：探测间隔秒数，最小 5，默认 30
- `probe_url`：在线探测地址，默认 `http://captive.apple.com/hotspot-detect.html`
- `portal_host`：门户主机名，默认 `net.dlou.edu.cn`（与 DNS 映射配合使用）
- `kick_other`：默认 0；设为 1 时，若提示同时在线上限会先注销同账号其它终端（会把手机/电脑踢下线）
- `register_mac`：默认 0；实验性把路由器 WAN MAC 注册为 MAC 免认证（门户需支持 MAB）

> `kick_other`、`register_mac` 属于偏激进的功能，可能违反校园网使用规定，默认关闭，请自行评估风险。

## 凭据与隐私

- 学号和密码只保存在 `/etc/campus-login/credentials`（600，仅 root 可读）。
- 主程序通过 `credentials.sh` 逐行解析该文件，不 `source`，不会执行文件内容。
- 密码通过 stdin 传给 `curl`，不会出现在 `ps` 命令行参数中。
- 若从旧版脚本升级：安装时会写入新凭据文件，并自动删除 `/etc/config/campus-login` 里残留的 `option username/password`。

## 卸载

在仓库目录内执行（会提示确认）：

```sh
sh uninstall.sh
```

或直接使用已安装的维护工具：

```sh
campus-login-ctl uninstall
```

跳过确认（例如自动化脚本）：

```sh
sh uninstall.sh -y
```

卸载会停止并禁用服务，删除主程序、维护工具、凭据模块、配置、启动脚本、hotplug 脚本、凭据文件以及 `/tmp` 下的日志、cookie 和会话文件，不会动路由器其它配置。

## 前提与排查

- 固件来自 [ZqinKing/wrt_release](https://github.com/ZqinKing/wrt_release)，无线中继可正确获取校园网 IP。
- 路由器 WAN 已接入校园网并拿到 `172.22.x.x` 地址（`ifstatus wan` 查看）。
- 建议 WAN 使用校园 DNS `210.30.64.6`，并将 `net.dlou.edu.cn` 映射到 `172.16.204.77`。
- 需要 `curl`：`opkg update && opkg install curl`。
- 提示“未找到门户跳转 URL”：WAN 未接入校园网、未拿到 `172.22.x.x` 地址，或网络已经畅通。
- 提示“同时在线上限已满”：先断开手机/电脑的校园网，或把 `kick_other` 设为 `1`。
- 无法访问门户或下线失败：检查 DNS 是否为 `210.30.64.6`、`net.dlou.edu.cn` 是否解析到 `172.16.204.77`。
- 手机/电脑请连接路由器自己的 Wi-Fi，不要直接连校园网 SSID，否则会占用账号名额。
## Star History

<a href="https://www.star-history.com/?repos=maowang886%2Fdlou-rjlg&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=maowang886/dlou-rjlg&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=maowang886/dlou-rjlg&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=maowang886/dlou-rjlg&type=date&legend=top-left" />
 </picture>
</a>
