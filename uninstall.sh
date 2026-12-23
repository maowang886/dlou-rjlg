#!/bin/sh
# uninstall.sh - 卸载 campus-login（在仓库目录内以 root 执行）
# 用法:
#   sh uninstall.sh        # 交互确认
#   sh uninstall.sh -y     # 跳过确认

set -u

[ "$(id -u)" = "0" ] || { echo "错误: 请用 root 身份执行" >&2; exit 1; }

# 已安装维护工具时直接交给它处理（逻辑一致）
if [ -x /usr/bin/campus-login-ctl ]; then
    exec /usr/bin/campus-login-ctl uninstall "$@"
fi

if [ "${1:-}" != "-y" ] && [ "${1:-}" != "--yes" ]; then
    printf '确认卸载 campus-login 并删除配置和凭据？[y/N] '
    read -r ans
    case "$ans" in
        y|Y|yes|YES) ;;
        *) echo "已取消"; exit 0 ;;
    esac
fi

if [ -x /etc/init.d/campus-login ]; then
    /etc/init.d/campus-login stop 2>/dev/null || true
    /etc/init.d/campus-login disable 2>/dev/null || true
fi

rm -f /usr/bin/campus-login.sh /usr/bin/campus-login-ctl \
      /usr/lib/campus-login/credentials.sh \
      /etc/config/campus-login /etc/init.d/campus-login \
      /etc/hotplug.d/iface/99-campus-login \
      /etc/campus-login/credentials \
      /tmp/campus-login.log /tmp/campus-login.cookies /tmp/campus-login.userindex
rmdir /usr/lib/campus-login 2>/dev/null || true
rmdir /etc/campus-login 2>/dev/null || true

echo "已卸载 campus-login"
