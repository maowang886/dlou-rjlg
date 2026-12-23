#!/bin/sh
# credentials.sh - 校园网凭据读取模块（加固版）
#
# 数据文件: /etc/campus-login/credentials（目录 700、文件 600）
# 格式（每行一个键值，仅逐行解析，绝不 source 数据文件，避免任意代码执行）:
#   username=学号或工号
#   password=密码
#
# 可通过环境变量 CAMPUS_CRED_FILE / CAMPUS_CRED_DIR 覆盖路径（主要用于测试）。

CRED_DIR="${CAMPUS_CRED_DIR:-/etc/campus-login}"
CRED_FILE="${CAMPUS_CRED_FILE:-$CRED_DIR/credentials}"

cred_file_perms() {
    [ -f "$CRED_FILE" ] || return 1
    # OpenWrt(busybox) 用 -c，macOS/BSD 回退 -f
    stat -c '%a' "$CRED_FILE" 2>/dev/null || stat -f '%Lp' "$CRED_FILE" 2>/dev/null || true
}

# 返回 0 表示权限安全（600/400）或无法判断（无 stat 命令）
cred_check_perms() {
    perms="$(cred_file_perms 2>/dev/null)" || return 0
    [ -n "$perms" ] || return 0
    case "$perms" in
        600|400) return 0 ;;
        *) return 1 ;;
    esac
}

# 读取凭据到 CRED_USERNAME / CRED_PASSWORD
cred_load() {
    CRED_USERNAME=""
    CRED_PASSWORD=""
    [ -f "$CRED_FILE" ] && [ -r "$CRED_FILE" ] || return 1
    cr="$(printf '\r')"
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%"$cr"}"
        case "$line" in
            ''|'#'*) continue ;;
            username=*) CRED_USERNAME="${line#username=}" ;;
            password=*) CRED_PASSWORD="${line#password=}" ;;
        esac
    done < "$CRED_FILE"
    [ -n "$CRED_USERNAME" ] && [ -n "$CRED_PASSWORD" ]
}

# 原子写入凭据文件（目录 700、文件 600）
cred_write() {
    cred_u="$1"
    cred_p="$2"
    [ -n "$cred_u" ] && [ -n "$cred_p" ] || return 2
    case "$cred_u$cred_p" in
        *"
"*) return 2 ;;
    esac
    mkdir -p "$CRED_DIR" 2>/dev/null || return 1
    chmod 700 "$CRED_DIR" 2>/dev/null || true
    cred_old_umask="$(umask)"
    umask 077
    cred_tmp="$CRED_DIR/.credentials.$$"
    if printf 'username=%s\npassword=%s\n' "$cred_u" "$cred_p" > "$cred_tmp" \
        && chmod 600 "$cred_tmp" \
        && mv -f "$cred_tmp" "$CRED_FILE"; then
        chmod 600 "$CRED_FILE" 2>/dev/null || true
        umask "$cred_old_umask"
        return 0
    fi
    rm -f "$cred_tmp" 2>/dev/null || true
    umask "$cred_old_umask"
    return 1
}
