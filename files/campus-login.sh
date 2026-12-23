#!/bin/sh
# campus-login.sh - 大连海洋大学 锐捷 ePortal 自动登录脚本（OpenWrt / POSIX sh + curl，加固版）
# 用法: campus-login.sh [login|logout|check|daemon]
# 配置: /etc/config/campus-login（仅非敏感项）
# 凭据: /etc/campus-login/credentials（600），经 /usr/lib/campus-login/credentials.sh 读取
# 说明: 本脚本不包含任何学号/密码，密码也不会出现在 curl 命令行参数中。

umask 077

CONF_FILE="${CONF_FILE:-/etc/config/campus-login}"
CRED_MODULE="${CRED_MODULE:-/usr/lib/campus-login/credentials.sh}"
JAR="${JAR:-/tmp/campus-login.cookies}"
STATE_LOG="${STATE_LOG:-/tmp/campus-login.log}"
USERINDEX_FILE="${USERINDEX_FILE:-/tmp/campus-login.userindex}"

log() {
    msg="$(date '+%Y-%m-%d %H:%M:%S') $*"
    echo "$msg"
    [ -w "$(dirname "$STATE_LOG")" ] && echo "$msg" >> "$STATE_LOG" 2>/dev/null
    command -v logger >/dev/null 2>&1 && logger -t campus-login "$*" 2>/dev/null
    return 0
}

if [ ! -r "$CRED_MODULE" ]; then
    log "错误: 缺少凭据模块 $CRED_MODULE"
    exit 1
fi
# shellcheck disable=SC1090
. "$CRED_MODULE"

load_config() {
    CFG_ENABLED=""; CFG_SERVICE=""; CFG_PROBE_URL=""; CFG_UA=""; CFG_INTERVAL=""
    CFG_KICK=""; CFG_REGISTER_MAC=""; CFG_MAC=""; CFG_WAN_IF=""; CFG_PORTAL_HOST=""
    [ -f "$CONF_FILE" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        line="$(printf '%s' "$line" | tr -d '\r' | sed 's/^[[:space:]]*//')"
        case "$line" in
            option\ *)
                k=$(printf '%s\n' "$line" | awk '{print $2}')
                v=$(printf '%s\n' "$line" | sed -e "s/^[[:space:]]*option[[:space:]]*[^[:space:]]*[[:space:]]*//" -e "s/^'\(.*\)'$/\1/" -e 's/^"\(.*\)"$/\1/')
                case "$k" in
                    enabled)      CFG_ENABLED="$v" ;;
                    service)      CFG_SERVICE="$v" ;;
                    probe_url)    CFG_PROBE_URL="$v" ;;
                    user_agent)   CFG_UA="$v" ;;
                    check_interval) CFG_INTERVAL="$v" ;;
                    kick_other)   CFG_KICK="$v" ;;
                    register_mac) CFG_REGISTER_MAC="$v" ;;
                    portal_host)  CFG_PORTAL_HOST="$v" ;;
                    mac)          CFG_MAC="$v" ;;
                    wan_if)       CFG_WAN_IF="$v" ;;
                esac ;;
        esac
    done < "$CONF_FILE"
}

apply_config() {
    ENABLED="${CAMPUS_ENABLED:-${CFG_ENABLED:-1}}"
    SERVICE="${CAMPUS_SERVICE:-${CFG_SERVICE:-Internet}}"
    PROBE_URL="${CAMPUS_PROBE_URL:-${CFG_PROBE_URL:-http://captive.apple.com/hotspot-detect.html}}"
    PROBE_FALLBACKS="${CAMPUS_PROBE_FALLBACKS:-http://www.msftconnecttest.com/connecttest.txt http://detectportal.firefox.com/success.txt http://connectivitycheck.gstatic.com/generate_204}"
    UA="${CAMPUS_UA:-${CFG_UA:-Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)}}"
    INTERVAL="${CAMPUS_INTERVAL:-${CFG_INTERVAL:-30}}"
    case "$INTERVAL" in ''|*[!0-9]*) INTERVAL=30 ;; esac
    [ "$INTERVAL" -lt 5 ] && INTERVAL=5
    KICK_OTHER="${CAMPUS_KICK_OTHER:-${CFG_KICK:-0}}"
    REGISTER_MAC="${CAMPUS_REGISTER_MAC:-${CFG_REGISTER_MAC:-0}}"
    MAC_ADDR="${CAMPUS_MAC:-${CFG_MAC:-}}"
    WAN_IF="${CAMPUS_WAN_IF:-${CFG_WAN_IF:-}}"
    PORTAL_HOST="${CAMPUS_PORTAL_HOST:-${CFG_PORTAL_HOST:-net.dlou.edu.cn}}"
    CURL_BIN="${CURL_BIN:-curl}"
}

urlencode() {
    URLENC_VAL="$1" LC_ALL=C awk 'BEGIN{
        for (i = 1; i <= 255; i++) ord[sprintf("%c", i)] = i;
        s = ENVIRON["URLENC_VAL"];
        n = length(s);
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1);
            if (c ~ /[A-Za-z0-9._~-]/) printf "%s", c;
            else printf "%%%02X", ord[c];
        }
    }'
}

snippet() {
    printf '%s' "$1" | tr -d '\r\n' | cut -c1-200
}

# 判断门户返回是否为“同时在线数量上限”提示（兼容 JSON 的 \uXXXX 转义）
is_limit_message() {
    case "$1" in
        *上限*|*同时在线*) return 0 ;;
    esac
    printf '%s' "$1" | tr 'A-F' 'a-f' | grep -qF \
        -e '\u4e0a\u9650' \
        -e '\u540c\u65f6\u5728\u7ebf'
}

# 从 JSON 响应中提取 "message" 字段
json_message() {
    printf '%s' "$1" | tr -d '\r\n' | sed -n \
        -e 's/.*"message"[[:space:]]*:[[:space:]]*"\(.*\)"[[:space:]]*,\?[[:space:]]*"\(forwordurl\|keepaliveInterval\|validCodeUrl\|result\)".*/\1/p' \
        -e 's/.*"message"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1
}

# 从被门户劫持的 HTTP 响应（-i，含响应头）里提取跳转 URL：支持 302 Location 与 JS location.href
extract_portal_url() {
    printf '%s' "$1" | tr -d '\r' | sed -n \
        -e "s/.*[Ll]ocation\.href[[:space:]]*=[[:space:]]*'\([^']*\)'.*/\1/p" \
        -e 's/.*[Ll]ocation\.href[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' \
        -e 's/^[Ll]ocation:[[:space:]]*\(https\?:\/\/[^[:space:]]*\).*/\1/p' | head -n 1
}

probe_raw() {
    "$CURL_BIN" -sS -m 10 -A "$UA" -i "$1" 2>/dev/null
}

check_probe_online() {
    cp_url="$1"
    cp_raw="$2"
    [ -n "$cp_raw" ] || return 1
    case "$cp_url" in
        *generate_204*)
            printf '%s' "$cp_raw" | tr -d '\r' | grep -q '^HTTP/[0-9.]* 204' && return 0 ;;
        *msftconnecttest*)
            printf '%s' "$cp_raw" | tr -d '\r' | grep -q 'Microsoft Connect Test' && return 0 ;;
        *detectportal.firefox*)
            printf '%s' "$cp_raw" | tr -d '\r' | grep -qx 'success' && return 0 ;;
        *)
            printf '%s' "$cp_raw" | tr -d '\r' | grep -qi '<title>[[:space:]]*success[[:space:]]*</title>' && return 0 ;;
    esac
    return 1
}

is_online() {
    for probe_u in $PROBE_URL $PROBE_FALLBACKS; do
        probe_r="$(probe_raw "$probe_u")"
        if check_probe_online "$probe_u" "$probe_r"; then
            return 0
        fi
        # 已经是明显的门户劫持页，直接判定离线，不再请求备用地址
        if [ -n "$probe_r" ] && [ -n "$(extract_portal_url "$probe_r")" ]; then
            return 1
        fi
    done
    return 1
}

find_portal_url() {
    for probe_u in $PROBE_URL $PROBE_FALLBACKS; do
        probe_r="$(probe_raw "$probe_u")"
        portal_u="$(extract_portal_url "$probe_r")"
        case "$portal_u" in
            http://*|https://*)
                printf '%s' "$portal_u"
                return 0 ;;
        esac
    done
    return 1
}

valid_url() {
    case "$1" in
        http://*|https://*) ;;
        *) return 1 ;;
    esac
    printf '%s' "$1" | grep -q '[[:space:]]' && return 1
    return 0
}

# 把十六进制 userIndex 还原成明文字符串
hex2str() {
    printf '%s' "$1" | LC_ALL=C awk '{
        n = length($0); out = "";
        for (i = 1; i <= n; i += 2) {
            h = substr($0, i, 2); v = 0;
            for (j = 1; j <= 2; j++) {
                c = substr(h, j, 1);
                if (c >= "0" && c <= "9") d = c + 0;
                else if (c >= "a" && c <= "f") d = index("abcdef", c) + 9;
                else if (c >= "A" && c <= "F") d = index("ABCDEF", c) + 9;
                else d = 0;
                v = v * 16 + d;
            }
            out = out sprintf("%c", v);
        }
        printf "%s", out;
    }'
}

# 保存/读取登录会话（portal_root 与 userIndex），供 logout 使用
save_session() {
    ss_root="$1"
    ss_ui="$2"
    [ -n "$ss_ui" ] || return 0
    ss_tmp="${USERINDEX_FILE}.$$"
    if printf 'portal_root=%s\nuserIndex=%s\n' "$ss_root" "$ss_ui" > "$ss_tmp" 2>/dev/null; then
        chmod 600 "$ss_tmp" 2>/dev/null || true
        mv -f "$ss_tmp" "$USERINDEX_FILE" 2>/dev/null || rm -f "$ss_tmp" 2>/dev/null
    fi
}

load_session() {
    SESSION_ROOT=""
    SESSION_UI=""
    [ -f "$USERINDEX_FILE" ] && [ -r "$USERINDEX_FILE" ] || return 1
    cr="$(printf '\r')"
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%"$cr"}"
        case "$line" in
            portal_root=*) SESSION_ROOT="${line#portal_root=}" ;;
            userIndex=*)   SESSION_UI="${line#userIndex=}" ;;
        esac
    done < "$USERINDEX_FILE"
    [ -n "$SESSION_UI" ]
}

clear_session() {
    rm -f "$USERINDEX_FILE" 2>/dev/null || true
}

wan_mac() {
    if [ -n "$MAC_ADDR" ]; then printf '%s' "$MAC_ADDR"; return 0; fi
    dev="$WAN_IF"
    if [ -z "$dev" ]; then
        dev="$(ip route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit }}')"
    fi
    [ -n "$dev" ] || dev="wan"
    if [ -r "/sys/class/net/$dev/address" ]; then
        cat "/sys/class/net/$dev/address"
    else
        printf '%s' "$dev"
    fi
}

# 可选：把路由器 WAN MAC 注册为“MAC 免认证”（需门户开启 isAlowMab，默认关闭）
register_mac() {
    portal_root="$1"; user_index="$2"
    [ -n "$user_index" ] || { log "register_mac: 未取得 userIndex，跳过"; return 1; }
    mac="$(wan_mac)"
    log "尝试注册 MAC 免认证: mac=$mac"
    rm_body="mac=$(urlencode "$mac")&userIndex=$(urlencode "$user_index")"
    rm_resp="$(printf '%s' "$rm_body" | "$CURL_BIN" -sS -m 15 -A "$UA" \
        -H 'Content-Type: application/x-www-form-urlencoded; charset=UTF-8' \
        --data-binary @- \
        "$portal_root/InterFace.do?method=registerMac" 2>/dev/null)"
    log "registerMac 响应: $(snippet "$rm_resp")"
}

# 可选：注销同账号其它在线终端（仅当 kick_other=1 时使用；默认关闭）
kick_other_sessions() {
    portal_root="$1"
    log "尝试注销同账号其它在线终端..."
    ko_body="userId=$(urlencode "$USERNAME")&pass=$(urlencode "$PASSWORD")"
    ko_resp="$(printf '%s' "$ko_body" | "$CURL_BIN" -sS -m 15 -A "$UA" \
        -H 'Content-Type: application/x-www-form-urlencoded; charset=UTF-8' \
        --data-binary @- \
        "$portal_root/InterFace.do?method=logoutByUserIdAndPass" 2>/dev/null)"
    log "logoutByUserIdAndPass 响应: $(snippet "$ko_resp")"
    sleep 2
}

try_portal_logout() {
    tp_root="$1"
    tp_ui="$2"
    tp_body="userIndex=$(urlencode "$tp_ui")"
    LOGOUT_RESP="$(printf '%s' "$tp_body" | "$CURL_BIN" -sS -m 15 -A "$UA" \
        -H 'Content-Type: application/x-www-form-urlencoded; charset=UTF-8' \
        --data-binary @- \
        "$tp_root/InterFace.do?method=logout" 2>/dev/null)"
    printf '%s' "$LOGOUT_RESP" | grep -q '"result"[[:space:]]*:[[:space:]]*"success"'
}

discover_userindex() {
    du_root="$1"
    du_final="$("$CURL_BIN" -sS -m 10 -A "$UA" -L -o /dev/null -w '%{url_effective}' \
        "$du_root/redirectortosuccess.jsp" 2>/dev/null)"
    printf '%s' "$du_final" | sed -n 's/.*[?&]userIndex=\([^&]*\).*/\1/p' | head -n 1
}

logout_all_sessions() {
    las_root="$1"
    cred_load || return 1
    las_body="userId=$(urlencode "$CRED_USERNAME")&pass=$(urlencode "$CRED_PASSWORD")"
    LOGOUT_RESP="$(printf '%s' "$las_body" | "$CURL_BIN" -sS -m 15 -A "$UA" \
        -H 'Content-Type: application/x-www-form-urlencoded; charset=UTF-8' \
        --data-binary @- \
        "$las_root/InterFace.do?method=logoutByUserIdAndPass" 2>/dev/null)"
    printf '%s' "$LOGOUT_RESP" | grep -q '"result"[[:space:]]*:[[:space:]]*"success"'
}

do_logout() {
    load_session || true
    portal_root="${SESSION_ROOT:-}"
    ui="${SESSION_UI:-}"

    # 没有会话记录时，尝试从劫持页或配置推导门户地址
    if [ -z "$portal_root" ]; then
        pu="$(find_portal_url 2>/dev/null || true)"
        if [ -n "$pu" ]; then
            case "$pu" in
                *\?*) portal_root="${pu%%\?*}"; portal_root="${portal_root%/*}" ;;
            esac
        fi
    fi
    if [ -z "$portal_root" ] && [ -n "${PORTAL_HOST:-}" ]; then
        portal_root="http://${PORTAL_HOST}/eportal"
    fi
    if [ -z "$portal_root" ]; then
        log "无法确定门户地址，无法执行下线"
        return 1
    fi

    if [ -z "$ui" ]; then
        ui="$(discover_userindex "$portal_root" 2>/dev/null || true)"
    fi

    if [ -n "$ui" ]; then
        log "尝试注销当前会话..."
        if try_portal_logout "$portal_root" "$ui"; then
            clear_session
            log "下线成功"
            return 0
        fi
        # 兼容部分门户要求解码后的 userIndex
        case "$ui" in
            *[!0-9a-fA-F]*) ;;
            *)
                if [ "${#ui}" -gt 16 ]; then
                    ui_plain="$(hex2str "$ui")"
                    if [ -n "$ui_plain" ] && [ "$ui_plain" != "$ui" ] && try_portal_logout "$portal_root" "$ui_plain"; then
                        clear_session
                        log "下线成功"
                        return 0
                    fi
                fi ;;
        esac
        log "userIndex 注销未成功: $(snippet "${LOGOUT_RESP:-}")"
    else
        log "未找到已保存的 userIndex，尝试按账号密码注销..."
    fi

    # 兜底：按账号密码注销该账号在线会话
    if logout_all_sessions "$portal_root"; then
        clear_session
        log "下线成功（已注销账号在线会话）"
        return 0
    fi
    if ! is_online; then
        clear_session
        log "当前已离线"
        return 0
    fi
    log "下线失败: $(snippet "${LOGOUT_RESP:-}")"
    return 1
}

do_login() {
    if ! cred_load; then
        log "错误: 未找到或无法读取凭据文件（${CRED_FILE}），请重新执行安装脚本"
        return 2
    fi
    if ! cred_check_perms; then
        log "警告: 凭据文件权限过宽（当前 $(cred_file_perms)），建议执行 chmod 600 ${CRED_FILE}"
    fi
    USERNAME="$CRED_USERNAME"
    PASSWORD="$CRED_PASSWORD"

    if is_online; then
        log "当前已在线，无需登录"
        return 0
    fi

    url="$(find_portal_url)"
    if [ -z "$url" ]; then
        log "未在探测响应中找到门户跳转 URL（WAN 未接入校园网或网络已通）"
        return 1
    fi
    if ! valid_url "$url"; then
        log "门户 URL 非法，已忽略"
        return 1
    fi
    case "$url" in
        *\?*) ;;
        *) log "门户 URL 缺少 queryString"; return 1 ;;
    esac

    base="${url%%\?*}"
    query="${url#*\?}"
    portal_root="${base%/*}"

    log "获取到门户会话参数（queryString ${#query} 字节），开始登录..."
    # 1) GET 门户首页拿 JSESSIONID
    "$CURL_BIN" -sS -m 15 -c "$JAR" -b "$JAR" -A "$UA" -o /dev/null "$url" 2>/dev/null
    chmod 600 "$JAR" 2>/dev/null || true

    # 2) queryString 双重编码；请求体用 stdin 传给 curl，密码不进入命令行/ps
    qs="$(urlencode "$query")"
    qs2="$(urlencode "$qs")"
    u_enc="$(urlencode "$USERNAME")"
    p_enc="$(urlencode "$PASSWORD")"
    s_enc="$(urlencode "$SERVICE")"
    body="userId=${u_enc}&password=${p_enc}&service=${s_enc}&queryString=${qs2}&operatorPwd=&operatorUserId=&validcode=&passwordEncrypt=false"

    attempt=1
    while [ "$attempt" -le 2 ]; do
        resp="$(printf '%s' "$body" | "$CURL_BIN" -sS -m 20 -b "$JAR" -c "$JAR" -A "$UA" \
            -e "$url" \
            -H 'Content-Type: application/x-www-form-urlencoded; charset=UTF-8' \
            --data-binary @- \
            "$portal_root/InterFace.do?method=login" 2>/dev/null)"
        msg="$(json_message "$resp")"
        if printf '%s' "$resp" | grep -q '"result"[[:space:]]*:[[:space:]]*"success"'; then
            log "登录成功: $msg"
            ui_hex="$(printf '%s' "$resp" | sed -n 's/.*"userIndex"[[:space:]]*:[[:space:]]*"\([0-9a-fA-F]*\)".*/\1/p')"
            if [ -n "$ui_hex" ] && [ "${#ui_hex}" -gt 16 ]; then
                UI_PLAIN="$(hex2str "$ui_hex")"
            else
                UI_PLAIN="$ui_hex"
            fi
            save_session "$portal_root" "$ui_hex"
            [ "$REGISTER_MAC" = "1" ] && register_mac "$portal_root" "$UI_PLAIN"
            sleep 2
            if is_online; then
                log "连通性验证通过"
                return 0
            fi
            log "登录返回成功但探测未通过，稍后重试"
            return 4
        fi
        log "登录失败（第 $attempt 次）: ${msg:-$(snippet "$resp")}"
        if is_limit_message "$msg" || is_limit_message "$resp"; then
            if [ "$KICK_OTHER" = "1" ] && [ "$attempt" = "1" ]; then
                kick_other_sessions "$portal_root"
                attempt=$((attempt + 1))
                continue
            fi
            log "提示: 账号同时在线上限已满，请先下线手机/电脑，或设置 kick_other '1'"
            return 3
        fi
        return 1
    done
    return 1
}

load_config
apply_config

case "${1:-login}" in
    check)
        if is_online; then log "在线"; exit 0; else log "离线/被重定向"; exit 1; fi ;;
    login)
        [ "$ENABLED" = "1" ] || { log "已禁用 (enabled=0)"; exit 0; }
        do_login; exit $? ;;
    logout)
        do_logout; exit $? ;;
    daemon)
        log "守护进程启动，探测间隔 ${INTERVAL}s"
        backoff="$INTERVAL"
        while :; do
            load_config
            apply_config
            if [ "$ENABLED" != "1" ]; then
                sleep "$INTERVAL"
                backoff="$INTERVAL"
                continue
            fi
            if is_online; then
                backoff="$INTERVAL"
            else
                do_login
                rc=$?
                if [ "$rc" = "0" ]; then
                    backoff="$INTERVAL"
                else
                    backoff=$((backoff * 2))
                    [ "$backoff" -gt 300 ] && backoff=300
                    log "本次登录未成功（退出码 $rc），${backoff}s 后重试"
                fi
            fi
            sleep "$backoff"
        done ;;
    *)
        echo "用法: $0 [login|logout|check|daemon]" >&2; exit 64 ;;
esac
