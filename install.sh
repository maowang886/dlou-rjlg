#!/bin/sh
# install.sh - 校园网自动登录（锐捷 ePortal）OpenWrt 安装脚本（加固版）
#
# 用法（在解压后的仓库目录内以 root 执行）:
#   sh install.sh
#   CAMPUS_USERNAME=学号 CAMPUS_PASSWORD=密码 sh install.sh
#
# 说明:
#   - 从同目录的 files/ 读取程序文件并安装到路由器。
#   - 凭据单独保存在 /etc/campus-login/credentials（目录 700、文件 600），
#     由 /usr/lib/campus-login/credentials.sh 模块逐行解析，主程序不含任何学号/密码。
#   - 可重复执行；已存在的 /etc/config/campus-login 会保留，只更新凭据并重载服务。
#   - 若旧版配置里有明文 option username/password，会自动迁移到凭据文件并从配置中删除。
#   - 前提: 路由器 WAN 已接入校园网并拿到 172.22.x.x 地址（DHCP 客户端）。

set -u

say() { printf '%s\n' "$*"; }
die() { printf '错误: %s\n' "$*" >&2; exit 1; }

DIR="$(cd "$(dirname "$0")" && pwd)"
FILES="$DIR/files"
[ -d "$FILES" ] || die "未找到 $FILES，请在解压后的仓库目录内执行 sh install.sh"
for f in campus-login.sh credentials.sh campus-login-ctl campus-login.config campus-login.init 99-campus-login.hotplug; do
    [ -f "$FILES/$f" ] || die "缺少文件: files/$f"
done

[ "$(id -u)" = "0" ] || die "请用 root 身份执行（ssh root@路由器IP）"

if [ $# -gt 0 ]; then
    die "已移除命令行参数方式（密码会进入 shell 历史/ps）；请直接运行 sh install.sh 交互输入，或使用 CAMPUS_USERNAME / CAMPUS_PASSWORD 环境变量"
fi

# ---------- 1. 取账号密码 ----------
if [ -n "${CAMPUS_USERNAME:-}" ] && [ -n "${CAMPUS_PASSWORD:-}" ]; then
    USERNAME="$CAMPUS_USERNAME"
    PASSWORD="$CAMPUS_PASSWORD"
else
    printf '校园网账号（学号/工号）: '
    read -r USERNAME
    [ -n "$USERNAME" ] || die "账号不能为空"
    printf '校园网密码（输入时不显示）: '
    if [ -t 0 ]; then
        stty -echo 2>/dev/null || true
        trap 'stty echo 2>/dev/null' EXIT INT TERM
        read -r PASSWORD
        stty echo 2>/dev/null || true
        trap - EXIT INT TERM
        printf '\n'
    else
        read -r PASSWORD
    fi
fi
[ -n "${USERNAME:-}" ] || die "账号不能为空"
[ -n "${PASSWORD:-}" ] || die "密码不能为空"
case "$USERNAME$PASSWORD" in *'
'*) die "账号或密码不能包含换行符" ;; esac

# ---------- 2. 安装文件 ----------
say "==> 1/5 安装程序、凭据模块与配置文件..."
mkdir -p /usr/bin /usr/lib/campus-login /etc/config /etc/init.d /etc/hotplug.d/iface /etc/campus-login

cp "$FILES/credentials.sh" /usr/lib/campus-login/credentials.sh
cp "$FILES/campus-login.sh" /usr/bin/campus-login.sh
cp "$FILES/campus-login-ctl" /usr/bin/campus-login-ctl
cp "$FILES/campus-login.init" /etc/init.d/campus-login
cp "$FILES/99-campus-login.hotplug" /etc/hotplug.d/iface/99-campus-login

if [ -f /etc/config/campus-login ]; then
    say "    已存在 /etc/config/campus-login，保留原有配置"
else
    cp "$FILES/campus-login.config" /etc/config/campus-login
fi

chmod 755 /usr/bin/campus-login.sh /usr/bin/campus-login-ctl /etc/init.d/campus-login
chmod 644 /usr/lib/campus-login/credentials.sh /etc/config/campus-login /etc/hotplug.d/iface/99-campus-login
chmod 700 /etc/campus-login

# 兜底：万一下载/解压过程中换行被改坏，统一去掉 CR
for f in /usr/bin/campus-login.sh /usr/bin/campus-login-ctl /usr/lib/campus-login/credentials.sh /etc/config/campus-login /etc/init.d/campus-login /etc/hotplug.d/iface/99-campus-login; do
    sed -i 's/\r$//' "$f" 2>/dev/null || true
done

# ---------- 3. 写入私有凭据文件 ----------
say "==> 2/5 写入私有凭据文件..."
CRED_MODULE=/usr/lib/campus-login/credentials.sh
. "$CRED_MODULE"
cred_write "$USERNAME" "$PASSWORD" || die "写入凭据文件失败（${CRED_FILE}）"
unset PASSWORD CAMPUS_PASSWORD CAMPUS_USERNAME
say "    凭据已写入 ${CRED_FILE}（权限 $(cred_file_perms)）"

# 旧版配置里的明文账号/密码迁移后删除，避免继续留在 644 配置文件中
if grep -q '^[[:space:]]*option[[:space:]]*username[[:space:]]' /etc/config/campus-login 2>/dev/null \
   || grep -q '^[[:space:]]*option[[:space:]]*password[[:space:]]' /etc/config/campus-login 2>/dev/null; then
    sed -i -e '/^[[:space:]]*option[[:space:]]*username[[:space:]]/d' \
           -e '/^[[:space:]]*option[[:space:]]*password[[:space:]]/d' /etc/config/campus-login
    say "    已从 /etc/config/campus-login 移除旧的明文账号/密码字段"
fi

# ---------- 4. 检查 curl ----------
say "==> 3/5 检查 curl 依赖..."
if ! command -v curl >/dev/null 2>&1; then
    say "    未找到 curl，尝试 opkg 安装（需要路由器当前能上网）..."
    (opkg update >/dev/null 2>&1 && opkg install curl >/dev/null 2>&1) || true
fi
if ! command -v curl >/dev/null 2>&1; then
    say ""
    say "!! 路由器缺少 curl，脚本暂时无法登录（文件与账号已写好，装好 curl 后重跑本脚本即可）。"
    say "   任选其一补装："
    say "   A) 把 WAN 临时接手机热点，执行: opkg update && opkg install curl"
    say "      然后把 WAN 切回校园网，再执行: sh install.sh"
    say "   B) 电脑按架构 aarch64_cortex-a53 下载 curl 及依赖 ipk，传到路由器 /tmp/ 后执行:"
    say "      opkg install /tmp/*.ipk"
    exit 1
fi

# ---------- 5. 测试登录 ----------
say "==> 4/5 测试登录（可能需要几秒钟）..."
sh /usr/bin/campus-login.sh login
RC=$?
if [ "$RC" != "0" ]; then
    say ""
    say "!! 登录未成功（退出码 $RC）。最近日志:"
    tail -n 8 /tmp/campus-login.log 2>/dev/null || true
    case "$RC" in
        2) say "提示: 凭据文件缺失或不可读，请重新执行本脚本输入账号密码。" ;;
        3) say "提示: 账号还有其它终端在线。先断开手机/电脑的校园网；或执行下面命令允许自动踢旧终端:"
           say "      uci set campus-login.main.kick_other='1' && uci commit campus-login && /etc/init.d/campus-login restart" ;;
        4) say "提示: 门户返回成功但连通性探测未通过，可能仍在生效中；稍后执行 sh /usr/bin/campus-login.sh check 复查。" ;;
        *) say "提示: ① 确认 WAN 已连上校园网且拿到 172.22.x.x 地址（ifstatus wan）；"
           say "      ② 确认学号与密码正确（密码可在 /etc/campus-login/credentials 中核对，注意权限 600）；"
           say "      ③ 若提示“未找到门户跳转 URL”，说明 WAN 未接入校园网或网络已通。" ;;
    esac
    exit "$RC"
fi

# ---------- 6. 启用服务 ----------
say "==> 5/5 启用开机自启并启动守护..."
/etc/init.d/campus-login enable
/etc/init.d/campus-login restart
sleep 1

say ""
say "全部完成，路由器已自动登录并在后台守护（每 30 秒探测一次，掉线自动重登）。"
say "  - 看状态:   campus-login-ctl status"
say "  - 看日志:   campus-login-ctl log"
say "  - 改密码:   campus-login-ctl passwd（或重新执行 sh install.sh）"
say "  - 重启守护: campus-login-ctl restart"
say "  - 下线:     campus-login-ctl logout（重新上线: campus-login-ctl online）"
say "  - 卸载:     sh uninstall.sh（仓库目录内执行）或 campus-login-ctl uninstall"
say "  - 凭据文件: /etc/campus-login/credentials（600，仅 root 可读）"
say "  - 重启验证: reboot 后等 1~2 分钟，再看日志应出现“登录成功”"
say "  - 手机/电脑请连接路由器自己的 Wi-Fi，不要直接连校园网 SSID，否则会占用账号名额"
