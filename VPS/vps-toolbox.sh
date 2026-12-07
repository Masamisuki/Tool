#!/usr/bin/env bash
# ==============================================================================
#  VPS 常用工具箱  (vps-toolbox)
#
#  把常用的一键脚本整合成一个带菜单的入口。
#
#  用法:
#     bash vps-toolbox.sh                # 本地运行
#     curl -fsSL <地址> | bash           # 在线运行（已处理 tty，可正常交互）
#     bash <(curl -fsSL <地址>)
#
#  说明:
#     · 所有需要输入的地方都强制从 /dev/tty 读取，所以 curl|bash 也不会出错
#     · 交互式子脚本的 stdin 也从 /dev/tty 接入
#     · 每项执行完会暂停，按回车回到菜单
# ==============================================================================
set -uo pipefail

VERSION="3.62"

# 安装后的命令名
CMD_NAME="qc"
INSTALL_PATH="/usr/local/bin/${CMD_NAME}"


# BBR / TCP 调优（Eric86777/vps-tcp-tune）
NET_TUNE_URL="https://raw.githubusercontent.com/Eric86777/vps-tcp-tune/refs/heads/main/net-tcp-tune.sh"

# aria2 磁力下载用的公共 tracker（比纯 DHT 找节点快得多）
ARIA2_TRACKERS="udp://tracker.opentrackr.org:1337/announce,udp://open.stealth.si:80/announce,udp://tracker.torrent.eu.org:451/announce,udp://exodus.desync.com:6969/announce,udp://tracker.moeking.me:6969/announce,udp://explodie.org:6969/announce"

# WARP (warp-go) —— fscarmen/warp，纯用户态实现，专治「纯 IPv6 机器没有 IPv4」
WARPGO_URL="https://gitlab.com/fscarmen/warp/-/raw/main/warp-go.sh"

# Docker 官方安装脚本
DOCKER_GET_URL="https://get.docker.com"

# emby-rp 期望版本（Emby-rp 发新版时同步更新；既是提示文案，也是 act_embyproxy 的最低版本校验门槛）
# 门槛提高还能挡住 raw CDN 缓存的旧版，自动切到 jsDelivr 拿修复版
EMBY_RP_VERSION="1.3.8"

# 自身在线地址（自安装/自更新时按顺序尝试，第一个成功即止）
# 只保留官方源和 jsDelivr：第三方加速镜像不受我们控制，内容被换也看不出来，
# 绝不能作为以 root 身份执行的脚本的下载源。
# 可用环境变量覆盖，例如：
#   SELF_URL="https://raw.githubusercontent.com/Masamisuki/Tool/main/VPS/vps-toolbox.sh" \
#     bash vps-toolbox.sh install
SELF_URLS=(
  "${SELF_URL:-https://raw.githubusercontent.com/Masamisuki/Tool/main/VPS/vps-toolbox.sh}"
  "https://cdn.jsdelivr.net/gh/Masamisuki/Tool@main/VPS/vps-toolbox.sh"
)

# 远程脚本内容标志（run_remote 用）：下载后必须包含该行才执行。
# 防的是镜像串货 / CDN 返回错误页 / 地址被换成别的东西；
# 不能防上游仓库本身被投毒（真要防那一层得 pin commit SHA）。
# key 是 run_remote 的第一个参数（显示名）；新增远程脚本时记得在这里补一行。
declare -A REMOTE_MARKERS=(
  ["net-tcp-tune"]="net-tcp-tune.log"
  ["tcpfit"]="单机 TCP 调优代理"
  ["warp-go.sh"]="trap cleanup_resources EXIT INT TERM"
  ["install-lite.sh"]="POSIX installer for systemd Linux and OpenWrt/procd soft routers."
  ["NodeQuality"]="LloydAsp/NodeQuality"
  ["TcpQuality"]="TcpQuality 默认入口"
  ["bbrv3"]="# Managed by Actions-bbr-v3"
  ["get-docker.sh"]="Docker Engine for Linux installation script."
  ["mmwx-install"]="# 妙妙屋X - Xray 服务器管理与订阅拼车系统 安装脚本"
  ["dstatus-install"]="# docs/install-docker/install.sh"
  ["reinstall.sh（用法）"]="### BEGIN reinstall.sh ###"
)

# ---------------------------------------------------------------- tty 检测
# 注意：不能只用 `[ -r /dev/tty ]`，ssh 无 pty 时该判断会误判，
#       必须真正尝试打开一次。
HAVE_TTY=0
if { true < /dev/tty; } 2>/dev/null; then HAVE_TTY=1; fi

# ---------------------------------------------------------------- 颜色
if [ -t 1 ]; then   # 只在 stdout 是终端时上色，重定向/管道里不输出转义符
  RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
  BLUE=$'\033[0;34m'; CYAN=$'\033[0;36m'; MAGENTA=$'\033[0;35m'
  BOLD=$'\033[1m'; DIM=$'\033[2m'; NC=$'\033[0m'
else
  RED=''; GREEN=''; YELLOW=''; BLUE=''; CYAN=''; MAGENTA=''; BOLD=''; DIM=''; NC=''
fi

# ---------------------------------------------------------------- 基础输出
hr()    { printf '%s\n' "${DIM}──────────────────────────────────────────────────────────────${NC}"; }
info()  { printf '  %s\n' "$1"; }
dim()   { printf '  %s%s%s\n' "$DIM" "$1" "$NC"; }
ok()    { printf '  %s✔%s %s\n' "$GREEN" "$NC" "$1"; }
warn()  { printf '  %s⚠%s %s\n' "$YELLOW" "$NC" "$1"; }
err()   { printf '  %s✘%s %s\n' "$RED" "$NC" "$1"; }
step()  { printf '\n%s▸ %s%s\n' "$BOLD" "$1" "$NC"; }

# ---------------------------------------------------------------- 输入（关键）
# 优先读 /dev/tty，保证 `curl | bash` 时也能交互
# 返回非 0 表示读到 EOF（Ctrl+D），调用方应据此退出
ask() {
  local prompt="$1" __var="$2" __in=''
  if [ "$HAVE_TTY" = 1 ]; then
    if ! read -r -p "$prompt" __in < /dev/tty; then printf -v "$__var" '%s' ''; return 1; fi
  else
    if ! read -r -p "$prompt" __in; then printf -v "$__var" '%s' ''; return 1; fi
  fi
  printf -v "$__var" '%s' "$__in"
  return 0
}

pause() {
  local _dummy
  ask $'\n'"${DIM}按回车返回菜单 ...${NC}" _dummy || true
}

confirm() {
  local a
  # 默认 Y：直接回车即确认；读到 EOF（非交互/Ctrl+D）仍按取消处理。
  ask "  ${YELLOW}$1 [Y/n]: ${NC}" a || return 1
  case "$a" in
    ''|[yY]|[yY][eE][sS]) return 0 ;;
    *) return 1 ;;
  esac
}

# 断网 / 不可逆操作专用：不受默认 Y 影响，必须完整输入 yes 才确认；EOF 仍取消。
confirm_explicit() {
  local a
  ask "  ${YELLOW}$1（请输入 yes 确认）: ${NC}" a || return 1
  [ "$a" = "yes" ] && return 0
  return 1
}

# ---------------------------------------------------------------- root 检查
if [ "$(id -u)" -ne 0 ]; then
  printf '%s\n' "${YELLOW}本工具多数功能需要 root 权限。${NC}"
  if [ -f "$0" ] && [ -r "$0" ]; then
    printf '%s\n' "正在尝试用 sudo 重新运行 ..."
    # 不用 sudo -E：默认 sudoers 下普通用户没有 SETENV 权限，-E 会直接失败；
    # 同时 -E 会把调用者的 BASH_ENV / TMPDIR 等带进 root shell。
    # 自定义源只在确实设置过时单独透传。
    if [ -n "${SELF_URL:-}" ]; then
      exec sudo SELF_URL="$SELF_URL" bash "$0" "$@"
    fi
    exec sudo bash "$0" "$@"
  else
    printf '%s\n' "${RED}请用 root 运行，例如： sudo bash vps-toolbox.sh${NC}"
    exit 1
  fi
fi

# ---------------------------------------------------------------- 临时文件清理
# Ctrl+C 时各函数里的 rm 跑不到，这里兜底
# 临时目录名带本进程 PID（见 run_remote / act_flyx），trap 只清自己的，多实例并发不互删
_CLEANUP_FILES=()
_register_tmp() { _CLEANUP_FILES+=("$1"); }
_cleanup_tmp() {
  local f
  if [ "${#_CLEANUP_FILES[@]}" -gt 0 ]; then
    for f in "${_CLEANUP_FILES[@]}"; do rm -f "$f" 2>/dev/null || true; done
  fi
  rm -rf "${TMPDIR:-/tmp}"/vpstool.$$.* 2>/dev/null || true
}
trap _cleanup_tmp EXIT
trap '_cleanup_tmp; exit 130' INT TERM

# ---------------------------------------------------------------- 下载并执行
HAVE_CURL=0; command -v curl >/dev/null 2>&1 && HAVE_CURL=1
HAVE_WGET=0; command -v wget >/dev/null 2>&1 && HAVE_WGET=1

fetch() {   # fetch <url> <outfile>
  local url="$1" out="$2"
  if [ "$HAVE_CURL" = 1 ]; then
    # --max-time 是总超时：连上了但服务器不吐数据时也会退出，不会永远吊着
    curl -q -fsSL --connect-timeout 20 --max-time 120 --retry 2 --retry-delay 2 "$url" -o "$out"
  elif [ "$HAVE_WGET" = 1 ]; then
    wget -q -T 30 -t 2 -O "$out" "$url"
  else
    err "curl / wget 都没有，请先执行「1. 安装基础依赖」"
    return 1
  fi
}

# run_remote <显示名> <url> [解释器] [传给脚本的参数...]
# 下载后会按 REMOTE_MARKERS 校验内容（查不到标志行就不执行），新增脚本记得补标志。
run_remote() {
  local name="$1" url="$2" interp="${3:-bash}"; shift 3 || true
  local tmp rc=0 base dir marker
  # 用 URL 里的文件名落盘：部分脚本会读 $0 判断自身名字（例如 warp-go 的自更新）
  base="$(printf '%s' "${url%%\?*}" | sed 's|.*/||; s|[^A-Za-z0-9._-]|_|g')"
  [ -n "$base" ] || base="script.sh"
  # 临时目录名带上本进程 PID：多实例并发时 trap 只清自己的，不会删掉另一个实例的下载目录
  dir="$(mktemp -d "${TMPDIR:-/tmp}/vpstool.$$.XXXXXX")" || { err "无法创建临时目录"; return 1; }
  tmp="$dir/$base"

  step "下载 $name"
  dim "$url"
  if ! fetch "$url" "$tmp"; then
    err "下载失败（网络不通 / 地址失效 / 被墙）"
    rm -rf "$dir"; return 1
  fi
  if [ ! -s "$tmp" ]; then
    err "下载内容为空"
    rm -rf "$dir"; return 1
  fi
  # 内容校验：先拒掉 HTML 错误页（CDN/镜像返回 200 但内容不对时常见），
  # 再按 REMOTE_MARKERS 核对这就是要跑的那个脚本。
  if head -c 512 "$tmp" | grep -qiE '<!DOCTYPE|<html|404: Not Found|AccessDenied'; then
    err "下载内容是 HTML 错误页，不是脚本，拒绝执行"
    rm -rf "$dir"; return 1
  fi
  marker="${REMOTE_MARKERS[$name]:-}"
  if [ -z "$marker" ]; then
    warn "$name 未在 REMOTE_MARKERS 登记标志行，跳过内容校验（仅剩 HTML 检查）"
  fi
  if [ -n "$marker" ] && ! grep -qF -- "$marker" "$tmp"; then
    err "内容校验失败：下载到的不是 $name（缺少标志行），拒绝执行"
    rm -rf "$dir"; return 1
  fi
  ok "已下载 $(wc -c < "$tmp") 字节"

  step "执行 $name"
  dim "交互式操作请按提示直接输入；Ctrl+C 可中断"
  hr
  if [ "$HAVE_TTY" = 1 ]; then
    "$interp" "$tmp" "$@" < /dev/tty
  else
    "$interp" "$tmp" "$@"
  fi
  rc=$?
  hr
  if [ "$rc" -eq 0 ]; then ok "$name 执行完成"
  elif [ "$rc" -ge 130 ]; then warn "$name 被中断（退出码 $rc）"
  else warn "$name 退出码 $rc，请留意上方输出"; fi
  rm -rf "$dir"
  return "$rc"
}

# ================================================================ 各项功能

# CA 证书是否存在（本地信任库缺失，跟网络无关：精简镜像 / DD 后的系统常没有）
_ca_ok() {
  [ -f /etc/ssl/certs/ca-certificates.crt ] \
    || [ -f /etc/pki/tls/certs/ca-bundle.crt ] \
    || [ -f /etc/ssl/cert.pem ]
}

# 探测 apt/dpkg 前端锁被谁占用（返回进程信息，空表示没占用）
_apt_lock_holder() {
  if command -v fuser >/dev/null 2>&1; then
    local pid
    for pid in $(fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock 2>/dev/null); do
      ps -p "$pid" -o pid=,comm=,args= 2>/dev/null
    done
  else
    ps -eo pid=,comm=,args= 2>/dev/null | grep -E 'apt-get|apt |dpkg|unattended-upgrade' | grep -v grep
  fi
}

act_deps() {
  local missing="" c rc=0 still_missing=""
  step "安装基础依赖：sudo curl wget ca-certificates"
  for c in sudo curl wget; do
    command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
  done
  if [ -z "$missing" ] && _ca_ok; then ok "所需命令都已存在"; return 0; fi
  [ -n "$missing" ] && info "缺少:$missing"
  _ca_ok || info "缺少: ca-certificates（缺了它所有 https 下载都会失败）"

  # 装之前先探测包管理器锁：把 apt 原始报错翻译成可读提示，避免用户一头雾水
  if command -v apt-get >/dev/null 2>&1; then
    local holder
    holder="$(_apt_lock_holder)"
    if [ -n "$holder" ]; then
      warn "检测到 apt 锁正被占用，另一个安装/更新进程可能在跑："
      printf '%s\n' "$holder" | sed 's/^/      /'
      info "常见来源：unattended-upgrades、另一处 apt 操作，或上次安装未结束。"
      info "建议：确认不是卡死后等它结束再试；不要直接删锁文件（可能损坏系统）。"
    fi
  fi

  if   command -v apt-get >/dev/null 2>&1; then apt-get update -y && apt-get install -y $missing ca-certificates; rc=$?
  elif command -v dnf     >/dev/null 2>&1; then dnf install -y $missing ca-certificates; rc=$?
  elif command -v yum     >/dev/null 2>&1; then yum install -y $missing ca-certificates; rc=$?
  elif command -v apk     >/dev/null 2>&1; then apk add --no-cache $missing ca-certificates; rc=$?
  elif command -v pacman  >/dev/null 2>&1; then pacman -Sy --noconfirm $missing ca-certificates; rc=$?
  elif command -v zypper  >/dev/null 2>&1; then zypper -n install $missing ca-certificates; rc=$?
  else err "未识别的包管理器"; return 1; fi

  # 安装后逐个复核：以命令是否真正就位为准，而不是包管理器的返回码
  for c in $missing; do
    if command -v "$c" >/dev/null 2>&1; then ok "$c 安装成功"; else err "$c 仍然缺失"; still_missing="$still_missing $c"; fi
  done
  if ! _ca_ok; then err "ca-certificates 仍然缺失"; still_missing="$still_missing ca-certificates"; fi

  HAVE_CURL=0; command -v curl >/dev/null 2>&1 && HAVE_CURL=1
  HAVE_WGET=0; command -v wget >/dev/null 2>&1 && HAVE_WGET=1

  # 关键修复：只要有依赖没就位就返回 1，让 act_bootstrap 报"部分完成"而不是"完成"
  [ -n "$still_missing" ] && return 1
  [ "$rc" -ne 0 ] && return 1
  return 0
}

act_timezone() {
  local tz="${1:-Asia/Shanghai}"
  step "设置时区为 $tz"
  if command -v timedatectl >/dev/null 2>&1; then
    if timedatectl set-timezone "$tz" 2>/dev/null; then
      ok "已设置：$(timedatectl show -p Timezone --value 2>/dev/null)"
    else
      err "设置失败"; return 1
    fi
  else
    ln -sf "/usr/share/zoneinfo/$tz" /etc/localtime && echo "$tz" > /etc/timezone
    ok "已设置：$(cat /etc/timezone 2>/dev/null)"
  fi
  info "当前时间：$(date '+%Y-%m-%d %H:%M:%S %Z')"
}

act_journal() {
  local f=/etc/systemd/journald.conf size="${1:-500M}"
  step "限制 journald 日志为 $size（单文件 50M）"
  if ! command -v journalctl >/dev/null 2>&1; then err "没有 systemd-journald，跳过"; return 1; fi
  info "清理前：$(journalctl --disk-usage 2>/dev/null | sed 's/^/  /')"
  journalctl --vacuum-size="$size" >/dev/null 2>&1 || true
  [ -f "$f" ] && cp -a "$f" "$f.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null
  touch "$f"
  # 空文件或缺 [Journal] 段时，先补段头，否则追加的配置落在段外会被忽略
  if ! grep -qE '^\[Journal\]' "$f"; then
    # 文件非空且末尾缺换行时先补一个，避免段头粘在上一行末尾
    [ -s "$f" ] && [ -n "$(tail -c 1 "$f" 2>/dev/null)" ] && printf '\n' >> "$f"
    printf '[Journal]\n' >> "$f"
  fi
  if grep -qE '^#?\s*SystemMaxUse=' "$f"; then
    sed -i -E "s|^#?\s*SystemMaxUse=.*|SystemMaxUse=$size|" "$f"
  else
    printf 'SystemMaxUse=%s\n' "$size" >> "$f"
  fi
  if grep -qE '^#?\s*SystemMaxFileSize=' "$f"; then
    sed -i -E 's|^#?\s*SystemMaxFileSize=.*|SystemMaxFileSize=50M|' "$f"
  else
    printf 'SystemMaxFileSize=50M\n' >> "$f"
  fi
  systemctl restart systemd-journald 2>/dev/null && ok "已生效"
  info "生效配置：$(grep -E '^SystemMax(Use|FileSize)=' "$f" | tr '\n' ' ')"
  info "清理后：$(journalctl --disk-usage 2>/dev/null | sed 's/^/  /')"
}

act_bootstrap() {
  step "一键基础初始化（依赖 + 时区 + 日志限制）"
  local failed=""
  act_deps || failed="$failed 依赖"
  echo
  act_timezone || failed="$failed 时区"
  echo
  act_journal || failed="$failed 日志限制"
  echo
  if [ -n "$failed" ]; then
    warn "基础初始化部分完成，未完成：${failed# }"
    case "$failed" in
      *依赖*) info "依赖装不齐会卡住后续所有下载功能，等 apt 释放后重跑菜单 1 即可" ;;
    esac
  else
    ok "基础初始化完成"
  fi
}

# 把 bbr 装成 /usr/local/bin/bbr 真实命令。
# 官方做法是往 ~/.bashrc 写 alias，但 alias 必须 source 或重连 SSH 才生效，
# 所以这里额外落一个可执行文件：任何 shell、任何时刻敲 bbr 都能用。
install_bbr_cmd() {
  local dst="/usr/local/bin/bbr"
  mkdir -p /usr/local/bin 2>/dev/null || { err "无法创建 /usr/local/bin"; return 1; }
  cat > "$dst" <<'BBR_CMD_EOF'
#!/usr/bin/env bash
# bbr —— net-tcp-tune 快捷入口（由 vps-toolbox 安装）
# 等价于官方别名：
#   alias bbr="bash <(curl -q -fsSL ".../net-tcp-tune.sh?$(date +%s)")"
set -uo pipefail
URL="https://raw.githubusercontent.com/Eric86777/vps-tcp-tune/refs/heads/main/net-tcp-tune.sh?$(date +%s)"
TMP="$(mktemp "${TMPDIR:-/tmp}/net-tcp-tune.XXXXXX.sh")"
# Ctrl+C / 中断时也要删掉临时脚本，不在 /tmp 留残留
trap 'rm -f "$TMP"' EXIT
trap 'rm -f "$TMP"; exit 130' INT TERM
if command -v curl >/dev/null 2>&1; then
  curl -q -fsSL --connect-timeout 20 --retry 2 "$URL" -o "$TMP" || { echo "下载 net-tcp-tune.sh 失败" >&2; rm -f "$TMP"; exit 1; }
elif command -v wget >/dev/null 2>&1; then
  wget -q -T 20 -t 2 -O "$TMP" "$URL" || { echo "下载 net-tcp-tune.sh 失败" >&2; rm -f "$TMP"; exit 1; }
else
  echo "需要 curl 或 wget，请先在工具箱里执行「1. 安装基础依赖」" >&2
  exit 1
fi
[ -s "$TMP" ] || { echo "下载内容为空" >&2; rm -f "$TMP"; exit 1; }
if head -c 512 "$TMP" | grep -qiE '<!DOCTYPE|<html|404: Not Found|AccessDenied'; then
  echo "下载内容是 HTML 错误页，不是脚本，拒绝执行" >&2; rm -f "$TMP"; exit 1
fi
if ! grep -qF -- 'net-tcp-tune.log' "$TMP"; then
  echo "内容校验失败：下载到的不是 net-tcp-tune.sh（缺少标志行），拒绝执行" >&2; rm -f "$TMP"; exit 1
fi
bash "$TMP"
rc=$?
rm -f "$TMP"
exit $rc
BBR_CMD_EOF
  chmod +x "$dst" 2>/dev/null || { err "chmod 失败"; return 1; }
  [ -s "$dst" ] || { err "写入失败"; return 1; }
  return 0
}

act_net_tune() {
  step "BBR v3 优化 —— net-tcp-tune"
  info "Eric86777/vps-tcp-tune 主脚本，带完整交互菜单"
  echo

  # 先确保 bbr 命令存在，否则用户装完敲 bbr 会 command not found；
  # 旧版 bbr 没有内容校验，检测到就重装。
  local bbr_ok=0
  if command -v bbr >/dev/null 2>&1 && grep -qF -- 'net-tcp-tune.log' "$(command -v bbr)" 2>/dev/null; then
    bbr_ok=1
  fi
  if [ "$bbr_ok" = 1 ]; then
    ok "bbr 命令已就绪：$(command -v bbr)"
  else
    if command -v bbr >/dev/null 2>&1; then info "bbr 命令是旧版（无内容校验），正在更新 ..."
    else info "先安装 bbr 快捷命令 ..."; fi
    if install_bbr_cmd; then
      ok "已安装 /usr/local/bin/bbr"
      dim "任何 shell 直接敲 bbr 即可，不需要 source"
    else
      warn "bbr 命令安装失败，但下面仍会直接运行调优脚本"
    fi
  fi
  echo

  run_remote "net-tcp-tune" "${NET_TUNE_URL}?$(date +%s)" bash

  echo
  info "以后随时输入 ${BOLD}bbr${NC} 即可再次打开调优菜单"
}

act_tcpfit() {
  step "tcpfit —— 单机 TCP 精细调优"
  info "实测推导参数，不使用抄来的固定值；交互式菜单"
  run_remote "tcpfit" \
    "https://raw.githubusercontent.com/Kylin010/tcpfit/main/tcpfit.sh?$(date +%s)" \
    bash
}

act_bbrv3() {
  step "BBRv3 内核 —— byJoey/Actions-bbr-v3（官方主线 + BBRv3 补丁）"
  info "给 Debian 12+ / Ubuntu 24.04+ 装带 BBRv3 的官方主线内核（apt 装 .deb）"
  echo

  # 只支持 Debian 12+ / Ubuntu 24.04+：先按 /etc/os-release 拦住不支持的系统，
  # 否则 dpkg 检测为空时仍会放行去跑安装脚本（非 Debian 系上必失败，还可能跑一半）。
  local osid="" osver=""
  if [ -f /etc/os-release ]; then
    osid="$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"' | head -n1)"
    osver="$(sed -n 's/^VERSION_ID=//p' /etc/os-release | tr -d '"' | head -n1)"
  fi
  case "$osid" in
    debian)
      if [ "$(printf '%s\n%s\n' "$osver" "12" | sort -V | head -n1)" != "12" ]; then
        err "BBRv3 需要 Debian 12+，当前是 Debian ${osver:-未知}"; return 1
      fi ;;
    ubuntu)
      if [ "$(printf '%s\n%s\n' "$osver" "24.04" | sort -V | head -n1)" != "24.04" ]; then
        err "BBRv3 需要 Ubuntu 24.04+，当前是 Ubuntu ${osver:-未知}"; return 1
      fi ;;
    *) err "BBRv3 只支持 Debian 12+ / Ubuntu 24.04+，当前系统：${osid:-未知} ${osver:-}"; return 1 ;;
  esac

  local up="https://raw.githubusercontent.com/byJoey/Actions-bbr-v3/main/install.sh"

  # ---------- 检测（包名带 -joeyblog-bbrv3） ----------
  local pkgs="" running=0 installed=0
  pkgs=$(dpkg -l 2>/dev/null | awk '/^ii/ && $2 ~ /^linux-image-/ && $2 ~ /joeyblog-bbrv3/ {sub(/^linux-image-/, "", $2); print $2}')
  [ -n "$pkgs" ] && installed=1
  case "$(uname -r)" in *joeyblog-bbrv3*) running=1 ;; esac

  hr
  printf '  %s当前内核%s   : %s\n' "$DIM" "$NC" "$(uname -r)"
  if [ "$running" = 1 ]; then
    ok "BBRv3 内核【已安装，且正在运行】"
  elif [ "$installed" = 1 ]; then
    warn "BBRv3 内核【已安装，但当前没在运行】—— 需要重启"
  else
    warn "BBRv3 内核【未安装】"
  fi
  if [ -n "$pkgs" ]; then
    printf '  %s已装的包%s   :\n' "$DIM" "$NC"
    echo "$pkgs" | sed 's/^/      linux-image-/'
  fi
  printf '  %s拥塞控制%s   : %s\n' "$DIM" "$NC" "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)"
  printf '  %s可用算法%s   : %s\n' "$DIM" "$NC" "$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)"
  printf '  %s队列规则%s   : %s\n' "$DIM" "$NC" "$(sysctl -n net.core.default_qdisc 2>/dev/null)"
  hr
  echo

  warn "上游菜单只用 1（安装/更新）和 9（卸载）"
  dim "  2-8、10-14 都别用 —— 参数一律交给 tcpfit（qc → 3）"
  dim "  原因：qdisc 会打架 / sysctl.d 文件互相覆盖 / 疯批模式与整形相反"
  echo
  dim "  装完算法名仍然是 bbr（补丁替换的是实现，没改名）"
  dim "  → tcpfit 设 bbr 时，实际跑的就是 BBRv3，零配置吻合"
  dim "  ⚠️ 装内核前确认能回退：dpkg -l | grep linux-image"
  echo

  if [ "$installed" = 1 ]; then
    ok "已安装 —— 直接进入上游菜单（不再询问）"
    echo
  else
    if ! confirm "确认执行？"; then warn "已取消"; return 0; fi
    echo
  fi

  # 走 run_remote：落盘 + 非空 + HTML 检查，不再直接管道执行。
  # 上游 install.sh 标志行已对照源码核对（# Managed by Actions-bbr-v3，2026-11-19），REMOTE_MARKERS 里已加 bbrv3。
  run_remote "bbrv3" "$up" bash

  echo
  info "后续："
  dim "  ① 装了新内核 → 重启生效: reboot"
  dim "  ② 重启后验证:        uname -r | grep joeyblog"
  dim "  ③ 再跑 tcpfit 调参数: qc → 3"
  dim "  ④ 卸载:              重跑本项 → 上游菜单选 9"
}

# ============================================================ SSH 加固（内置，替代 key.sh）
# 只做两项：密钥管理 + 修改 SSH 端口。无外部脚本依赖、不装任何软件包。
# 改端口失败会自动回滚到原端口——这是防锁死兜底，不是"恢复原状"功能。

_SSH_MAIN=/etc/ssh/sshd_config
_SSH_DIR=/etc/ssh/sshd_config.d
_SSH_DROPIN="${_SSH_DIR}/00-vpstoolbox.conf"
_SSH_AUTH="${HOME:-/root}/.ssh/authorized_keys"

# SSH 危险操作专用确认：默认 N，回车=取消，只有输入 y/yes 才继续
_ssh_confirm_no() {
  local a
  ask "  ${YELLOW}$1 [y/N]: ${NC}" a || return 1
  case "$a" in
    [yY]|[yY][eE][sS]) return 0 ;;
    *) return 1 ;;
  esac
}

# 探测 init 系统
_ssh_init() {
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    echo systemd
  elif command -v rc-service >/dev/null 2>&1; then
    echo openrc
  else
    echo sysvinit
  fi
}

# 读取当前真正生效的端口：sshd -T 优先，再退回配置文件
_ssh_get_port() {
  local bin="" p=""
  if command -v sshd >/dev/null 2>&1; then bin=sshd
  elif [ -x /usr/sbin/sshd ]; then bin=/usr/sbin/sshd; fi
  [ -n "$bin" ] && p=$("$bin" -T 2>/dev/null | awk 'tolower($1)=="port"{v=$2} END{print v}')
  [ -z "$p" ] && p=$(grep -iE '^[[:space:]]*Port[[:space:]]+' "$_SSH_MAIN" 2>/dev/null | tail -1 | awk '{print $2}')
  [ -z "$p" ] && [ -f "$_SSH_DROPIN" ] && \
    p=$(grep -iE '^[[:space:]]*Port[[:space:]]+' "$_SSH_DROPIN" 2>/dev/null | tail -1 | awk '{print $2}')
  echo "${p:-22}"
}

# 把某文件里的同名全局参数注释掉（第一个 Match 块之后不动，避免误伤差异化配置）
_ssh_comment_param() {
  local param="$1" file="$2" tmp
  [ -f "$file" ] && [ -s "$file" ] || return 0
  tmp=$(mktemp)
  awk -v p="$param" '
    BEGIN { inm=0 }
    tolower($0) ~ /^[[:space:]]*match[[:space:]]/ { inm=1 }
    inm { print; next }
    /disabled by vpstoolbox/ { print; next }
    $0 ~ ("^[[:space:]]*#?[[:space:]]*" p "[[:space:]=][[:space:]]*.*$") {
      line=$0
      sub(/^[[:space:]]*#?[[:space:]]*/, "", line)
      sub(/^[^[:space:]=]+[[:space:]=][[:space:]]*/, "", line)
      sub(/[[:space:]]+$/, "", line)
      if (line=="") print "# " p " (disabled by vpstoolbox)"
      else print "# " p " " line " (disabled by vpstoolbox)"
      next
    }
    { print }
  ' "$file" > "$tmp"
  [ -s "$tmp" ] && cp "$tmp" "$file"
  rm -f "$tmp"
}

# 写端口：优先 drop-in，主配置没加载 .d 目录时退回改主文件
_ssh_set_port() {
  local port="$1" use_dir=0 conf tmp
  if [ -d "$_SSH_DIR" ] && grep -qiE '^[[:space:]]*Include[[:space:]]+.*sshd_config\.d' "$_SSH_MAIN" 2>/dev/null; then
    use_dir=1
  elif [ -d "$_SSH_DIR" ]; then
    warn "主配置未加载 $_SSH_DIR/*.conf，本次直接写入主配置文件"
  fi
  if [ "$use_dir" = 1 ]; then
    _ssh_comment_param Port "$_SSH_MAIN"
    for conf in "$_SSH_DIR"/*.conf; do
      [ -f "$conf" ] || continue
      [ "$conf" = "$_SSH_DROPIN" ] && continue
      _ssh_comment_param Port "$conf"
    done
    [ ! -f "$_SSH_DROPIN" ] && : > "$_SSH_DROPIN"
    sed -i -E '/^[[:space:]]*#?[[:space:]]*Port[[:space:]=]/d' "$_SSH_DROPIN"
    echo "Port $port" >> "$_SSH_DROPIN"
  else
    [ -f "$_SSH_MAIN" ] || { err "找不到 $_SSH_MAIN"; return 1; }
    tmp=$(mktemp)
    awk -v p="$port" '
      BEGIN { inm=0; ins=0 }
      tolower($0) ~ /^[[:space:]]*match[[:space:]]/ {
        if (!ins) { print "Port " p; ins=1 }
        inm=1
      }
      !inm && $0 ~ /^[[:space:]]*#?[[:space:]]*Port[[:space:]=]/ { next }
      { print }
      END { if (!ins) print "Port " p }
    ' "$_SSH_MAIN" > "$tmp"
    if [ -s "$tmp" ]; then cp "$tmp" "$_SSH_MAIN"; rm -f "$tmp"
    else rm -f "$tmp"; err "写入 $_SSH_MAIN 失败"; return 1; fi
  fi
}

# 语法检查 + 重启 sshd；改端口时屏蔽 ssh.socket，否则 systemd 会忽略 Port
_ssh_restart() {
  # 参数 $1=1 时跳过 ssh.socket 屏蔽（一键卸载恢复时要 unmask，不能再屏蔽回去）
  local skip_mask="${1:-0}" bin="" unit="" rc=1
  if command -v sshd >/dev/null 2>&1; then bin=sshd
  elif [ -x /usr/sbin/sshd ]; then bin=/usr/sbin/sshd; fi
  if [ -n "$bin" ] && ! "$bin" -t; then
    err "sshd 配置语法检查失败，已取消重启以防止断连"
    return 1
  fi
  case "$(_ssh_init)" in
    systemd)
      # ssh.socket 会忽略 sshd_config 里的 Port，改端口必须先屏蔽它
      if [ "$skip_mask" != 1 ] && systemctl list-unit-files 2>/dev/null | grep -qi 'ssh.socket'; then
        dim "  检测到 ssh.socket，正在屏蔽以避免忽略 Port（恢复用 systemctl unmask ssh.socket）"
        systemctl stop ssh.socket >/dev/null 2>&1
        systemctl disable ssh.socket >/dev/null 2>&1
        systemctl mask ssh.socket >/dev/null 2>&1
      fi
      systemctl daemon-reload >/dev/null 2>&1
      # 不靠 list-unit-files 的文本匹配（不同版本输出带前导空格/别名，易漏判）。
      # 直接逐个尝试常见的服务名，哪个能 restart 成功就用哪个；单元不存在会自然跳过。
      for unit in ssh sshd; do
        systemctl unmask "$unit.service" >/dev/null 2>&1 || true
        if systemctl restart "$unit.service" >/dev/null 2>&1; then
          systemctl enable "$unit.service" >/dev/null 2>&1 || true
          rc=0
          break
        fi
      done
      [ "$rc" -ne 0 ] && err "ssh / sshd 服务重启失败，请检查服务名或用控制台手动重启"
      ;;
    openrc) rc-service sshd restart >/dev/null 2>&1 && rc=0 ;;
    *)      ( service ssh restart >/dev/null 2>&1 || service sshd restart >/dev/null 2>&1 ) && rc=0 ;;
  esac
  return "$rc"
}

_ssh_port_free() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -Htuln "sport = :${port}" 2>/dev/null | grep -q . && return 1
  elif command -v netstat >/dev/null 2>&1; then
    netstat -tuln 2>/dev/null | grep -qE "[:.]${port}[[:space:]]" && return 1
  fi
  return 0
}

_ssh_wait_port() {
  local port="$1" i
  command -v ss >/dev/null 2>&1 || command -v netstat >/dev/null 2>&1 || return 0
  for i in 1 2 3 4 5; do
    if command -v ss >/dev/null 2>&1; then
      ss -Htuln "sport = :${port}" 2>/dev/null | grep -q . && return 0
    else
      netstat -tuln 2>/dev/null | grep -qE "[:.]${port}[[:space:]]" && return 0
    fi
    sleep 1
  done
  return 1
}

_ssh_fw_open() {
  local port="$1"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'active'; then
    ufw allow "$port/tcp" >/dev/null 2>&1 && return 0
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --permanent --add-port="${port}/tcp" >/dev/null 2>&1 && \
      firewall-cmd --reload >/dev/null 2>&1 && return 0
  fi
  return 1
}

_ssh_fw_close() {
  local port="$1"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'active'; then
    ufw delete allow "$port/tcp" >/dev/null 2>&1
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --permanent --remove-port="${port}/tcp" >/dev/null 2>&1
    firewall-cmd --reload >/dev/null 2>&1
  fi
  return 0
}

# ---------- Fail2Ban ----------
_SSH_JAIL="/etc/fail2ban/jail.local"

_ssh_f2b_status() {
  if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client ping >/dev/null 2>&1; then
    printf '%s运行中%s' "$GREEN" "$NC"
  elif command -v fail2ban-client >/dev/null 2>&1; then
    printf '%s已装未运行%s' "$YELLOW" "$NC"
  else
    printf '%s未安装%s' "$DIM" "$NC"
  fi
}

_ssh_pkg_mgr() {
  if   command -v apt-get >/dev/null 2>&1; then echo apt
  elif command -v dnf    >/dev/null 2>&1; then echo dnf
  elif command -v yum    >/dev/null 2>&1; then echo yum
  elif command -v apk    >/dev/null 2>&1; then echo apk
  elif command -v zypper >/dev/null 2>&1; then echo zypper
  else echo none; fi
}

# 生成精简 jail.local：只配 sshd jail，动态读取当前端口，系统日志后端
_ssh_f2b_gen_jail() {
  local port backend="auto" logpath="" filter="sshd" banaction="iptables-multiport"
  port=$(_ssh_get_port); [ -z "$port" ] && port=22
  # systemd + python3-systemd 走 journal，否则退回日志文件
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ] && \
     python3 -c 'import systemd' 2>/dev/null; then
    backend="systemd"
  else
    if [ -f /var/log/auth.log ]; then logpath="/var/log/auth.log"
    elif [ -f /var/log/secure ]; then logpath="/var/log/secure"; fi
  fi
  command -v iptables >/dev/null 2>&1 || command -v nft >/dev/null 2>&1 || true
  if ! command -v iptables >/dev/null 2>&1 && command -v nft >/dev/null 2>&1; then
    banaction="nftables-multiport"
  fi
  cat <<EOF
[DEFAULT]
backend = ${backend}
bantime.increment = true
bantime.factor = 2
bantime.maxtime = 7d
dbfile = /var/lib/fail2ban/fail2ban.sqlite3
dbpurgeage = 648000

[sshd]
enabled = true
port = ${port}
filter = ${filter}
${logpath:+logpath = ${logpath}}
maxretry = 5
bantime = 600
findtime = 3600
banaction = ${banaction}
ignoreip = 127.0.0.1/8
EOF
}

_ssh_f2b_install() {
  step "安装 Fail2Ban"
  local mgr; mgr=$(_ssh_pkg_mgr)
  [ "$mgr" = none ] && { err "未识别的包管理器，请手动安装 fail2ban"; return 1; }
  info "包管理器：$mgr"
  case "$mgr" in
    apt)
      # 等 apt 锁释放：unattended-upgrades / 系统升级常占锁，直接装会失败。
      # 复用已有的 _apt_lock_holder，最多等 24 轮 × 5 秒 = 2 分钟
      local _f2b_wait=0 _holder
      _holder=$(_apt_lock_holder)
      while [ -n "$_holder" ] && [ "$_f2b_wait" -lt 24 ]; do
        if [ "$_f2b_wait" -eq 0 ]; then
          warn "检测到 apt 正被占用（系统更新/其他安装），等待锁释放..."
          printf '%s\n' "$_holder" | sed 's/^/      /'
        fi
        _f2b_wait=$((_f2b_wait + 1))
        sleep 5
        _holder=$(_apt_lock_holder)
      done
      if [ -n "$_holder" ]; then
        warn "等待 2 分钟后 apt 仍被占用，本次跳过 Fail2Ban（避免卡死整个初始化）"
        dim "  稍后手动安装：apt-get install -y fail2ban && systemctl enable --now fail2ban"
        return 0
      fi
      # 索引刷新失败不致命：旧索引里可能仍有 fail2ban，继续尝试安装
      apt-get update -qq 2>/dev/null || warn "apt 索引更新失败，尝试用现有索引继续"
      local _f2b_out
      # 关键修复：fail2ban 与 python3-systemd 必须分开装。
      # 精简镜像源里常缺 python3-systemd；把它和 fail2ban 绑在同一条 apt 命令里，
      # 会让整条命令失败、连累 fail2ban 装不上，脚本却误报"请检查软件源"。
      if ! _f2b_out=$(DEBIAN_FRONTEND=noninteractive apt-get install -y fail2ban 2>&1); then
        warn "fail2ban 安装报错，apt 输出："
        printf '%s\n' "$_f2b_out" | tail -6 | sed 's/^/    /'
      fi
      # python3-systemd 仅用于 systemd journal 后端，属可选增强；
      # 装不上则退回日志文件后端（见 _ssh_f2b_gen_jail），不影响 fail2ban 主程序
      DEBIAN_FRONTEND=noninteractive apt-get install -y python3-systemd >/dev/null 2>&1 || true
      ;;
    dnf|yum)  $mgr install -y fail2ban >/dev/null 2>&1 ;;
    apk)  apk add --no-cache fail2ban >/dev/null 2>&1 ;;
    zypper) zypper --non-interactive install fail2ban >/dev/null 2>&1 ;;
  esac
  hash -r 2>/dev/null
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    err "Fail2Ban 安装失败（fail2ban-client 不存在）"
    [ "$mgr" = apt ] && dim "  手动排查：apt-get update && apt-get install -y fail2ban"
    return 1
  fi
  # 生成配置 + 建数据库目录
  [ -f "$_SSH_JAIL" ] || _ssh_f2b_gen_jail > "$_SSH_JAIL"
  mkdir -p /var/lib/fail2ban && chmod 755 /var/lib/fail2ban
  systemctl unmask fail2ban >/dev/null 2>&1 || true
  systemctl enable fail2ban >/dev/null 2>&1 || true
  systemctl restart fail2ban >/dev/null 2>&1
  sleep 2
  if fail2ban-client ping >/dev/null 2>&1; then
    ok "Fail2Ban 已安装并运行"
    dim "  配置文件 $_SSH_JAIL"
  else
    warn "已安装但服务未起来，请检查：journalctl -u fail2ban -n 30"
  fi
}

_ssh_f2b_uninstall() {
  step "卸载 Fail2Ban"
  if ! confirm_explicit "确认卸载 Fail2Ban（含配置与数据库）？请输入 yes"; then
    warn "已取消"; return 0
  fi
  local mgr; mgr=$(_ssh_pkg_mgr)
  systemctl stop fail2ban >/dev/null 2>&1
  systemctl disable fail2ban >/dev/null 2>&1
  case "$mgr" in
    apt)  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq fail2ban python3-systemd >/dev/null 2>&1
          apt-get autoremove -y --purge >/dev/null 2>&1 ;;
    dnf|yum)  $mgr remove -y fail2ban >/dev/null 2>&1 ;;
    apk)  apk del fail2ban >/dev/null 2>&1 ;;
    zypper) zypper --non-interactive remove fail2ban >/dev/null 2>&1 ;;
  esac
  hash -r 2>/dev/null
  # 兜底清残留（apt 卸载失败时）
  command -v fail2ban-client >/dev/null 2>&1 && dpkg --purge --force-all fail2ban >/dev/null 2>&1 || true
  rm -f /usr/bin/fail2ban-client /usr/bin/fail2ban-server /usr/local/bin/fail2ban-* 2>/dev/null
  rm -rf /var/lib/dpkg/info/fail2ban.* 2>/dev/null
  rm -f /var/log/fail2ban.log*
  if _ssh_confirm_no "是否同时删除配置和数据库（$_SSH_JAIL、/etc/fail2ban、/var/lib/fail2ban）？"; then
    rm -rf /etc/fail2ban /var/lib/fail2ban
    ok "已删除配置与数据库"
  fi
  ok "Fail2Ban 卸载完成"
}

# 读 jail.local 里 [sshd] 段的参数值
_ssh_f2b_get() {
  local key="$1"
  [ -f "$_SSH_JAIL" ] || return 0
  awk -v k="$key" '
    BEGIN { inb=0 }
    /^\[sshd\][[:space:]]*$/ { inb=1; next }
    /^[[:space:]]*\[/ { inb=0 }
    inb && $0 ~ "^[[:space:]]*" k "[[:space:]]*=" {
      v=$0; sub(/^[[:space:]]*[^=]+=[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v); print v
    }
  ' "$_SSH_JAIL"
}

_ssh_f2b_set() {
  local key="$1" val="$2" tmp
  [ -f "$_SSH_JAIL" ] || { err "找不到 $_SSH_JAIL"; return 1; }
  tmp=$(mktemp)
  awk -v k="$key" -v v="$val" '
    BEGIN { inb=0; done=0 }
    /^\[sshd\][[:space:]]*$/ { inb=1; print; next }
    /^[[:space:]]*\[/ { inb=0 }
    inb && !done && $0 ~ "^[[:space:]]*" k "[[:space:]]*=" { print k " = " v; done=1; next }
    { print }
    END { if (!done) print k " = " v }
  ' "$_SSH_JAIL" > "$tmp"
  cp "$tmp" "$_SSH_JAIL" && rm -f "$tmp"
  systemctl restart fail2ban >/dev/null 2>&1
  ok "已设置 $key = $val"
}

# 改 SSH 端口后同步 Fail2Ban jail 的 port，避免 F2B 盯着旧端口导致防暴破失效
# 仅在 F2B 已安装且 jail 存在时生效；未装则由后续 _ssh_f2b_install 生成新 jail
_ssh_f2b_sync_port() {
  local port="$1"
  command -v fail2ban-client >/dev/null 2>&1 || return 0
  [ -f "$_SSH_JAIL" ] || return 0
  [ "$(_ssh_f2b_get port)" = "$port" ] && return 0
  _ssh_f2b_set port "$port"
}

_ssh_f2b_menu() {
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    step "Fail2Ban 防护"
    info "当前未安装 Fail2Ban（防 SSH 暴力破解）"
    if confirm "现在安装？"; then _ssh_f2b_install; fi
    return 0
  fi
  local c
  while true; do
    step "Fail2Ban 防护管理"
    info "服务状态：$(_ssh_f2b_status)"
    dim "  最大重试 $(_ssh_f2b_get maxretry)  封禁 $(_ssh_f2b_get bantime)s  窗口 $(_ssh_f2b_get findtime)s"
    echo
    info "  1) 安装 / 重装"
    info "  2) 启用 / 停止服务"
    info "  3) 改最大重试次数（当前 $(_ssh_f2b_get maxretry)）"
    info "  4) 改封禁时长 秒（当前 $(_ssh_f2b_get bantime)）"
    info "  5) 改监测窗口 秒（当前 $(_ssh_f2b_get findtime)）"
    info "  6) 查看最近封禁"
    info "  7) 卸载 Fail2Ban"
    info "  0) 返回"
    if ! ask "  选择 [0-7]: " c; then echo; return 0; fi
    case "$c" in
      1) _ssh_f2b_install ;;
      2) if fail2ban-client ping >/dev/null 2>&1; then
           systemctl stop fail2ban >/dev/null 2>&1; warn "已停止"
         else
           systemctl start fail2ban >/dev/null 2>&1; ok "已启动"
         fi ;;
      3) local v; ask "  新值（回车取消）: " v || continue
         [ -n "$v" ] && [[ "$v" =~ ^[0-9]+$ ]] && _ssh_f2b_set maxretry "$v" || warn "无效值" ;;
      4) local v; ask "  新值 秒（回车取消）: " v || continue
         [ -n "$v" ] && [[ "$v" =~ ^[0-9]+$ ]] && _ssh_f2b_set bantime "$v" || warn "无效值" ;;
      5) local v; ask "  新值 秒（回车取消）: " v || continue
         [ -n "$v" ] && [[ "$v" =~ ^[0-9]+$ ]] && _ssh_f2b_set findtime "$v" || warn "无效值" ;;
      6) step "最近封禁（sshd jail）"
         if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client ping >/dev/null 2>&1; then
           fail2ban-client status sshd 2>/dev/null | sed 's/^/  /'
         else warn "服务未运行"; fi ;;
      7) _ssh_f2b_uninstall && return 0 ;;
      0|'') return 0 ;;
      *) err "无效选项：$c" ;;
    esac
    echo
  done
}

# ---------- 密码登录开关 ----------
_ssh_toggle_password() {
  step "密码登录开关"
  local cur
  cur=$(_ssh_get_val PasswordAuthentication yes)
  info "当前密码登录：${CYAN}${cur}${NC}"
  local c
  if [ "${cur,,}" = no ]; then
    if ! _ssh_confirm_no "要启用密码登录吗？"; then warn "已取消"; return 0; fi
    _ssh_set_val PasswordAuthentication yes
    _ssh_set_val PubkeyAuthentication yes
    if _ssh_restart; then
      ok "密码登录已启用"
      if confirm "要为当前用户 ($(whoami)) 设置密码吗？"; then passwd "$(whoami)"; fi
    else
      err "配置已写入但 sshd 重启失败，请用控制台检查"
    fi
  else
    warn "禁用密码登录前，务必确认密钥登录可用，否则会锁死！"
    if ! _ssh_confirm_no "确认禁用密码登录？"; then warn "已取消"; return 0; fi
    _ssh_set_val PasswordAuthentication no
    _ssh_set_val ChallengeResponseAuthentication no
    _ssh_set_val KbdInteractiveAuthentication no
    if _ssh_restart; then
      ok "密码登录已禁用，现在只能密钥登录"
    else
      err "配置已写入但 sshd 重启失败，切勿断开当前连接！"
    fi
  fi
}

# 读 sshd 参数生效值（sshd -T 优先，再读配置文件）
_ssh_get_val() {
  local key="$1" def="$2" bin="" v=""
  if command -v sshd >/dev/null 2>&1; then bin=sshd
  elif [ -x /usr/sbin/sshd ]; then bin=/usr/sbin/sshd; fi
  [ -n "$bin" ] && v=$("$bin" -T 2>/dev/null | awk -v k="$key" 'tolower($1)==tolower(k){x=$2} END{print x}')
  [ -z "$v" ] && [ -f "$_SSH_DROPIN" ] && \
    v=$(grep -iE "^[[:space:]]*${key}[[:space:]]+" "$_SSH_DROPIN" 2>/dev/null | tail -1 | awk '{print $2}')
  [ -z "$v" ] && [ -f "$_SSH_MAIN" ] && \
    v=$(grep -iE "^[[:space:]]*${key}[[:space:]]+" "$_SSH_MAIN" 2>/dev/null | tail -1 | awk '{print $2}')
  echo "${v:-$def}"
}

# 写任意 sshd 参数（复用端口那套 drop-in / 主文件逻辑）
_ssh_set_val() {
  local param="$1" value="$2" use_dir=0 conf tmp
  if [ -d "$_SSH_DIR" ] && grep -qiE '^[[:space:]]*Include[[:space:]]+.*sshd_config\.d' "$_SSH_MAIN" 2>/dev/null; then
    use_dir=1
  fi
  if [ "$use_dir" = 1 ]; then
    _ssh_comment_param "$param" "$_SSH_MAIN"
    for conf in "$_SSH_DIR"/*.conf; do
      [ -f "$conf" ] || continue
      [ "$conf" = "$_SSH_DROPIN" ] && continue
      _ssh_comment_param "$param" "$conf"
    done
    [ ! -f "$_SSH_DROPIN" ] && : > "$_SSH_DROPIN"
    sed -i -E "/^[[:space:]]*#?[[:space:]]*(${param})[[:space:]=]/d" "$_SSH_DROPIN"
    echo "${param} ${value}" >> "$_SSH_DROPIN"
  else
    [ -f "$_SSH_MAIN" ] || { err "找不到 $_SSH_MAIN"; return 1; }
    tmp=$(mktemp)
    awk -v p="$param" -v v="$value" '
      BEGIN { inm=0; ins=0 }
      tolower($0) ~ /^[[:space:]]*match[[:space:]]/ {
        if (!ins) { print p " " v; ins=1 }
        inm=1
      }
      !inm && $0 ~ ("^[[:space:]]*#?[[:space:]]*" p "[[:space:]=]") { next }
      { print }
      END { if (!ins) print p " " v }
    ' "$_SSH_MAIN" > "$tmp"
    [ -s "$tmp" ] && cp "$tmp" "$_SSH_MAIN"
    rm -f "$tmp"
  fi
}

# 扫出有效公钥行：全局数组 行号/类型/标记
declare -a _SSH_KEY_LINE=() _SSH_KEY_TYPE=() _SSH_KEY_META=()
_ssh_key_scan() {
  _SSH_KEY_LINE=(); _SSH_KEY_TYPE=(); _SSH_KEY_META=()
  [ -f "$_SSH_AUTH" ] || return 0
  local n=0 row type meta
  while IFS= read -r row; do
    n=$((n + 1))
    type=$(printf '%s\n' "$row" | awk '{for(i=1;i<=NF;i++) if($i ~ /^(ssh-|ecdsa-|sk-)/){print $i; exit}}')
    [ -z "$type" ] && continue
    meta=$(printf '%s\n' "$row" | grep -oE '\[[^]]+\]' | tail -1)
    [ -z "$meta" ] && meta='(未标记)'
    _SSH_KEY_LINE+=("$n"); _SSH_KEY_TYPE+=("$type"); _SSH_KEY_META+=("$meta")
  done < "$_SSH_AUTH"
}

# 追加公钥：保留 option 前缀、按 base64 主体去重、带时间戳标记
_ssh_key_append() {
  local content="$1" tag="$2" auth="$_SSH_AUTH" ts
  ts=$(date '+%Y-%m-%d %H:%M:%S')
  mkdir -p "$(dirname "$auth")" && chmod 700 "$(dirname "$auth")"
  touch "$auth" && chmod 600 "$auth"
  [ -s "$auth" ] && [ -n "$(tail -c1 "$auth" 2>/dev/null)" ] && echo >> "$auth"
  local added=0 dup=0 line core b64
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    line=$(printf '%s\n' "$line" | sed 's/[[:space:]]*$//')
    core=$(printf '%s\n' "$line" | awk '{
      for(i=1;i<=NF;i++){
        if($i ~ /^(ssh-|ecdsa-|sk-)/){
          for(j=1;j<=i+1 && j<=NF;j++) printf "%s%s", $j, (j<i+1?" ":"")
          print ""; exit
        }
      }
    }')
    [ -z "$core" ] && continue
    b64=$(printf '%s\n' "$core" | awk '{print $NF}')
    if grep -qF "$b64" "$auth" 2>/dev/null; then dup=$((dup+1)); continue; fi
    printf '%s [%s|%s]\n' "$core" "$ts" "$tag" >> "$auth"
    added=$((added+1))
  done <<< "$content"
  chmod 600 "$auth"
  ok "已添加 $added 把公钥"$([ "$dup" -gt 0 ] && printf "，跳过重复 $dup 把")
}

_ssh_key_del_line() {
  local lineno="$1" tmp
  tmp=$(mktemp)
  awk -v n="$lineno" 'NR!=n' "$_SSH_AUTH" > "$tmp" && cp "$tmp" "$_SSH_AUTH"
  rm -f "$tmp"; chmod 600 "$_SSH_AUTH"
}

# 从 GitHub 用户名拉公钥：先走 .keys 纯文本端点，偶发 404/网络波动时回退 GitHub API
# 用法: _ssh_gh_keys <用户名> <输出文件>；成功 0 并写入公钥，失败 1
_ssh_gh_keys() {
  local user="$1" out="$2" tmp nkeys=0
  # 主端点：https://github.com/<user>.keys，一行一把
  if fetch "https://github.com/${user}.keys" "$out" \
     && ! head -c 512 "$out" | grep -qiE '<!DOCTYPE|<html|404: Not Found' \
     && nkeys=$(grep -cE '^(ssh-|ecdsa-|sk-)' "$out" 2>/dev/null) \
     && [ "${nkeys:-0}" -gt 0 ]; then
    return 0
  fi
  # 回退：REST API 的 JSON 里抽 "key" 字段（.keys 偶发 404 时用）
  tmp=$(mktemp)
  if fetch "https://api.github.com/users/${user}/keys" "$tmp" \
     && grep -q '"key"' "$tmp"; then
    grep -oE '"key"[[:space:]]*:[[:space:]]*"[^"]+"' "$tmp" \
      | sed -E 's/.*"key"[[:space:]]*:[[:space:]]*"([^"]+)"/\1/' > "$out"
    nkeys=$(grep -cE '^(ssh-|ecdsa-|sk-)' "$out" 2>/dev/null)
    rm -f "$tmp"
    [ "${nkeys:-0}" -gt 0 ] && return 0
  fi
  rm -f "$tmp"
  return 1
}

# 从 GitHub 拉取某用户的全部公钥并批量导入（复用 append 的去重逻辑）
# .keys 端点返回纯公钥文本，每行一把；也接受用户直接贴完整 URL
_ssh_key_from_github() {
  step "从 GitHub 拉取公钥"
  local input url tmp content nkeys user=""
  ask "  GitHub 用户名或完整 .keys 链接: " input || { echo; return 0; }
  [ -z "$input" ] && { warn "没有输入"; return 0; }
  case "$input" in
    http://*|https://*) url="$input" ;;
    */*)  url="https://github.com/${input}" ;;                 # 已是 user/... 形式
    *)    user="$input"; url="https://github.com/${input}.keys" ;;  # 纯用户名
  esac
  # 没带 .keys 又不是完整链接时补上（避免拉到 HTML 主页）
  case "$url" in *.keys) ;; *) url="${url%/}.keys" ;; esac
  dim "  拉取 $url"
  tmp=$(mktemp)
  if [ -n "$user" ]; then
    # 纯用户名：.keys 偶发 404 时自动回退 API，别急着判"账号无公钥"
    if ! _ssh_gh_keys "$user" "$tmp"; then
      err "拉取失败（网络不通 / 被墙 / API 也拿不到），请稍后重试或改用本地文件/raw 链接"
      rm -f "$tmp"; return 0
    fi
  elif ! fetch "$url" "$tmp"; then
    err "拉取失败（链接失效 / 网络不通 / 被墙）"; rm -f "$tmp"; return 0
  fi
  # 校验：内容里至少有一行是 ssh-/ecdsa-/sk- 开头的公钥，且不是 HTML 错误页
  if head -c 512 "$tmp" | grep -qiE '<!DOCTYPE|<html|404: Not Found'; then
    err "拉到的是错误页，不是公钥"; rm -f "$tmp"; return 0
  fi
  nkeys=$(grep -cE '^(ssh-|ecdsa-|sk-)' "$tmp" 2>/dev/null)
  if [ "${nkeys:-0}" -eq 0 ]; then
    err "内容里没有找到有效公钥"; rm -f "$tmp"; return 0
  fi
  ok "找到 $nkeys 把公钥"
  content=$(cat "$tmp"); rm -f "$tmp"
  # 备注用用户名，一眼看出来源
  local tag
  case "$url" in
    https://github.com/*)
      tag="GitHub:$(printf '%s' "$url" | sed -E 's#https://github.com/([^/]+).*#\1#; s#\.keys$##')" ;;
    *) tag="GitHub" ;;
  esac
  _ssh_key_append "$content" "$tag"
}

_ssh_keys_menu() {
  step "SSH 密钥管理"
  _ssh_key_scan
  local n=${#_SSH_KEY_LINE[@]} i
  if [ "$n" -eq 0 ]; then
    warn "当前没有任何有效公钥（$_SSH_AUTH）"
  else
    info "当前有 $n 把公钥："
    for ((i=0; i<n; i++)); do
      printf '  %s[%s]%s %-10s %s\n' "$CYAN" "${_SSH_KEY_LINE[$i]}" "$NC" \
        "${_SSH_KEY_TYPE[$i]}" "${_SSH_KEY_META[$i]}"
    done
  fi
  echo
  info "  1) 添加公钥（手动粘贴）"
  info "  2) 从 GitHub 拉取公钥（推荐，输用户名即可）"
  info "  3) 删除指定公钥"
  info "  4) 清空全部公钥"
  info "  0) 返回"
  local c
  if ! ask "  选择 [0-4]: " c; then echo; return 0; fi
  case "$c" in
    1)
      step "添加公钥"
      info "一行一把公钥，粘贴完输入一个空行结束："
      local line content="" k
      for ((k=0; k<50; k++)); do
        ask "  > " line || break
        [ -z "$line" ] && break
        content+="$line"$'\n'
      done
      [ -z "$content" ] && { warn "没有输入内容"; return 0; }
      local src
      ask "  备注来源（回车 = 手动添加）: " src || return 0
      [ -z "$src" ] && src="手动添加"
      _ssh_key_append "$content" "$src"
      ;;
    2) _ssh_key_from_github ;;
    3)
      [ "$n" -eq 0 ] && { warn "没有可删除的公钥"; return 0; }
      local idx found=0 j
      ask "  输入要删除的序号（回车取消）: " idx || return 0
      [ -z "$idx" ] && return 0
      for ((j=0; j<n; j++)); do
        [ "${_SSH_KEY_LINE[$j]}" = "$idx" ] && { found=1; break; }
      done
      [ "$found" -eq 0 ] && { err "序号 $idx 不存在"; return 0; }
      if _ssh_confirm_no "确认删除第 $idx 行公钥？"; then
        _ssh_key_del_line "${_SSH_KEY_LINE[$j]}" && ok "已删除"
      fi
      ;;
    4)
      [ "$n" -eq 0 ] && { warn "没有可清空的公钥"; return 0; }
      if confirm_explicit "确认清空全部公钥？清空后可能再也无法登录（请输入 yes）"; then
        : > "$_SSH_AUTH"; chmod 600 "$_SSH_AUTH"; ok "已清空全部公钥"
      fi
      ;;
    0|'') return 0 ;;
    *) err "无效选项：$c" ;;
  esac
}

_ssh_port_menu() {
  step "修改 SSH 端口"
  local cur np fw=0 ok_port=0
  cur=$(_ssh_get_port)
  info "当前 SSH 端口：$CYAN$cur$NC"
  if [ -n "${SSH_CLIENT:-}" ] || [ -n "${SSH_TTY:-}" ]; then
    warn "检测到远程 SSH 会话：改完请先用新终端验证，别关当前窗口"
  fi
  if ! ask "  新端口 (1-65535，回车取消): " np; then echo; return 0; fi
  [ -z "$np" ] && { info "已取消"; return 0; }
  case "$np" in *[!0-9]*) err "端口必须是纯数字"; return 0 ;; esac
  [ "$np" -lt 1 ] || [ "$np" -gt 65535 ] && { err "端口范围 1-65535"; return 0; }
  [ "$np" = "$cur" ] && { warn "与当前端口相同，无需修改"; return 0; }
  if ! _ssh_port_free "$np"; then err "端口 $np 已被占用，请换一个"; return 0; fi
  if ! _ssh_confirm_no "确认把 SSH 端口从 $cur 改为 $np？"; then warn "已取消"; return 0; fi

  _ssh_fw_open "$np" && fw=1
  if ! _ssh_set_port "$np"; then
    [ "$fw" -eq 1 ] && _ssh_fw_close "$np"
    return 0
  fi
  if _ssh_restart; then
    if _ssh_wait_port "$np"; then ok_port=1; else err "SSH 已重启，但 $np 未监听"; fi
  fi

  if [ "$ok_port" -eq 1 ]; then
    ok "SSH 端口已改为 $np"
    _ssh_f2b_sync_port "$np"
    warn "云服务器请到安全组放行 TCP $np，否则会连不上"
  else
    warn "改端口失败，正在自动回滚到 $cur ..."
    _ssh_restore_one Port "$cur"
    [ "$fw" -eq 1 ] && _ssh_fw_close "$np"
    if _ssh_restart && _ssh_wait_port "$cur"; then
      warn "已回滚到 $cur，当前连接应该安全"
    else
      err "回滚也失败！请立即用 VNC/控制台把 $_SSH_MAIN 的 Port 改回 $cur 后重启 sshd"
    fi
  fi
}

# ---------- 卸载 / 恢复原状 ----------
# 说明：本工具没有改动前的逐字节备份，恢复采用"回到安全默认"策略（端口22/密码登录开），
# 目标是可登录，而非精确到加固前的每一个字节。公钥默认不删，避免把自己锁在外面。
# 恢复会抹掉本工具留下的修改痕迹：① 删 (disabled by vpstoolbox) 注释标记行
# ② drop-in 空了就删  ③ 目标参数直接写回主配置（Match 前），不建 drop-in、不打标记

# 直接把参数写进主配置（Match 块之前），不建 drop-in、不打标记
_ssh_write_main_direct() {
  local param="$1" value="$2" tmp
  [ -f "$_SSH_MAIN" ] || { err "找不到 $_SSH_MAIN"; return 1; }
  tmp=$(mktemp)
  awk -v p="$param" -v v="$value" '
    BEGIN { inm=0; ins=0 }
    tolower($0) ~ /^[[:space:]]*match[[:space:]]/ {
      if (!ins) { print p " " v; ins=1 }
      inm=1
    }
    !inm && $0 ~ ("^[[:space:]]*#?[[:space:]]*" p "[[:space:]=]") { next }
    { print }
    END { if (!ins) print p " " v }
  ' "$_SSH_MAIN" > "$tmp"
  [ -s "$tmp" ] && cp "$tmp" "$_SSH_MAIN"
  rm -f "$tmp"
}

# 单项零残留恢复：抹掉某参数的标记行/drop-in 行，直接写主配置目标值
# 只动指定参数，不误伤其它（如单独恢复密码登录时不改端口）
_ssh_restore_one() {
  local param="$1" value="$2" f
  for f in "$_SSH_MAIN" "$_SSH_DIR"/*.conf; do
    [ -f "$f" ] || continue
    sed -i -E "/^[[:space:]]*#[[:space:]]*${param}[[:space:]].*\(disabled by vpstoolbox\)[[:space:]]*$/d" "$f"
  done
  [ -f "$_SSH_DROPIN" ] && sed -i -E "/^[[:space:]]*#?[[:space:]]*${param}[[:space:]=]/d" "$_SSH_DROPIN"
  [ -f "$_SSH_DROPIN" ] && [ ! -s "$_SSH_DROPIN" ] && rm -f "$_SSH_DROPIN"
  _ssh_write_main_direct "$param" "$value"
}

# 静默卸载 Fail2Ban（含配置与数据库），供一键恢复调用；交互版见 _ssh_f2b_uninstall
_ssh_f2b_purge_quiet() {
  command -v fail2ban-client >/dev/null 2>&1 || { dim "  Fail2Ban 未安装，跳过"; return 0; }
  local mgr; mgr=$(_ssh_pkg_mgr)
  systemctl stop fail2ban >/dev/null 2>&1
  systemctl disable fail2ban >/dev/null 2>&1
  case "$mgr" in
    apt)  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq fail2ban python3-systemd >/dev/null 2>&1
          apt-get autoremove -y --purge >/dev/null 2>&1 ;;
    dnf|yum)  $mgr remove -y fail2ban >/dev/null 2>&1 ;;
    apk)  apk del fail2ban >/dev/null 2>&1 ;;
    zypper) zypper --non-interactive remove fail2ban >/dev/null 2>&1 ;;
  esac
  hash -r 2>/dev/null
  command -v fail2ban-client >/dev/null 2>&1 && dpkg --purge --force-all fail2ban >/dev/null 2>&1 || true
  rm -f /usr/bin/fail2ban-client /usr/bin/fail2ban-server /usr/local/bin/fail2ban-* 2>/dev/null
  rm -rf /var/lib/dpkg/info/fail2ban.* 2>/dev/null
  rm -rf /etc/fail2ban /var/lib/fail2ban
  rm -f /var/log/fail2ban.log*
  ok "Fail2Ban 已卸载（含配置与数据库）"
}

# 恢复 SSH 端口为 22：先撤销本工具开的端口放行，再解屏蔽 socket，写回 22 并验证
_ssh_restore_port() {
  step "恢复 SSH 端口为 22"
  local cur; cur=$(_ssh_get_port)
  info "当前端口：$CYAN$cur$NC  →  将恢复为 22"
  [ "$cur" = 22 ] && { ok "端口已经是 22，无需恢复"; return 0; }
  if ! _ssh_confirm_no "确认把端口恢复为 22？"; then warn "已取消"; return 0; fi
  _ssh_fw_close "$cur"
  _ssh_restore_one Port 22
  if systemctl list-unit-files 2>/dev/null | grep -qi 'ssh.socket'; then
    systemctl unmask ssh.socket >/dev/null 2>&1 || true
  fi
  if _ssh_restart 1 && _ssh_wait_port 22; then
    ok "端口已恢复为 22"
    warn "请用 22 端口重新连接（当前已建立的会话不受影响）"
  else
    err "恢复失败：sshd 未在 22 监听，请用 VNC/控制台检查 $_SSH_MAIN"
  fi
}

# 恢复密码登录为 yes（撤销"禁用密码登录"）
_ssh_restore_password() {
  step "恢复密码登录"
  local cur; cur=$(_ssh_get_val PasswordAuthentication yes)
  info "当前密码登录：$CYAN$cur$NC  →  将恢复为 yes"
  [ "${cur,,}" = yes ] && { ok "密码登录已开启，无需恢复"; return 0; }
  if ! _ssh_confirm_no "确认恢复密码登录（PasswordAuthentication yes）？"; then warn "已取消"; return 0; fi
  _ssh_restore_one PasswordAuthentication yes
  _ssh_restore_one PubkeyAuthentication yes
  _ssh_restore_one KbdInteractiveAuthentication yes
  if _ssh_restart 1; then
    ok "密码登录已恢复"
    warn "若当前用户没有密码，请另开终端执行 passwd $(whoami) 设置后再断开"
  else
    err "配置已写入但 sshd 重启失败，请用控制台检查"
  fi
}

# 删除本工具导入的公钥：靠 _ssh_key_append 写的时间戳标记 [YYYY-MM-DD HH:MM:SS|标签] 识别
_ssh_key_del_toolmark() {
  step "删除本工具导入的公钥"
  local auth="$_SSH_AUTH" tmp marked removed
  [ -f "$auth" ] || { warn "没有公钥文件 $_SSH_AUTH"; return 0; }
  marked=$(grep -cE '\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\|' "$auth" 2>/dev/null || echo 0)
  [ "${marked:-0}" -eq 0 ] && { warn "没有发现本工具导入的公钥"; return 0; }
  warn "将删除 $marked 把带本工具标记的公钥（其余公钥保留）"
  if ! confirm_explicit "确认删除？请输入 yes"; then warn "已取消"; return 0; fi
  tmp=$(mktemp)
  grep -vE '\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\|' "$auth" > "$tmp" || true
  removed=$(( $(wc -l < "$auth") - $(wc -l < "$tmp") ))
  cp "$tmp" "$auth"; rm -f "$tmp"; chmod 600 "$auth"
  ok "已删除 $removed 把公钥"
  warn "若这曾是你的唯一登录方式且密码登录未开，你将无法再 SSH 登录"
}

# 一键恢复：Fail2Ban + 端口 + 密码登录 + 解屏蔽 socket，不删公钥（防锁死）
_ssh_uninstall_all() {
  step "一键恢复原状"
  warn "将依次：卸载 Fail2Ban → 端口恢复 22 → 恢复密码登录 → 解除 ssh.socket 屏蔽"
  warn "不会删除公钥（防止把自己锁在外面）；如需删除请用下一级菜单第 4 项"
  if ! _ssh_confirm_no "确认执行一键恢复？"; then warn "已取消"; return 0; fi
  _ssh_f2b_purge_quiet
  # 撤销加固时开的防火墙端口（单项恢复有这步，一键之前漏了）
  local cur; cur=$(_ssh_get_port)
  [ "$cur" != 22 ] && _ssh_fw_close "$cur"
  _ssh_restore_one Port 22
  _ssh_restore_one PasswordAuthentication yes
  _ssh_restore_one PubkeyAuthentication yes
  _ssh_restore_one KbdInteractiveAuthentication yes
  if systemctl list-unit-files 2>/dev/null | grep -qi 'ssh.socket'; then
    systemctl unmask ssh.socket >/dev/null 2>&1 || true
    dim "  已解除 ssh.socket 屏蔽"
  fi
  if _ssh_restart 1 && _ssh_wait_port 22; then
    ok "一键恢复完成：端口 22、密码登录开启、Fail2Ban 已卸载"
    warn "请用 22 端口 + 密码/密钥重新登录确认后再断开当前会话"
  else
    err "恢复后 sshd 未在 22 监听，请用 VNC/控制台检查 $_SSH_MAIN"
  fi
}

_ssh_uninstall_menu() {
  step "卸载 / 恢复原状（撤销本工具的加固）"
  warn "恢复操作改的是登录通道，可能让当前连接失效，请确认你仍能登录后再动手"
  local c
  while true; do
    info "  1) 恢复 SSH 端口为 22"
    info "  2) 恢复密码登录为 yes"
    info "  3) 卸载 Fail2Ban（含配置与数据库）"
    info "  4) 删除本工具导入的公钥"
    info "  5) 一键全部恢复（1+2+3，不删公钥以防锁死）"
    info "  0) 返回"
    if ! ask "  选择 [0-5]: " c; then echo; return 0; fi
    case "$c" in
      1) _ssh_restore_port ;;
      2) _ssh_restore_password ;;
      3) _ssh_f2b_uninstall ;;
      4) _ssh_key_del_toolmark ;;
      5) _ssh_uninstall_all ;;
      0|'') return 0 ;;
      *) err "无效选项：$c" ;;
    esac
    echo
  done
}

# ---------- 一键 SSH 初始化（非交互，命令行子命令 key-init）----------
_ssh_key_init_help() {
  cat <<'HELP'
一键 SSH 初始化 —— 非交互，一次完成多步加固

用法:
  qc key-init --github <来源> [--port <端口>] [--f2b] [--reset-keys] [-y]

参数:
  --github, -g <来源>     公钥来源，见下方「来源写法」
  --port,   -p <端口>     把 SSH 端口改为该值（失败自动回滚）
  --f2b                    安装 / 重装 Fail2Ban
  --reset-keys             先清空当前所有公钥（默认不清；不备份）
  -y, --yes                跳过总确认直接执行
  -h, --help               显示本帮助

来源写法（--github 的值）:
  用户名       https://github.com/<用户名>.keys（需该账号在设置里添加过 SSH 公钥）
  本地文件路径  如 /root/mykeys.txt，从文件读取
  http(s) 链接  任意 raw 链接，如 gist / 仓库 raw 链接

示例:
  qc key-init --github /root/mykeys.txt --port 5522 --f2b --reset-keys
  qc key-init --github https://gist.githubusercontent.com/xxx/raw/keys -f2b -y

注意:
  · --reset-keys 直接清空，不备份；请确认密钥来源可靠
  · 先拉取并校验公钥成功，才会清空/改写本机，拉失败则整体不改动
  · GitHub .keys 偶发 404 会自动回退 API 重试；两条路都不通才报错，可改用本地文件或 raw 链接
  · 改端口后请用新端口重新登录验证，云服务器记得放行安全组
HELP
}

act_key_init() {
  local gh_user="" port="" want_f2b=0 reset_keys=0 assume_yes=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --github|-g)
        [ $# -ge 2 ] || { err "--github 缺少用户名"; return 1; }
        gh_user="$2"; shift 2 ;;
      --port|-p)
        [ $# -ge 2 ] || { err "--port 缺少端口号"; return 1; }
        port="$2"; shift 2 ;;
      --f2b)        want_f2b=1; shift ;;
      --reset-keys) reset_keys=1; shift ;;
      -y|--yes)     assume_yes=1; shift ;;
      -h|--help)    _ssh_key_init_help; return 0 ;;
      *) err "未知参数: $1"; echo; _ssh_key_init_help; return 1 ;;
    esac
  done

  if [ -z "$gh_user" ] && [ -z "$port" ] && [ "$want_f2b" -eq 0 ] && [ "$reset_keys" -eq 0 ]; then
    err "没有指定任何操作"; echo; _ssh_key_init_help; return 1
  fi
  if [ -n "$port" ]; then
    case "$port" in *[!0-9]*) err "端口必须是纯数字: $port"; return 1 ;; esac
    if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then err "端口范围 1-65535: $port"; return 1; fi
  fi

  step "一键 SSH 初始化 —— 执行计划"
  [ "$reset_keys" -eq 1 ] && info "  ① 清空当前所有公钥（不备份）" || dim "  ① 不清空现有公钥"
  [ -n "$gh_user" ]    && info "  ② 从 $gh_user 导入公钥" || dim "  ② 不导入公钥"
  [ -n "$port" ]       && info "  ③ SSH 端口 → $port（失败自动回滚）" || dim "  ③ 不改端口"
  [ "$want_f2b" -eq 1 ] && info "  ④ 安装 / 重装 Fail2Ban" || dim "  ④ 不装 Fail2Ban"
  echo
  if [ -n "${SSH_CLIENT:-}" ] || [ -n "${SSH_TTY:-}" ]; then
    warn "当前为远程 SSH 会话：改端口后请用新终端验证，别关当前窗口"
  fi
  if [ "$assume_yes" -ne 1 ]; then
    if ! _ssh_confirm_no "确认按以上计划执行？"; then warn "已取消"; return 0; fi
  fi

  # 先把公钥读到内存并校验：这一步成功才动本机，避免拉失败还清空了密钥
  # 来源三种：本地文件路径 / http(s) raw 链接 / GitHub 用户名(→ .keys)
  local tmp="" content="" nkeys=0 tag="" url="" src="$gh_user"
  if [ -n "$src" ]; then
    case "$src" in
      http://*|https://*)
        url="$src"; tag="URL"
        step "拉取公钥：$url"
        tmp=$(mktemp)
        if ! fetch "$url" "$tmp"; then err "拉取失败（链接失效 / 网络不通）"; rm -f "$tmp"; return 1; fi
        ;;
      /*|./*|../*|~/*)
        [ -f "$src" ] || { err "本地文件不存在：$src"; return 1; }
        tag="文件:$(basename "$src")"
        step "读取本地公钥：$src"
        tmp=$(mktemp)
        cp "$src" "$tmp" || { err "读取文件失败"; rm -f "$tmp"; return 1; }
        ;;
      *)
        url="https://github.com/${src}.keys"; tag="GitHub:$src"
        step "拉取 GitHub 公钥：$url"
        tmp=$(mktemp)
        # .keys 偶发 404 时自动回退 API；都拿不到再报错，不误判成"账号没公钥"
        if ! _ssh_gh_keys "$src" "$tmp"; then
          err "拉取失败：网络不通 / 被墙 / $src 不存在或 API 也拿不到公钥，请稍后重试"
          dim "  可改用本地文件路径或 gist / 仓库 raw 链接作为来源"
          rm -f "$tmp"; return 1
        fi
        ;;
    esac
    if head -c 512 "$tmp" | grep -qiE '<!DOCTYPE|<html|404: Not Found'; then
      err "拉到的是错误页，不是公钥"; rm -f "$tmp"; return 1
    fi
    nkeys=$(grep -cE '^(ssh-|ecdsa-|sk-)' "$tmp" 2>/dev/null)
    if [ "${nkeys:-0}" -eq 0 ]; then
      err "内容里没有找到有效公钥"; rm -f "$tmp"; return 1
    fi
    ok "找到 $nkeys 把公钥"
    content=$(cat "$tmp"); rm -f "$tmp"
  fi

  # ① 清空（按用户要求不备份）
  if [ "$reset_keys" -eq 1 ]; then
    if ! : > "$_SSH_AUTH" 2>/dev/null; then err "清空 $_SSH_AUTH 失败"; return 1; fi
    chmod 600 "$_SSH_AUTH" 2>/dev/null
    ok "已清空当前所有公钥"
  fi

  # ② 导入公钥（复用 append 的去重 + 时间戳标记）
  if [ -n "$src" ]; then
    step "导入 $nkeys 把公钥"
    _ssh_key_append "$content" "$tag"
  fi

  # ③ 改端口（复刻 _ssh_port_menu 的核心逻辑：放行→写入→重启→验证→失败回滚）
  if [ -n "$port" ]; then
    local cur="" fw=0
    cur=$(_ssh_get_port)
    if [ "$cur" = "$port" ]; then
      dim "  端口已经是 $port，跳过"
    elif ! _ssh_port_free "$port"; then
      err "端口 $port 已被占用，跳过改端口"
    else
      step "修改 SSH 端口：$cur → $port"
      _ssh_fw_open "$port" && fw=1
      if _ssh_set_port "$port" && _ssh_restart && _ssh_wait_port "$port"; then
        ok "端口已改为 $port"
        _ssh_f2b_sync_port "$port"
        warn "云服务器请到安全组放行 TCP $port"
      else
        warn "改端口失败，自动回滚到 $cur ..."
        _ssh_restore_one Port "$cur"
        [ "$fw" -eq 1 ] && _ssh_fw_close "$port"
        if _ssh_restart && _ssh_wait_port "$cur"; then
          warn "已回滚到 $cur，当前连接安全"
        else
          err "回滚也失败！请用 VNC/控制台把 $_SSH_MAIN 的 Port 改回 $cur"
        fi
      fi
    fi
  fi

  # ④ 装 Fail2Ban（jail 端口动态读当前端口，改端口在前所以拿到的是新端口）
  if [ "$want_f2b" -eq 1 ]; then
    _ssh_f2b_install
  fi

  echo
  ok "一键 SSH 初始化完成"
}

act_keysh() {
  step "SSH 加固（内置）—— 不依赖任何外部脚本"
  local port pwdauth keys n
  port=$(_ssh_get_port)
  pwdauth=$(_ssh_get_val PasswordAuthentication yes)
  _ssh_key_scan; n=${#_SSH_KEY_LINE[@]}
  dim "  端口 $port   密码登录 $pwdauth   公钥 $n 把   Fail2Ban $(_ssh_f2b_status)"
  if [ -n "${SSH_CLIENT:-}" ] || [ -n "${SSH_TTY:-}" ]; then
    warn "当前为远程 SSH 会话，改动后请用新终端验证再关旧窗口"
  fi
  echo
  local c
  while true; do
    info "  1) 密钥管理（添加 / 查看 / 删除）"
    info "  2) 密码登录开关"
    info "  3) Fail2Ban 防暴破"
    info "  4) 修改 SSH 端口"
    info "  5) 卸载 / 恢复原状"
    info "  0) 返回工具箱"
    if ! ask "  选择 [0-5]: " c; then echo; return 0; fi
    case "$c" in
      1) _ssh_keys_menu ;;
      2) _ssh_toggle_password ;;
      3) _ssh_f2b_menu ;;
      4) _ssh_port_menu ;;
      5) _ssh_uninstall_menu ;;
      0|'') return 0 ;;
      *) err "无效选项：$c" ;;
    esac
    echo
  done
}

act_embyproxy() {
  step "emby-rp —— Emby HTTPS 反代管理器（Caddy / Nginx）"
  info "自研脚本：独立反代 / 前后端分离 / 推流域名改写，多站点并存"
  echo
  dim "  仓库      https://github.com/Masamisuki/Tool/tree/main/VPS"
  dim "  形态      独立反代（整站） / 前后端分离（根路径给前端，前缀回源）"
  dim "  引擎      caddy（自动签证书） / nginx（certbot + 响应体与 Location 改写）"
  dim "  命令      emby（短） / emby-rp，装好后直接敲 emby 进菜单"
  echo

  local tmp ver="" installed=""
  # 临时文件用 mktemp 且带 PID：固定路径 /root/emby-rp.sh 在两实例并发时会互相覆盖
  tmp="$(mktemp "${TMPDIR:-/tmp}/emby-rp.$$.XXXXXX.sh")" || { err "无法创建临时文件"; return 1; }
  _register_tmp "$tmp"   # Ctrl+C 也由 EXIT/INT trap 清掉；函数正常返回时下面显式清

  # ---------- 已有安装就先把现状列出来 ----------
  if command -v emby >/dev/null 2>&1; then
    installed="$(command -v emby)"
  elif command -v emby-rp >/dev/null 2>&1; then
    installed="$(command -v emby-rp)"
  elif [ -x /usr/local/bin/emby-rp ]; then
    installed="/usr/local/bin/emby-rp"
  fi

  if [ -n "$installed" ]; then
    ok "已安装：$installed（$("$installed" --version 2>/dev/null)）"
    echo
    "$installed" list 2>/dev/null || true
    echo
    dim "  下面会拉 v${EMBY_RP_VERSION} 覆盖安装（站点与证书都保留）"
  else
    info "未安装，先拉取脚本本体（不会动系统配置）"
  fi
  echo

  # ---------- 下载 ----------
  # 脚本已搬到 Tool 仓库的 VPS/ 下，Tool 仓库没有 emby 的 tag，
  # 所以不用 jsDelivr@tag；raw 直链排第一保证拿到最新版，
  # jsDelivr@main 做备用（@main 有 12 小时缓存，版本号校验会挡住旧版）
  local want="$EMBY_RP_VERSION" ts
  ts="$(date +%s)"
  local urls=(
    "https://raw.githubusercontent.com/Masamisuki/Tool/main/VPS/emby-rp.sh?$ts"
    "https://cdn.jsdelivr.net/gh/Masamisuki/Tool@main/VPS/emby-rp.sh"
  )
  local u got=0
  for u in "${urls[@]}"; do
    dim "  下载 ${u%%\?*}"
    if ! fetch "$u" "$tmp" 2>/dev/null; then
      dim "    不通，换下一个源"
      continue
    fi
    if ! grep -q '^CMD_NAME="emby-rp"' "$tmp" 2>/dev/null; then
      dim "    内容不对，换下一个源"
      continue
    fi
    ver=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$tmp" | head -n1)
    # 版本号比预期低（镜像缓存）就继续试下一个源
    if [ -n "$ver" ] && [ -n "$want" ] && \
       [ "$(printf '%s\n%s\n' "$ver" "$want" | sort -V | head -n1)" != "$want" ]; then
      warn "    该源给的是 v$ver，低于 v$want，换下一个源"
      continue
    fi
    got=1
    break
  done
  if [ "$got" != 1 ]; then
    err "下载失败或无可用版本（镜像可能还在缓存旧版），请稍后重试"
    dim "  手动下载：https://raw.githubusercontent.com/Masamisuki/Tool/main/VPS/emby-rp.sh"
    rm -f "$tmp"
    return 1
  fi
  ver=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$tmp" | head -n1)
  # 不再 chmod 644：这是 root 下载的脚本，没必要让所有用户可读
  ok "脚本就绪${ver:+（v$ver）}"
  echo

  # ---------- 进菜单 ----------
  info "打开 emby-rp 菜单：新建站点 / 列表 / 自检 / 日志 / 删除 / 卸载"
  dim "  非交互环境可直接用：emby add -d 域名 -y"
  echo
  if [ "$HAVE_TTY" = 1 ]; then
    bash "$tmp" menu < /dev/tty || warn "emby-rp 非正常退出"
  else
    bash "$tmp" menu || warn "emby-rp 非正常退出"
  fi
  rm -f "$tmp"

  echo
  info "常用命令："
  dim "  emby                 打开菜单"
  dim "  emby list            列出站点"
  dim "  emby check <站点名>  连通性 / 证书自检"
  dim "  emby logs <站点名> -f 跟踪访问日志"
  dim "  emby uninstall       卸载（逐步确认）"
  dim "  emby uninstall --all 一键彻底卸载（证书/包/数据目录全清，无残留）"
  dim "  也可进菜单选 8 = 彻底卸载（等同 --all）"
  echo
  dim "  前后端分离 + 推流域写法的例子："
  dim "  emby add -d api.你的域名 -e nginx -u https://服务商API域 \\"
  dim "      --rewrite '服务商推流域=>你的推流域名' -y"
  dim "  emby add -d 你的推流域名 -e nginx -u https://服务商推流域 -y"
}

act_warpgo() {
  step "WARP (warp-go) —— 给纯 IPv6 机器加 IPv4 出口"
  info "fscarmen/warp 的 warp-go.sh；纯用户态实现，不碰内核，兼容性最好"
  echo
  dim "  适用：机器只有 IPv6，但需要 IPv4 下载东西 / 跑脚本 / 访问 IPv4-only 站点"
  dim "  装完命令：warp-go（之后直接敲 warp-go 进菜单）"
  echo
  info "  ${BOLD}菜单里选 2${NC} = 「IPv4 全局 + IPv6 优先」（推荐）"
  dim "  只加 IPv4 接口，IPv6 保持原生 —— 只有纯 IPv4 的站点才走 WARP"
  warn "不要选 3~7：那些会把 IPv6 一起劫持，原生 IPv6 性能会崩"
  echo
  warn "「全局」会改写 IPv4 默认路由，确认机器上没有别的 IPv4 配置"

  # ---------- 检测是否已经装过 ----------
  local installed=0
  if command -v warp-go >/dev/null 2>&1 || [ -x /opt/warp-go/warp-go ] || [ -d /opt/warp-go ]; then
    installed=1
  fi

  if [ "$installed" = 1 ]; then
    ok "检测到 warp-go 已安装 —— 直接执行（重新配置 / 重装）"
    [ -x /opt/warp-go/warp-go ] && dim "  程序: /opt/warp-go/warp-go"
    command -v warp-go >/dev/null 2>&1 && dim "  短命令: $(command -v warp-go)"
    echo
  else
    if ! confirm "确认继续？"; then warn "已取消"; return 0; fi
  fi

  run_remote "warp-go.sh" "$WARPGO_URL" bash

  echo
  step "验证出口"
  # set -u 下必须初始化：没有 curl/wget 时下面的分支不会给它们赋值
  local v4="" v6=""
  if [ "$HAVE_CURL" = 1 ]; then
    v4=$(curl -4 -s --max-time 10 https://ifconfig.me 2>/dev/null)
    v6=$(curl -6 -s --max-time 10 https://ifconfig.me 2>/dev/null)
  elif [ "$HAVE_WGET" = 1 ]; then
    v4=$(wget -q -4 -T 10 -t 1 -O - https://ifconfig.me 2>/dev/null)
    v6=$(wget -q -6 -T 10 -t 1 -O - https://ifconfig.me 2>/dev/null)
  fi
  if [ -n "$v4" ]; then ok "IPv4 出口: $v4      ${DIM}(应该是 Cloudflare 的地址)${NC}"
  else warn "IPv4 出口取不到 —— 检查 WARP 是否已启动"; fi
  if [ -n "$v6" ]; then ok "IPv6 出口: $v6      ${DIM}(应该还是你原来的)${NC}"
  else dim "  IPv6 出口取不到（这台可能没有 IPv6）"; fi
  echo

  if command -v warp-go >/dev/null 2>&1; then
    ok "warp-go 已就绪：$(command -v warp-go)"
  else
    dim "  没看到 warp-go 命令，重新登录 SSH 或执行 hash -r 再试"
  fi
}

# ---------------------------------------------------------------- IPv6 管理
# 实测踩过的坑（都在 7.x 内核 + 静态 /128 地址的机器上复现过）：
#   1. 不能只靠 net.ipv6.conf.all.disable_ipv6=1。某些内核里写 all 并不会
#      传播到已经存在的接口，结果 all 读出来是 1、但 eth0 仍然是 0，
#      IPv6 地址和出口完全正常。所以这里逐个接口显式设置并逐个校验。
#   2. all=1 的接口会连带把 lo 也禁掉，::1 失效；这里最后把 lo 单独开回来。
#   3. 备份放 /var/lib/vps-toolbox/，不留在 /etc/sysctl.d/（会被 sysctl --system 读走）。
#   4. 恢复时静态/DHCPv6 地址不会自己回来；检测到没地址会询问是否重启网络。

# 列出需要处理的物理/公网接口（排除 lo 和容器虚拟网卡）
_ipv6_ifs() {
  local i
  for i in $(ls /sys/class/net 2>/dev/null); do
    [ "$i" = "lo" ] && continue
    case "$i" in
      docker*|br-*|veth*|virbr*|cni*|flannel*|cali*|kube*|podman*|lxc*) continue ;;
    esac
    printf '%s\n' "$i"
  done
}

_ipv6_addrs() {
  ip -6 addr show scope global 2>/dev/null | awk '/inet6/{print $2}' | head -5
}

# 所有非 lo 接口都 disable_ipv6=1 才算真的禁用；只看 all 会误判
_ipv6_is_disabled() {
  local i v seen=0
  for i in $(_ipv6_ifs); do
    seen=1
    v=$(sysctl -n "net.ipv6.conf.${i}.disable_ipv6" 2>/dev/null)
    [ "$v" = "1" ] || return 1
  done
  [ "$seen" = 1 ] || return 1
  return 0
}

# 逐个接口设值，返回失败接口名（空=全成功）
_ipv6_apply() {
  local val="$1" i bad=""
  for i in $(_ipv6_ifs); do
    if ! sysctl -w "net.ipv6.conf.${i}.disable_ipv6=${val}" >/dev/null 2>&1; then
      bad="$bad $i"
    fi
    # sysctl -w 成功但值没落下去，也算失败
    if [ "$(sysctl -n "net.ipv6.conf.${i}.disable_ipv6" 2>/dev/null)" != "$val" ]; then
      case " $bad " in *" $i "*) ;; *) bad="$bad $i" ;; esac
    fi
  done
  sysctl -w net.ipv6.conf.lo.disable_ipv6=0 >/dev/null 2>&1
  printf '%s' "${bad# }"
  [ -z "$bad" ]
}

# 生成 /etc/sysctl.d/99-disable-ipv6.conf：显式列出每个接口
_ipv6_write_conf() {
  local i
  {
    echo "# 永久禁用 IPv6（由 vps-toolbox 生成）"
    echo "# 注意：all=1 在部分内核上不会传播到已存在的接口，所以逐个显式列出。"
    echo "net.ipv6.conf.all.disable_ipv6 = 1"
    echo "net.ipv6.conf.default.disable_ipv6 = 1"
    for i in $(_ipv6_ifs); do
      echo "net.ipv6.conf.${i}.disable_ipv6 = 1"
    done
    echo "net.ipv6.conf.lo.disable_ipv6 = 0"
  } > /etc/sysctl.d/99-disable-ipv6.conf
}

_ipv6_restore_hint() {
  echo
  local addrs
  addrs="$(_ipv6_addrs)"
  if [ -n "$addrs" ]; then
    ok "当前 IPv6 地址："
    printf '%s\n' "$addrs" | sed 's/^/    /'
    return 0
  fi
  warn "当前没有 IPv6 地址 —— 需要重新触发网络配置才会回来"
  if [ "${IPV6_STATIC_RESTORED:-0}" = 1 ]; then
    dim "  已拷回 static 配置，重启网络后静态地址就会回来"
  fi
  local tool=""
  if [ -d /etc/netplan ] && ls /etc/netplan/*.yaml >/dev/null 2>&1; then
    tool="netplan";  dim "  Ubuntu(netplan):  netplan apply"
  elif [ -f /etc/network/interfaces ]; then
    tool="ifupdown"; dim "  Debian(ifupdown): systemctl restart networking"
  elif systemctl is-active --quiet systemd-networkd 2>/dev/null; then
    tool="networkd"; dim "  networkd:         systemctl restart systemd-networkd"
  fi
  dim "  然后确认：ip -6 addr show scope global"

  [ -n "$tool" ] || return 0
  echo
  if ! confirm_explicit "要现在立刻重启网络让地址回来吗？（SSH 可能断连）"; then
    info "已跳过 —— 你也可以之后手动执行上面那条命令"
    return 0
  fi
  case "$tool" in
    netplan)   netplan apply >/dev/null 2>&1 ;;
    ifupdown)  systemctl restart networking >/dev/null 2>&1 ;;
    networkd)  systemctl restart systemd-networkd >/dev/null 2>&1 ;;
  esac
  sleep 3
  addrs="$(_ipv6_addrs)"
  if [ -n "$addrs" ]; then
    ok "IPv6 地址已恢复："
    printf '%s\n' "$addrs" | sed 's/^/    /'
  else
    warn "重启网络后仍没有地址 —— 请检查商家的 IPv6 下发配置"
  fi
}

_ipv6_disable_runtime() {
  if ! confirm "确认临时禁用 IPv6？（重启后自动恢复）"; then
    info "已取消"; return 0
  fi
  sysctl -w net.ipv6.conf.all.disable_ipv6=1 >/dev/null 2>&1
  sysctl -w net.ipv6.conf.default.disable_ipv6=1 >/dev/null 2>&1
  local bad
  bad="$(_ipv6_apply 1)" || true
  echo
  if _ipv6_is_disabled; then
    ok "IPv6 已临时禁用（只改运行时，不动任何配置文件）"
    dim "  重启后自动恢复；要永久禁用请选 2"
  else
    err "仍有接口没禁掉：${bad:-未知}"
    dim "  逐个查：sysctl -a | grep 'net.ipv6.conf.*disable_ipv6'"
    return 1
  fi
  _ipv6_restore_hint
}


# 生成 systemd 服务：启动后（等网络就绪）再强制设一次。
# 只靠 /etc/sysctl.d 不够 —— 实测有的机器上 sysctl.d 应用得太早，
# 或者被网络服务/cloud-init 覆盖，重启后 eth0 又变回 disable_ipv6=0。
#
# 注意：不能把 shell 变量直接写进 ExecStart —— systemd 会自己展开 $VAR/${VAR}，
# 导致 ${d##*/} 被吃成空字符串。所以逻辑放到独立脚本里。
_ipv6_helper_path() { printf '%s' "/usr/local/libexec/disable-ipv6.sh"; }

_ipv6_write_helper() {
  local p; p="$(_ipv6_helper_path)"
  mkdir -p "$(dirname "$p")" || return 1
  cat > "$p" <<'IPV6_HELPER_EOF'
#!/bin/sh
# 由 vps-toolbox 生成：开机后把每个非 lo 接口的 IPv6 关掉。
for d in /sys/class/net/*; do
  n=${d##*/}
  [ "$n" = "lo" ] && continue
  sysctl -q -w "net.ipv6.conf.$n.disable_ipv6=1" 2>/dev/null || true
done
sysctl -q -w net.ipv6.conf.lo.disable_ipv6=0 2>/dev/null || true
exit 0
IPV6_HELPER_EOF
  chmod 755 "$p" || return 1
}

_ipv6_write_service() {
  local p; p="$(_ipv6_helper_path)"
  _ipv6_write_helper || return 1
  cat > /etc/systemd/system/disable-ipv6.service <<IPV6_SVC_EOF
[Unit]
Description=Disable IPv6 (vps-toolbox)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStartPre=/bin/sleep 3
ExecStart=${p}

[Install]
WantedBy=multi-user.target
IPV6_SVC_EOF
}

_ipv6_remove_service() {
  systemctl disable --now disable-ipv6.service >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/disable-ipv6.service
  rm -f "$(_ipv6_helper_path)"
  systemctl daemon-reload >/dev/null 2>&1 || true
}

# 收集 ifupdown 配置文件：主文件 + 它 source 的 interfaces.d/ 下的文件。
# 只扫被 source 的文件：没被引用的文件里写什么都不生效，报了也是误报。
_ipv6_iface_files() {
  [ -f /etc/network/interfaces ] || return 0
  printf '%s\n' /etc/network/interfaces
  if grep -qE '^[[:space:]]*source[[:space:]]+/etc/network/interfaces\.d/' /etc/network/interfaces 2>/dev/null; then
    local f
    for f in /etc/network/interfaces.d/*; do
      [ -f "$f" ] && printf '%s\n' "$f"
    done
  fi
}

# 备份并注释掉给定文件里的 inet6 static 段（恢复时把 .bak-ipv6 拷回去）。
# 只动 static 段：auto/dhcp 段留着不影响禁用，注释了反而丢配置。
# 写临时文件再 mv，避免原地改写到一半；已有备份时保留不动。
_ipv6_comment_static() {
  local f bak n
  for f in "$@"; do
    [ -f "$f" ] || continue
    bak="$f.bak-ipv6"
    if [ -f "$bak" ]; then
      dim "  已有备份，保留不动：$bak"
    else
      cp -p "$f" "$bak" || { err "备份失败：$f"; return 1; }
      dim "  已备份：$bak"
      # 本次新建的备份记下来：禁用失败/取消时只恢复这些（已有备份是旧状态，恢复会回退）
      IPV6_NEW_BAK_FILES="${IPV6_NEW_BAK_FILES:+$IPV6_NEW_BAK_FILES }$f"
    fi
    n=$(awk '$1=="iface" && $3=="inet6" && $4=="static" {c++} END{print c+0}' "$f" 2>/dev/null)
    # 从 iface ... inet6 static 起注释，到空行/下一个段落为止；auto/dhcp 段不动。
    awk '/^$|^(auto|allow-|source|mapping)/{s=0} /^iface /{s=($3=="inet6" && $4=="static")} s && NF{sub(/^/, "#")} 1' \
      "$f" > "$f.tmp-ipv6" || { err "改写失败：$f"; rm -f "$f.tmp-ipv6"; return 1; }
    mv "$f.tmp-ipv6" "$f" || { err "改写失败：$f"; return 1; }
    ok "已注释 $f 里的 $n 段 inet6 static 配置"
    dim "  恢复 IPv6 时先拷回去：cp $bak $f && systemctl restart networking"
  done
  return 0
}

# 把本次新注释的 static 段恢复原样（只恢复本次新建备份的文件）
_ipv6_restore_new_commented() {
  local f
  [ -n "${IPV6_NEW_BAK_FILES:-}" ] || return 0
  # shellcheck disable=SC2086
  for f in $IPV6_NEW_BAK_FILES; do
    if [ -f "$f.bak-ipv6" ]; then
      cp -p "$f.bak-ipv6" "$f" 2>/dev/null \
        && dim "  已恢复 $f（从 $f.bak-ipv6）" \
        || warn "  恢复失败：$f，手动执行：cp $f.bak-ipv6 $f"
    fi
  done
  IPV6_NEW_BAK_FILES=""
}

_ipv6_disable_permanent() {
  # 只对 inet6 static 才报警：auto/dhcp 是动态配置，sysctl 禁用与之不冲突；
  # static 段会在开机时让 ifup 尝试加地址（禁了 IPv6 后加不上，会报错），
  # 所以提供一键备份+注释；不注释也可以继续，只是每次开机都会有报错日志。
  local files f static_files="" has_dyn=0
  IPV6_NEW_BAK_FILES=""
  files="$(_ipv6_iface_files)"
  for f in $files; do
    [ -f "$f" ] || continue
    if awk '$1=="iface" && $3=="inet6" && $4=="static" {f=1} END{exit !f}' "$f" 2>/dev/null; then
      static_files="$static_files $f"
    elif awk '$1=="iface" && $3=="inet6" {f=1} END{exit !f}' "$f" 2>/dev/null; then
      has_dyn=1
    fi
  done
  if [ -n "$static_files" ]; then
    warn "检测到 inet6 static 配置：${static_files# }"
    dim "  开机时 ifup 会尝试加这些静态地址（禁了 IPv6 后加不上，会报错）"
    if confirm "先备份并注释掉这些 static 段，再继续禁用？"; then
      # shellcheck disable=SC2086
      _ipv6_comment_static $static_files || { info "已取消"; return 0; }
    else
      confirm "不注释直接继续？" || { info "已取消"; return 0; }
    fi
  elif [ "$has_dyn" = 1 ]; then
    dim "  检测到 inet6 auto/dhcp 动态配置，sysctl 禁用与之不冲突，直接继续"
  fi
  if ! confirm "确认永久禁用 IPv6？"; then
    _ipv6_restore_new_commented
    info "已取消"; return 0
  fi

  mkdir -p /var/lib/vps-toolbox
  local bak=/var/lib/vps-toolbox/ipv6-state.bak
  # 只在第一次写：重复执行「永久禁用」时当前值已经是 1，
  # 再覆盖就把「原始状态」冲掉了（老版本就是这个 bug）。
  if [ -f "$bak" ]; then
    dim "  已有原始状态备份，保留不动：$bak"
  else
    {
      printf 'net.ipv6.conf.all.disable_ipv6=%s\n' "$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || echo 0)"
      printf 'net.ipv6.conf.default.disable_ipv6=%s\n' "$(sysctl -n net.ipv6.conf.default.disable_ipv6 2>/dev/null || echo 0)"
    } > "$bak"
    dim "  原始状态已备份到 $bak"
  fi

  _ipv6_write_conf
  sysctl --system >/dev/null 2>&1
  local bad
  bad="$(_ipv6_apply 1)" || true

  # 落一份开机后再执行一次的服务，保证重启后不会被网络服务改回去
  _ipv6_write_service
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable disable-ipv6.service >/dev/null 2>&1 || true
  systemctl restart disable-ipv6.service >/dev/null 2>&1 || true

  echo
  if _ipv6_is_disabled; then
    ok "IPv6 已永久禁用（重启后仍生效）"
    dim "  sysctl: /etc/sysctl.d/99-disable-ipv6.conf"
    dim "  开机重放: disable-ipv6.service ($(systemctl is-enabled disable-ipv6.service 2>/dev/null || echo unknown))"
    dim "  备份: $bak"
    dim "  恢复: 回到本菜单选 3"
  else
    err "禁用失败，未禁掉的接口：${bad:-未知}"
    dim "  逐个查：sysctl -a | grep 'net.ipv6.conf.*disable_ipv6'"
    rm -f /etc/sysctl.d/99-disable-ipv6.conf
    _ipv6_remove_service
    # _ipv6_apply 只复位各接口，all/default 也要复位，否则还留在 1
    sysctl -w net.ipv6.conf.all.disable_ipv6=0 >/dev/null 2>&1
    sysctl -w net.ipv6.conf.default.disable_ipv6=0 >/dev/null 2>&1
    _ipv6_apply 0 >/dev/null 2>&1 || true
    _ipv6_restore_new_commented
    dim "  已回滚"
    return 1
  fi
}


# 把之前永久禁用时注释掉的 inet6 static 段拷回。
# 询问后自动拷回，成功后删掉备份（此时 $f 已还原成原始内容，备份冗余）；
# 跳过或拷回失败则保留备份，不丢档。必须在「地址/重启网络」提示之前调用，
# 否则 static 地址在重启网络时仍是注释状态，加不回来。
_ipv6_restore_static_baks() {
  local f files=""
  for f in /etc/network/interfaces /etc/network/interfaces.d/*; do
    [ -f "$f.bak-ipv6" ] || continue
    files="$files $f"
  done
  [ -n "$files" ] || return 0
  echo
  info "检测到之前注释掉的 inet6 static 配置备份："
  for f in $files; do dim "  $f.bak-ipv6  ->  $f"; done
  if ! confirm "要现在把这些 static 段拷回吗？"; then
    dim "  已跳过 —— 备份保留，地址没回来时手动执行："
    for f in $files; do dim "    cp -p $f.bak-ipv6 $f"; done
    return 0
  fi
  for f in $files; do
    if cp -p "$f.bak-ipv6" "$f" 2>/dev/null; then
      # 拷回成功：配置已还原，删掉冗余备份，做到零残留（删不掉也不影响配置）
      if rm -f "$f.bak-ipv6" 2>/dev/null; then
        ok "已拷回：$f（备份已清理）"
      else
        ok "已拷回：$f（备份删除失败，可手动 rm $f.bak-ipv6）"
      fi
      IPV6_STATIC_RESTORED=1
    else
      warn "拷回失败：$f —— 备份已保留，手动执行：cp -p $f.bak-ipv6 $f"
    fi
  done
  return 0
}

_ipv6_restore() {
  local has_conf=0 has_svc=0
  [ -f /etc/sysctl.d/99-disable-ipv6.conf ] && has_conf=1
  [ -f /etc/systemd/system/disable-ipv6.service ] && has_svc=1

  if [ "$has_conf" = 0 ] && [ "$has_svc" = 0 ]; then
    warn "没有找到永久禁用配置（sysctl / systemd 都没有）"
    if _ipv6_is_disabled; then
      info "IPv6 当前是禁用的，但没有永久配置 —— 可能是临时禁用（重启即恢复）"
      if confirm "要现在立刻恢复吗？"; then
        sysctl -w net.ipv6.conf.all.disable_ipv6=0 >/dev/null 2>&1
        sysctl -w net.ipv6.conf.default.disable_ipv6=0 >/dev/null 2>&1
        _ipv6_apply 0 >/dev/null 2>&1 || true
        ok "已在运行时恢复"
        IPV6_STATIC_RESTORED=0
        _ipv6_restore_static_baks
        _ipv6_restore_hint
      fi
    else
      dim "IPv6 本来就是启用的，无需操作"
    fi
    return 0
  fi

  if ! confirm "确认取消永久禁用并恢复 IPv6？"; then
    info "已取消"; return 0
  fi

  rm -f /etc/sysctl.d/99-disable-ipv6.conf
  _ipv6_remove_service

  local bak=/var/lib/vps-toolbox/ipv6-state.bak
  # 「取消禁用」的语义就是启用 IPv6，所以这里固定恢复成 0。
  # 不再拿备份值当恢复依据 —— 老版本重复禁用会把备份写成 1，
  # 那样恢复出来还是禁用状态，越修越乱。备份只留作排查参考。
  local v_all=0 v_def=0
  if [ -f "$bak" ]; then
    local old_all; old_all=$(sed -n 's/^net\.ipv6\.conf\.all\.disable_ipv6=//p' "$bak" | tail -1)
    if [ "$old_all" = "1" ]; then
      dim "  备份记录的是 1（可能是旧版重复禁用写坏的），忽略，直接恢复为启用"
    else
      dim "  备份记录的原始状态: all=${old_all:-0}"
    fi
  fi
  sysctl -w net.ipv6.conf.all.disable_ipv6="$v_all" >/dev/null 2>&1
  sysctl -w net.ipv6.conf.default.disable_ipv6="$v_def" >/dev/null 2>&1
  # 逐个接口恢复（不能只改 all，某些内核不传播）
  _ipv6_apply "$v_all" >/dev/null 2>&1 || true
  # 恢复时同样保证 lo 的 IPv6 是开着的
  sysctl -w net.ipv6.conf.lo.disable_ipv6=0 >/dev/null 2>&1
  sysctl --system >/dev/null 2>&1

  echo
  if _ipv6_is_disabled; then
    warn "IPv6 仍处于禁用状态 —— 还有别的配置在起作用"
    dim "  排查: grep -rn disable_ipv6 /etc/sysctl.conf /etc/sysctl.d/ 2>/dev/null"
    dim "  以及: sysctl -a | grep 'net.ipv6.conf.*disable_ipv6'"
    dim "  备份已保留：$bak"
    return 1
  fi
  # 恢复确认成功后再删备份（以前先删再查，失败就丢了备份）
  rm -f "$bak"
  # 这个目录只放上面那个备份；恢复成功后空了就删掉，做到零残留。
  # rmdir 只删空目录，若里面还有别的东西则不动，不会误删。
  rmdir /var/lib/vps-toolbox 2>/dev/null || true
  ok "IPv6 已恢复启用"
  # 之前注释过 static 段的话，只恢复 sysctl 地址回不来：
  # 先拷回配置（拷回成功会删备份），再做地址/重启网络提示，顺序不能反。
  IPV6_STATIC_RESTORED=0
  _ipv6_restore_static_baks
  _ipv6_restore_hint
}

act_ipv6() {
  local a
  step "IPv6 管理 —— 临时/永久禁用或恢复"
  info "适用场景：商家 IPv6 路由不通、只想走 IPv4、或排查双栈带来的连接问题"
  echo

  # 状态不能用 all 判断：某些内核里 all=1 但 eth0 仍是 0
  if _ipv6_is_disabled; then
    printf '  当前状态: %s已禁用%s\n' "$RED" "$NC"
  else
    local badif="" anyoff=0 i
    for i in $(_ipv6_ifs); do
      if [ "$(sysctl -n "net.ipv6.conf.${i}.disable_ipv6" 2>/dev/null)" = "1" ]; then
        anyoff=1
      else
        badif="$badif $i"
      fi
    done
    # 只有「至少一个接口已禁用、至少一个仍启用」才算部分禁用；
    # 一个都没禁用时（all=1 但内核没传播的场景）就是完全启用，不能误标
    if [ -n "$badif" ] && [ "$anyoff" = 1 ]; then
      printf '  当前状态: %s部分禁用%s（%s 仍是启用，IPv6 实际在工作）\n' "$YELLOW" "$NC" "${badif# }"
    else
      printf '  当前状态: %s已启用%s\n' "$GREEN" "$NC"
    fi
  fi

  local addrs
  addrs="$(_ipv6_addrs)"
  if [ -n "$addrs" ]; then
    printf '%s\n' "$addrs" | sed "s/^/  ${DIM}地址: /; s/\$/${NC}/"
  else
    dim "  地址: 无"
  fi

  if [ -f /etc/sysctl.d/99-disable-ipv6.conf ]; then
    warn "存在永久禁用配置 /etc/sysctl.d/99-disable-ipv6.conf"
  fi

  echo
  info "  1) 临时禁用      ${DIM}sysctl -w，只改运行时，重启自动恢复${NC}"
  info "  2) 永久禁用      ${DIM}写 /etc/sysctl.d/99-disable-ipv6.conf${NC}"
  info "  3) 取消永久禁用  ${DIM}删除配置并尽力恢复 IPv6${NC}"
  info "  0) 返回"
  echo
  ask "  请选择 [0-3]: " a

  case "${a:-0}" in
    1) _ipv6_disable_runtime ;;
    2) _ipv6_disable_permanent ;;
    3) _ipv6_restore ;;
    *) return 0 ;;
  esac
}

act_lite() {
  step "Komari / Lite Agent 安装"
  info "nuomiiiii/lite 的 POSIX 安装脚本（systemd 与 OpenWrt 通用）"
  run_remote "install-lite.sh" \
    "https://raw.githubusercontent.com/nuomiiiii/lite/main/install-lite.sh?$(date +%s)" \
    sh
}

act_nodequality() {
  step "NodeQuality —— 综合测评（IP 质量 / 硬件 / 网络 / 回程）"
  info "会下载 BenchOS 运行环境，耗时较长（数分钟）"
  run_remote "NodeQuality" "https://run.NodeQuality.com?$(date +%s)" bash
}

act_tcpquality() {
  step "TcpQuality —— TCP 质量测试"
  info "默认在临时 Debian rootfs 的 chroot 中运行"
  run_remote "TcpQuality" \
    "https://raw.githubusercontent.com/ibsgss/TcpQuality/main/runTcpQuality.sh?$(date +%s)" \
    bash
}

act_iperf3() {
  step "iperf3 服务端 —— 状态 / 启动 / 停止"
  info "需要测速时才启动，用完可以关掉（不占端口、不随开机启动）"
  echo

  # ---------- 确保已安装 ----------
  if ! command -v iperf3 >/dev/null 2>&1; then
    info "iperf3 未安装，正在安装 ..."
    if command -v apt-get >/dev/null 2>&1; then
      apt-get update -qq >/dev/null 2>&1
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq iperf3 >/dev/null 2>&1
    elif command -v dnf >/dev/null 2>&1; then
      dnf install -y -q iperf3 >/dev/null 2>&1
    elif command -v yum >/dev/null 2>&1; then
      yum install -y -q iperf3 >/dev/null 2>&1
    elif command -v apk >/dev/null 2>&1; then
      apk add --no-cache iperf3 >/dev/null 2>&1
    fi
    if ! command -v iperf3 >/dev/null 2>&1; then
      err "自动安装失败，请手动装：apt install -y iperf3"
      return 1
    fi
    ok "已安装：$(iperf3 --version 2>&1 | head -1)"
  fi

  # ss 属于 iproute2，精简系统可能没装 —— 没有就装，否则下面读不到端口
  if ! command -v ss >/dev/null 2>&1; then
    if   command -v apt-get >/dev/null 2>&1; then DEBIAN_FRONTEND=noninteractive apt-get install -y -qq iproute2 >/dev/null 2>&1 || true
    elif command -v dnf     >/dev/null 2>&1; then dnf install -y -q iproute2 >/dev/null 2>&1 || true
    elif command -v yum     >/dev/null 2>&1; then yum install -y -q iproute2 >/dev/null 2>&1 || true
    elif command -v apk     >/dev/null 2>&1; then apk add --no-cache iproute2 >/dev/null 2>&1 || true
    fi
  fi

  local a running curport port myip unit_state unit_active unit_exists stopped
  while true; do
    # ---------- 刷新状态 ----------
    running=0; curport=""
    if pgrep -x iperf3 >/dev/null 2>&1; then
      running=1
      curport=$(ss -tlnp 2>/dev/null | grep iperf3 | head -1 | sed -E 's/.*:([0-9]+)[[:space:]].*/\1/')
    fi
    unit_state=""; unit_active=""; unit_exists=0
    if systemctl list-unit-files 2>/dev/null | grep -q '^iperf3\.service'; then
      unit_exists=1
      unit_state=$(systemctl is-enabled iperf3.service 2>/dev/null || echo unknown)
      unit_active=$(systemctl is-active iperf3.service 2>/dev/null || echo unknown)
    fi

    echo
    hr
    if [ "$running" = 1 ]; then
      ok "当前状态：iperf3 【运行中】"
      printf '    PID  : %s\n' "$(pgrep -x iperf3 | tr '\n' ' ')"
      printf '    端口 : %s\n' "${curport:-未知}"
      ss -tlnp 2>/dev/null | grep iperf3 | sed 's/^/    /'
    else
      warn "当前状态：iperf3 【未运行 / 已关闭】"
      dim "    不占端口，也不随开机启动 —— 只有你手动启动时才会跑"
    fi
    if [ "$unit_exists" = 1 ] && [ "$unit_active" = "active" ]; then
      warn "iperf3.service 正由 systemd 托管（Restart=always）—— 直接 kill 会在 15 秒后自动拉起"
      dim "    选 2 停止会连 systemd 一起 disable，那才是真的关掉"
    elif [ "$unit_state" = "enabled" ]; then
      warn "iperf3.service 处于 enabled（开机会自动启动，装包时被自动打开的）"
      dim "    选 2 停止会一并 systemctl disable"
    fi
    hr
    echo
    info "  1) 启动（可指定端口，默认 5201）"
    info "  2) 停止（关闭，释放端口）"
    info "  3) 重启（换端口）"
    info "  4) 显示测速命令"
    info "  0) 返回"
    echo
    if ! ask "  请选择 [0-4]: " a; then return 0; fi

    case "${a:-0}" in
      1)
        if [ "$running" = 1 ]; then
          warn "已经在运行（端口 ${curport:-?}）。要换端口请选 3。"
        else
          if ! ask "  监听端口 [默认 5201]: " port; then return 0; fi
          port="${port:-5201}"
          if ! [ "$port" -ge 1 ] 2>/dev/null || [ "$port" -gt 65535 ] 2>/dev/null; then
            err "端口不合法：$port"; continue
          fi
          if [ "$unit_exists" = 1 ] && { [ "$unit_active" = "active" ] || [ "$unit_state" = "enabled" ]; }; then
            info "先关掉 systemd 托管的 iperf3.service（stop + 取消开机自启）"
            systemctl disable --now iperf3 >/dev/null 2>&1 || true
            sleep 1
          fi
          iperf3 -s -D -p "$port" >/dev/null 2>&1 || true
          sleep 1
          if pgrep -x iperf3 >/dev/null 2>&1; then
            ok "已启动（端口 $port）"
            dim "  防火墙放行: iptables -I INPUT -p tcp --dport $port -j ACCEPT"
            dim "  ⚠️ 云安全组也要放行 TCP $port"
          else
            err "启动失败 —— 端口 $port 可能被占用"
            ss -tlnp 2>/dev/null | grep ":$port " | sed 's/^/    /' || true
          fi
        fi
        ;;
      2)
        stopped=0
        if [ "$unit_exists" = 1 ] && { [ "$unit_active" = "active" ] || [ "$unit_state" = "enabled" ]; }; then
          info "关闭 systemd 托管的 iperf3.service（stop + 取消开机自启）"
          systemctl disable --now iperf3 >/dev/null 2>&1 || true
          stopped=1
        fi
        if pgrep -x iperf3 >/dev/null 2>&1; then
          pkill -x iperf3 2>/dev/null || true
          stopped=1
        fi
        [ "$stopped" = 1 ] && sleep 2
        if pgrep -x iperf3 >/dev/null 2>&1; then
          err "停止失败，进程还在：$(pgrep -x iperf3 | tr '\n' ' ')"
        elif [ "$stopped" = 1 ]; then
          ok "已停止，端口已释放"
          [ "$unit_exists" = 1 ] && dim "  systemd 已 disable —— 重启机器也不会自己起来"
        else
          dim "  本来就没在跑"
        fi
        ;;
      3)
        if [ "$running" = 0 ]; then
          warn "当前没在运行，请选 1 启动"
        else
          if ! ask "  新端口 [当前 ${curport:-5201}]: " port; then return 0; fi
          port="${port:-${curport:-5201}}"
          if ! [ "$port" -ge 1 ] 2>/dev/null || [ "$port" -gt 65535 ] 2>/dev/null; then
            err "端口不合法：$port"; continue
          fi
          if [ "$unit_exists" = 1 ] && { [ "$unit_active" = "active" ] || [ "$unit_state" = "enabled" ]; }; then
            systemctl disable --now iperf3 >/dev/null 2>&1 || true
          fi
          pkill -x iperf3 2>/dev/null || true
          sleep 1
          iperf3 -s -D -p "$port" >/dev/null 2>&1 || true
          sleep 1
          if pgrep -x iperf3 >/dev/null 2>&1; then
            ok "已重启到端口 $port"
          else
            err "重启失败 —— 端口 $port 可能被占用"
          fi
        fi
        ;;
      4)
        if [ "$running" = 1 ]; then
          myip=""
          if [ "$HAVE_CURL" = 1 ]; then
            myip=$(curl -4 -s --max-time 5 https://ifconfig.me 2>/dev/null)
          elif [ "$HAVE_WGET" = 1 ]; then
            myip=$(wget -q -T 5 -t 1 -O - https://ifconfig.me 2>/dev/null)
          fi
          myip="${myip:-<本机IP>}"
          echo
          info "在【另一台机器】上跑："
          dim "  iperf3 -c $myip -p ${curport:-5201} -t 30 -P 8 -R      # 下载方向（服务器→你）"
          dim "  iperf3 -c $myip -p ${curport:-5201} -t 30 -P 8         # 上传方向（你→服务器）"
          echo
          dim "  -P 8 是多流（单流受 TCP 拥塞影响，测不准）；-R 是反向"
        else
          warn "iperf3 没在运行，先选 1 启动"
        fi
        ;;
      *) return 0 ;;
    esac
  done
}


# ---------------------------------------------------------------- Speedtest 测速（Ookla 官方 CLI，tarball 直装，不碰 apt 源）
# 官方静态 tarball：解压后单个二进制，装到 /usr/local/bin/speedtest，不碰 apt 源。
# 落地物：二进制 + 首次运行生成的 Ookla 许可配置 + 选地区时的节点 CSV 缓存，卸载时全部清理。
# 覆盖 x86_64 / aarch64 / armhf / armel / i386；musl 静态链接，不依赖系统 glibc。
_speedtest_arch() {
  local m; m="$(uname -m 2>/dev/null)"
  case "$m" in
    x86_64|amd64) echo x86_64 ;;
    aarch64|arm64) echo aarch64 ;;
    armv7*|armv6*|armhf) echo armhf ;;
    armv5*|armel) echo armel ;;
    i386|i486|i586|i686) echo i386 ;;
    *) echo "" ;;
  esac
}

_speedtest_install() {
  local arch url tmp tgz rc
  arch="$(_speedtest_arch)"
  [ -n "$arch" ] || { err "不支持的 CPU 架构：$(uname -m)"; return 1; }
  url="https://install.speedtest.net/app/cli/ookla-speedtest-1.2.0-linux-${arch}.tgz"
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/vpst-speedtest.$$.XXXXXX")" || { err "无法创建临时目录"; return 1; }
  tgz="$tmp/speedtest.tgz"

  step "下载 Ookla Speedtest CLI（$arch）"
  dim "$url"
  if ! fetch "$url" "$tgz"; then err "下载失败（网络不通 / 地址失效）"; rm -rf "$tmp"; return 1; fi
  if ! gzip -t "$tgz" 2>/dev/null; then
    err "下载内容不是有效的压缩包，拒绝安装"
    rm -rf "$tmp"; return 1
  fi
  if ! tar -xzf "$tgz" -C "$tmp" speedtest 2>/dev/null || [ ! -s "$tmp/speedtest" ]; then
    err "解压失败（压缩包内没有 speedtest 二进制）"; rm -rf "$tmp"; return 1
  fi
  # 内容校验：确认是 Ookla 官方二进制，防止下到错东西
  if ! "$tmp/speedtest" --version 2>&1 | grep -qi 'Speedtest by Ookla'; then
    err "内容校验失败：不是 Ookla 官方 CLI，拒绝安装"
    rm -rf "$tmp"; return 1
  fi

  step "安装到 /usr/local/bin/speedtest"
  if command -v install >/dev/null 2>&1; then
    install -m 0755 "$tmp/speedtest" /usr/local/bin/speedtest
  else
    cp "$tmp/speedtest" /usr/local/bin/speedtest && chmod 0755 /usr/local/bin/speedtest
  fi
  rc=$?
  rm -rf "$tmp"
  if [ "$rc" -ne 0 ] || [ ! -x /usr/local/bin/speedtest ]; then
    err "安装失败（可能需要 root 权限）"; return 1
  fi
  ok "已安装：$(/usr/local/bin/speedtest --version 2>&1 | head -1)"
  dim "  不写 apt 源、不装依赖——卸载时清理二进制与运行产生的配置/缓存"
  return 0
}

# 拉取地区节点 CSV（spiritLHLS/speedtest.net-CN-ID，每天更新），按地区缓存到 /tmp，当天有效
# 用法：_speedtest_region_csv <国家代码或名称> ; 成功则回显csv路径，失败返回1
_speedtest_region_csv() {
  local q="${1:-}" key csv cache url
  case "$q" in
    SG|sg|Singapore|singapore|新加坡) key=SG ;;
    HK|hk|HongKong|hongkong|香港)      key=HK ;;
    JP|jp|Japan|japan|日本)            key=JP ;;
    TW|tw|Taiwan|taiwan|台湾)          key=TW ;;
    CN|cn|China|china|中国|大陆)        key=CN ;;
    *) key="$(printf '%s' "$q" | tr '[:lower:]' '[:upper:]' | tr -cd 'A-Z')" ;;
  esac
  [ -n "$key" ] || { err "地区不能为空"; return 1; }
  cache="${TMPDIR:-/tmp}/vpst-speedtest-${key}-$(date +%Y%m%d).csv"
  if [ -s "$cache" ]; then
    csv="$cache"
  else
    url="https://raw.githubusercontent.com/spiritLHLS/speedtest.net-CN-ID/main/${key}.csv"
    step "下载 ${key} 地区节点列表" >&2
    dim "$url" >&2
    if ! fetch "$url" "$cache"; then
      err "节点列表下载失败：地区代码 $key 可能不存在（支持 SG/HK/JP/TW/CN）"
      rm -f "$cache"; return 1
    fi
    if ! head -1 "$cache" | grep -qi '^id,'; then
      err "节点列表格式异常，拒绝使用"; rm -f "$cache"; return 1
    fi
    csv="$cache"
  fi
  printf '%s\n' "$csv"
  return 0
}

# 展示地区节点并让用户挑 ID：成功后把 ID 写入全局变量 SPEEDTEST_PICKED_ID
_speedtest_pick_region() {
  local csv q
  if ! ask "  输入地区（SG新加坡/HK香港/JP日本/TW台湾/CN中国大陆，回车默认 SG）: " q; then return 0; fi
  q="${q:-SG}"
  csv="$(_speedtest_region_csv "$q")" || return 0

  echo
  info "节点列表（ID  城市  运营商）—— 输入数字 ID 测速，直接回车取消："
  hr
  # CSV: id,country_code,country,city,ip,host,port,supplier
  awk -F',' 'NR>1 && $1 ~ /^[0-9]+$/ {printf "  %-8s %-22s %s\n", $1, $4, $8}' "$csv" | head -60
  hr
  local id
  if ! ask "  粘贴要用的服务器 ID（回车取消）: " id; then return 0; fi
  id="$(printf '%s' "$id" | tr -cd '0-9')"
  if [ -z "$id" ]; then dim "  已取消"; return 0; fi
  if ! awk -F',' -v i="$id" 'NR>1 && $1==i {f=1} END{exit !f}' "$csv"; then
    err "ID $id 不在 $q 节点列表里，请从上面复制"; return 0
  fi
  SPEEDTEST_PICKED_ID="$id"
  return 0
}

act_speedtest() {
  step "Speedtest 测速 —— Ookla 官方 CLI"
  info "测下载 / 上传 / 延迟 / 丢包，走 Speedtest 全球服务器网络"
  echo

  local b a sid format
  while true; do
    echo
    hr
    if [ -x /usr/local/bin/speedtest ]; then
      ok "当前状态：已安装"
      dim "  $(/usr/local/bin/speedtest --version 2>&1 | head -1)"
    elif command -v speedtest >/dev/null 2>&1; then
      warn "检测到 speedtest 命令，但不在 /usr/local/bin"
      dim "  路径：$(command -v speedtest)"
      dim "  本工具只会管理自己装的 /usr/local/bin/speedtest，不动其它来源"
    else
      warn "当前状态：未安装"
      dim "  选 1 安装（官方 tarball，约 1 MB，不碰 apt 源）"
    fi
    hr
    echo
    info "  1) 安装 / 更新 Speedtest CLI"
    info "  2) 开始测速（自动选最近服务器）"
    info "  3) 指定服务器测速（输入 ID，或列出 Ookla 附近节点）"
    info "  4) 列出 Ookla 附近服务器（按 IP 定位，可能不准）"
    info "  5) 按国家/地区选节点 ★ 推荐（IP 定位不准时用）"
    info "  6) 卸载（清二进制 + 许可配置 + 地区节点缓存）"
    info "  0) 返回"
    echo
    dim "  提示：若 IP 定位与实际所在地不符（如人在新加坡却显示德国），用 5 选地区节点"
    echo
    if ! ask "  请选择 [0-6]: " a; then return 0; fi

    case "${a:-0}" in
      1)
        _speedtest_install
        ;;
      2|3)
        if [ ! -x /usr/local/bin/speedtest ]; then
          warn "还没安装本工具管理的 Speedtest，请先选 1"
          continue
        fi
        if [ "$a" = 3 ]; then
          if ! ask "  服务器 ID（留空则列出服务器）: " sid; then return 0; fi
          if [ -z "$sid" ]; then
            info "列出附近服务器 ..."
            /usr/local/bin/speedtest --accept-license --accept-gdpr --servers < /dev/tty 2>&1 || true
            echo
            if ! ask "  复制上面的 ID 粘贴到这里（直接回车取消）: " sid; then continue; fi
            [ -z "$sid" ] && continue
          fi
        fi
        echo
        info "开始测速，约需 30-40 秒 ..."
        echo
        if [ "$a" = 3 ] && [ -n "$sid" ]; then
          /usr/local/bin/speedtest --accept-license --accept-gdpr --server-id="$sid" < /dev/tty 2>&1
        else
          /usr/local/bin/speedtest --accept-license --accept-gdpr < /dev/tty 2>&1
        fi
        ;;
      4)
        if [ ! -x /usr/local/bin/speedtest ]; then
          warn "还没安装本工具管理的 Speedtest，请先选 1"
          continue
        fi
        info "列出附近服务器 ..."
        /usr/local/bin/speedtest --accept-license --accept-gdpr --servers < /dev/tty 2>&1 || true
        ;;
      5)
        if [ ! -x /usr/local/bin/speedtest ]; then
          warn "还没安装本工具管理的 Speedtest，请先选 1"
          continue
        fi
        SPEEDTEST_PICKED_ID=""
        _speedtest_pick_region
        if [ -n "$SPEEDTEST_PICKED_ID" ]; then
          echo
          info "用地区节点 $SPEEDTEST_PICKED_ID 开始测速，约需 30-40 秒 ..."
          echo
          /usr/local/bin/speedtest --accept-license --accept-gdpr --server-id="$SPEEDTEST_PICKED_ID" < /dev/tty 2>&1
        fi
        ;;
      6)
        if [ ! -x /usr/local/bin/speedtest ] && [ ! -f /usr/local/bin/speedtest ]; then
          dim "  本工具未安装 Speedtest，无需卸载"
          continue
        fi
        if ! confirm_explicit "确认删除 Speedtest（二进制 + 许可配置 + 地区节点缓存）？"; then
          dim "  已取消"
          continue
        fi
        rm -f /usr/local/bin/speedtest
        # 清理 Ookla CLI 运行 --accept-license 后生成的许可配置（按 home 清，兼容 sudo -E）
        rm -f "${HOME:-/root}/.config/ookla/speedtest-cli.json" "/root/.config/ookla/speedtest-cli.json"
        rmdir "${HOME:-/root}/.config/ookla" /root/.config/ookla 2>/dev/null || true
        # 清理本工具按天缓存的地区节点 CSV（仅 vpst-speedtest 前缀，不动其它 /tmp 文件）
        rm -f "${TMPDIR:-/tmp}"/vpst-speedtest-*.csv
        if [ ! -e /usr/local/bin/speedtest ]; then
          ok "已卸载（二进制 / 许可配置 / 地区节点缓存均已清理）"
          if command -v speedtest >/dev/null 2>&1; then
            warn "系统里还有其它来源的 speedtest：$(command -v speedtest)（本工具未动它）"
          fi
          # 残留自检
          local left=0
          [ -e /usr/local/bin/speedtest ] && left=1
          [ -e "${HOME:-/root}/.config/ookla/speedtest-cli.json" ] && left=1
          ls "${TMPDIR:-/tmp}"/vpst-speedtest-*.csv >/dev/null 2>&1 && left=1
          [ "$left" -eq 0 ] && ok "残留自检：干净" || warn "仍有残留，请手动检查"
        else
          err "删除失败，请手动：rm -f /usr/local/bin/speedtest"
        fi
        ;;
      *) return 0 ;;
    esac
  done
}

# 确保 aria2 已安装，未装则安装；成功返回 0
_aria2_ensure_installed() {
  if command -v aria2c >/dev/null 2>&1; then
    ok "aria2 已安装：$(aria2c --version 2>&1 | head -1)"
    return 0
  fi
  info "aria2 未安装，正在安装 ..."
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update >/dev/null 2>&1 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq aria2 >/dev/null 2>&1
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q aria2 >/dev/null 2>&1
  elif command -v yum >/dev/null 2>&1; then
    yum install -y -q aria2 >/dev/null 2>&1
  elif command -v apk >/dev/null 2>&1; then
    apk add --no-cache aria2 >/dev/null 2>&1
  else
    err "找不到支持的包管理器，请手动安装 aria2"
    return 1
  fi
  if ! command -v aria2c >/dev/null 2>&1; then
    err "自动安装失败，请手动装：apt install -y aria2"
    return 1
  fi
  ok "已安装：$(aria2c --version 2>&1 | head -1)"
}

# 彻底卸载 aria2：停进程 → 删下载目录/日志 → 卸包 → 残留自检
_aria2_uninstall() {
  step "卸载 aria2（彻底清理）"
  hr
  info "将执行以下清理："
  info "  1) 停止 aria2c 下载进程"
  info "  2) 停止本工具开启的网页下载服务"
  info "  3) 删除下载目录 /opt/downloads（含全部文件）"
  info "  4) 删除日志 /tmp/aria2*.log、/tmp/http-<端口>.log"
  info "  5) 卸载 aria2 软件包"
  echo
  if command -v aria2c >/dev/null 2>&1; then
    info "aria2 版本：$(aria2c --version 2>&1 | head -1)"
  else
    dim "  aria2c 命令不存在（可能已经卸载）"
  fi
  if [ -d /opt/downloads ]; then
    local cnt sz
    cnt=$(find /opt/downloads -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)
    sz=$(du -sh /opt/downloads 2>/dev/null | awk '{print $1}')
    info "下载目录：/opt/downloads（${cnt} 项，${sz:-?}）"
  fi
  local srvport
  srvport=$(pgrep -a -f "python3 -m http\.server.*--directory /opt/downloads" 2>/dev/null | grep -o 'http.server [0-9]*' | awk '{print $2}' | head -1)
  [ -n "$srvport" ] && info "网页下载服务：运行中（端口 $srvport）"
  echo
  warn "下载文件与日志删除后不可恢复；aria2 包会被卸载（不区分原先是谁装的）"
  if ! confirm_explicit "确认彻底卸载 aria2？"; then info "已取消"; return 0; fi

  # 1) 停进程
  local stopped=0
  if pgrep -x aria2c >/dev/null 2>&1; then
    pkill -x aria2c 2>/dev/null || true
    stopped=1
  fi
  if pgrep -f "python3 -m http\.server.*--directory /opt/downloads" >/dev/null 2>&1; then
    # 逐个核对命令行，只杀本工具启动的实例，不碰别的 http.server
    local p cmd
    for p in $(pgrep -f "python3 -m http\.server.*--directory /opt/downloads" 2>/dev/null); do
      cmd=$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null)
      case "$cmd" in
        *"--directory /opt/downloads"*) kill "$p" 2>/dev/null || true ;;
      esac
    done
    stopped=1
  fi
  [ "$stopped" = 1 ] && { sleep 1; ok "相关进程已停止"; }

  # 2) 删目录和日志（find -delete 连隐藏文件一起清）
  rm -rf /opt/downloads
  rm -f /tmp/aria2*.log /tmp/http-[0-9]*.log
  ok "下载目录与日志已删除"

  # 3) 卸包
  local rc=0
  if   command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq aria2 >/dev/null 2>&1 || rc=$?
    # purge 后 dpkg 若残留 rc 状态，再清一次
    if command -v dpkg-query >/dev/null 2>&1 && dpkg-query -W -f='${db:Status-Abbrev}' aria2 2>/dev/null | grep -q '^rc'; then
      dpkg --purge aria2 >/dev/null 2>&1 || true
    fi
    # aria2 会自动带进依赖 libaria2-0（运行库）。只 purge 主包会留下孤儿依赖，
    # 不能全局 autoremove（会误删机器上其它无关孤儿包），这里精准清掉它。
    # 先确认它是自动安装的、且没有别的包依赖它，再删，避免误伤。
    if dpkg-query -W -f='${Status}' libaria2-0 2>/dev/null | grep -q 'install ok installed'; then
      local auto=1 rdep
      apt-mark showauto 2>/dev/null | grep -qx 'libaria2-0' || auto=0
      # 只排除自身；其余反向依赖（含 libaria2-0-dev 等）逐个查是否已安装。
      # 不能按前缀排除 dev 包——它依赖 libaria2-0，装着就必须保留。
      rdep="$(apt-cache rdepends libaria2-0 2>/dev/null | sed '1,/Reverse Depends:/d' | sed 's/^[[:space:]|]*//' | grep -vE '^libaria2-0$' | tr '\n' ' ')"
      local inuse=0 p
      for p in $rdep; do
        dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' && { inuse=1; break; }
      done
      if [ "$auto" = 1 ] && [ "$inuse" = 0 ]; then
        DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq libaria2-0 >/dev/null 2>&1 || true
        ok "已清理 aria2 的孤儿依赖 libaria2-0"
      else
        dim "  libaria2-0 被其它包依赖或非自动安装，保留不动"
      fi
    fi
    # 清掉本次安装产生的 apt 缓存 deb（只删 aria2/libaria2 相关，不碰其它缓存）
    rm -f /var/cache/apt/archives/aria2_*.deb /var/cache/apt/archives/libaria2-0_*.deb \
          /var/cache/apt/archives/libaria2-0-dev_*.deb 2>/dev/null || true
  elif command -v dnf >/dev/null 2>&1; then
    dnf remove -y -q aria2 >/dev/null 2>&1 || rc=$?
  elif command -v yum >/dev/null 2>&1; then
    yum remove -y -q aria2 >/dev/null 2>&1 || rc=$?
  elif command -v apk >/dev/null 2>&1; then
    apk del aria2 >/dev/null 2>&1 || rc=$?
  else
    err "找不到支持的包管理器，请手动卸载 aria2 包"
    rc=1
  fi
  # 以「命令是否还在」为准判断结果，比包管理器退出码更可靠（如包本就不存在时 purge 会返回非 0）
  if ! command -v aria2c >/dev/null 2>&1; then
    ok "aria2 软件包已卸载"
  else
    warn "aria2c 仍存在，卸载可能未成功（包管理器退出码 $rc），请手动检查"
  fi

  # 4) 残留自检
  hr
  info "残留自检："
  local left=0 x
  command -v aria2c >/dev/null 2>&1 && { err "aria2c 命令仍存在"; left=1; }
  pgrep -x aria2c >/dev/null 2>&1 && { err "aria2c 进程仍在运行"; left=1; }
  pgrep -f "python3 -m http\.server.*--directory /opt/downloads" >/dev/null 2>&1 && { err "网页下载服务仍在运行"; left=1; }
  [ -e /opt/downloads ] && { err "/opt/downloads 仍存在"; left=1; }
  x=$(find /tmp -maxdepth 1 \( -name 'aria2*.log' -o -name 'http-[0-9]*.log' \) -print 2>/dev/null)
  if [ -n "$x" ]; then
    err "以下日志仍存在："
    printf '%s\n' "$x" | sed 's/^/    /'
    left=1
  fi
  if command -v dpkg-query >/dev/null 2>&1; then
    dpkg-query -W -f='${db:Status-Abbrev}\n' aria2 2>/dev/null | grep -q '^rc' && warn "dpkg 中 aria2 仍有 rc 状态记录（非文件残留）"
    # 孤儿依赖：libaria2-0 若还装着（自动包、又无人依赖）算残留
    if dpkg-query -W -f='${Status}' libaria2-0 2>/dev/null | grep -q 'install ok installed'; then
      local rdep2 inuse2=0 p2
      rdep2="$(apt-cache rdepends libaria2-0 2>/dev/null | sed '1,/Reverse Depends:/d' | sed 's/^[[:space:]|]*//' | grep -vE '^libaria2-0$' | tr '\n' ' ')"
      for p2 in $rdep2; do
        dpkg-query -W -f='${Status}' "$p2" 2>/dev/null | grep -q 'install ok installed' && { inuse2=1; break; }
      done
      [ "$inuse2" = 0 ] && { err "孤儿依赖 libaria2-0 仍存在"; left=1; }
    fi
  fi
  # apt 缓存里的 aria2 安装包
  x="$(ls /var/cache/apt/archives/aria2_*.deb /var/cache/apt/archives/libaria2-0_*.deb /var/cache/apt/archives/libaria2-0-dev_*.deb 2>/dev/null)"
  if [ -n "$x" ]; then
    err "apt 缓存仍有 aria2 安装包："
    printf '%s\n' "$x" | sed 's/^/    /'
    left=1
  fi
  if [ "$left" = 0 ]; then
    ok "未发现残留，卸载干净"
  else
    warn "仍有上述残留，请按提示手动处理"
  fi
  hr
}

act_aria2() {
  step "aria2 下载工具"
  local choice url id log free_mb lastprog lastfile port myip srvport
  while true; do
    echo
    info "  1) 安装 aria2"
    info "  2) 下载（输入磁力链接或直链）"
    info "  3) 查看下载进度"
    info "  4) 清除下载文件"
    info "  5) 网页下载服务（开端口，浏览器里下）"
    info "  6) 卸载 aria2（含下载文件，彻底清理）"
    info "  0) 返回"
    if ! ask "  请选择 [0-6]: " choice; then return 0; fi
    case "$choice" in
      1)
        _aria2_ensure_installed || continue
        mkdir -p /opt/downloads
        ok "下载目录：/opt/downloads"
        echo
        df -h /opt
        ;;
      2)
        _aria2_ensure_installed || continue
        mkdir -p /opt/downloads
        if ! ask "  输入下载地址（磁力链接或 http(s) 直链）: " url; then continue; fi
        url="$(printf '%s' "$url" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        # 粘贴时可能带上首尾引号，先剥掉
        url="${url#\"}"; url="${url%\"}"
        url="${url#"'"}"; url="${url%"'"}"
        if [ -z "$url" ]; then warn "地址为空，已取消"; continue; fi
        case "$url" in
          magnet:\?*|http://*|https://*) ;;
          *) err "地址格式不对：只支持 magnet:? 开头的磁力链接或 http(s) 直链"; continue ;;
        esac
        # 按完整参数匹配：子串匹配会把「同一文件不同参数的直链」误判为重复
        if pgrep -a aria2c 2>/dev/null | awk -v u="$url" '{for(i=1;i<=NF;i++) if($i==u) f=1} END{exit f?0:1}'; then
          warn "这个地址正在下载中，重复添加已跳过"
          continue
        fi
        # 用 -BM 取兆数比较：-BG 向上取整，1.5G 会显示成 2G，跳过「不足 2G」警告
        free_mb=$(df --output=avail -BM /opt 2>/dev/null | tail -1 | tr -dc '0-9')
        if [ -n "$free_mb" ] && [ "$free_mb" -lt 2048 ] 2>/dev/null; then
          warn "/opt 可用空间不足 2G（剩余约 ${free_mb}M），大文件可能下到一半失败"
          confirm "仍要继续吗？" || continue
        fi
        id="$(date +%Y%m%d-%H%M%S)-$RANDOM"
        log="/tmp/aria2-$id.log"
        # 直接后台启动，不包子 shell：( ... & ) 会留一个 bash 父进程攥着终端不退出
        setsid aria2c --dir=/opt/downloads --seed-time=0 --bt-tracker="$ARIA2_TRACKERS" "$url" >"$log" 2>&1 < /dev/null &
        sleep 2
        # 小文件直链可能在 2 秒内下完退出，单看进程会误报「启动失败」。
        # 进程还在 = 下载中；进程已退但日志有 Download complete = 秒下完（也是成功）。
        if pgrep -a aria2c 2>/dev/null | awk -v u="$url" '{for(i=1;i<=NF;i++) if($i==u) f=1} END{exit f?0:1}' \
           || grep -qiE 'Download (complete|complete:)|下载完成' "$log" 2>/dev/null; then
          ok "已开始下载，日志：$log"
          dim "  选 3 可以查看进度；退出菜单、断开 SSH 都不会停"
        else
          err "启动失败，看日志找原因：$log"
          tail -5 "$log" 2>/dev/null | sed 's/^/  /'
        fi
        ;;
      3)
        echo
        if pgrep -x aria2c >/dev/null 2>&1; then
          info "运行中的下载："
          pgrep -a aria2c 2>/dev/null | grep -o 'magnet:?[^ ]*\|https\?://[^ ]*' | sed 's/^/  /'
        else
          dim "  当前没有正在进行的下载"
        fi
        echo
        info "各任务最新进度："
        for log in /tmp/aria2-*.log /tmp/aria2.log; do
          [ -f "$log" ] || continue
          lastprog=$(grep '^\[#' "$log" 2>/dev/null | tail -1)
          lastfile=$(grep '^FILE:' "$log" 2>/dev/null | tail -1)
          [ -n "$lastprog" ] || [ -n "$lastfile" ] || continue
          printf '  %s\n' "$(basename "$log")"
          [ -n "$lastprog" ] && printf '    %s\n' "$lastprog"
          [ -n "$lastfile" ] && printf '    %s\n' "$lastfile"
        done
        echo
        info "已下载文件（/opt/downloads）："
        if [ -d /opt/downloads ] && [ -n "$(ls -A /opt/downloads 2>/dev/null)" ]; then
          ls -lh /opt/downloads | sed 's/^/  /'
          du -sh /opt/downloads 2>/dev/null | sed 's/^/  合计：/'
        else
          dim "  下载目录为空"
        fi
        ;;
      4)
        if [ ! -d /opt/downloads ] || [ -z "$(ls -A /opt/downloads 2>/dev/null)" ]; then
          dim "下载目录已经是空的，没什么可清"
          continue
        fi
        echo
        ls -lh /opt/downloads | sed 's/^/  /'
        du -sh /opt/downloads 2>/dev/null | sed 's/^/  合计：/'
        if pgrep -x aria2c >/dev/null 2>&1; then
          warn "有下载正在进行，清除会先停止它们"
        fi
        if ! confirm "确定删除 /opt/downloads 下的全部文件吗？"; then warn "已取消"; continue; fi
        pkill -x aria2c 2>/dev/null || true
        sleep 1
        # find -delete 连隐藏文件一起清（glob 的 * 匹配不到点文件）
        find /opt/downloads -mindepth 1 -delete 2>/dev/null
        rm -f /tmp/aria2*.log
        if [ -z "$(ls -A /opt/downloads 2>/dev/null)" ]; then
          ok "已清除"
        else
          err "清除不完全，/opt/downloads 里还有文件残留"
        fi
        ;;
      5)
        if ! command -v python3 >/dev/null 2>&1; then
          err "没找到 python3，装一下再用：apt install -y python3"
          continue
        fi
        # ss 属于 iproute2，精简系统可能没装 —— 没有就装，否则下面端口检查和启动验证都读不到
        if ! command -v ss >/dev/null 2>&1; then
          if   command -v apt-get >/dev/null 2>&1; then DEBIAN_FRONTEND=noninteractive apt-get install -y -qq iproute2 >/dev/null 2>&1 || true
          elif command -v dnf     >/dev/null 2>&1; then dnf install -y -q iproute2 >/dev/null 2>&1 || true
          elif command -v yum     >/dev/null 2>&1; then yum install -y -q iproute2 >/dev/null 2>&1 || true
          elif command -v apk     >/dev/null 2>&1; then apk add --no-cache iproute2 >/dev/null 2>&1 || true
          fi
        fi
        mkdir -p /opt/downloads
        srvport=$(pgrep -a -f "python3 -m http\.server.*--directory /opt/downloads" 2>/dev/null | grep -o 'http.server [0-9]*' | awk '{print $2}' | head -1)
        if [ -n "$srvport" ]; then
          myip=""
          if [ "$HAVE_CURL" = 1 ]; then
            myip=$(curl -4 -s --max-time 5 https://ifconfig.me 2>/dev/null)
          fi
          [ -n "$myip" ] || myip=$(hostname -I 2>/dev/null | awk '{print $1}')
          ok "网页下载服务运行中：http://${myip:-服务器IP}:$srvport"
          warn "  注意：此服务无密码、明文传输，任何能访问该端口的人都能列出并下载 /opt/downloads 全部文件"
          warn "  建议仅在受信任网络使用，或配合防火墙限制来源 IP；用完立即关闭"
          if confirm "是否关闭它？"; then
            # 只关本工具启动的那个（端口 + /opt/downloads 目录都对上才杀），不碰别的 http.server
            pkill -f "python3 -m http\.server $srvport --directory /opt/downloads" 2>/dev/null || true
            sleep 1
            if pgrep -f "python3 -m http\.server $srvport --directory /opt/downloads" >/dev/null 2>&1; then
              warn "关闭失败，请手动处理"
            else
              ok "已关闭"
            fi
          fi
          continue
        fi
        if ! ask "  端口 [默认 8000]: " port; then continue; fi
        port="${port:-8000}"
        if ! [ "$port" -ge 1 ] 2>/dev/null || [ "$port" -gt 65535 ] 2>/dev/null; then
          err "端口不合法：$port"; continue
        fi
        if ss -tln 2>/dev/null | grep -q ":$port "; then
          err "端口 $port 已被占用，换一个"; continue
        fi
        # 直接后台启动，不包子 shell：( ... & ) 会留一个 bash 父进程攥着终端不退出
        setsid python3 -m http.server "$port" --directory /opt/downloads >/tmp/http-"$port".log 2>&1 < /dev/null &
        sleep 1
        if ss -tln 2>/dev/null | grep -q ":$port "; then
          myip=""
          if [ "$HAVE_CURL" = 1 ]; then
            myip=$(curl -4 -s --max-time 5 https://ifconfig.me 2>/dev/null)
          fi
          [ -n "$myip" ] || myip=$(hostname -I 2>/dev/null | awk '{print $1}')
          ok "已开启：http://${myip:-服务器IP}:$port"
          warn "  注意：此服务无密码、明文传输，任何能访问该端口的人都能列出并下载 /opt/downloads 全部文件"
          warn "  建议仅在受信任网络使用，或配合防火墙限制来源 IP；用完回来选 5 关闭"
        else
          err "启动失败，看日志：/tmp/http-$port.log"
        fi
        ;;
      6) _aria2_uninstall ;;
      0) return 0 ;;
      *) err "无效选项：$choice" ;;
    esac
  done
}

act_docker() {
  step "Docker 安装 —— 容器化应用的前置依赖"
  if command -v docker >/dev/null 2>&1; then
    ok "Docker 已安装：$(docker --version 2>/dev/null)"
    docker compose version 2>/dev/null | sed 's/^/    /' || true
    docker info --format '    数据目录: {{.DockerRootDir}}   存储驱动: {{.Driver}}' 2>/dev/null || true
    printf '    服务状态: '; systemctl is-active docker 2>/dev/null || echo unknown
    local cnt
    cnt=$(docker ps -q 2>/dev/null | wc -l)
    printf '    运行中容器: %s 个\n' "${cnt:-0}"
    echo
    dim "  已安装，跳过安装（重装会重启 docker 守护进程，把所有容器停掉）"
    dim "  真要重装：先下载到本地检查再执行，不要直接管道给 sh"
    dim "    curl -fsSL -o /tmp/get-docker.sh $DOCKER_GET_URL && sh /tmp/get-docker.sh"
    echo
    info "常用命令："
    dim "  docker ps                看运行中的容器"
    dim "  docker compose up -d     按当前目录的 compose 启动"
    dim "  docker system df         看空间占用"
    dim "  docker image prune -f    清悬空镜像"
    return 0
  fi

  info "将使用 Docker 官方脚本：$DOCKER_GET_URL"
  dim "  自动配置 apt/yum 源，安装 docker-ce + compose 插件 + buildx"
  dim "  国内机器如果卡住，先在「1) 安装基础依赖」里确认网络，或自行配镜像源"
  echo
  if ! confirm "确认安装？"; then warn "已取消"; return 0; fi

  # 走 run_remote：落盘 + 非空 + HTML 检查，不再裸下载执行。
  # 上游 get-docker.sh 标志行已对照源码核对（Docker Engine for Linux installation script.，2026-11-19），REMOTE_MARKERS 里已加。
  step "执行安装（约 1-3 分钟）"
  local rc=0
  run_remote "get-docker.sh" "$DOCKER_GET_URL" sh || rc=$?

  echo
  if command -v docker >/dev/null 2>&1; then
    ok "$(docker --version 2>/dev/null)"
    printf '  服务状态: '; systemctl is-active docker 2>/dev/null || echo unknown
    docker compose version 2>/dev/null | sed 's/^/  /' || dim "  (compose 插件可能需单独装)"
    if [ -z "$(docker ps -q 2>/dev/null)" ] && ! docker info >/dev/null 2>&1; then
      warn "docker 命令在但守护进程没起来，试：systemctl enable --now docker"
    fi
  else
    err "安装失败（退出码 $rc）"
    dim "  排查：确认能访问 download.docker.com，或手动下载检查后执行"
    dim "    curl -fsSL -o /tmp/get-docker.sh $DOCKER_GET_URL && sh /tmp/get-docker.sh"
    return 1
  fi
}

act_nginx() {
  step "Nginx 安装 —— 高性能 Web 服务器 / 反向代理"
  if command -v nginx >/dev/null 2>&1; then
    ok "Nginx 已安装：$(nginx -v 2>&1)"
    printf '    可执行文件: %s\n' "$(command -v nginx)"
    local cpath
    cpath=$(nginx -V 2>&1 | grep -oE -- '--conf-path=[^ ]+' | cut -d= -f2)
    [ -z "$cpath" ] && cpath="/etc/nginx/nginx.conf"
    printf '    配置文件  : %s\n' "$cpath"
    printf '    服务状态  : '; systemctl is-active nginx 2>/dev/null || echo unknown
    printf '    开机自启  : '; systemctl is-enabled nginx 2>/dev/null || echo disabled
    echo
    dim "  已安装，跳过（重装会覆盖配置，请先备份）"
    dim "  常用命令："
    dim "    nginx -t                  测试配置语法"
    dim "    systemctl reload nginx    平滑重载配置"
    dim "    systemctl restart nginx   重启"
    return 0
  fi

  local mgr; mgr=$(_ssh_pkg_mgr)
  [ "$mgr" = none ] && { err "未识别的包管理器，请手动安装 nginx"; return 1; }
  info "包管理器：$mgr"
  echo
  dim "  将安装发行版官方源里的 nginx（稳定版）"
  dim "  装完自动启动并设开机自启，默认监听 80"
  echo
  if ! confirm "确认安装？"; then warn "已取消"; return 0; fi

  # apt 等锁（复用 v3.59 给 fail2ban 的那套）：系统更新/unattended-upgrades 常占锁
  if [ "$mgr" = apt ]; then
    local _wait=0 _holder
    _holder=$(_apt_lock_holder)
    while [ -n "$_holder" ] && [ "$_wait" -lt 24 ]; do
      if [ "$_wait" -eq 0 ]; then
        warn "检测到 apt 正被占用（系统更新/其他安装），等待锁释放..."
        printf '%s\n' "$_holder" | sed 's/^/      /'
      fi
      _wait=$((_wait + 1)); sleep 5
      _holder=$(_apt_lock_holder)
    done
    if [ -n "$_holder" ]; then
      warn "等待 2 分钟后 apt 仍被占用，本次跳过安装"
      dim "  稍后手动：apt-get install -y nginx"
      return 0
    fi
  fi

  step "执行安装（约 30 秒 - 2 分钟）"
  local out rc=0
  case "$mgr" in
    apt)      apt-get update -qq 2>/dev/null || true
              out=$(DEBIAN_FRONTEND=noninteractive apt-get install -y nginx 2>&1) || rc=$? ;;
    dnf|yum)  out=$($mgr install -y nginx 2>&1) || rc=$? ;;
    apk)      out=$(apk add --no-cache nginx 2>&1) || rc=$? ;;
    zypper)   out=$(zypper --non-interactive install nginx 2>&1) || rc=$? ;;
  esac
  if [ "$rc" -ne 0 ]; then
    warn "安装报错（退出码 $rc），输出如下："
    printf '%s\n' "$out" | tail -8 | sed 's/^/    /'
  fi

  echo
  if command -v nginx >/dev/null 2>&1; then
    ok "Nginx 已安装：$(nginx -v 2>&1)"
    if command -v systemctl >/dev/null 2>&1; then
      systemctl enable --now nginx >/dev/null 2>&1 || warn "启动失败，检查 80 端口是否被占用"
      printf '    服务状态  : '; systemctl is-active nginx 2>/dev/null || echo inactive
      printf '    开机自启  : '; systemctl is-enabled nginx 2>/dev/null || echo disabled
    fi
    echo
    dim "  配置目录  : /etc/nginx/（站点配置在 conf.d/ 与 sites-enabled/）"
    dim "  测试配置  : nginx -t"
    dim "  重载配置  : systemctl reload nginx"
    # 端口占用提醒：这 Machines 上 80/443 可能已被面板容器占用
    if command -v ss >/dev/null 2>&1 && ss -tln 2>/dev/null | grep -qE ':80 |:443 '; then
      echo
      warn "检测到 80/443 已被占用（如面板容器），nginx 可能起不来"
      dim "  处理：改 nginx 监听端口，或停掉占用端口的服务"
    fi
  else
    err "安装失败，nginx 命令仍不存在"
    dim "  请检查软件源，或手动：apt-get install -y nginx"
    return 1
  fi
}

act_flyx() {
  step "Flyx 面板 —— 一键安装脚本（kure29/flyx）"
  info "发布页：https://github.com/kure29/flyx/releases/latest"
  echo
  dim "  安装命令："
  dim "  curl -L https://github.com/kure29/flyx/releases/latest/download/panel_install.sh -o panel_install.sh && chmod +x panel_install.sh && ./panel_install.sh"
  echo
  dim "  要求: Debian/Ubuntu + root；需要能访问 github.com"
  dim "  访问不了 github 时可在 https://github.com/ 前加加速前缀（如 https://ghfast.top/）"
  echo
  if ! confirm "确认执行？"; then warn "已取消"; return 0; fi

  local dir rc=0
  # 临时目录名带上本进程 PID：多实例并发时 trap 只清自己的
  dir="$(mktemp -d "${TMPDIR:-/tmp}/vpstool.$$.XXXXXX")" || { err "无法创建临时目录"; return 1; }

  step "下载 panel_install.sh"
  if ! fetch "https://github.com/kure29/flyx/releases/latest/download/panel_install.sh" "$dir/panel_install.sh"; then
    err "下载失败（网络不通 / 地址失效 / 被墙）"
    rm -rf "$dir"; return 1
  fi
  if [ ! -s "$dir/panel_install.sh" ]; then
    err "下载内容为空"
    rm -rf "$dir"; return 1
  fi
  # 内容校验：先拒掉 HTML 错误页，再核对标志行（上游标志行已对照源码核对，REPO="kure29/flyx"，2026-11-19）。
  # 这里不走 run_remote：安装脚本要在自己的目录里跑（cd "$dir"），换执行目录可能改行为。
  if head -c 512 "$dir/panel_install.sh" | grep -qiE '<!DOCTYPE|<html|404: Not Found|AccessDenied'; then
    err "下载内容是 HTML 错误页，不是脚本，拒绝执行"
    rm -rf "$dir"; return 1
  fi
  if ! grep -qF -- 'REPO="kure29/flyx"' "$dir/panel_install.sh"; then
    err "下载内容缺少标志行 REPO=\"kure29/flyx\"，不是 Flyx 安装脚本，拒绝执行"
    rm -rf "$dir"; return 1
  fi
  chmod +x "$dir/panel_install.sh"
  ok "已下载 $(wc -c < "$dir/panel_install.sh") 字节"

  step "执行 Flyx 面板安装"
  dim "交互式操作请按提示直接输入；Ctrl+C 可中断"
  hr
  if [ "$HAVE_TTY" = 1 ]; then
    ( cd "$dir" && ./panel_install.sh ) < /dev/tty || rc=$?
  else
    ( cd "$dir" && ./panel_install.sh ) || rc=$?
  fi
  rm -rf "$dir"
  hr
  if [ "$rc" = 0 ]; then
    ok "Flyx 面板安装脚本执行完成"
    dim "  面板地址 / 端口以安装脚本输出为准"
  else
    warn "安装脚本退出码：$rc"
  fi
}

act_miaomiaowux() {
  step "妙妙屋X 主控安装 —— 一键安装脚本"
  info "仓库：https://github.com/iluobei/miaomiaowuX"
  echo
  dim "  安装主控（Master），默认端口 12889；装完按脚本输出访问面板"
  dim "  要求: Debian/Ubuntu、RHEL 系或 Alpine + root；需要能访问 github.com"
  echo
  if ! confirm "确认执行？"; then warn "已取消"; return 0; fi

  # 上游 install.sh 标志行已对照源码核对（# 妙妙屋X - Xray 服务器管理与订阅拼车系统 安装脚本，2026-11-22），REMOTE_MARKERS 里已加 mmwx-install。
  run_remote "mmwx-install" \
    "https://raw.githubusercontent.com/iluobei/miaomiaowuX/main/install.sh" \
    bash
}

act_dstatus() {
  step "DStatus 面板安装 —— 一键安装脚本（Docker 版）"
  info "安装源：https://down.vps.mom/downloads/docker-image/install.sh"
  echo
  dim "  等价于：curl -fsSL https://down.vps.mom/downloads/docker-image/install.sh | bash -s -- \\"
  dim "    --image-tag=stable --port=5555 --install-dir=/opt/dstatus"
  echo
  dim "  · 镜像通道 stable / dev / alpha，此处固定 stable"
  dim "  · 面板端口 5555，默认只绑定 127.0.0.1（外网访问需自行反代，如本机的 nginx）"
  dim "  · 安装目录 /opt/dstatus（ compose / 数据都在里面）"
  dim "  · 要求: root + 已装 Docker（没装先用菜单第 7 项装 Docker）"
  echo
  if ! confirm "确认执行？"; then warn "已取消"; return 0; fi

  # 标志行已对照源码核对（docs/install-docker/install.sh，DStatus 一键安装脚本 Docker 版）；
  # 单文件脚本、$0 只用于帮助文本，run_remote 落临时目录执行即可。
  run_remote "dstatus-install" \
    "https://down.vps.mom/downloads/docker-image/install.sh" \
    bash \
    --image-tag=stable --port=5555 --install-dir=/opt/dstatus
}

act_status() {
  step "系统状态汇总"
  local cc qd
  info "系统    : $( (. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-未知}") )"
  info "内核    : $(uname -r)   ($(uname -m))"
  info "虚拟化  : $(systemd-detect-virt 2>/dev/null || echo 未知)"
  info "CPU     : $(nproc) 核   负载: $(cut -d' ' -f1-3 /proc/loadavg)"
  info "内存    : $(free -m | awk '/^Mem:/{printf "%dMB 总 / %dMB 可用", $2, $7}')"
  info "Swap    : $(free -m | awk '/^Swap:/{printf "%dMB 总 / %dMB 已用", $2, $3}')"
  info "磁盘 /  : $(df -hP / | awk 'NR==2{printf "%s 总 / %s 已用 (%s)", $2, $3, $5}')"
  info "时区    : $(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo 未知)"
  info "当前时间: $(date '+%Y-%m-%d %H:%M:%S %Z')"
  info "运行时长: $(uptime -p 2>/dev/null || uptime)"
  hr
  info "网络地址:"
  local v4 v6 p4 p6 gw4 gw6 vfilter
  # 过滤掉 docker / 网桥 / 容器 等虚拟网卡，只留真实对外网卡
  vfilter='^(docker|br-|veth|virbr|cni|flannel|cali|kube|podman|lxc)'
  v4=$(ip -4 -o addr show scope global 2>/dev/null | awk -v re="$vfilter" '$2 !~ re {print $4}' | tr '\n' ' ' | sed 's/ $//')
  v6=$(ip -6 -o addr show scope global 2>/dev/null | awk -v re="$vfilter" '$2 !~ re {print $4}' | tr '\n' ' ' | sed 's/ $//')
  gw4=$(ip -4 route show default 2>/dev/null | awk '{print $3}' | head -1)
  gw6=$(ip -6 route show default 2>/dev/null | awk '{print $3}' | head -1)
  printf '  %s本地 IPv4%s : %s\n' "$DIM" "$NC" "${v4:-无}"
  printf '  %s本地 IPv6%s : %s\n' "$DIM" "$NC" "${v6:-无}"
  printf '  %s默认网关%s : IPv4 %s   IPv6 %s\n' "$DIM" "$NC" "${gw4:-无}" "${gw6:-无}"
  # 出口 IP：best effort，各 5 秒超时，拿不到就写"取不到"
  if command -v curl >/dev/null 2>&1; then
    p4=$(curl -4 -s --max-time 5 https://ifconfig.me 2>/dev/null)
    p6=$(curl -6 -s --max-time 5 https://ifconfig.me 2>/dev/null)
  elif command -v wget >/dev/null 2>&1; then
    p4=$(wget -q -4 -T 5 -t 1 -O - https://ifconfig.me 2>/dev/null)
    p6=$(wget -q -6 -T 5 -t 1 -O - https://ifconfig.me 2>/dev/null)
  fi
  if [ "$HAVE_CURL" = 1 ] || [ "$HAVE_WGET" = 1 ]; then
    printf '  %s出口 IPv4%s : %s\n' "$DIM" "$NC" "${p4:-取不到（可能没有 IPv4 出口）}"
    printf '  %s出口 IPv6%s : %s\n' "$DIM" "$NC" "${p6:-取不到（可能没有 IPv6 出口）}"
  else
    dim "  出口 IP: 需要 curl 或 wget（可选 1 装依赖）"
  fi
  hr
  cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo '?')
  qd=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo '?')
  info "拥塞控制: $cc     队列算法: $qd"
  if [ "$cc" = "bbr" ]; then ok "BBR 已启用"; else warn "BBR 未启用"; fi
  if command -v modinfo >/dev/null 2>&1; then
    local bv; bv=$(modinfo tcp_bbr 2>/dev/null | awk '/^version:/{print $2}')
    [ -n "${bv:-}" ] && info "tcp_bbr 模块版本: $bv  （v3 通常为 3.x）"
  fi
  hr
  info "journald: $(journalctl --disk-usage 2>/dev/null | grep -oE '[0-9.]+[KMG]' | head -1)"
  hr
  info "监听端口:"
  ss -tlnp 2>/dev/null | awk 'NR>1{split($4,a,":"); printf "    %-8s %s\n", a[length(a)], $6}' | head -14
  hr
  info "相关服务状态:"
  local found=0 s st
  for s in vless-reality xray sing-box hysteria-server lite-agent komari-agent docker caddy nginx snell-server wg-quick@wg0; do
    st=$(systemctl is-active "$s" 2>/dev/null || true)
    if [ -n "$st" ] && [ "$st" != "inactive" ] && [ "$st" != "unknown" ]; then
      printf '    %-20s %s\n' "$s" "$st"; found=1
    fi
  done
  [ "$found" = 0 ] && dim "    （未检测到常见服务）"
  hr
  if command -v docker >/dev/null 2>&1; then
    local dver
    dver=$(docker --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1)
    ok "Docker: 已安装${dver:+ (v$dver)}"
    docker ps -a --format '    {{.Names}}: {{.Status}} ({{.Image}})' 2>/dev/null | head -10
  else
    dim "Docker: 未安装"
  fi
}

act_reinstall() {
  local tmp="/tmp/reinstall.sh"
  local url="https://raw.githubusercontent.com/bin456789/reinstall/main/reinstall.sh"

  step "重装系统 —— bin456789/reinstall  (13.5k star)"
  printf '  %s%s⚠  此操作会清空整台机器的所有数据  ⚠%s\n' "$RED" "$BOLD" "$NC"
  warn "重装期间机器完全离线，请先确认服务商控制台 / VNC / 救援模式可用"
  warn "确认无误后再继续，重装失败可能只能让服务商救援"

  step "下载 reinstall.sh 到 $tmp"
  if ! fetch "$url?$(date +%s)" "$tmp"; then
    err "下载失败"; return 1
  fi
  if [ ! -s "$tmp" ] || ! grep -qF -- '### BEGIN reinstall.sh ###' "$tmp"; then
    err "下载内容不是 reinstall.sh，拒绝交付"; rm -f "$tmp"; return 1
  fi
  chmod +x "$tmp" 2>/dev/null || true
  ok "已下载 $(wc -c < "$tmp") 字节  ->  $tmp"

  echo
  hr
  printf '  %s终端已交给你，自己敲命令。%s\n' "$BOLD" "$NC"
  printf '  例： %ssh %s debian 12%s\n' "$YELLOW" "$tmp" "$NC"
  dim "  系统版本、用户名、密码、SSH 端口、公钥都由 reinstall.sh 自己问你"
  dim "  敲 exit 回到工具箱菜单"
  hr
  echo

  # 不做任何选择、不碰凭据；把终端交给用户，原样执行上游脚本
  if [ "$HAVE_TTY" = 1 ]; then
    bash -i < /dev/tty
  else
    bash -i
  fi
}

# 清掉 rc 文件里历史的 qc 别名（先备份再删）
#   _clean_qc_alias          → 装的时候用，warn 提醒备份过
#   _clean_qc_alias quiet    → 卸的时候用，只 info 一句
_clean_qc_alias() {
  local quiet="${1:-}" rc
  for rc in "$HOME/.bashrc" "$HOME/.zshrc" "$HOME/.bash_profile" "$HOME/.profile"; do
    [ -f "$rc" ] || continue
    grep -qE "^[[:space:]]*alias[[:space:]]+${CMD_NAME}=" "$rc" 2>/dev/null || continue
    cp -a "$rc" "$rc.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
    sed -i -E "/^[[:space:]]*alias[[:space:]]+${CMD_NAME}=/d" "$rc"
    if [ "$quiet" = "quiet" ]; then
      info "已清理 $rc 中的别名（备份 .bak-*）"
    else
      warn "已从 $rc 中移除旧的 ${CMD_NAME} 别名（备份 .bak-*）"
    fi
  done
  return 0
}

act_install_self() {
  step "安装 ${CMD_NAME} 快捷命令"
  info "安装位置: $INSTALL_PATH"
  info "装好后在任意 shell（bash / zsh / fish 均可）直接输入 ${BOLD}${CMD_NAME}${NC} 即可打开本菜单"
  echo

  local src=""
  # 判断当前是不是从真实文件运行（管道运行的话 $0 不是文件）
  if [ -f "$0" ] && [ -r "$0" ] && head -n1 "$0" 2>/dev/null | grep -q '^#!'; then
    src="$0"
    # 从已安装的 qc 跑进来时强制走网络下载，否则永远无法自我更新。
    # 直接 cp 到自身会报 "are the same file"，所以这里先清空 src。
    if [ "$src" -ef "$INSTALL_PATH" ] 2>/dev/null; then
      src=""
      info "当前从已安装的 ${CMD_NAME} 运行，正在从网络拉取最新版更新"
    else
      info "来源: 当前文件  $src"
    fi
  else
    info "当前是管道方式运行，从网络下载最新版"
  fi

  mkdir -p /usr/local/bin || { err "无法创建 /usr/local/bin"; return 1; }

  if [ -n "$src" ]; then
    bash -n "$src" 2>/dev/null || { err "脚本语法检查不通过，拒绝安装"; return 1; }
    # 先拷到临时文件再原子替换 —— 复制中途失败不会毁掉已存在的安装（与网络路径一致）
    local tmp
    tmp="$(mktemp "${TMPDIR:-/tmp}/vps-toolbox.XXXXXX")" || { err "无法创建临时文件"; return 1; }
    cp -f "$src" "$tmp" || { err "复制失败"; rm -f "$tmp"; return 1; }
    chmod +x "$tmp"
    mv -f "$tmp" "$INSTALL_PATH" || { err "写入 $INSTALL_PATH 失败"; rm -f "$tmp"; return 1; }
  else
    # 先下到临时文件，验证通过再原子替换 —— 失败时不会毁掉已存在的安装
    local u got=0 tmp
    tmp="$(mktemp "${TMPDIR:-/tmp}/vps-toolbox.XXXXXX")" || { err "无法创建临时文件"; return 1; }
    for u in "${SELF_URLS[@]}"; do
      dim "  尝试 $u"
      if fetch "$u" "$tmp" 2>/dev/null \
         && [ -s "$tmp" ] \
         && head -n1 "$tmp" 2>/dev/null | grep -q '^#!' \
         && grep -qF -- 'CMD_NAME="qc"' "$tmp" \
         && bash -n "$tmp" 2>/dev/null; then
        ok "  这个源可用"
        got=1
        break
      fi
      dim "  不可用，换下一个"
    done
    if [ "$got" != 1 ]; then
      rm -f "$tmp"
      err "所有下载源都失败"
      if [ -f "$INSTALL_PATH" ]; then
        warn "已保留原有的 $INSTALL_PATH，未做改动"
      fi
      return 1
    fi
    chmod +x "$tmp"
    mv -f "$tmp" "$INSTALL_PATH" || { rm -f "$tmp"; err "写入 $INSTALL_PATH 失败"; return 1; }
  fi
  chmod +x "$INSTALL_PATH"

  if [ -s "$INSTALL_PATH" ] && head -n1 "$INSTALL_PATH" | grep -q '^#!' \
     && grep -qF -- 'CMD_NAME="qc"' "$INSTALL_PATH" \
     && bash -n "$INSTALL_PATH" 2>/dev/null; then
    ok "已安装：$INSTALL_PATH  ($(wc -c < "$INSTALL_PATH") 字节)"
  else
    err "安装异常：文件内容不是有效脚本"
    rm -f "$INSTALL_PATH"
    return 1
  fi

  # 清掉历史上可能存在的同名 alias，避免和命令冲突
  _clean_qc_alias

  echo
  if command -v "$CMD_NAME" >/dev/null 2>&1; then
    ok "验证通过：$(command -v "$CMD_NAME")"
    info "现在直接输入 ${BOLD}${CMD_NAME}${NC} 就能打开菜单"
  else
    warn "已安装，但当前 PATH 里找不到 /usr/local/bin，请检查 PATH"
  fi
}

act_uninstall_self() {
  step "卸载 ${CMD_NAME} 快捷命令"
  if [ -f "$INSTALL_PATH" ]; then
    rm -f "$INSTALL_PATH" && ok "已删除 $INSTALL_PATH"
  else
    info "$INSTALL_PATH 不存在"
  fi
  _clean_qc_alias quiet
}

act_qc_menu() {
  local a
  step "${CMD_NAME} 快捷命令"
  if [ -f "$INSTALL_PATH" ]; then
    ok "当前状态：已安装  ($INSTALL_PATH)"
    info "在任何地方输入 ${BOLD}${CMD_NAME}${NC} 即可打开菜单"
  else
    warn "当前状态：未安装"
    info "安装后可在任意 shell 直接输入 ${CMD_NAME} 打开菜单"
  fi
  echo
  info "  1) 安装 / 更新为最新版"
  info "  2) 卸载"
  info "  0) 返回"
  echo
  ask "  请选择 [0-2]: " a
  case "${a:-0}" in
    1) act_install_self ;;
    2) act_uninstall_self ;;
    *) return 0 ;;
  esac
}

# ================================================================ 菜单

banner() {
  [ "$HAVE_TTY" = 1 ] && clear 2>/dev/null || true
  printf '%s\n' "${CYAN}${BOLD}"
  printf '   ╔══════════════════════════════════════════════════════════╗\n'
  printf '   ║              VPS 常用工具箱   v%-4s                      ║\n' "$VERSION"
  printf '   ║        基础环境 · 网络调优 · 安全 · 代理 · 测评           ║\n'
  printf '   ╚══════════════════════════════════════════════════════════╝\n'
  printf '%s\n' "${NC}"
  printf '  %s主机%s %s   %s内核%s %s\n' "$DIM" "$NC" "$(hostname)" "$DIM" "$NC" "$(uname -r)"
  printf '  %s系统%s %s\n' "$DIM" "$NC" "$( (. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-未知}") )"
  printf '  %s时间%s %s\n' "$DIM" "$NC" "$(date '+%Y-%m-%d %H:%M:%S %Z')"
  if [ -f "$INSTALL_PATH" ]; then
    printf '  %s✔%s %s 命令已安装，任何地方输入 %s%s%s 即可打开本菜单\n' \
      "$GREEN" "$NC" "$CMD_NAME" "$BOLD" "$CMD_NAME" "$NC"
  else
    printf '  %s提示：选 20 安装 %s%s%s 命令，以后直接敲 %s%s%s 进菜单%s\n' \
      "$DIM" "$BOLD" "$CMD_NAME" "$NC" "$BOLD" "$CMD_NAME" "$NC" "$NC"
  fi
  echo
}

menu() {
  printf '  %s%2s)%s  一键基础初始化\n' "$CYAN$BOLD" "1" "$NC"
  printf '  %s%2s)%s  BBR v3 优化脚本\n' "$CYAN$BOLD" "2" "$NC"
  printf '  %s%2s)%s  BBRv3 内核\n' "$CYAN$BOLD" "3" "$NC"
  printf '  %s%2s)%s  TCP 调优\n' "$CYAN$BOLD" "4" "$NC"
  printf '  %s%2s)%s  SSH 加固（内置）\n' "$CYAN$BOLD" "5" "$NC"
  printf '  %s%2s)%s  IPv6 管理\n' "$CYAN$BOLD" "6" "$NC"
  printf '  %s%2s)%s  Docker 安装\n' "$CYAN$BOLD" "7" "$NC"
  printf '  %s%2s)%s  Emby 反代\n' "$CYAN$BOLD" "8" "$NC"
  printf '  %s%2s)%s  Flyx 面板\n' "$CYAN$BOLD" "9" "$NC"
  printf '  %s%2s)%s  DStatus 面板安装\n' "$CYAN$BOLD" "10" "$NC"
  printf '  %s%2s)%s  妙妙屋X 安装\n' "$CYAN$BOLD" "11" "$NC"
  printf '  %s%2s)%s  Komari Lite\n' "$CYAN$BOLD" "12" "$NC"
  printf '  %s%2s)%s  NodeQuality\n' "$CYAN$BOLD" "13" "$NC"
  printf '  %s%2s)%s  TcpQuality\n' "$CYAN$BOLD" "14" "$NC"
  printf '  %s%2s)%s  iperf3 服务端\n' "$CYAN$BOLD" "15" "$NC"
  printf '  %s%2s)%s  Speedtest 测速\n' "$CYAN$BOLD" "16" "$NC"
  printf '  %s%2s)%s  aria2 下载工具\n' "$CYAN$BOLD" "17" "$NC"
  printf '  %s%2s)%s  Nginx 安装\n' "$CYAN$BOLD" "18" "$NC"
  printf '  %s%2s)%s  查看系统状态汇总\n' "$CYAN$BOLD" "19" "$NC"
  printf '  %s%2s)%s  安装/卸载 qc 快捷命令\n' "$CYAN$BOLD" "20" "$NC"
  printf '  %s%2s)%s  %s重装系统 (DD)%s\n' "$CYAN$BOLD" "21" "$NC" "$RED" "$NC"
  printf '  %s%2s)%s  %s退出%s\n' "$CYAN$BOLD" "0" "$NC" "$DIM" "$NC"
  hr
}

main() {
  local choice
  while true; do
    banner
    menu
    if ! ask "  ${BOLD}请输入选项${NC} [0-21]: " choice; then
      printf '\n  %s输入结束，退出%s\n\n' "$CYAN" "$NC"; exit 0
    fi
    case "${choice:-}" in
      1)  act_bootstrap ;;
      2)  act_net_tune ;;
      3)  act_bbrv3 ;;
      4)  act_tcpfit ;;
      5)  act_keysh ;;
      6)  act_ipv6 ;;
      7)  act_docker ;;
      8) act_embyproxy ;;
      9) act_flyx ;;
      10) act_dstatus ;;
      11) act_miaomiaowux ;;
      12) act_lite ;;
      13) act_nodequality ;;
      14) act_tcpquality ;;
      15) act_iperf3 ;;
      16) act_speedtest ;;
      17) act_aria2 ;;
      18) act_nginx ;;
      19) act_status ;;
      20) act_qc_menu ;;
      21) act_reinstall ;;

      0|q|Q|quit|exit) printf '\n  %s再见%s\n\n' "$CYAN" "$NC"; exit 0 ;;
      "") continue ;;
      *)  err "无效选项：$choice" ;;
    esac
    pause
  done
}

usage() {
  cat <<'USAGE'
VPS 常用工具箱

用法:
  bash vps-toolbox.sh              打开交互菜单
  bash vps-toolbox.sh <命令>       直接执行某一项

命令:
  status        查看系统状态汇总
  bootstrap     一键基础初始化（依赖 + 时区 + journald 日志）
  tunenet       net-tcp-tune 调优
  tcpfit        tcpfit 调优
  bbrv3         BBRv3 内核（byJoey/Actions-bbr-v3，装内核）
  key           SSH 加固（内置：密钥/密码开关/Fail2Ban/改端口）
  key-init      一键 SSH 初始化（非交互：清密钥/导公钥/改端口/装F2B）
  emby          emby-rp —— Emby HTTPS 反代（Caddy/Nginx，含前后端分离）
  lite          Komari Lite Agent
  nodequality   NodeQuality 测评
  tcpquality    TcpQuality 测试
  iperf3        iperf3 服务端（状态 / 启动 / 停止，用完可关）
  speedtest     Speedtest 测速（Ookla 官方 CLI，安装/测速/卸载）
  aria2         aria2 下载工具（安装 / 下载 / 进度 / 清除 / 网页下载）
  warp          WARP (warp-go) —— 给纯 IPv6 机器加 IPv4 出口
  ipv6          IPv6 管理 —— 临时/永久禁用或恢复
  flyx          Flyx 面板 —— 一键安装脚本（kure29/flyx）
  mmwx          妙妙屋X 主控安装（一键安装脚本）
  docker        安装 Docker（官方脚本）
  nginx         安装 Nginx（发行版官方源，含服务自启）
  qc            安装/卸载 qc 快捷命令
  dstatus       DStatus 面板安装（Docker 版，端口 5555）
  install       安装 qc 快捷命令，装完自动进入菜单
  uninstall     卸载 qc 快捷命令
  reinstall     重装系统 (会清空机器)
  help          显示本帮助
USAGE
}

case "${1:-}" in
  ""|-m|--menu|menu)      main ;;
  status)                 act_status ;;
  bootstrap|init)         act_bootstrap ;;
  tunenet|bbr)            act_net_tune ;;
  tcpfit)                 act_tcpfit ;;
  bbrv3|bbr3|kernel)      act_bbrv3 ;;
  key|key.sh)             act_keysh ;;
  key-init|ssh-init)      shift; act_key_init "$@" ;;
  emby|embyproxy|ep)      act_embyproxy ;;
  lite|komari)            act_lite ;;
  nodequality|nq)         act_nodequality ;;
  tcpquality|tq)          act_tcpquality ;;
  iperf3|iperf)           act_iperf3 ;;
  speedtest|st)           act_speedtest ;;
  aria2)                  act_aria2 ;;
  warp|warpgo|warp-go)    act_warpgo ;;
  ipv6|ipv6mgr)           act_ipv6 ;;
  flyx|flyxpanel) act_flyx ;;
  mmwx|miaomiaowux) act_miaomiaowux ;;
  docker|dockerd)         act_docker ;;
  nginx|nginx-install)    act_nginx ;;
  qc|cmd)                 act_qc_menu ;;
  dstatus|dstatus-install) act_dstatus ;;
  install)
    # 装完直接进入菜单，省得再敲一次 qc
    if act_install_self; then
      if [ "$HAVE_TTY" = 1 ]; then
        printf '\n'
        info "正在打开菜单 ..."
        sleep 1
        exec "$INSTALL_PATH"
      else
        printf '\n  %s已安装。之后输入 %s 即可打开菜单%s\n\n' "$CYAN" "$CMD_NAME" "$NC"
      fi
    fi
    ;;
  uninstall)              act_uninstall_self ;;
  reinstall|dd)           act_reinstall ;;
  -h|--help|help)         usage ;;
  *) printf '%s\n' "未知参数: $1"; echo; usage; exit 1 ;;
esac
