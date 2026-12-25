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
#     · 无 tty（ssh 无 pty / cron / CI）时拒绝交互输入，不会吞脚本行；
#       请下载到文件后运行，或用 ssh -t 分配 pty
#     · Alpine 等默认无 bash 的系统需先 apk add bash 再运行本脚本
# ==============================================================================
set -uo pipefail

# 固定 PATH / umask：root 身份下不让调用者 PATH 里的可写目录劫持命令
PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PATH
umask 022
hash -r 2>/dev/null || true

VERSION="3.74"

# 安装后的命令名
CMD_NAME="qc"
INSTALL_PATH="/usr/local/bin/${CMD_NAME}"


# BBR / TCP 调优（Eric86777/vps-tcp-tune）
NET_TUNE_URL="https://raw.githubusercontent.com/Eric86777/vps-tcp-tune/refs/heads/main/net-tcp-tune.sh"


# WARP (warp-go) —— fscarmen/warp，纯用户态实现，专治「纯 IPv6 机器没有 IPv4」
WARPGO_URL="https://gitlab.com/fscarmen/warp/-/raw/main/warp-go.sh"

# Docker 官方安装脚本
DOCKER_GET_URL="https://get.docker.com"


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
  ["NodeQuality"]="github.com/mihomoQ/NodeQuality"
  ["TcpQuality"]="ningyvu/TcpQuality"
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
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-}" != "dumb" ]; then
  # 只在 stdout 是终端时上色，重定向/管道里不输出转义符；NO_COLOR/TERM=dumb 时不上色
  RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
  BLUE=$'\033[0;34m'; CYAN=$'\033[0;36m'; MAGENTA=$'\033[0;35m'
  BOLD=$'\033[1m'; DIM=$'\033[2m'; NC=$'\033[0m'
  # 菜单分组色：真彩色 > 256 色 > 基础色，逐级降级，老终端也不会乱码
  case "${COLORTERM:-}" in
    truecolor|24bit)
      C1=$'\033[38;2;56;189;248m';  C2=$'\033[38;2;167;139;250m'
      C3=$'\033[38;2;52;211;153m';  C4=$'\033[38;2;251;191;36m'
      C5=$'\033[38;2;148;163;184m'; TITLE_C=$'\033[38;2;224;242;254m'
      MUTED=$'\033[38;2;100;116;139m'; TRUECOLOR=1 ;;
    *)
      if [ "$(tput colors 2>/dev/null || echo 0)" -ge 256 ] 2>/dev/null; then
        C1=$'\033[38;5;75m'; C2=$'\033[38;5;141m'; C3=$'\033[38;5;78m'
        C4=$'\033[38;5;214m'; C5=$'\033[38;5;103m'; TITLE_C=$'\033[38;5;195m'
        MUTED=$'\033[38;5;60m'; TRUECOLOR=0
      else
        C1="$CYAN"; C2="$MAGENTA"; C3="$GREEN"; C4="$YELLOW"; C5="$DIM"
        TITLE_C="$BOLD"; MUTED="$DIM"; TRUECOLOR=0
      fi ;;
  esac
else
  RED=''; GREEN=''; YELLOW=''; BLUE=''; CYAN=''; MAGENTA=''; BOLD=''; DIM=''; NC=''
  C1=''; C2=''; C3=''; C4=''; C5=''; TITLE_C=''; MUTED=''; TRUECOLOR=0
fi

# ---------------------------------------------------------------- 基础输出
term_cols() {
  local c
  c="$(tput cols 2>/dev/null || true)"
  case "$c" in ''|*[!0-9]*) c=80 ;; esac
  [ "$c" -lt 40 ] && c=40
  printf '%s' "$c"
}
# 画一条指定长度的横线（字符数按显示宽度算，─ 占 1 格）
_line() { local n="$1" out='' i; for ((i=0;i<n;i++)); do out+='─'; done; printf '%s' "$out"; }
hr() {
  local w; w="$(term_cols)"; [ "$w" -gt 64 ] && w=64
  printf '  %s%s%s\n' "$MUTED" "$(_line $((w-4)))" "$NC"
}
info()  { printf '  %s\n' "$1"; }
dim()   { printf '  %s%s%s\n' "$DIM" "$1" "$NC"; }
ok()    { printf '  %s✔%s %s\n' "$GREEN" "$NC" "$1"; }
warn()  { printf '  %s⚠%s %s\n' "$YELLOW" "$NC" "$1"; }
err()   { printf '  %s✘%s %s\n' "$RED" "$NC" "$1"; }
step()  { printf '\n  %s▸%s %s%s%s\n' "$C1" "$NC" "$BOLD" "$1" "$NC"; }
# 子菜单条目：mi 编号 "名称" [分组色]；0 返回自动置灰
mi() {
  if [ "$1" = "0" ]; then
    printf '  %s%2s%s  %s%s%s\n' "$MUTED" "$1" "$NC" "$MUTED" "$2" "$NC"
  else
    printf '  %s%s%2s%s  %s\n' "${3:-$C1}" "$BOLD" "$1" "$NC" "$2"
  fi
}
# 菜单分组标题：grp "名称" 颜色 名称显示宽度
grp() {
  local w; w="$(term_cols)"; [ "$w" -gt 64 ] && w=64
  local tail=$((w - 8 - $3)); [ "$tail" -lt 0 ] && tail=0
  printf '\n  %s─ %s%s %s%s%s\n' "$2" "$1" "$NC" "$MUTED" "$(_line "$tail")" "$NC"
}

# ---------------------------------------------------------------- 输入（关键）
# 优先读 /dev/tty，保证 `curl | bash` 时也能交互
# 返回非 0 表示读到 EOF（Ctrl+D），调用方应据此退出
_ASK_NOTTY_WARNED=0
ask() {
  local prompt="$1" __var="$2" __in=''
  # 变量名碰撞防护：拒绝与内部变量同名的目标
  case "$__var" in prompt|__var|__in) return 1 ;; esac
  if [ "$HAVE_TTY" = 1 ]; then
    if ! read -r -p "$prompt" __in < /dev/tty; then printf -v "$__var" '%s' ''; return 1; fi
  elif [ -t 0 ]; then
    if ! read -r -p "$prompt" __in; then printf -v "$__var" '%s' ''; return 1; fi
  else
    # 无 tty 且 stdin 不是终端：stdin 可能是 curl|bash 的脚本流，
    # 读它会吞掉后续代码行。直接拒绝交互（按取消处理）。
    printf -v "$__var" '%s' ''
    if [ "$_ASK_NOTTY_WARNED" = 0 ]; then
      _ASK_NOTTY_WARNED=1
      printf '%s\n' "  ${YELLOW}无 tty，无法交互输入，已按取消处理。请下载脚本到文件后运行，或用 ssh -t 分配 pty。${NC}" >&2
    fi
    return 1
  fi
  printf -v "$__var" '%s' "$__in"
  return 0
}

pause() {
  local _dummy
  [ "${HAVE_TTY:-0}" = 1 ] || [ -t 0 ] || return 0
  [ "${_INTERRUPTED:-0}" = 1 ] && return 0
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
# 延后到分发前调用（见文件末尾），这样 help / --version / status 非 root 也能看。
_require_root() {
  [ "${EUID:-$(id -u 2>/dev/null || echo 1)}" -eq 0 ] && return 0
  printf '%s\n' "${YELLOW}本工具多数功能需要 root 权限。${NC}"
  # 只在 $0 是带路径的普通文件时才 sudo 重执行：
  # curl|bash 时 $0 是字面量 bash，当前目录同名文件绝不能当脚本以 root 执行。
  local self=""
  case "$0" in */*) self="$0" ;; esac
  if [ -n "$self" ] && [ -f "$self" ] && [ -r "$self" ]; then
    self="$(readlink -f "$self" 2>/dev/null || printf '%s' "$self")"
    if ! command -v sudo >/dev/null 2>&1; then
      printf '%s\n' "${RED}系统没有 sudo，请切换到 root 后运行： bash $self${NC}"
      exit 1
    fi
    printf '%s\n' "正在尝试用 sudo 重新运行 ..."
    # 不用 sudo -E：默认 sudoers 下普通用户没有 SETENV 权限，-E 会直接失败；
    # 同时 -E 会把调用者的 BASH_ENV / TMPDIR 等带进 root shell。
    # 自定义源只在确实设置过且为 https 时单独透传。
    case "${SELF_URL:-}" in
      https://*) exec sudo SELF_URL="$SELF_URL" bash "$self" "$@" ;;
    esac
    exec sudo bash "$self" "$@"
  else
    printf '%s\n' "${RED}请用 root 运行，例如： sudo bash vps-toolbox.sh（在线运行请先下载到文件）${NC}"
    exit 1
  fi
}

# ---------------------------------------------------------------- 临时文件清理
# Ctrl+C 时各函数里的 rm 跑不到，这里兜底
# 临时目录名带本进程 PID（见 run_remote），trap 只清自己的，多实例并发不互删
_CLEANUP_FILES=()
_register_tmp() { _CLEANUP_FILES+=("$1"); }
_cleanup_tmp() {
  local f
  if [ "${#_CLEANUP_FILES[@]}" -gt 0 ]; then
    for f in "${_CLEANUP_FILES[@]}"; do rm -rf "$f" 2>/dev/null || true; done
  fi
  rm -rf "${TMPDIR:-/tmp}"/vpstool.$$.* 2>/dev/null || true
}
_INTERRUPTED=0
trap _cleanup_tmp EXIT
# INT 只设标志：子脚本处理完中断后工具箱回菜单，而不是必退；
# 菜单/非子脚本处的中断由 main 检查标志后退出。TERM 直接清理退出。
trap '_INTERRUPTED=1' INT
trap '_cleanup_tmp; exit 143' TERM

# ---------------------------------------------------------------- 下载并执行
HAVE_CURL=0; command -v curl >/dev/null 2>&1 && HAVE_CURL=1
HAVE_WGET=0; command -v wget >/dev/null 2>&1 && HAVE_WGET=1

_fetch_once() {  # _fetch_once <url> <outfile>
  local url="$1" out="$2" rc=0 sz=0
  if [ "$HAVE_CURL" = 1 ]; then
    # --proto/--proto-redir 限定 https，防重定向降级到 http 明文；
    # --max-filesize 防故障/被控服务器填满磁盘；-- 防 URL 被当选项解析
    curl -q -fsSL --proto '=https' --proto-redir '=https' \
      --connect-timeout 20 --max-time 120 --max-filesize 20971520 \
      --retry 4 --retry-delay 3 -o "$out" -- "$url" || rc=$?
  elif [ "$HAVE_WGET" = 1 ]; then
    wget --no-config --https-only -q -T 30 -t 4 -O "$out" -- "$url" || rc=$?
    if [ "$rc" -eq 0 ] && [ -f "$out" ]; then
      sz=$(wc -c < "$out" 2>/dev/null || echo 0)
      if [ "${sz:-0}" -gt 20971520 ]; then
        err "下载内容超过 20MB 上限，拒绝使用"; rm -f "$out"; return 1
      fi
    fi
  else
    err "curl / wget 都没有，请先执行「1. 安装基础依赖」"
    return 1
  fi
  return "$rc"
}

fetch() {   # fetch <url> <outfile>；只允许 https，拒绝降级重定向与软链目标
  local url="$1" out="$2" rc=0 mirror="" rest owner repo branch path
  case "$url" in
    https://*) ;;
    *) err "拒绝非 https 下载地址：$url"; return 1 ;;
  esac
  if [ -L "$out" ]; then err "下载目标是符号链接，拒绝写入：$out"; return 1; fi
  _fetch_once "$url" "$out" && return 0
  rc=$?
  # raw.githubusercontent.com 在部分线路上会 503/重置；失败后自动换 jsDelivr 镜像重试
  # （同一仓库同一分支内容，后续仍有 marker + 语法校验）
  case "$url" in
    https://raw.githubusercontent.com/*)
      rest="${url#https://raw.githubusercontent.com/}"
      owner="${rest%%/*}"; rest="${rest#*/}"
      repo="${rest%%/*}"; rest="${rest#*/}"
      branch="${rest%%/*}"; path="${rest#*/}"
      if [ -n "$owner" ] && [ -n "$repo" ] && [ -n "$branch" ] && [ -n "$path" ] && [ "$path" != "$rest" ]; then
        mirror="https://cdn.jsdelivr.net/gh/${owner}/${repo}@${branch}/${path}"
        warn "直连失败，换 jsDelivr 镜像重试：$mirror"
        rm -f "$out"
        _fetch_once "$mirror" "$out" && return 0
        rc=$?
      fi
      ;;
  esac
  return "$rc"
}

# run_remote <显示名> <url> [解释器] [传给脚本的参数...]
# 下载后会按 REMOTE_MARKERS 校验内容（查不到标志行就不执行），新增脚本记得补标志。
run_remote() {
  local name="${1:-}" url="${2:-}" interp="${3:-bash}"
  [ -n "$name" ] && [ -n "$url" ] || { err "run_remote 参数不足"; return 1; }
  if [ "$#" -ge 3 ]; then shift 3; elif [ "$#" -eq 2 ]; then shift 2; else shift "$#"; fi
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
    # fail-closed：未登记标志一律拒绝，拼写错误不能静默降级掉唯一校验
    err "$name 未在 REMOTE_MARKERS 登记标志行，拒绝执行"
    rm -rf "$dir"; return 1
  fi
  if ! grep -qF -- "$marker" "$tmp"; then
    err "内容校验失败：下载到的不是 $name（缺少标志行），拒绝执行"
    rm -rf "$dir"; return 1
  fi
  # 语法预检：截断/串货的半截脚本在执行前拦下
  case "$interp" in
    bash|sh)
      if ! "$interp" -n "$tmp" 2>/dev/null; then
        err "内容校验失败：$name 语法检查不通过（可能下载被截断），拒绝执行"
        rm -rf "$dir"; return 1
      fi ;;
  esac
  ok "已下载 $(wc -c < "$tmp") 字节"

  step "执行 $name"
  dim "交互式操作请按提示直接输入；Ctrl+C 可中断"
  hr
  if [ "$HAVE_TTY" = 1 ]; then
    "$interp" "$tmp" "$@" < /dev/tty
  else
    # 无 tty 时子脚本 stdin 接 /dev/null，绝不继承 curl|bash 的脚本流
    warn "无 tty：子脚本以非交互方式运行，需要输入的步骤可能失败"
    "$interp" "$tmp" "$@" < /dev/null
  fi
  rc=$?
  # 子脚本处 Ctrl+C：清标志回菜单，不退出工具箱
  if [ "${_INTERRUPTED:-0}" = 1 ]; then _INTERRUPTED=0; [ "$rc" -eq 0 ] && rc=130; fi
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
  [ -s /etc/ssl/certs/ca-certificates.crt ] \
    || [ -s /etc/pki/tls/certs/ca-bundle.crt ] \
    || [ -s /etc/ssl/cert.pem ]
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
  step "安装基础依赖：curl wget ca-certificates（sudo 可选）"
  # 已是 root 时 sudo 不是必需（Alpine 的 sudo 在 community 仓库），装不上不判失败
  for c in curl wget; do
    command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
  done
  command -v sudo >/dev/null 2>&1 || dim "提示：未装 sudo（当前已是 root，不影响使用）"
  if [ -z "$missing" ] && _ca_ok; then ok "所需命令都已存在"; return 0; fi
  [ -n "$missing" ] && info "缺少:$missing"
  _ca_ok || info "缺少: ca-certificates（缺了它所有 https 下载都会失败）"

  if command -v apt-get >/dev/null 2>&1; then
    local holder
    holder="$(_apt_lock_holder)"
    if [ -n "$holder" ]; then
      warn "检测到 apt 锁正被占用，另一个安装/更新进程可能在跑："
      printf '%s
' "$holder" | sed 's/^/      /'
      info "常见来源：unattended-upgrades、另一处 apt 操作，或上次安装未结束。"
      info "建议：确认不是卡死后等它结束再试；不要直接删锁文件（可能损坏系统）。"
    fi
  fi

  # 包管理器 stdin 接 /dev/null + 非交互环境，防 conffile/needrestart 提问挂起或吞脚本行
  if command -v apt-get >/dev/null 2>&1; then
    # update 失败（一处坏源）只警告，继续用现有索引尝试 install
    DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get update -y -o DPkg::Lock::Timeout=60 < /dev/null \
      || warn "apt-get update 失败，尝试用现有索引继续安装"
    DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get install -y -o DPkg::Lock::Timeout=60 $missing ca-certificates < /dev/null; rc=$?
  elif command -v dnf     >/dev/null 2>&1; then dnf install -y $missing ca-certificates < /dev/null; rc=$?
  elif command -v yum     >/dev/null 2>&1; then yum install -y $missing ca-certificates < /dev/null; rc=$?
  elif command -v apk     >/dev/null 2>&1; then apk add --no-cache $missing ca-certificates < /dev/null; rc=$?
  elif command -v pacman  >/dev/null 2>&1; then
    # Arch 禁忌部分升级：只 -Sy 不 -Syu 就装包会库版本错配，必须全量升级
    warn "Arch 需要全量升级后装包（pacman -Syu），只同步数据库装包会损坏系统"
    if confirm "执行 pacman -Syu 并安装依赖？"; then
      pacman -Syu --noconfirm $missing ca-certificates < /dev/null; rc=$?
    else
      warn "已取消"; return 1
    fi
  elif command -v zypper  >/dev/null 2>&1; then zypper -n install $missing ca-certificates < /dev/null; rc=$?
  else err "未识别的包管理器"; return 1; fi
  [ "${_INTERRUPTED:-0}" = 1 ] && return 130

  for c in $missing; do
    if command -v "$c" >/dev/null 2>&1; then ok "$c 安装成功"; else err "$c 仍然缺失"; still_missing="$still_missing $c"; fi
  done
  if ! _ca_ok; then err "ca-certificates 仍然缺失"; still_missing="$still_missing ca-certificates"; fi

  HAVE_CURL=0; command -v curl >/dev/null 2>&1 && HAVE_CURL=1
  HAVE_WGET=0; command -v wget >/dev/null 2>&1 && HAVE_WGET=1
  hash -r 2>/dev/null || true

  [ -n "$still_missing" ] && return 1
  [ "$rc" -ne 0 ] && return 1
  return 0
}

act_timezone() {
  local tz="${1:-Asia/Shanghai}"
  step "设置时区为 $tz"
  case "$tz" in
    *[!A-Za-z0-9/_+-]*|*..*|/*) err "时区名不合法：$tz"; return 1 ;;
  esac
  if [ ! -f "/usr/share/zoneinfo/$tz" ]; then
    err "找不到 /usr/share/zoneinfo/$tz（可能没装 tzdata），未做修改"
    return 1
  fi
  if command -v timedatectl >/dev/null 2>&1 && timedatectl set-timezone "$tz" 2>/dev/null; then
    ok "已设置：$(timedatectl show -p Timezone --value 2>/dev/null)"
  else
    # timedatectl 不存在或不可用（容器/WSL）时回退软链，并逐项验结果
    if [ -d /etc/localtime ] && [ ! -L /etc/localtime ]; then
      err "/etc/localtime 是目录，无法设置"; return 1
    fi
    ln -sf "/usr/share/zoneinfo/$tz" /etc/localtime || { err "设置 /etc/localtime 失败"; return 1; }
    printf '%s
' "$tz" > /etc/timezone || { err "写 /etc/timezone 失败"; return 1; }
    if [ "$(readlink /etc/localtime 2>/dev/null)" != "/usr/share/zoneinfo/$tz" ]; then
      err "时区设置未生效"; return 1
    fi
    ok "已设置：$tz"
  fi
  info "当前时间：$(date '+%Y-%m-%d %H:%M:%S %Z')"
}

act_journal() {
  local size="${1:-500M}" dir=/etc/systemd/journald.conf.d f
  f="$dir/00-vpstoolbox.conf"
  step "限制 journald 日志为 $size（单文件 50M）"
  case "$size" in
    *[!0-9KMGT]*|'') err "日志大小格式不合法：$size"; return 1 ;;
  esac
  if ! command -v journalctl >/dev/null 2>&1 || [ ! -d /run/systemd/system ]; then
    err "没有正在运行的 systemd-journald，跳过"; return 1
  fi
  info "清理前：$(journalctl --disk-usage 2>/dev/null)"
  if ! confirm "将清理归档日志到 $size 并写入 journald 限制配置，继续？"; then
    warn "已取消"; return 0
  fi
  journalctl --vacuum-size="$size" >/dev/null 2>&1 || warn "vacuum 清理失败（继续写配置）"
  # 写 drop-in 而非主文件：drop-in 优先级明确，不会被主文件/其它 drop-in 顺序问题架空
  mkdir -p "$dir" || { err "无法创建 $dir"; return 1; }
  [ -f "$f" ] && cp -a "$f" "$f.bak" 2>/dev/null
  local tmp
  tmp="$(mktemp "$dir/.journald.XXXXXX")" || { err "无法创建临时文件"; return 1; }
  {
    printf '[Journal]
'
    printf 'SystemMaxUse=%s
' "$size"
    printf 'SystemMaxFileSize=50M
'
    printf 'RuntimeMaxUse=%s
' "$size"
  } > "$tmp" || { rm -f "$tmp"; err "写配置失败"; return 1; }
  chmod 644 "$tmp" && mv -f "$tmp" "$f" || { rm -f "$tmp"; err "写入 $f 失败"; return 1; }
  if systemctl restart systemd-journald 2>/dev/null; then
    ok "已生效（$f）"
  else
    err "配置已写入 $f，但 journald 重启失败，尚未生效"
    return 1
  fi
  info "生效配置：$(grep -E '^(System|Runtime)Max(Use|FileSize)=' "$f" | tr '
' ' ')"
  info "清理后：$(journalctl --disk-usage 2>/dev/null)"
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
    return 1
  fi
  ok "基础初始化完成"
  return 0
}

# 把 bbr 装成 /usr/local/bin/bbr 真实命令。
# 官方做法是往 ~/.bashrc 写 alias，但 alias 必须 source 或重连 SSH 才生效，
# 所以这里额外落一个可执行文件：任何 shell、任何时刻敲 bbr 都能用。
install_bbr_cmd() {
  local dst="/usr/local/bin/bbr" tmp
  mkdir -p /usr/local/bin 2>/dev/null || { err "无法创建 /usr/local/bin"; return 1; }
  # 已有非本工具的 bbr（或软链）：先备份/移除链接本身，绝不跟随软链截断目标
  if [ -L "$dst" ]; then
    warn "$dst 是符号链接，将替换链接本身（不改链接目标）"
  elif [ -e "$dst" ] && ! grep -qF -- 'net-tcp-tune.log' "$dst" 2>/dev/null; then
    local bak="$dst.bak-$(date +%Y%m%d-%H%M%S)"
    cp -a "$dst" "$bak" 2>/dev/null && warn "已有非本工具的 bbr，已备份到 $bak" \
      || { err "备份已有 $dst 失败，拒绝覆盖"; return 1; }
  fi
  tmp="$(mktemp /usr/local/bin/.bbr.XXXXXX)" || { err "无法创建临时文件"; return 1; }
  cat > "$tmp" <<'BBR_CMD_EOF'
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
  curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 20 --max-time 120 --max-filesize 20971520 --retry 2 -o "$TMP" -- "$URL" || { echo "下载 net-tcp-tune.sh 失败" >&2; rm -f "$TMP"; exit 1; }
elif command -v wget >/dev/null 2>&1; then
  wget --no-config --https-only -q -T 20 -t 2 -O "$TMP" -- "$URL" || { echo "下载 net-tcp-tune.sh 失败" >&2; rm -f "$TMP"; exit 1; }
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
bash -n "$TMP" 2>/dev/null || { echo "语法检查不通过，拒绝执行" >&2; rm -f "$TMP"; exit 1; }
bash "$TMP"
rc=$?
rm -f "$TMP"
exit $rc
BBR_CMD_EOF
  if [ ! -s "$tmp" ] || ! bash -n "$tmp" 2>/dev/null; then
    rm -f "$tmp"; err "bbr 命令生成失败"; return 1
  fi
  chmod 755 "$tmp" || { rm -f "$tmp"; err "chmod 失败"; return 1; }
  mv -f "$tmp" "$dst" || { rm -f "$tmp"; err "写入 $dst 失败"; return 1; }
  hash -r 2>/dev/null || true
  return 0
}

act_net_tune() {
  step "BBR v3 优化 —— net-tcp-tune"
  info "Eric86777/vps-tcp-tune 主脚本，带完整交互菜单"
  info "将安装 bbr 快捷命令并进入上游调优菜单"
  echo
  if ! confirm_explicit "确认安装 bbr 快捷命令并进入调优菜单？"; then warn "已取消"; return 0; fi
  echo

  # 先确保 bbr 命令存在，否则用户装完敲 bbr 会 command not found；
  # 旧版 bbr 没有内容校验，检测到就重装。
  local bbr_ok=0
  if command -v bbr >/dev/null 2>&1 && grep -qF -- 'net-tcp-tune.log' "$(command -v bbr)" 2>/dev/null; then
    bbr_ok=1
  fi
  if [ "$bbr_ok" = 1 ] && [ "$(command -v bbr)" != "/usr/local/bin/bbr" ]; then
    warn "PATH 中更靠前的 bbr 是 $(command -v bbr)，敲 bbr 跑的不是本工具装的那个"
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

  local rc=0
  run_remote "net-tcp-tune" "${NET_TUNE_URL}?$(date +%s)" bash || rc=$?
  echo
  if [ "$rc" -eq 0 ]; then
    info "以后随时输入 ${BOLD}bbr${NC} 即可再次打开调优菜单"
  else
    warn "调优脚本未成功完成（退出码 $rc）"
  fi
  return "$rc"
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

  # 前置检查：容器换不了内核、Secure Boot 可能拒未签名内核、/boot 空间、架构
  local virt="" arch boot_free=""
  virt="$(systemd-detect-virt --container 2>/dev/null || true)"
  if [ -n "$virt" ] && [ "$virt" != "none" ]; then
    err "当前是容器环境（$virt），无法更换宿主机内核，已中止"; return 1
  fi
  arch="$(uname -m)"
  case "$arch" in
    x86_64|amd64|aarch64|arm64) ;;
    *) err "架构 $arch 不在上游常见支持范围内，已中止"; return 1 ;;
  esac
  if command -v mokutil >/dev/null 2>&1 && mokutil --sb-state 2>/dev/null | grep -qi 'enabled'; then
    warn "Secure Boot 已启用：未签名内核重启可能起不来，请确认有控制台/VNC 可回退"
  fi
  boot_free="$(df -Pm /boot 2>/dev/null | awk 'NR==2{print $4}')"
  if [ -n "$boot_free" ] && [ "$boot_free" -lt 500 ] 2>/dev/null; then
    warn "/boot 剩余空间约 ${boot_free}MB，装新内核可能不够"
  fi
  local fallback
  fallback="$(dpkg -l 2>/dev/null | awk '/^ii/ && $2 ~ /^linux-image-[0-9]/ {n++} END{print n+0}')"
  info "当前已装内核包数量：$fallback（装新内核后请保留至少一个旧内核作回退）"
  echo
  if ! confirm_explicit "装内核是不可逆高风险操作，确认进入上游菜单？"; then
    warn "已取消"; return 0
  fi
  echo

  # 走 run_remote：落盘 + 非空 + HTML 检查，不再直接管道执行。
  # 上游 install.sh 标志行已对照源码核对（# Managed by Actions-bbr-v3，2026-11-19），REMOTE_MARKERS 里已加 bbrv3。
  local rc=0
  run_remote "bbrv3" "$up" bash || rc=$?
  if [ "$rc" -ne 0 ]; then
    warn "上游脚本未成功完成（退出码 $rc），不要按下面步骤重启，先排查上方输出"
    return "$rc"
  fi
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
# 目标账户固定为 root：不从 HOME 推导（su/sudo 时 HOME 可能还是原用户家目录）
_SSH_ROOT_HOME="$(getent passwd 0 2>/dev/null | cut -d: -f6)"
[ -n "$_SSH_ROOT_HOME" ] || _SSH_ROOT_HOME="/root"
_SSH_AUTH="${_SSH_ROOT_HOME}/.ssh/authorized_keys"
_SSH_STATE_DIR="/var/lib/vps-toolbox"

_ssh_bin() {
  if command -v sshd >/dev/null 2>&1; then printf '%s' sshd
  elif [ -x /usr/sbin/sshd ]; then printf '%s' /usr/sbin/sshd; fi
}
# 生效值（sshd -T 带连接上下文，Match 也算进去）；失败输出空
_ssh_effective() {
  local bin; bin="$(_ssh_bin)"; [ -n "$bin" ] || return 0
  "$bin" -T -C user=root,host=localhost,addr=127.0.0.1 2>/dev/null \
    | awk -v k="$1" 'tolower($1)==tolower(k){print $2; exit}'
}
_ssh_include_dropins() {
  [ -d "$_SSH_DIR" ] && [ -f "$_SSH_MAIN" ] && \
    grep -qiE '^[[:space:]]*Include[[:space:]=]+[^#]*sshd_config\.d' "$_SSH_MAIN" 2>/dev/null
}
# drop-in 目录下所有普通文件（sshd 不只加载 .conf，取决于 Include 通配）
_ssh_dropin_files() {
  local f
  [ -d "$_SSH_DIR" ] || return 0
  for f in "$_SSH_DIR"/*; do [ -f "$f" ] && printf '%s\n' "$f"; done
}
# 原子写：tmp 内容落到目标（跟随软链写目标、保留 inode 与权限），查退出码
_ssh_write_file() {  # _ssh_write_file <tmp> <目标>
  [ -s "$1" ] || return 1
  cat "$1" > "$2" 2>/dev/null
}
# 改配置前逐字节备份主配置 + 全部 drop-in；成功把目录写入 _SSH_BACKUP_DIR
_SSH_BACKUP_DIR=""
_ssh_backup_configs() {
  local ts f base
  ts="$(date +%Y%m%d-%H%M%S)-$$"
  _SSH_BACKUP_DIR="$_SSH_STATE_DIR/ssh-backup-$ts"
  mkdir -p "$_SSH_BACKUP_DIR/dropins" || return 1
  chmod 700 "$_SSH_STATE_DIR" "$_SSH_BACKUP_DIR" 2>/dev/null || true
  [ -f "$_SSH_MAIN" ] && { cp -a "$_SSH_MAIN" "$_SSH_BACKUP_DIR/sshd_config" || return 1; }
  while IFS= read -r f; do
    # 无 drop-in 时 heredoc 仍有一空行，跳过（否则 cp 空路径报错）
    [ -n "$f" ] || continue
    base="$(basename "$f")"
    cp -a "$f" "$_SSH_BACKUP_DIR/dropins/$base" || return 1
    printf '%s\n' "$base" >> "$_SSH_BACKUP_DIR/dropins.list"
  done <<EOF
$(_ssh_dropin_files)
EOF
  return 0
}
_ssh_restore_backup() {
  local dir="${1:-$_SSH_BACKUP_DIR}" f base
  [ -n "$dir" ] && [ -d "$dir" ] || return 1
  [ -f "$dir/sshd_config" ] && { cp -a "$dir/sshd_config" "$_SSH_MAIN" || return 1; }
  if [ -f "$dir/dropins.list" ]; then
    while IFS= read -r base; do
      [ -n "$base" ] || continue
      cp -a "$dir/dropins/$base" "$_SSH_DIR/$base" || return 1
    done < "$dir/dropins.list"
  fi
  # 备份后新建的本工具 drop-in 若备份里没有，删掉以真正回滚
  if [ -f "$_SSH_DROPIN" ] && ! grep -qx "$(basename "$_SSH_DROPIN")" "$dir/dropins.list" 2>/dev/null; then
    rm -f "$_SSH_DROPIN"
  fi
  return 0
}
# 公钥校验：剥离 options，只留 type+b64 并用 ssh-keygen 验证；结果写入 _SSH_KEY_CORE
_SSH_KEY_CORE="" _SSH_KEY_HAD_OPTIONS=0
_ssh_key_validate() {
  local line="$1" type="" b64="" tok i=0 tmp
  _SSH_KEY_CORE=""; _SSH_KEY_HAD_OPTIONS=0
  # 找 type token（options 在它之前，一律剥离）
  for tok in $line; do
    i=$((i+1))
    case "$tok" in
      ssh-*|ecdsa-*|sk-*) type="$tok"; break ;;
    esac
  done
  [ -n "$type" ] || return 1
  [ "$i" -gt 1 ] && _SSH_KEY_HAD_OPTIONS=1
  b64="$(printf '%s\n' "$line" | awk -v t="$type" '{for(j=1;j<=NF;j++) if($j==t){print $(j+1); exit}}')"
  case "$b64" in ''|*[!A-Za-z0-9+/=]*) return 1 ;; esac
  [ "${#b64}" -ge 40 ] || return 1
  _SSH_KEY_CORE="$type $b64"
  if command -v ssh-keygen >/dev/null 2>&1; then
    tmp="$(mktemp)" || return 1
    printf '%s\n' "$_SSH_KEY_CORE" > "$tmp"
    if ! ssh-keygen -l -f "$tmp" >/dev/null 2>&1; then rm -f "$tmp"; _SSH_KEY_CORE=""; return 1; fi
    rm -f "$tmp"
  fi
  return 0
}
_ssh_valid_key_count() {
  local n=0 line
  [ -f "$_SSH_AUTH" ] || { printf '0'; return 0; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    _ssh_key_validate "$line" && n=$((n+1))
  done < "$_SSH_AUTH"
  printf '%s' "$n"
}
_ssh_key_fingerprints() {  # 打印内容里每把有效钥的指纹
  local line tmp
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    if _ssh_key_validate "$line"; then
      tmp="$(mktemp)"; printf '%s\n' "$_SSH_KEY_CORE" > "$tmp"
      ssh-keygen -l -f "$tmp" 2>/dev/null | sed 's/^/    /'
      rm -f "$tmp"
    fi
  done <<< "$1"
}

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

# Fail2Ban 服务启停：兼容 systemd / openrc / sysvinit。
# 原实现一律用 systemctl，Alpine(openrc)、Gentoo 上装了也起不来。
_ssh_f2b_service() {
  local action="$1"
  case "$(_ssh_init)" in
    systemd)
      case "$action" in
        unmask)  systemctl unmask fail2ban >/dev/null 2>&1 || true ;;
        enable)  systemctl enable fail2ban >/dev/null 2>&1 || true ;;
        start)   systemctl start fail2ban >/dev/null 2>&1 ;;
        stop)    systemctl stop fail2ban >/dev/null 2>&1 ;;
        restart) systemctl restart fail2ban >/dev/null 2>&1 ;;
        disable) systemctl disable fail2ban >/dev/null 2>&1 ;;
      esac ;;
    openrc)
      case "$action" in
        enable)  rc-update add fail2ban default >/dev/null 2>&1 || true ;;
        start)   rc-service fail2ban start >/dev/null 2>&1 ;;
        stop)    rc-service fail2ban stop >/dev/null 2>&1 ;;
        restart) rc-service fail2ban restart >/dev/null 2>&1 ;;
        disable) rc-update del fail2ban default >/dev/null 2>&1 || true ;;
        unmask)  : ;;
      esac ;;
    sysvinit)
      case "$action" in
        enable)  update-rc.d fail2ban defaults >/dev/null 2>&1 || true ;;
        start)   service fail2ban start >/dev/null 2>&1 ;;
        stop)    service fail2ban stop >/dev/null 2>&1 ;;
        restart) service fail2ban restart >/dev/null 2>&1 ;;
        disable) update-rc.d fail2ban remove >/dev/null 2>&1 || true ;;
        unmask)  : ;;
      esac ;;
  esac
}

# 读取当前真正生效的端口：sshd -T 优先，再退回配置文件
_ssh_get_ports() {
  local bin p=""
  bin="$(_ssh_bin)"
  [ -n "$bin" ] && p=$("$bin" -T -C user=root,host=localhost,addr=127.0.0.1 2>/dev/null | awk 'tolower($1)=="port"{print $2}')
  if [ -z "$p" ]; then
    # 回退：按 Include 常见顺序（drop-in 在前）取全部 Port（Port 是累加语义）
    local f
    while IFS= read -r f; do
      [ -n "$f" ] && grep -iE '^[[:space:]]*Port[[:space:]=]' "$f" 2>/dev/null | awk '{print $2}' | tr -d '='
    done <<EOF
$(_ssh_dropin_files)
EOF
    grep -iE '^[[:space:]]*Port[[:space:]=]' "$_SSH_MAIN" 2>/dev/null | awk '{print $2}' | tr -d '='
    return 0
  fi
  printf '%s
' "$p"
}
_ssh_get_port() {
  local p
  p="$(_ssh_get_ports | head -n1)"
  echo "${p:-22}"
}

# 把某文件里的同名全局参数注释掉；大小写不敏感；Match all 后恢复全局；
# Match 块内含同名参数时返回 3（调用方必须警告：它可能压过全局值）
_ssh_comment_param() {
  local param="$1" file="$2" tmp rc=0
  [ -f "$file" ] && [ -s "$file" ] || return 0
  tmp=$(mktemp) || return 1
  awk -v p="$param" '
    BEGIN { inm=0; matchhit=0; lp=tolower(p) }
    {
      low=tolower($0)
      if (low ~ /^[[:space:]]*match[[:space:]=]/) {
        if (low ~ /^[[:space:]]*match[[:space:]=]+all[[:space:]]*$/) inm=0; else inm=1
        print; next
      }
      # 提取本行参数名（跳过注释行）
      line=$0; sub(/^[[:space:]]+/, "", line)
      if (line ~ /^#/) { print; next }
      name=line; sub(/[[:space:]=].*$/, "", name)
      if (tolower(name)==lp) {
        if (inm) { matchhit=1; print; next }
        val=line; sub(/^[^[:space:]=]+[[:space:]=][[:space:]]*/, "", val)
        sub(/[[:space:]]+$/, "", val)
        if (val=="") print "# " p " (disabled by vpstoolbox)"
        else print "# " p " " val " (disabled by vpstoolbox)"
        next
      }
      print
    }
    END { exit(matchhit ? 3 : 0) }
  ' "$file" > "$tmp" || rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ]; then rm -f "$tmp"; return 1; fi
  _ssh_write_file "$tmp" "$file" || { rm -f "$tmp"; return 1; }
  rm -f "$tmp"
  return "$rc"
}
# 从文件删除某参数的全部行（大小写不敏感，含注释行），查退出码
_ssh_delete_param() {
  local param="$1" file="$2" tmp
  [ -f "$file" ] || return 0
  tmp=$(mktemp) || return 1
  awk -v p="$param" '
    { line=$0; sub(/^[[:space:]]*#?[[:space:]]*/, "", line)
      name=line; sub(/[[:space:]=].*$/, "", name)
      if (tolower(name)==tolower(p)) next
      print }
  ' "$file" > "$tmp" || { rm -f "$tmp"; return 1; }
  # 删除后可能为空文件，允许写空
  cat "$tmp" > "$file" 2>/dev/null || { rm -f "$tmp"; return 1; }
  rm -f "$tmp"
  return 0
}

_ssh_set_port() {
  local port="$1" conf tmp rc=0
  if _ssh_include_dropins; then
    _ssh_comment_param Port "$_SSH_MAIN" || rc=$?
    [ "$rc" -eq 3 ] && warn "主配置 Match 块内有 Port，可能影响生效端口"
    [ "$rc" -gt 0 ] && [ "$rc" -ne 3 ] && return 1
    while IFS= read -r conf; do
      [ -n "$conf" ] || continue
      [ "$conf" = "$_SSH_DROPIN" ] && continue
      rc=0; _ssh_comment_param Port "$conf" || rc=$?
      [ "$rc" -eq 3 ] && warn "$conf 的 Match 块内有 Port，可能影响生效端口"
      [ "$rc" -gt 0 ] && [ "$rc" -ne 3 ] && return 1
    done <<EOF
$(_ssh_dropin_files)
EOF
    mkdir -p "$_SSH_DIR" || return 1
    [ -f "$_SSH_DROPIN" ] || : > "$_SSH_DROPIN" || return 1
    _ssh_delete_param Port "$_SSH_DROPIN" || return 1
    printf 'Port %s
' "$port" >> "$_SSH_DROPIN" || return 1
  else
    [ -d "$_SSH_DIR" ] && warn "主配置未加载 $_SSH_DIR，本次直接写入主配置文件"
    [ -f "$_SSH_MAIN" ] || { err "找不到 $_SSH_MAIN"; return 1; }
    tmp=$(mktemp) || return 1
    awk -v p="$port" '
      BEGIN { inm=0; ins=0 }
      {
        low=tolower($0)
        if (low ~ /^[[:space:]]*match[[:space:]=]/) {
          if (!ins && !(low ~ /match[[:space:]=]+all[[:space:]]*$/)) { print "Port " p; ins=1 }
          inm = (low ~ /match[[:space:]=]+all[[:space:]]*$/) ? 0 : 1
          print; next
        }
        line=$0; sub(/^[[:space:]]+/, "", line)
        name=line; sub(/[[:space:]=].*$/, "", name)
        if (!inm && line !~ /^#/ && tolower(name)=="port") next
        print
      }
      END { if (!ins) print "Port " p }
    ' "$_SSH_MAIN" > "$tmp" || { rm -f "$tmp"; return 1; }
    _ssh_write_file "$tmp" "$_SSH_MAIN" || { rm -f "$tmp"; err "写入 $_SSH_MAIN 失败"; return 1; }
    rm -f "$tmp"
  fi
  return 0
}

# socket 激活状态记录/恢复：mask 前记下原状态，恢复时对称还原
_ssh_socket_units() {
  local u
  for u in ssh.socket sshd.socket; do
    systemctl list-unit-files "$u" 2>/dev/null | grep -q "^$u" && printf '%s
' "$u"
  done
}
_ssh_socket_record_and_mask() {
  local state="$_SSH_STATE_DIR/ssh-socket.state" u en ac
  mkdir -p "$_SSH_STATE_DIR" || return 1
  # 只在第一次记录，重复改端口不覆盖原始状态
  if [ ! -f "$state" ]; then
    : > "$state" || return 1
    while IFS= read -r u; do
      [ -n "$u" ] || continue
      en="$(systemctl is-enabled "$u" 2>/dev/null || echo unknown)"
      ac="$(systemctl is-active "$u" 2>/dev/null || echo unknown)"
      printf '%s %s %s
' "$u" "$en" "$ac" >> "$state"
    done <<EOF
$(_ssh_socket_units)
EOF
  fi
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    dim "  检测到 $u，正在屏蔽以避免忽略 Port（恢复时会按记录还原）"
    systemctl stop "$u" >/dev/null 2>&1
    systemctl disable "$u" >/dev/null 2>&1
    systemctl mask "$u" >/dev/null 2>&1 || return 1
  done <<EOF
$(_ssh_socket_units)
EOF
  return 0
}
_ssh_socket_restore() {
  local state="$_SSH_STATE_DIR/ssh-socket.state" u en ac rc=0
  [ "$(_ssh_init)" = systemd ] || return 0
  if [ -f "$state" ]; then
    while read -r u en ac; do
      [ -n "$u" ] || continue
      systemctl unmask "$u" >/dev/null 2>&1 || rc=1
      case "$en" in enabled|enabled-runtime) systemctl enable "$u" >/dev/null 2>&1 || rc=1 ;; esac
      case "$ac" in active) systemctl start "$u" >/dev/null 2>&1 || rc=1 ;; esac
    done < "$state"
    [ "$rc" -eq 0 ] && rm -f "$state"
  else
    # 无记录（旧版本屏蔽的）：至少 unmask 并 enable/start 常见 socket
    while IFS= read -r u; do
      [ -n "$u" ] || continue
      systemctl unmask "$u" >/dev/null 2>&1 || true
    done <<EOF
$(_ssh_socket_units)
EOF
  fi
  systemctl daemon-reload >/dev/null 2>&1 || true
  return "$rc"
}
_ssh_restart() {
  local skip_mask="${1:-0}" bin unit rc=1
  bin="$(_ssh_bin)"
  if [ -n "$bin" ] && ! "$bin" -t; then
    err "sshd 配置语法检查失败，已取消重启以防止断连"
    return 1
  fi
  case "$(_ssh_init)" in
    systemd)
      if [ "$skip_mask" != 1 ]; then
        _ssh_socket_record_and_mask || warn "ssh socket 屏蔽失败，Port 可能被 socket 忽略"
      fi
      systemctl daemon-reload >/dev/null 2>&1
      for unit in ssh sshd; do
        systemctl list-unit-files "$unit.service" 2>/dev/null | grep -q "^$unit\.service" || continue
        systemctl unmask "$unit.service" >/dev/null 2>&1 || true
        if systemctl restart "$unit.service" >/dev/null 2>&1; then
          systemctl enable "$unit.service" >/dev/null 2>&1 || true
          rc=0; break
        fi
      done
      if [ "$rc" -ne 0 ]; then
        err "ssh / sshd 服务重启失败，请检查服务名或用控制台手动重启"
        # 服务没起来时把 socket 还原，避免无任何监听
        [ "$skip_mask" != 1 ] && _ssh_socket_restore
      fi
      ;;
    openrc) rc-service sshd restart >/dev/null 2>&1 && rc=0 ;;
    *)      ( service ssh restart >/dev/null 2>&1 || service sshd restart >/dev/null 2>&1 ) && rc=0 ;;
  esac
  return "$rc"
}

# 返回 0 空闲 / 1 被占 / 2 无工具无法判断（调用方须警告，不得默认空闲）
_ssh_port_free() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -Htnl "sport = :${port}" 2>/dev/null | grep -q . && return 1
    return 0
  elif command -v netstat >/dev/null 2>&1; then
    netstat -tnl 2>/dev/null | grep -qE "[:.]${port}[[:space:]]" && return 1
    return 0
  fi
  return 2
}

# 连上端口并读 SSH banner 确认是 sshd 在监听（不只看有进程占端口）
_ssh_wait_port() {
  local port="$1" i banner=""
  for i in 1 2 3 4 5 6 7 8 9 10; do
    banner="$(timeout 2 bash -c 'exec 3<>/dev/tcp/127.0.0.1/"$1"; IFS= read -r -t 2 line <&3; printf "%s" "$line"' _ "$port" 2>/dev/null || true)"
    case "$banner" in SSH-*) return 0 ;; esac
    sleep 1
  done
  return 1
}

# 返回 0 已放行 / 1 无启用中的防火墙（无需放行）/ 2 放行失败（调用方须中止或确认）
_ssh_fw_open() {
  local port="$1" state="$_SSH_STATE_DIR/fw-opened-ports"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
    ufw allow "$port/tcp" >/dev/null 2>&1 || return 2
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --permanent --add-port="${port}/tcp" >/dev/null 2>&1 || return 2
    firewall-cmd --reload >/dev/null 2>&1 || return 2
  else
    return 1
  fi
  mkdir -p "$_SSH_STATE_DIR" 2>/dev/null
  grep -qx "$port" "$state" 2>/dev/null || printf '%s
' "$port" >> "$state" 2>/dev/null
  return 0
}

# 只删本工具记录过的放行规则，不动用户预置规则；$2=force 时强制删
_ssh_fw_close() {
  local port="$1" state="$_SSH_STATE_DIR/fw-opened-ports" tmp
  if [ "${2:-}" != force ]; then
    grep -qx "$port" "$state" 2>/dev/null || return 0
  fi
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
    ufw delete allow "$port/tcp" >/dev/null 2>&1 || return 1
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --permanent --remove-port="${port}/tcp" >/dev/null 2>&1 || return 1
    firewall-cmd --reload >/dev/null 2>&1 || return 1
  fi
  if [ -f "$state" ]; then
    tmp=$(mktemp) && grep -vx "$port" "$state" > "$tmp" 2>/dev/null; mv -f "$tmp" "$state" 2>/dev/null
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
  local port backend="auto" logpath="" banaction="" ignoreip="127.0.0.1/8 ::1" client=""
  port=$(_ssh_get_port); [ -z "$port" ] && port=22
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ] && \
     python3 -c 'import systemd' 2>/dev/null; then
    backend="systemd"
  elif [ -f /var/log/auth.log ]; then logpath="/var/log/auth.log"; backend="polling"
  elif [ -f /var/log/secure ]; then logpath="/var/log/secure"; backend="polling"
  else
    # 无 journal 后端也无日志文件：生成了也防护不了，明确失败
    err "Fail2Ban 无可用日志后端（缺 python3-systemd 且无 auth.log/secure）"
    return 1
  fi
  if command -v nft >/dev/null 2>&1; then banaction="nftables-multiport"
  elif command -v iptables >/dev/null 2>&1; then banaction="iptables-multiport"
  else err "系统既无 nft 也无 iptables，Fail2Ban 无法封禁"; return 1; fi
  # 白名单当前 SSH 来源 IP，防把自己封在外面
  client="$(printf '%s' "${SSH_CONNECTION:-}" | awk '{print $1}')"
  case "$client" in
    *[!0-9a-fA-F.:]*|'') ;;
    *) ignoreip="$ignoreip $client" ;;
  esac
  cat <<EOF
[DEFAULT]
backend = ${backend}
bantime.increment = true
bantime.factor = 2
bantime.maxtime = 7d
dbfile = /var/lib/fail2ban/fail2ban.sqlite3
dbpurgeage = 648000
ignoreip = ${ignoreip}

[sshd]
enabled = true
port = ${port}
filter = sshd[mode=aggressive]
${logpath:+logpath = ${logpath}}
maxretry = 5
bantime = 600
findtime = 3600
banaction = ${banaction}
ignoreip = ${ignoreip}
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
        warn "等待 2 分钟后 apt 仍被占用，Fail2Ban 本次未安装"
        dim "  稍后手动安装：apt-get install -y fail2ban && systemctl enable --now fail2ban"
        return 1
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
    dnf|yum)  $mgr install -y fail2ban < /dev/null >/dev/null 2>&1 ;;
    apk)  apk add --no-cache fail2ban < /dev/null >/dev/null 2>&1 ;;
    zypper) zypper --non-interactive install fail2ban < /dev/null >/dev/null 2>&1 ;;
  esac
  hash -r 2>/dev/null
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    err "Fail2Ban 安装失败（fail2ban-client 不存在）"
    [ "$mgr" = apt ] && dim "  手动排查：apt-get update && apt-get install -y fail2ban"
    return 1
  fi
  # 生成/更新配置 + 建数据库目录（已有 jail.local 也同步端口，避免盯旧端口）
  mkdir -p /etc/fail2ban /var/lib/fail2ban || { err "无法创建 Fail2Ban 目录"; return 1; }
  chmod 755 /var/lib/fail2ban || return 1
  if [ -f "$_SSH_JAIL" ]; then
    _ssh_f2b_set port "$(_ssh_get_port)" >/dev/null 2>&1 || warn "同步 jail 端口失败，请检查 $_SSH_JAIL"
  else
    local _jail_tmp
    _jail_tmp="$(mktemp)" || return 1
    if ! _ssh_f2b_gen_jail > "$_jail_tmp" || [ ! -s "$_jail_tmp" ]; then
      rm -f "$_jail_tmp"; err "生成 jail.local 失败，Fail2Ban 未启用"; return 1
    fi
    chmod 644 "$_jail_tmp" && mv -f "$_jail_tmp" "$_SSH_JAIL" || { rm -f "$_jail_tmp"; return 1; }
  fi
  _ssh_f2b_service unmask
  _ssh_f2b_service enable || warn "Fail2Ban 开机自启设置失败"
  _ssh_f2b_service restart || { err "Fail2Ban 服务重启失败"; return 1; }
  sleep 2
  # 不只 ping：必须 sshd jail 真正在跑才算防护生效
  if fail2ban-client ping >/dev/null 2>&1 && fail2ban-client status sshd >/dev/null 2>&1; then
    ok "Fail2Ban 已安装并运行（sshd jail 生效，端口 $(_ssh_f2b_get port)）"
    dim "  配置文件 $_SSH_JAIL"
    dim "  ignoreip 已含本机与当前 SSH 来源；换 IP 登录输错多次仍可能被封"
    return 0
  fi
  err "已安装但 sshd jail 未生效，请检查：journalctl -u fail2ban -n 30 / fail2ban-client status sshd"
  return 1
}

_ssh_f2b_uninstall() {
  step "卸载 Fail2Ban"
  if ! confirm_explicit "确认卸载 Fail2Ban？请输入 yes"; then
    warn "已取消"; return 0
  fi
  _ssh_f2b_purge_quiet ask
}

_ssh_f2b_get() {
  local key="$1"
  [ -f "$_SSH_JAIL" ] || return 0
  awk -v k="$key" '
    BEGIN { inb=0 }
    /^\[sshd\][[:space:]]*$/ { inb=1; next }
    /^[[:space:]]*\[/ { inb=0 }
    inb && $0 ~ "^[[:space:]]*" k "[[:space:]]*=" {
      v=$0; sub(/^[[:space:]]*[^=]+=[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v)
      print v; exit
    }
  ' "$_SSH_JAIL"
}

# 只在 [sshd] 段内设置：键不存在时插入段内，去重，查写与重启结果
_ssh_f2b_set() {
  local key="$1" val="$2" tmp rc=0
  [ -f "$_SSH_JAIL" ] || { err "找不到 $_SSH_JAIL"; return 1; }
  case "$key" in
    maxretry|findtime)
      case "$val" in ''|*[!0-9]*|0) err "$key 必须是 ≥1 的整数"; return 1 ;; esac ;;
    bantime)
      case "$val" in ''|*[!0-9]*) err "bantime 必须是 ≥0 的整数"; return 1 ;; esac ;;
  esac
  tmp=$(mktemp) || return 1
  awk -v k="$key" -v v="$val" '
    BEGIN { inb=0; done=0; seen=0 }
    /^\[sshd\][[:space:]]*$/ { inb=1; seen=1; print; next }
    /^[[:space:]]*\[/ {
      if (inb && !done) { print k " = " v; done=1 }
      inb=0; print; next
    }
    inb && $0 ~ "^[[:space:]]*" k "[[:space:]]*=" {
      if (!done) { print k " = " v; done=1 }
      next
    }
    { print }
    END {
      if (!seen) exit 3
      if (inb && !done) print k " = " v
    }
  ' "$_SSH_JAIL" > "$tmp" || rc=$?
  if [ "$rc" -ne 0 ]; then rm -f "$tmp"; err "$_SSH_JAIL 里没有 [sshd] 段，未修改"; return 1; fi
  cat "$tmp" > "$_SSH_JAIL" 2>/dev/null || { rm -f "$tmp"; err "写 $_SSH_JAIL 失败"; return 1; }
  rm -f "$tmp"
  if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client ping >/dev/null 2>&1; then
    _ssh_f2b_service restart || { err "已写 $key=$val，但 Fail2Ban 重启失败"; return 1; }
  fi
  ok "已设置 $key = $val"
  return 0
}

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
    mi 1 "安装 / 重装" "$C2"
    mi 2 "启用 / 停止服务" "$C2"
    mi 3 "改最大重试次数（当前 $(_ssh_f2b_get maxretry)）" "$C2"
    mi 4 "改封禁时长 秒（当前 $(_ssh_f2b_get bantime)）" "$C2"
    mi 5 "改监测窗口 秒（当前 $(_ssh_f2b_get findtime)）" "$C2"
    mi 6 "查看最近封禁" "$C2"
    mi 7 "卸载 Fail2Ban" "$C2"
    mi 0 "返回"
    if ! ask "  选择 [0-7]: " c; then echo; return 0; fi
    case "$c" in
      1) _ssh_f2b_install ;;
      2) if fail2ban-client ping >/dev/null 2>&1; then
           if _ssh_f2b_service stop; then warn "已停止"; else err "停止失败"; fi
         else
           if _ssh_f2b_service start; then ok "已启动"; else err "启动失败"; fi
         fi ;;
      3) local v; ask "  新值（回车取消）: " v || continue
         if [ -n "$v" ] && [[ "$v" =~ ^[0-9]+$ ]]; then _ssh_f2b_set maxretry "$v"; else warn "无效值"; fi ;;
      4) local v; ask "  新值 秒（回车取消）: " v || continue
         if [ -n "$v" ] && [[ "$v" =~ ^[0-9]+$ ]]; then _ssh_f2b_set bantime "$v"; else warn "无效值"; fi ;;
      5) local v; ask "  新值 秒（回车取消）: " v || continue
         if [ -n "$v" ] && [[ "$v" =~ ^[0-9]+$ ]]; then _ssh_f2b_set findtime "$v"; else warn "无效值"; fi ;;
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
  info "当前密码登录：${CYAN}${cur}${NC}（目标账户 root，公钥文件 $_SSH_AUTH）"
  if [ "${cur,,}" = no ]; then
    if ! _ssh_confirm_no "要启用密码登录吗？"; then warn "已取消"; return 0; fi
    _ssh_backup_configs || { err "备份 sshd 配置失败，已中止"; return 1; }
    if _ssh_set_val PasswordAuthentication yes && _ssh_set_val PubkeyAuthentication yes \
       && _ssh_set_val KbdInteractiveAuthentication yes && _ssh_restart \
       && [ "$(_ssh_effective passwordauthentication)" = yes ]; then
      ok "密码登录已启用"
      if confirm "要为 root 设置密码吗？"; then passwd root; fi
      return 0
    fi
    err "启用失败，正在回滚配置..."
    _ssh_restore_backup && _ssh_restart 1
    err "已回滚，请用控制台检查 sshd 配置"
    return 1
  fi
  # 禁用前置校验：任一不过直接中止，绝不先写后报
  warn "禁用密码登录前先校验密钥登录条件，校验不过不会做任何修改"
  local pub permit methods akf nkeys
  pub="$(_ssh_effective pubkeyauthentication)"
  permit="$(_ssh_effective permitrootlogin)"
  methods="$(_ssh_effective authenticationmethods)"
  akf="$(_ssh_effective authorizedkeysfile)"
  nkeys="$(_ssh_valid_key_count)"
  if [ -n "$pub" ] && [ "${pub,,}" = no ]; then
    err "PubkeyAuthentication 当前为 no，禁用密码会锁死，已中止"; return 1
  fi
  if [ "${permit,,}" = no ]; then
    err "PermitRootLogin 为 no，root 密钥登录不通，禁用密码会锁死，已中止"; return 1
  fi
  case "${methods,,}" in
    *password*|*keyboard-interactive*)
      err "AuthenticationMethods 要求密码/键盘交互（$methods），禁用密码会锁死，已中止"; return 1 ;;
  esac
  case "$akf" in
    ''|*authorized_keys*) ;;
    *) err "AuthorizedKeysFile 是自定义路径（$akf），本工具校验的 $_SSH_AUTH 不是登录用的，已中止"; return 1 ;;
  esac
  if [ "${nkeys:-0}" -lt 1 ]; then
    err "$_SSH_AUTH 里没有一把通过 ssh-keygen 验证的公钥，禁用密码会锁死，已中止"
    dim "  先在「密钥管理」里添加并另开终端验证密钥能登录，再来禁用密码"
    return 1
  fi
  ok "校验通过：有效公钥 $nkeys 把，PubkeyAuthentication=${pub:-yes}，PermitRootLogin=${permit:-prohibit-password}"
  warn "仍请确认你已用密钥成功登录过本机；没验证过不要禁用"
  if ! _ssh_confirm_no "确认禁用密码登录？"; then warn "已取消"; return 0; fi
  _ssh_backup_configs || { err "备份 sshd 配置失败，已中止"; return 1; }
  if _ssh_set_val PubkeyAuthentication yes \
     && _ssh_set_val PasswordAuthentication no \
     && _ssh_set_val ChallengeResponseAuthentication no \
     && _ssh_set_val KbdInteractiveAuthentication no \
     && _ssh_restart \
     && [ "$(_ssh_effective passwordauthentication)" = no ]; then
    ok "密码登录已禁用，现在只能密钥登录（备份在 $_SSH_BACKUP_DIR）"
    return 0
  fi
  err "禁用失败或生效值不对，正在回滚配置..."
  _ssh_restore_backup && _ssh_restart 1
  err "已回滚到修改前配置，切勿断开当前连接，先检查 sshd 配置"
  return 1
}

_ssh_get_val() {
  local key="$1" def="$2" v="" f
  v="$(_ssh_effective "$key")"
  if [ -z "$v" ]; then
    # 回退按首值生效：drop-in（Include 常见位置在文件头）在前，主文件在后，
    # 只取全局段（Match 前）的第一个值，大小写不敏感
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      v="$(awk -v k="$key" '
        { low=tolower($0)
          if (low ~ /^[[:space:]]*match[[:space:]=]/) {
            if (low ~ /match[[:space:]=]+all[[:space:]]*$/) inm=0; else inm=1
            next }
          if (inm) next
          line=$0; sub(/^[[:space:]]+/, "", line); if (line ~ /^#/) next
          name=line; sub(/[[:space:]=].*$/, "", name)
          if (tolower(name)==tolower(k)) {
            val=line; sub(/^[^[:space:]=]+[[:space:]=][[:space:]]*/, "", val)
            split(val, a, /[[:space:]]+/); print a[1]; exit } }
      ' "$f" 2>/dev/null)"
      [ -n "$v" ] && break
    done <<EOF
$(_ssh_dropin_files)
$_SSH_MAIN
EOF
    [ -z "$v" ] && warn "无法确认 $key 的生效值（sshd -T 不可用），以下为默认值"
  fi
  echo "${v:-$def}"
}

_ssh_set_val() {
  local param="$1" value="$2" conf tmp rc=0
  if _ssh_include_dropins; then
    _ssh_comment_param "$param" "$_SSH_MAIN" || rc=$?
    [ "$rc" -eq 3 ] && warn "主配置 Match 块内有 $param，可能压过全局设置"
    [ "$rc" -gt 0 ] && [ "$rc" -ne 3 ] && return 1
    while IFS= read -r conf; do
      [ -n "$conf" ] || continue
      [ "$conf" = "$_SSH_DROPIN" ] && continue
      rc=0; _ssh_comment_param "$param" "$conf" || rc=$?
      [ "$rc" -eq 3 ] && warn "$conf 的 Match 块内有 $param，可能压过全局设置"
      [ "$rc" -gt 0 ] && [ "$rc" -ne 3 ] && return 1
    done <<EOF
$(_ssh_dropin_files)
EOF
    mkdir -p "$_SSH_DIR" || return 1
    [ -f "$_SSH_DROPIN" ] || : > "$_SSH_DROPIN" || return 1
    _ssh_delete_param "$param" "$_SSH_DROPIN" || return 1
    printf '%s %s
' "$param" "$value" >> "$_SSH_DROPIN" || return 1
  else
    [ -f "$_SSH_MAIN" ] || { err "找不到 $_SSH_MAIN"; return 1; }
    tmp=$(mktemp) || return 1
    awk -v p="$param" -v v="$value" '
      BEGIN { inm=0; ins=0 }
      {
        low=tolower($0)
        if (low ~ /^[[:space:]]*match[[:space:]=]/) {
          if (!ins && !(low ~ /match[[:space:]=]+all[[:space:]]*$/)) { print p " " v; ins=1 }
          inm = (low ~ /match[[:space:]=]+all[[:space:]]*$/) ? 0 : 1
          print; next
        }
        line=$0; sub(/^[[:space:]]+/, "", line)
        name=line; sub(/[[:space:]=].*$/, "", name)
        if (!inm && line !~ /^#/ && tolower(name)==tolower(p)) next
        print
      }
      END { if (!ins) print p " " v }
    ' "$_SSH_MAIN" > "$tmp" || { rm -f "$tmp"; return 1; }
    _ssh_write_file "$tmp" "$_SSH_MAIN" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
  fi
  return 0
}

declare -a _SSH_KEY_LINE=() _SSH_KEY_TYPE=() _SSH_KEY_META=()
_ssh_key_scan() {
  _SSH_KEY_LINE=(); _SSH_KEY_TYPE=(); _SSH_KEY_META=()
  [ -f "$_SSH_AUTH" ] || return 0
  local n=0 row type meta
  while IFS= read -r row || [ -n "$row" ]; do
    n=$((n + 1))
    case "$row" in ''|'#'*) continue ;; esac
    _ssh_key_validate "$row" || continue
    type="${_SSH_KEY_CORE%% *}"
    meta=$(printf '%s
' "$row" | grep -oE '\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]+\|[^]]+\][[:space:]]*$' | tail -1)
    [ -z "$meta" ] && meta='(未标记)'
    _SSH_KEY_LINE+=("$n"); _SSH_KEY_TYPE+=("$type"); _SSH_KEY_META+=("$meta")
  done < "$_SSH_AUTH"
}

# 追加公钥：剥离 options、逐行 ssh-keygen 验证、按主体去重、带时间戳标记
# 结果计数写入 _SSH_KEY_ADDED/_SSH_KEY_DUP/_SSH_KEY_INVALID；无有效钥返回 1
_SSH_KEY_ADDED=0 _SSH_KEY_DUP=0 _SSH_KEY_INVALID=0
_ssh_key_append() {
  local content="$1" tag="$2" auth="$_SSH_AUTH" ts dir
  _SSH_KEY_ADDED=0; _SSH_KEY_DUP=0; _SSH_KEY_INVALID=0
  # 标签清洗：只留安全字符，防伪造标记/注入新行
  tag="$(printf '%s' "$tag" | tr -cd 'A-Za-z0-9._: -' | cut -c1-40)"
  [ -n "$tag" ] || tag="import"
  ts=$(date '+%Y-%m-%d %H:%M:%S')
  dir="$(dirname "$auth")"
  mkdir -p "$dir" || { err "无法创建 $dir"; return 1; }
  chmod 700 "$dir" || { err "无法设置 $dir 权限"; return 1; }
  touch "$auth" || { err "无法写入 $auth"; return 1; }
  chmod 600 "$auth" || { err "无法设置 $auth 权限"; return 1; }
  if [ -s "$auth" ] && [ -n "$(tail -c1 "$auth" 2>/dev/null)" ]; then
    printf '
' >> "$auth" || return 1
  fi
  local line b64 existing stripped=0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    if ! _ssh_key_validate "$line"; then
      _SSH_KEY_INVALID=$((_SSH_KEY_INVALID+1)); continue
    fi
    [ "$_SSH_KEY_HAD_OPTIONS" = 1 ] && stripped=$((stripped+1))
    b64="${_SSH_KEY_CORE#* }"
    # 按主体字段精确去重（不做子串匹配）
    existing=0
    local eline
    while IFS= read -r eline || [ -n "$eline" ]; do
      case "$eline" in ''|'#'*) continue ;; esac
      if _ssh_key_validate "$eline" && [ "${_SSH_KEY_CORE#* }" = "$b64" ]; then existing=1; break; fi
    done < "$auth"
    # 上面的校验覆盖了 _SSH_KEY_CORE，重新校验当前行取回 core
    _ssh_key_validate "$line" || continue
    if [ "$existing" = 1 ]; then _SSH_KEY_DUP=$((_SSH_KEY_DUP+1)); continue; fi
    printf '%s [%s|%s]
' "$_SSH_KEY_CORE" "$ts" "$tag" >> "$auth" || { err "写入 $auth 失败"; return 1; }
    _SSH_KEY_ADDED=$((_SSH_KEY_ADDED+1))
  done <<< "$content"
  chmod 600 "$auth" || return 1
  [ "$stripped" -gt 0 ] && warn "已剥离 $stripped 把公钥的 options 前缀（command/cert-authority 等不导入）"
  [ "$_SSH_KEY_INVALID" -gt 0 ] && warn "跳过 $_SSH_KEY_INVALID 行无效公钥"
  if [ "$_SSH_KEY_ADDED" -gt 0 ]; then
    ok "已添加 $_SSH_KEY_ADDED 把公钥$([ "$_SSH_KEY_DUP" -gt 0 ] && printf '，跳过重复 %s 把' "$_SSH_KEY_DUP")"
    return 0
  fi
  if [ "$_SSH_KEY_DUP" -gt 0 ]; then
    ok "公钥已存在，跳过重复 $_SSH_KEY_DUP 把"
    return 0
  fi
  err "没有一把有效公钥被添加"
  return 1
}

_ssh_key_del_line() {
  local lineno="$1" tmp
  tmp=$(mktemp) || return 1
  awk -v n="$lineno" 'NR!=n' "$_SSH_AUTH" > "$tmp" || { rm -f "$tmp"; return 1; }
  cat "$tmp" > "$_SSH_AUTH" 2>/dev/null || { rm -f "$tmp"; return 1; }
  rm -f "$tmp"; chmod 600 "$_SSH_AUTH"
}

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
  local input url tmp content nkeys=0 user="" full_url=0 line
  ask "  GitHub 用户名或完整 https .keys 链接: " input || { echo; return 0; }
  [ -z "$input" ] && { warn "没有输入"; return 0; }
  case "$input" in
    http://*) err "拒绝 http 明文链接，请用 https"; return 0 ;;
    https://*) url="$input"; full_url=1 ;;
    */*) err "请输入纯 GitHub 用户名，或完整的 https .keys 链接"; return 0 ;;
    *)
      case "$input" in
        *[!A-Za-z0-9-]*|-*|*-) err "GitHub 用户名不合法：$input"; return 0 ;;
      esac
      user="$input"; url="https://github.com/${input}.keys" ;;
  esac
  dim "  拉取 $url"
  tmp=$(mktemp) || return 0
  if [ -n "$user" ]; then
    if ! _ssh_gh_keys "$user" "$tmp"; then
      err "拉取失败（网络不通 / 被墙 / API 也拿不到），请稍后重试或改用本地文件/raw 链接"
      rm -f "$tmp"; return 0
    fi
  elif ! fetch "$url" "$tmp"; then
    err "拉取失败（链接失效 / 网络不通 / 被墙）"; rm -f "$tmp"; return 0
  fi
  if head -c 512 "$tmp" | grep -qiE '<!DOCTYPE|<html|404: Not Found'; then
    err "拉到的是错误页，不是公钥"; rm -f "$tmp"; return 0
  fi
  content=$(cat "$tmp"); rm -f "$tmp"
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] && _ssh_key_validate "$line" && nkeys=$((nkeys+1))
  done <<< "$content"
  if [ "$nkeys" -eq 0 ]; then
    err "内容里没有找到通过验证的公钥"; return 0
  fi
  ok "找到 $nkeys 把有效公钥，指纹如下（请核对是不是你自己的）："
  _ssh_key_fingerprints "$content"
  if ! _ssh_confirm_no "确认把以上公钥导入 root？用户名打错会给陌生人开门"; then
    warn "已取消，未导入"; return 0
  fi
  local tag="GitHub"
  [ -n "$user" ] && tag="GitHub:$user"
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
  mi 1 "添加公钥（手动粘贴）" "$C2"
  mi 2 "从 GitHub 拉取公钥（推荐，输用户名即可）" "$C2"
  mi 3 "删除指定公钥" "$C2"
  mi 4 "清空全部公钥" "$C2"
  mi 0 "返回"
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
        if : > "$_SSH_AUTH" && chmod 600 "$_SSH_AUTH"; then ok "已清空全部公钥"
        else err "清空失败"; fi
      fi
      ;;
    0|'') return 0 ;;
    *) err "无效选项：$c" ;;
  esac
}

_ssh_port_menu() {
  step "修改 SSH 端口"
  local cur np fwrc=1 ok_port=0 ports
  cur=$(_ssh_get_port)
  ports="$(_ssh_get_ports | tr '
' ' ')"
  info "当前 SSH 端口：$CYAN$cur$NC"
  [ "$(printf '%s' "$ports" | wc -w)" -gt 1 ] && warn "当前监听多个端口（$ports），改端口会收敛为单端口，备份可回滚"
  if [ -n "${SSH_CLIENT:-}" ] || [ -n "${SSH_TTY:-}" ]; then
    warn "检测到远程 SSH 会话：改完请先用新终端验证，别关当前窗口"
  fi
  if ! ask "  新端口 (1-65535，回车取消): " np; then echo; return 0; fi
  [ -z "$np" ] && { info "已取消"; return 0; }
  case "$np" in *[!0-9]*) err "端口必须是纯数字"; return 0 ;; esac
  np=$((10#$np))
  if [ "$np" -lt 1 ] || [ "$np" -gt 65535 ]; then err "端口范围 1-65535"; return 0; fi
  [ "$np" = "$cur" ] && { warn "与当前端口相同，无需修改"; return 0; }
  case "$np" in 80|443|53) warn "端口 $np 是知名服务端口，确认没有其它服务要用" ;; esac
  _ssh_port_free "$np"; local pfrc=$?
  if [ "$pfrc" -eq 1 ]; then err "端口 $np 已被占用，请换一个"; return 0; fi
  if [ "$pfrc" -eq 2 ]; then warn "无 ss/netstat，无法确认端口 $np 是否被占用"; fi
  if ! _ssh_confirm_no "确认把 SSH 端口从 $cur 改为 $np？"; then warn "已取消"; return 0; fi

  _ssh_backup_configs || { err "备份 sshd 配置失败，已中止"; return 0; }
  _ssh_fw_open "$np"; fwrc=$?
  if [ "$fwrc" -eq 2 ]; then
    err "本机防火墙放行 $np 失败，继续改端口可能锁死"
    if ! _ssh_confirm_no "仍要继续？"; then warn "已取消"; return 0; fi
  fi
  if ! _ssh_set_port "$np"; then
    err "写端口配置失败，正在回滚..."
    _ssh_restore_backup
    [ "$fwrc" -eq 0 ] && _ssh_fw_close "$np"
    return 0
  fi
  if _ssh_restart && _ssh_wait_port "$np" && [ "$(_ssh_effective port)" = "$np" ]; then
    ok_port=1
  fi
  if [ "$ok_port" -eq 1 ]; then
    ok "SSH 端口已改为 $np（备份在 $_SSH_BACKUP_DIR）"
    _ssh_f2b_sync_port "$np" || warn "Fail2Ban 端口同步失败，请手动检查"
    # 成功后关掉本工具之前为旧端口开的放行规则
    [ "$cur" != "$np" ] && _ssh_fw_close "$cur"
    warn "云服务器请到安全组放行 TCP $np，否则会连不上"
  else
    warn "改端口失败，正在自动回滚到 $cur ..."
    _ssh_restore_backup
    [ "$fwrc" -eq 0 ] && _ssh_fw_close "$np"
    if _ssh_restart 1 && _ssh_wait_port "$cur"; then
      warn "已回滚到 $cur，当前连接应该安全"
    else
      err "回滚也失败！请立即用 VNC/控制台恢复备份 $_SSH_BACKUP_DIR 后重启 sshd"
    fi
  fi
}

_ssh_write_main_direct() {
  local param="$1" value="$2" tmp
  [ -f "$_SSH_MAIN" ] || { err "找不到 $_SSH_MAIN"; return 1; }
  tmp=$(mktemp) || return 1
  awk -v p="$param" -v v="$value" '
    BEGIN { inm=0; ins=0 }
    {
      low=tolower($0)
      if (low ~ /^[[:space:]]*match[[:space:]=]/) {
        if (!ins && !(low ~ /match[[:space:]=]+all[[:space:]]*$/)) { print p " " v; ins=1 }
        inm = (low ~ /match[[:space:]=]+all[[:space:]]*$/) ? 0 : 1
        print; next
      }
      line=$0; sub(/^[[:space:]]+/, "", line)
      name=line; sub(/[[:space:]=].*$/, "", name)
      if (!inm && line !~ /^#/ && tolower(name)==tolower(p)) next
      print
    }
    END { if (!ins) print p " " v }
  ' "$_SSH_MAIN" > "$tmp" || { rm -f "$tmp"; return 1; }
  _ssh_write_file "$tmp" "$_SSH_MAIN" || { rm -f "$tmp"; return 1; }
  rm -f "$tmp"
  return 0
}

# 单项零残留恢复：删标记行与 drop-in 行（大小写不敏感、全部 drop-in 文件），
# 目标值写回主配置；同时清掉其它 drop-in 里的同名参数防首值压制
_ssh_restore_one() {
  local param="$1" value="$2" f tmp rc=0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    tmp=$(mktemp) || return 1
    awk -v p="$param" '
      /\(disabled by vpstoolbox\)[[:space:]]*$/ {
        line=$0; sub(/^[[:space:]]*#[[:space:]]*/, "", line)
        name=line; sub(/[[:space:]=].*$/, "", name)
        if (tolower(name)==tolower(p)) next
      }
      { print }
    ' "$f" > "$tmp" || { rm -f "$tmp"; return 1; }
    cat "$tmp" > "$f" 2>/dev/null || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    # 非本工具 drop-in 里的同名参数也会按首值压制主配置，一并注释掉并留标记
    if [ "$f" != "$_SSH_MAIN" ]; then
      _ssh_comment_param "$param" "$f" || rc=$?
      [ "$rc" -gt 0 ] && [ "$rc" -ne 3 ] && return 1
      rc=0
    fi
  done <<EOF
$_SSH_MAIN
$(_ssh_dropin_files)
EOF
  if [ -f "$_SSH_DROPIN" ]; then
    _ssh_delete_param "$param" "$_SSH_DROPIN" || return 1
    [ ! -s "$_SSH_DROPIN" ] && rm -f "$_SSH_DROPIN"
  fi
  _ssh_write_main_direct "$param" "$value"
}

# 卸载 Fail2Ban 本体：只走包管理器，不 autoremove、不手删 dpkg 元数据；
# $1=ask 时询问是否删配置数据库，否则一并删除（供一键恢复）
_ssh_f2b_purge_quiet() {
  local mgr rc=0
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    dim "  Fail2Ban 未安装，跳过"
    [ "${1:-}" = ask ] && return 0
    rm -rf /etc/fail2ban /var/lib/fail2ban 2>/dev/null
    return 0
  fi
  mgr=$(_ssh_pkg_mgr)
  _ssh_f2b_service stop
  _ssh_f2b_service disable
  case "$mgr" in
    apt)  DEBIAN_FRONTEND=noninteractive apt-get purge -y fail2ban < /dev/null >/dev/null 2>&1 || rc=1 ;;
    dnf|yum)  $mgr remove -y fail2ban < /dev/null >/dev/null 2>&1 || rc=1 ;;
    apk)  apk del fail2ban < /dev/null >/dev/null 2>&1 || rc=1 ;;
    zypper) zypper --non-interactive remove fail2ban < /dev/null >/dev/null 2>&1 || rc=1 ;;
    *) err "未识别的包管理器，请手动卸载 fail2ban"; return 1 ;;
  esac
  hash -r 2>/dev/null || true
  if command -v fail2ban-client >/dev/null 2>&1; then
    err "Fail2Ban 卸载失败（fail2ban-client 仍存在），请用包管理器手动排查"
    return 1
  fi
  [ "$rc" -ne 0 ] && warn "包管理器返回非零，但 fail2ban-client 已不存在"
  if [ "${1:-}" = ask ]; then
    if _ssh_confirm_no "是否同时删除配置和数据库（/etc/fail2ban、/var/lib/fail2ban）？"; then
      rm -rf /etc/fail2ban /var/lib/fail2ban && ok "已删除配置与数据库" || { err "删除配置失败"; return 1; }
    fi
  else
    rm -rf /etc/fail2ban /var/lib/fail2ban
  fi
  rm -f /var/log/fail2ban.log* 2>/dev/null
  ok "Fail2Ban 已卸载"
  return 0
}

_ssh_restore_port() {
  step "恢复 SSH 端口为 22"
  local cur; cur=$(_ssh_get_port)
  info "当前端口：$CYAN$cur$NC  →  将恢复为 22"
  if ! _ssh_confirm_no "确认把端口恢复为 22？"; then warn "已取消"; return 0; fi
  _ssh_backup_configs || { err "备份失败，已中止"; return 1; }
  [ "$cur" != 22 ] && _ssh_fw_close "$cur"
  _ssh_restore_one Port 22 || { err "写配置失败"; _ssh_restore_backup; return 1; }
  _ssh_socket_restore || warn "ssh socket 状态还原不完整，请检查 systemctl status ssh.socket sshd.socket"
  if _ssh_restart 1 && _ssh_wait_port 22 && [ "$(_ssh_effective port)" = 22 ]; then
    ok "端口已恢复为 22"
    warn "请用 22 端口重新连接（当前已建立的会话不受影响）"
    return 0
  fi
  err "恢复失败：sshd 未在 22 监听，正在回滚到修改前配置..."
  _ssh_restore_backup && _ssh_restart 1
  err "请用 VNC/控制台检查 $_SSH_MAIN（备份在 $_SSH_BACKUP_DIR）"
  return 1
}

_ssh_restore_password() {
  step "恢复密码登录"
  local cur; cur=$(_ssh_get_val PasswordAuthentication yes)
  info "当前密码登录：$CYAN$cur$NC  →  将恢复为 yes"
  if ! _ssh_confirm_no "确认恢复密码登录（PasswordAuthentication yes）？"; then warn "已取消"; return 0; fi
  _ssh_backup_configs || { err "备份失败，已中止"; return 1; }
  # ChallengeResponse 是 KbdInteractive 的别名，必须一并恢复防残留压制
  if _ssh_restore_one PasswordAuthentication yes \
     && _ssh_restore_one PubkeyAuthentication yes \
     && _ssh_restore_one ChallengeResponseAuthentication yes \
     && _ssh_restore_one KbdInteractiveAuthentication yes \
     && _ssh_restart 1 \
     && [ "$(_ssh_effective passwordauthentication)" = yes ]; then
    ok "密码登录已恢复"
    warn "若 root 没有密码，请另开终端执行 passwd root 设置后再断开"
    return 0
  fi
  err "恢复失败，正在回滚配置..."
  _ssh_restore_backup && _ssh_restart 1
  err "请用控制台检查 sshd 配置（备份在 $_SSH_BACKUP_DIR）"
  return 1
}

_ssh_key_del_toolmark() {
  step "删除本工具导入的公钥"
  local auth="$_SSH_AUTH" tmp marked removed
  [ -f "$auth" ] || { warn "没有公钥文件 $_SSH_AUTH"; return 0; }
  # 只认行尾的本工具标记，避免误删注释里恰含时间戳样式的自有公钥
  marked=$(grep -cE '\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\|[^]]+\][[:space:]]*$' "$auth" 2>/dev/null || true)
  [ -z "$marked" ] && marked=0
  [ "${marked:-0}" -eq 0 ] && { warn "没有发现本工具导入的公钥"; return 0; }
  warn "将删除 $marked 把带本工具标记的公钥（其余公钥保留）"
  if ! confirm_explicit "确认删除？请输入 yes"; then warn "已取消"; return 0; fi
  tmp=$(mktemp) || return 1
  grep -vE '\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\|[^]]+\][[:space:]]*$' "$auth" > "$tmp" || true
  removed=$(( $(wc -l < "$auth") - $(wc -l < "$tmp") ))
  cat "$tmp" > "$auth" 2>/dev/null || { rm -f "$tmp"; err "写 $auth 失败"; return 1; }
  rm -f "$tmp"; chmod 600 "$auth" || return 1
  ok "已删除 $removed 把公钥"
  warn "若这曾是你的唯一登录方式且密码登录未开，你将无法再 SSH 登录"
}

_ssh_uninstall_all() {
  step "一键恢复原状"
  warn "将依次：卸载 Fail2Ban → 端口恢复 22 → 恢复密码登录 → 还原 ssh socket 状态"
  warn "不会删除公钥（防止把自己锁在外面）；如需删除请用下一级菜单第 4 项"
  if ! _ssh_confirm_no "确认执行一键恢复？"; then warn "已取消"; return 0; fi
  local failed=""
  _ssh_backup_configs || { err "备份失败，已中止"; return 1; }
  _ssh_f2b_purge_quiet || failed="$failed Fail2Ban卸载"
  local cur; cur=$(_ssh_get_port)
  [ "$cur" != 22 ] && _ssh_fw_close "$cur"
  _ssh_restore_one Port 22 || failed="$failed 端口"
  _ssh_restore_one PasswordAuthentication yes || failed="$failed 密码登录"
  _ssh_restore_one PubkeyAuthentication yes || failed="$failed 公钥登录"
  _ssh_restore_one ChallengeResponseAuthentication yes || failed="$failed 键盘交互"
  _ssh_restore_one KbdInteractiveAuthentication yes || failed="$failed 键盘交互"
  _ssh_socket_restore || failed="$failed socket还原"
  if _ssh_restart 1 && _ssh_wait_port 22 \
     && [ "$(_ssh_effective port)" = 22 ] \
     && [ "$(_ssh_effective passwordauthentication)" = yes ] \
     && [ -z "$failed" ]; then
    ok "一键恢复完成：端口 22、密码登录开启、Fail2Ban 已卸载"
    warn "请用 22 端口 + 密码/密钥重新登录确认后再断开当前会话"
    return 0
  fi
  err "一键恢复未完全成功${failed:+（失败项：$failed）}，请用 VNC/控制台检查（备份在 $_SSH_BACKUP_DIR）"
  return 1
}

_ssh_uninstall_menu() {
  step "卸载 / 恢复原状（撤销本工具的加固）"
  warn "恢复操作改的是登录通道，可能让当前连接失效，请确认你仍能登录后再动手"
  local c
  while true; do
    mi 1 "恢复 SSH 端口为 22" "$C2"
    mi 2 "恢复密码登录为 yes" "$C2"
    mi 3 "卸载 Fail2Ban（含配置与数据库）" "$C2"
    mi 4 "删除本工具导入的公钥" "$C2"
    mi 5 "一键全部恢复（1+2+3，不删公钥以防锁死）" "$C2"
    mi 0 "返回"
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
  --reset-keys             先清空当前所有公钥（默认不清；会备份到 /var/lib/vps-toolbox/）
  -y, --yes                跳过总确认直接执行
  -h, --help               显示本帮助

来源写法（--github 的值）:
  用户名       https://github.com/<用户名>.keys（需该账号在设置里添加过 SSH 公钥）
  本地文件路径  如 /root/mykeys.txt，从文件读取
  https 链接    任意 raw 链接，如 gist / 仓库 raw 链接（拒绝 http 明文）

示例:
  qc key-init --github /root/mykeys.txt --port 5522 --f2b --reset-keys
  qc key-init --github https://gist.githubusercontent.com/xxx/raw/keys --f2b -y

注意:
  · --reset-keys 清空前会备份 authorized_keys；无公钥来源时单独使用会强警告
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
    port=$((10#$port))
    if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then err "端口范围 1-65535: $port"; return 1; fi
  fi
  local failed=""

  step "一键 SSH 初始化 —— 执行计划"
  [ "$reset_keys" -eq 1 ] && info "  ① 清空当前所有公钥（先备份）" || dim "  ① 不清空现有公钥"
  [ -n "$gh_user" ]    && info "  ② 从 $gh_user 导入公钥" || dim "  ② 不导入公钥"
  [ -n "$port" ]       && info "  ③ SSH 端口 → $port（失败自动回滚）" || dim "  ③ 不改端口"
  [ "$want_f2b" -eq 1 ] && info "  ④ 安装 / 重装 Fail2Ban" || dim "  ④ 不装 Fail2Ban"
  echo
  if [ -n "${SSH_CLIENT:-}" ] || [ -n "${SSH_TTY:-}" ]; then
    warn "当前为远程 SSH 会话：改端口后请用新终端验证，别关当前窗口"
  fi
  if [ "$reset_keys" -eq 1 ] && [ -z "$gh_user" ]; then
    warn "--reset-keys 无公钥来源：清空后可能再也无法密钥登录"
    if [ "$assume_yes" -ne 1 ] && ! confirm_explicit "确认只清空公钥？"; then
      warn "已取消"; return 0
    fi
  elif [ "$assume_yes" -ne 1 ]; then
    if ! _ssh_confirm_no "确认按以上计划执行？"; then warn "已取消"; return 0; fi
  fi

  # 先把公钥读到内存并校验：这一步成功才动本机，避免拉失败还清空了密钥
  # 来源三种：本地文件路径 / http(s) raw 链接 / GitHub 用户名(→ .keys)
  local tmp="" content="" nkeys=0 tag="" url="" src="$gh_user"
  if [ -n "$src" ]; then
    # ~ 展开与相对路径文件优先判定，避免 mykeys.txt 被当 GitHub 用户名
    case "$src" in '~/'*) src="${_SSH_ROOT_HOME}/${src#~/}" ;; esac
    if [ -f "$src" ]; then
      tag="文件:$(basename "$src")"
      step "读取本地公钥：$src"
      tmp=$(mktemp)
      cp "$src" "$tmp" || { err "读取文件失败"; rm -f "$tmp"; return 1; }
    else
    case "$src" in
      http://*)
        err "拒绝 http 明文公钥来源，请用 https"; return 1 ;;
      https://*)
        url="$src"; tag="URL"
        step "拉取公钥：$url"
        tmp=$(mktemp)
        if ! fetch "$url" "$tmp"; then err "拉取失败（链接失效 / 网络不通）"; rm -f "$tmp"; return 1; fi
        ;;
      /*|./*|../*)
        err "本地文件不存在：$src"; return 1 ;;
      *)
        case "$src" in
          *[!A-Za-z0-9-]*|-*|*-) err "GitHub 用户名不合法：$src"; return 1 ;;
        esac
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
    fi
    if head -c 512 "$tmp" | grep -qiE '<!DOCTYPE|<html|404: Not Found'; then
      err "拉到的是错误页，不是公钥"; rm -f "$tmp"; return 1
    fi
    content=$(cat "$tmp"); rm -f "$tmp"
    local _line
    nkeys=0
    while IFS= read -r _line || [ -n "$_line" ]; do
      [ -n "$_line" ] && _ssh_key_validate "$_line" && nkeys=$((nkeys+1))
    done <<< "$content"
    if [ "$nkeys" -eq 0 ]; then
      err "内容里没有找到通过验证的公钥，未做任何修改"; return 1
    fi
    ok "找到 $nkeys 把有效公钥，指纹如下："
    _ssh_key_fingerprints "$content"
  fi

  # ① 清空（先备份、先建目录）
  if [ "$reset_keys" -eq 1 ]; then
    mkdir -p "$(dirname "$_SSH_AUTH")" && chmod 700 "$(dirname "$_SSH_AUTH")" || { err "无法创建 .ssh 目录"; return 1; }
    if [ -f "$_SSH_AUTH" ]; then
      mkdir -p "$_SSH_STATE_DIR" && chmod 700 "$_SSH_STATE_DIR"
      local _ak_bak="$_SSH_STATE_DIR/authorized_keys.bak-$(date +%Y%m%d-%H%M%S)"
      cp -a "$_SSH_AUTH" "$_ak_bak" || { err "备份公钥失败，已中止清空"; return 1; }
      dim "  原公钥已备份到 $_ak_bak"
    fi
    if ! : > "$_SSH_AUTH" 2>/dev/null; then err "清空 $_SSH_AUTH 失败"; return 1; fi
    chmod 600 "$_SSH_AUTH" || return 1
    ok "已清空当前所有公钥"
  fi

  # ② 导入公钥（复用 append 的去重 + 时间戳标记）
  if [ -n "$src" ]; then
    step "导入 $nkeys 把公钥"
    _ssh_key_append "$content" "$tag" || failed="$failed 公钥导入"
  fi

  # ③ 改端口（复刻 _ssh_port_menu 的核心逻辑：放行→写入→重启→验证→失败回滚）
  if [ -n "$port" ]; then
    local cur="" fw=0
    cur=$(_ssh_get_port)
    if [ "$cur" = "$port" ]; then
      dim "  端口已经是 $port，跳过"
    else
      _ssh_port_free "$port"; local pfrc=$?
      if [ "$pfrc" -eq 1 ]; then
        err "端口 $port 已被占用，跳过改端口"; failed="$failed 改端口"
      else
        [ "$pfrc" -eq 2 ] && warn "无 ss/netstat，无法确认端口 $port 是否被占用"
        step "修改 SSH 端口：$cur → $port"
        local _port_ok=1
        _ssh_backup_configs || { err "备份 sshd 配置失败"; failed="$failed 改端口"; _port_ok=0; }
        if [ "$_port_ok" -eq 1 ]; then
          _ssh_fw_open "$port"; local fwrc=$?
          [ "$fwrc" -eq 0 ] && fw=1
          if [ "$fwrc" -eq 2 ]; then
            err "本机防火墙放行 $port 失败，为防锁死跳过改端口"
            failed="$failed 改端口"
          elif _ssh_set_port "$port" && _ssh_restart && _ssh_wait_port "$port" \
               && [ "$(_ssh_effective port)" = "$port" ]; then
            ok "端口已改为 $port"
            _ssh_f2b_sync_port "$port" || warn "Fail2Ban 端口同步失败"
            [ "$cur" != "$port" ] && _ssh_fw_close "$cur"
            warn "云服务器请到安全组放行 TCP $port"
          else
            warn "改端口失败，自动回滚到 $cur ..."
            failed="$failed 改端口"
            _ssh_restore_backup
            [ "$fw" -eq 1 ] && _ssh_fw_close "$port"
            if _ssh_restart 1 && _ssh_wait_port "$cur"; then
              warn "已回滚到 $cur，当前连接安全"
            else
              err "回滚也失败！请用 VNC/控制台恢复备份 $_SSH_BACKUP_DIR"
            fi
          fi
        fi
      fi
    fi
  fi

  # ④ 装 Fail2Ban（jail 端口动态读当前端口，改端口在前所以拿到的是新端口）
  if [ "$want_f2b" -eq 1 ]; then
    _ssh_f2b_install || failed="$failed Fail2Ban"
  fi

  echo
  if [ -n "$failed" ]; then
    err "一键 SSH 初始化部分失败：${failed# }"
    return 1
  fi
  ok "一键 SSH 初始化完成"
  return 0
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
    mi 1 "密钥管理（添加 / 查看 / 删除）" "$C2"
    mi 2 "密码登录开关" "$C2"
    mi 3 "Fail2Ban 防暴破" "$C2"
    mi 4 "修改 SSH 端口" "$C2"
    mi 5 "卸载 / 恢复原状" "$C2"
    mi 0 "返回工具箱"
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
    if ! confirm_explicit "WARP 会改写 IPv4 默认路由，确认继续？"; then warn "已取消"; return 0; fi
  fi

  local rc=0
  run_remote "warp-go.sh" "$WARPGO_URL" bash || rc=$?
  [ "$rc" -ne 0 ] && { warn "warp-go 脚本未成功完成（退出码 $rc）"; return "$rc"; }

  echo
  step "验证出口"
  # set -u 下必须初始化：没有 curl/wget 时下面的分支不会给它们赋值
  local v4="" v6=""
  if [ "$HAVE_CURL" = 1 ]; then
    v4=$(curl -4 -fsS --proto '=https' --max-time 10 https://ifconfig.me 2>/dev/null)
    v6=$(curl -6 -fsS --proto '=https' --max-time 10 https://ifconfig.me 2>/dev/null)
  elif [ "$HAVE_WGET" = 1 ]; then
    v4=$(wget --no-config --https-only -q -4 -T 10 -t 1 -O - https://ifconfig.me 2>/dev/null)
    v6=$(wget --no-config --https-only -q -6 -T 10 -t 1 -O - https://ifconfig.me 2>/dev/null)
  fi
  case "$v4" in *[!0-9.]*) v4="" ;; esac
  case "$v6" in *[!0-9a-fA-F:]*) v6="" ;; esac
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
  for i in /sys/class/net/*; do
    i="${i##*/}"
    [ "$i" = "lo" ] && continue
    case "$i" in
      docker*|br-*|br0|veth*|virbr*|vmbr*|cni*|flannel*|cali*|kube*|podman*|lxc*|wg*|tun*|tap*|tailscale*|zt*|ppp*|sit*|ip6tnl*|gre*|gretap*) continue ;;
    esac
    printf '%s
' "$i"
  done
}
_ipv6_all_ifs() {
  local i
  for i in /sys/class/net/*; do printf '%s
' "${i##*/}"; done
}
# 直接读写 /proc，避免 VLAN 接口名 eth0.100 的 sysctl 键解析歧义
_ipv6_get() {  # _ipv6_get <all|default|接口>
  cat "/proc/sys/net/ipv6/conf/$1/disable_ipv6" 2>/dev/null
}
_ipv6_set() {  # _ipv6_set <all|default|接口> <0|1>
  printf '%s' "$2" > "/proc/sys/net/ipv6/conf/$1/disable_ipv6" 2>/dev/null
}
# 快照全部接口（含被排除的容器/VPN 接口）+ all/default/lo 原值
_ipv6_snapshot() {  # _ipv6_snapshot <文件>
  local out="$1" i v
  mkdir -p "$(dirname "$out")" || return 1
  : > "$out" || return 1
  for i in all default $(_ipv6_all_ifs); do
    v="$(_ipv6_get "$i")"
    # 个别接口可能没有 disable_ipv6 文件，跳过而不是让整个快照失败
    [ -n "$v" ] || continue
    printf '%s=%s\n' "$i" "$v" >> "$out" || return 1
  done
  chmod 600 "$out" 2>/dev/null || true
  return 0
}
_ipv6_restore_snapshot() {  # _ipv6_restore_snapshot <文件>
  # 按快照逐项写回原值（原来是 1 的恢复成 1，不强制启用）；
  # 快照顺序 all/default 在前、接口在后，避免 all 写回传播覆盖接口原值。
  # 禁用期间新建的接口不在快照里，按快照 default 原值处理。
  local f="$1" i v rc=0 listed=" " defv=""
  [ -f "$f" ] || return 1
  while IFS='=' read -r i v; do
    case "$i" in ''|'#'*) continue ;; esac
    listed="$listed$i "
    [ "$i" = "default" ] && defv="$v"
    _ipv6_set "$i" "$v" || rc=1
  done < "$f"
  if [ -n "$defv" ]; then
    for i in $(_ipv6_all_ifs); do
      case "$listed" in *" $i "*) ;; *) _ipv6_set "$i" "$defv" || rc=1 ;; esac
    done
  fi
  return "$rc"
}
# 校验当前值与快照逐项一致；不一致的项打印到 stdout 并返回非 0
_ipv6_verify_snapshot() {  # _ipv6_verify_snapshot <文件>
  local f="$1" i v cur diff=""
  [ -f "$f" ] || return 1
  while IFS='=' read -r i v; do
    case "$i" in ''|'#'*) continue ;; esac
    cur="$(_ipv6_get "$i")"
    [ "$cur" = "$v" ] || diff="${diff}${i}: 快照=${v} 当前=${cur:-无此接口}
"
  done < "$f"
  printf '%s' "$diff"
  [ -z "$diff" ]
}
# 刷新快照：每次禁用都重新拍；但已处于禁用状态且旧快照还在时保留旧的，
# 否则会把已禁用的 1 覆盖进快照，恢复就回不去了
_ipv6_snapshot_refresh() {  # _ipv6_snapshot_refresh <文件>
  local f="$1"
  IPV6_SNAP_REFRESHED=0
  if [ -f "$f" ] && _ipv6_is_disabled; then
    dim "  当前已是禁用状态，保留原快照：$f"
    return 0
  fi
  _ipv6_snapshot "$f" || return 1
  IPV6_SNAP_REFRESHED=1
  return 0
}
# 恢复成功后清理本工具的状态文件，让文件数量回到禁用前
_ipv6_cleanup_state() {
  rm -f /var/lib/vps-toolbox/ipv6-runtime-snapshot \
        /var/lib/vps-toolbox/ipv6-state.bak \
        /var/lib/vps-toolbox/ipv6-rollback.sh \
        /var/lib/vps-toolbox/ipv6-rollback.pid \
        /var/lib/vps-toolbox/ipv6-service-state
  if [ "${IPV6_STATIC_DECLINED:-0}" != 1 ]; then
    rm -rf /var/lib/vps-toolbox/ifupdown
  fi
  rmdir /var/lib/vps-toolbox 2>/dev/null || true
}
_ipv6_has_ipv4_default() {
  ip -4 route show default 2>/dev/null | grep -q '^default'
}
_ipv6_ssh_via_v6() {
  local server
  server="$(printf '%s' "${SSH_CONNECTION:-}" | awk '{print $3}')"
  case "$server" in *:*) return 0 ;; esac
  return 1
}
# 纯 IPv6 / SSH 走 IPv6 时强确认 + 5 分钟延迟自动恢复，防回车锁死
_ipv6_schedule_rollback() {
  local script=/var/lib/vps-toolbox/ipv6-rollback.sh pidf=/var/lib/vps-toolbox/ipv6-rollback.pid
  mkdir -p /var/lib/vps-toolbox || return 1
  cat > "$script" <<'RB_EOF'
#!/bin/sh
# 5 分钟自动恢复：按快照逐项写回禁用前原值，并清掉本工具的文件
sleep 300
restored=0
for snap in /var/lib/vps-toolbox/ipv6-state.bak /var/lib/vps-toolbox/ipv6-runtime-snapshot; do
  [ -f "$snap" ] || continue
  while IFS='=' read -r i v; do
    case "$i" in ''|'#'*) continue ;; esac
    printf '%s' "$v" > "/proc/sys/net/ipv6/conf/$i/disable_ipv6" 2>/dev/null || true
  done < "$snap"
  restored=1
  break
done
if [ "$restored" = 0 ]; then
  for d in /sys/class/net/*; do
    n=${d##*/}
    printf '0' > "/proc/sys/net/ipv6/conf/$n/disable_ipv6" 2>/dev/null || true
  done
  printf '0' > /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || true
  printf '0' > /proc/sys/net/ipv6/conf/default/disable_ipv6 2>/dev/null || true
fi
rm -f /etc/sysctl.d/99-disable-ipv6.conf
[ -f /etc/sysctl.d/99-disable-ipv6.conf.bak-vpstoolbox ] && mv -f /etc/sysctl.d/99-disable-ipv6.conf.bak-vpstoolbox /etc/sysctl.d/99-disable-ipv6.conf
systemctl disable --now disable-ipv6.service >/dev/null 2>&1 || true
grep -q 'vps-toolbox' /etc/systemd/system/disable-ipv6.service 2>/dev/null && rm -f /etc/systemd/system/disable-ipv6.service
[ -f /etc/systemd/system/disable-ipv6.service.bak-vpstoolbox ] && mv -f /etc/systemd/system/disable-ipv6.service.bak-vpstoolbox /etc/systemd/system/disable-ipv6.service
grep -q '由 vps-toolbox 生成' /usr/local/libexec/disable-ipv6.sh 2>/dev/null && rm -f /usr/local/libexec/disable-ipv6.sh
[ -f /usr/local/libexec/disable-ipv6.sh.bak-vpstoolbox ] && mv -f /usr/local/libexec/disable-ipv6.sh.bak-vpstoolbox /usr/local/libexec/disable-ipv6.sh
systemctl daemon-reload >/dev/null 2>&1 || true
for f in /etc/network/interfaces /etc/network/interfaces.d/*; do
  [ -f "$f" ] && sed -i 's/^#vpstoolbox-ipv6# //' "$f" 2>/dev/null || true
done
rm -rf /var/lib/vps-toolbox/ifupdown
rm -f /var/lib/vps-toolbox/ipv6-state.bak /var/lib/vps-toolbox/ipv6-runtime-snapshot \
      /var/lib/vps-toolbox/ipv6-rollback.pid /var/lib/vps-toolbox/ipv6-service-state \
      /var/lib/vps-toolbox/ipv6-rollback.sh
rmdir /var/lib/vps-toolbox 2>/dev/null || true
RB_EOF
  chmod 700 "$script" || return 1
  nohup "$script" >/dev/null 2>&1 &
  printf '%s' "$!" > "$pidf"
  warn "已安排 5 分钟后自动恢复 IPv6；确认 IPv4 能登录后，回本菜单选 3 或 kill $(cat "$pidf") 取消自动恢复"
}
_ipv6_cancel_rollback() {
  local pidf=/var/lib/vps-toolbox/ipv6-rollback.pid pid
  [ -f "$pidf" ] || return 0
  pid="$(cat "$pidf" 2>/dev/null)"
  case "$pid" in ''|*[!0-9]*) ;; *) kill "$pid" 2>/dev/null || true ;; esac
  rm -f "$pidf" /var/lib/vps-toolbox/ipv6-rollback.sh
}
_ipv6_disable_guard() {  # $1=临时/永久
  if _ipv6_ssh_via_v6 || ! _ipv6_has_ipv4_default; then
    warn "检测到当前 SSH 可能走 IPv6，或机器没有 IPv4 默认路由：禁用 IPv6 可能直接锁死"
    if ! confirm_explicit "确认$1禁用 IPv6？将安排 5 分钟后自动恢复"; then
      info "已取消"; return 1
    fi
    _IPV6_RISKY=1
    return 0
  fi
  _IPV6_RISKY=0
  if ! confirm "确认$1禁用 IPv6？"; then info "已取消"; return 1; fi
  return 0
}

_ipv6_addrs() {
  command -v ip >/dev/null 2>&1 || return 0
  # 只看物理接口、排除 ULA 与 tentative/deprecated 地址
  local ifs i
  ifs=" $(_ipv6_ifs | tr '
' ' ') "
  ip -6 addr show scope global 2>/dev/null | awk -v ifs="$ifs" '
    /^[0-9]+:/ { iface=$2; sub(/:$/, "", iface); sub(/@.*/, "", iface) }
    /inet6/ {
      if (index(ifs, " " iface " ")==0) next
      if ($0 ~ /tentative|deprecated/) next
      addr=$2; sub(/\/.*/, "", addr)
      if (addr ~ /^(fd|fe8|fe9|fea|feb)/) next
      print $2
    }' | head -5
}

_ipv6_is_disabled() {
  local i v seen=0
  for i in $(_ipv6_ifs); do
    seen=1
    v="$(_ipv6_get "$i")"
    [ "$v" = "1" ] || return 1
  done
  [ "$seen" = 1 ] || return 1
  return 0
}
_ipv6_is_enabled() {
  local i seen=0
  [ "$(_ipv6_get all)" = "0" ] || return 1
  [ "$(_ipv6_get default)" = "0" ] || return 1
  for i in $(_ipv6_ifs); do
    seen=1
    [ "$(_ipv6_get "$i")" = "0" ] || return 1
  done
  [ "$seen" = 1 ]
}

_ipv6_apply() {
  local val="$1" i bad=""
  for i in $(_ipv6_ifs); do
    _ipv6_set "$i" "$val" || bad="$bad $i"
    if [ "$(_ipv6_get "$i")" != "$val" ]; then
      case " $bad " in *" $i "*) ;; *) bad="$bad $i" ;; esac
    fi
  done
  _ipv6_set lo 0 || true
  printf '%s' "${bad# }"
  [ -z "$bad" ]
}

_ipv6_write_conf() {
  local i f=/etc/sysctl.d/99-disable-ipv6.conf tmp
  mkdir -p /etc/sysctl.d || return 1
  if [ -f "$f" ] && ! grep -q '由 vps-toolbox 生成' "$f" 2>/dev/null; then
    cp -a "$f" "$f.bak-vpstoolbox" || return 1
    warn "已有非本工具的 $f，已备份为 $f.bak-vpstoolbox"
  fi
  tmp="$(mktemp /etc/sysctl.d/.99-disable-ipv6.XXXXXX)" || return 1
  {
    echo "# 永久禁用 IPv6（由 vps-toolbox 生成）"
    echo "# 注意：all=1 在部分内核上不会传播到已存在的接口，所以逐个显式列出。"
    echo "net.ipv6.conf.all.disable_ipv6 = 1"
    echo "net.ipv6.conf.default.disable_ipv6 = 1"
    for i in $(_ipv6_ifs); do
      echo "net.ipv6.conf.${i}.disable_ipv6 = 1"
    done
    echo "net.ipv6.conf.lo.disable_ipv6 = 0"
  } > "$tmp" || { rm -f "$tmp"; return 1; }
  chmod 644 "$tmp" && mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
  [ -s "$f" ]
}

_ipv6_restore_hint() {
  echo
  local addrs
  addrs="$(_ipv6_addrs)"
  if [ -n "$addrs" ]; then
    ok "当前 IPv6 地址："
    printf '%s
' "$addrs" | sed 's/^/    /'
    return 0
  fi
  if ! command -v ip >/dev/null 2>&1; then
    warn "没有 ip 命令，无法确认 IPv6 地址，请装 iproute2 后手动检查"
    return 0
  fi
  warn "当前物理接口没有可用 IPv6 地址 —— 需要重新触发网络配置才会回来"
  if [ "${IPV6_STATIC_RESTORED:-0}" = 1 ]; then
    dim "  已恢复 static 配置，重启网络后静态地址就会回来"
  fi
  # 按实际激活的服务识别管理工具，不只看配置文件存在
  local tool="" cmd=""
  if systemctl is-active --quiet NetworkManager 2>/dev/null; then
    tool="nm"; cmd="nmcli networking off; sleep 2; nmcli networking on"
    dim "  NetworkManager:   $cmd"
  elif [ -d /etc/netplan ] && ls /etc/netplan/*.yaml >/dev/null 2>&1 && command -v netplan >/dev/null 2>&1; then
    tool="netplan"; cmd="netplan apply"
    dim "  Ubuntu(netplan):  netplan apply"
  elif systemctl is-active --quiet networking 2>/dev/null; then
    tool="ifupdown"; cmd="systemctl restart networking"
    dim "  Debian(ifupdown): systemctl restart networking"
  elif systemctl is-active --quiet systemd-networkd 2>/dev/null; then
    tool="networkd"; cmd="systemctl restart systemd-networkd"
    dim "  networkd:         systemctl restart systemd-networkd"
  fi
  dim "  然后确认：ip -6 addr show scope global"
  [ -n "$tool" ] || { warn "未识别网络管理工具，请手动重启网络"; return 0; }
  echo
  if ! confirm_explicit "要现在立刻重启网络让地址回来吗？（SSH 可能断连）"; then
    info "已跳过 —— 你也可以之后手动执行上面那条命令"
    return 0
  fi
  local out rc=0 i
  case "$tool" in
    nm)       out="$(timeout 60 sh -c "$cmd" 2>&1)" || rc=$? ;;
    netplan)  out="$(timeout 60 netplan apply 2>&1)" || rc=$? ;;
    ifupdown) out="$(timeout 60 systemctl restart networking 2>&1)" || rc=$? ;;
    networkd) out="$(timeout 60 systemctl restart systemd-networkd 2>&1)" || rc=$? ;;
  esac
  [ "$rc" -ne 0 ] && { warn "重启网络命令失败（退出码 $rc）："; printf '%s
' "$out" | sed 's/^/    /'; }
  # DHCPv6/SLAAC+DAD 需要时间，轮询最多 30 秒
  for i in $(seq 1 15); do
    addrs="$(_ipv6_addrs)"
    [ -n "$addrs" ] && break
    sleep 2
  done
  if [ -n "$addrs" ]; then
    ok "IPv6 地址已恢复："
    printf '%s
' "$addrs" | sed 's/^/    /'
  else
    warn "重启网络后仍没有地址 —— 请检查商家的 IPv6 下发配置"
  fi
}

_ipv6_disable_runtime() {
  _IPV6_RISKY=0
  _ipv6_disable_guard "临时" || return 0
  local snap=/var/lib/vps-toolbox/ipv6-runtime-snapshot
  _ipv6_snapshot_refresh "$snap" || { err "快照当前状态失败，已中止"; return 1; }
  _ipv6_set all 1; _ipv6_set default 1
  local bad
  bad="$(_ipv6_apply 1)" || true
  echo
  if _ipv6_is_disabled; then
    ok "IPv6 已临时禁用（只改运行时，不动任何配置文件）"
    dim "  重启后自动恢复；要永久禁用请选 2；现在恢复请选 3"
    [ "${_IPV6_RISKY:-0}" = 1 ] && _ipv6_schedule_rollback
    return 0
  fi
  err "仍有接口没禁掉：${bad:-未知}，正在按快照回滚..."
  _ipv6_restore_snapshot "$snap"
  [ "${IPV6_SNAP_REFRESHED:-0}" = 1 ] && rm -f "$snap"
  dim "  逐个查：sysctl -a | grep 'net.ipv6.conf.*disable_ipv6'"
  return 1
}


_ipv6_helper_path() { printf '%s' "/usr/local/libexec/disable-ipv6.sh"; }

_ipv6_write_helper() {
  local p tmp; p="$(_ipv6_helper_path)"
  mkdir -p "$(dirname "$p")" || return 1
  if [ -f "$p" ] && ! grep -q '由 vps-toolbox 生成' "$p" 2>/dev/null; then
    cp -a "$p" "$p.bak-vpstoolbox" || return 1
    warn "已有非本工具的 $p，已备份"
  fi
  tmp="$(mktemp "$(dirname "$p")/.disable-ipv6.XXXXXX")" || return 1
  cat > "$tmp" <<'IPV6_HELPER_EOF'
#!/bin/sh
# 由 vps-toolbox 生成：开机后把每个物理网卡的 IPv6 关掉。
# 排除 docker/veth/cni/wg/tun 等虚拟网卡，与主流程 _ipv6_ifs() 一致。
for d in /sys/class/net/*; do
  n=${d##*/}
  [ "$n" = "lo" ] && continue
  case "$n" in
    docker*|br-*|br0|veth*|virbr*|vmbr*|cni*|flannel*|cali*|kube*|podman*|lxc*|wg*|tun*|tap*|tailscale*|zt*|ppp*|sit*|ip6tnl*|gre*|gretap*) continue ;;
  esac
  printf '1' > "/proc/sys/net/ipv6/conf/$n/disable_ipv6" 2>/dev/null || true
done
printf '0' > /proc/sys/net/ipv6/conf/lo/disable_ipv6 2>/dev/null || true
exit 0
IPV6_HELPER_EOF
  chmod 755 "$tmp" && mv -f "$tmp" "$p" || { rm -f "$tmp"; return 1; }
}

_ipv6_write_service() {
  local p f=/etc/systemd/system/disable-ipv6.service tmp
  p="$(_ipv6_helper_path)"
  [ -d /run/systemd/system ] || return 1
  _ipv6_write_helper || return 1
  if [ -f "$f" ] && ! grep -q 'vps-toolbox' "$f" 2>/dev/null; then
    cp -a "$f" "$f.bak-vpstoolbox" || return 1
    mkdir -p /var/lib/vps-toolbox
    systemctl is-enabled disable-ipv6.service 2>/dev/null > /var/lib/vps-toolbox/ipv6-service-state || echo disabled > /var/lib/vps-toolbox/ipv6-service-state
    warn "已有非本工具的 $f，已备份"
  fi
  mkdir -p /etc/systemd/system || return 1
  tmp="$(mktemp /etc/systemd/system/.disable-ipv6.XXXXXX)" || return 1
  cat > "$tmp" <<IPV6_SVC_EOF || { rm -f "$tmp"; return 1; }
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
  chmod 644 "$tmp" && mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
}

_ipv6_remove_service() {
  local f=/etc/systemd/system/disable-ipv6.service p
  p="$(_ipv6_helper_path)"
  systemctl disable --now disable-ipv6.service >/dev/null 2>&1 || true
  # 只删本工具生成的文件；有备份的外国文件恢复备份
  if [ -f "$f" ] && grep -q 'vps-toolbox' "$f" 2>/dev/null; then rm -f "$f"; fi
  [ -f "$f.bak-vpstoolbox" ] && mv -f "$f.bak-vpstoolbox" "$f"
  if [ -f "$p" ] && grep -q '由 vps-toolbox 生成' "$p" 2>/dev/null; then rm -f "$p"; fi
  [ -f "$p.bak-vpstoolbox" ] && mv -f "$p.bak-vpstoolbox" "$p"
  systemctl daemon-reload >/dev/null 2>&1 || true
  # 还原外国 service 原来的 enabled 状态
  if [ -f /var/lib/vps-toolbox/ipv6-service-state ]; then
    if [ "$(cat /var/lib/vps-toolbox/ipv6-service-state 2>/dev/null)" = "enabled" ]; then
      systemctl enable disable-ipv6.service >/dev/null 2>&1 || true
    else
      systemctl disable disable-ipv6.service >/dev/null 2>&1 || true
    fi
    rm -f /var/lib/vps-toolbox/ipv6-service-state
  fi
}

_ipv6_iface_files() {
  [ -f /etc/network/interfaces ] || return 0
  printf '%s
' /etc/network/interfaces
  if grep -qE '^[[:space:]]*(source[[:space:]]+/etc/network/interfaces\.d/|source-directory[[:space:]]+/etc/network/interfaces\.d)' /etc/network/interfaces 2>/dev/null; then
    local f base
    for f in /etc/network/interfaces.d/*; do
      [ -f "$f" ] || continue
      base="${f##*/}"
      # 绝不把备份/临时文件当配置枚举（重复禁用毁备份的根源）
      case "$base" in
        *.bak-ipv6|*.tmp-ipv6|*.bak|*.bak-*|README*|*.dpkg-*|*~) continue ;;
      esac
      printf '%s
' "$f"
    done
  fi
}
# 检测文件里是否有 inet6 static 段（容忍缩进与 CRLF）
_ipv6_has_static() {
  awk '{ sub(/
$/, ""); if ($1=="iface" && $3=="inet6" && $4=="static") f=1 } END{exit !f}' "$1" 2>/dev/null
}
_ipv6_has_inet6() {
  awk '{ sub(/
$/, ""); if ($1=="iface" && $3=="inet6") f=1 } END{exit !f}' "$1" 2>/dev/null
}

# 备份到 /var/lib/vps-toolbox/ifupdown/ 并用标记注释 static 段；
# 恢复时只剥标记，保留禁用期间用户对文件的其它修改
_ipv6_comment_static() {
  local f bakdir=/var/lib/vps-toolbox/ifupdown bak n tmp mode
  mkdir -p "$bakdir" && chmod 700 /var/lib/vps-toolbox "$bakdir" 2>/dev/null
  for f in "$@"; do
    [ -f "$f" ] || continue
    bak="$bakdir/$(printf '%s' "$f" | tr '/' '_').bak"
    if [ -f "$bak" ] && grep -q '^#vpstoolbox-ipv6# ' "$f" 2>/dev/null; then
      # 已是注释状态且有备份：保留原备份，不把注释后的内容覆盖进去
      dim "  已有备份，保留不动：$bak"
    else
      cp -p "$f" "$bak" || { err "备份失败：$f"; return 1; }
      grep -qF "$f" "$bakdir/manifest" 2>/dev/null || printf '%s\t%s\n' "$f" "$bak" >> "$bakdir/manifest"
      dim "  已备份：$bak"
      IPV6_NEW_BAK_FILES="${IPV6_NEW_BAK_FILES:+$IPV6_NEW_BAK_FILES }$f"
    fi
    n=$(awk '{ sub(/
$/, ""); if ($1=="iface" && $3=="inet6" && $4=="static") c++ } END{print c+0}' "$f" 2>/dev/null)
    tmp="$(mktemp "$(dirname "$f")/.ipv6-comment.XXXXXX")" || return 1
    # 状态持续到下一个顶层 stanza；只注释 iface 行与缩进选项行
    awk '
      {
        raw=$0; line=$0; sub(/
$/, "", line)
        nf=split(line, a, /[[:space:]]+/)
        # split 首元素可能为空（行首缩进），找第一个非空字段
        first=""; for (k=1;k<=nf;k++) if (a[k]!="") { first=a[k]; break }
        if (first=="iface") {
          # 字段按空白切分后定位 inet6/static
          s=0; seen=0
          for (k=1;k<=nf;k++) {
            if (a[k]=="inet6") seen=1
            else if (seen && a[k]=="static") s=1
          }
          if (s) print "#vpstoolbox-ipv6# " raw; else print raw
          next
        }
        if (first=="auto" || first=="allow-hotplug" || first=="allow-auto" || first=="source" || first=="source-directory" || first=="mapping" || first=="bridge") {
          s=0; print raw; next
        }
        if (s && line ~ /^[[:space:]]+[^[:space:]]/) {
          print "#vpstoolbox-ipv6# " raw; next
        }
        if (s && line !~ /^[[:space:]]*$/) s=0
        print raw
      }' "$f" > "$tmp" || { err "改写失败：$f"; rm -f "$tmp"; return 1; }
    mode="$(stat -c %a "$f" 2>/dev/null || echo 644)"
    chmod "$mode" "$tmp" 2>/dev/null || true
    # cat 写回跟随软链、保留属主/inode，不用 mv 替换链接本身
    cat "$tmp" > "$f" 2>/dev/null || { err "改写失败：$f"; rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    ok "已注释 $f 里的 $n 段 inet6 static 配置"
  done
  return 0
}
# 剥掉本工具的注释标记，恢复 static 段（保留其它修改）
_ipv6_uncomment_static() {
  local f="$1" tmp
  grep -q '^#vpstoolbox-ipv6# ' "$f" 2>/dev/null || return 0
  tmp="$(mktemp "$(dirname "$f")/.ipv6-uncomment.XXXXXX")" || return 1
  sed 's/^#vpstoolbox-ipv6# //' "$f" > "$tmp" || { rm -f "$tmp"; return 1; }
  cat "$tmp" > "$f" 2>/dev/null || { rm -f "$tmp"; return 1; }
  rm -f "$tmp"
  return 0
}

_ipv6_restore_new_commented() {
  local f
  [ -n "${IPV6_NEW_BAK_FILES:-}" ] || return 0
  for f in $IPV6_NEW_BAK_FILES; do
    if _ipv6_uncomment_static "$f"; then
      dim "  已恢复 $f 的 static 段"
    else
      warn "  恢复失败：$f，备份在 /var/lib/vps-toolbox/ifupdown/"
    fi
  done
  IPV6_NEW_BAK_FILES=""
}

_ipv6_disable_permanent() {
  local files f static_files="" has_dyn=0
  IPV6_NEW_BAK_FILES=""
  _IPV6_RISKY=0
  files="$(_ipv6_iface_files)"
  for f in $files; do
    [ -f "$f" ] || continue
    if _ipv6_has_static "$f"; then static_files="$static_files $f"
    elif _ipv6_has_inet6 "$f"; then has_dyn=1; fi
  done
  if [ -n "$static_files" ]; then
    warn "检测到 inet6 static 配置：${static_files# }"
    dim "  开机时 ifup 会尝试加这些静态地址（禁了 IPv6 后加不上，会报错）"
    if confirm "先备份并注释掉这些 static 段，再继续禁用？"; then
      _ipv6_comment_static $static_files || { _ipv6_restore_new_commented; info "已取消"; return 0; }
    else
      confirm "不注释直接继续？" || { info "已取消"; return 0; }
    fi
  elif [ "$has_dyn" = 1 ]; then
    dim "  检测到 inet6 auto/dhcp 动态配置，sysctl 禁用与之不冲突，直接继续"
  fi
  _ipv6_disable_guard "永久" || { _ipv6_restore_new_commented; return 0; }

  mkdir -p /var/lib/vps-toolbox && chmod 700 /var/lib/vps-toolbox || { err "无法创建状态目录"; _ipv6_restore_new_commented; return 1; }
  local bak=/var/lib/vps-toolbox/ipv6-state.bak
  _ipv6_snapshot_refresh "$bak" || { err "备份原始状态失败，已中止"; _ipv6_restore_new_commented; return 1; }
  dim "  禁用前状态快照：$bak"

  if ! _ipv6_write_conf; then
    err "写入 /etc/sysctl.d/99-disable-ipv6.conf 失败，已中止（未改运行时）"
    _ipv6_restore_new_commented
    return 1
  fi
  _ipv6_set all 1; _ipv6_set default 1
  local bad svc_ok=1
  bad="$(_ipv6_apply 1)" || true
  if [ -d /run/systemd/system ]; then
    if _ipv6_write_service; then
      systemctl daemon-reload >/dev/null 2>&1 || svc_ok=0
      systemctl enable disable-ipv6.service >/dev/null 2>&1 || svc_ok=0
      systemctl restart disable-ipv6.service >/dev/null 2>&1 || svc_ok=0
      [ "$(systemctl is-enabled disable-ipv6.service 2>/dev/null)" = enabled ] || svc_ok=0
    else
      svc_ok=0
    fi
  else
    warn "非 systemd 系统：只靠 sysctl.d，开机后可能被网络服务改回"
  fi

  echo
  if _ipv6_is_disabled && [ "$(_ipv6_get all)" = 1 ] && [ "$(_ipv6_get default)" = 1 ] && [ "$svc_ok" = 1 ]; then
    ok "IPv6 已永久禁用（重启后仍生效）"
    dim "  sysctl: /etc/sysctl.d/99-disable-ipv6.conf"
    [ -d /run/systemd/system ] && dim "  开机重放: disable-ipv6.service (enabled)"
    dim "  备份: $bak"
    dim "  恢复: 回到本菜单选 3"
    [ "${_IPV6_RISKY:-0}" = 1 ] && _ipv6_schedule_rollback
    return 0
  fi
  err "永久禁用未完全成功（未禁接口：${bad:-无}，开机服务：$([ "$svc_ok" = 1 ] && echo 正常 || echo 失败)），正在按快照回滚..."
  rm -f /etc/sysctl.d/99-disable-ipv6.conf
  [ -f /etc/sysctl.d/99-disable-ipv6.conf.bak-vpstoolbox ] && mv -f /etc/sysctl.d/99-disable-ipv6.conf.bak-vpstoolbox /etc/sysctl.d/99-disable-ipv6.conf
  _ipv6_remove_service
  _ipv6_restore_snapshot "$bak"
  _ipv6_restore_new_commented
  [ "${IPV6_SNAP_REFRESHED:-0}" = 1 ] && rm -f "$bak"
  dim "  已回滚到操作前状态"
  return 1
}

_ipv6_restore_static_baks() {
  local f files="" manifest=/var/lib/vps-toolbox/ifupdown/manifest
  # 新机制：标记注释，剥标记即可；旧机制：.bak-ipv6 整文件备份
  for f in $(_ipv6_iface_files); do
    grep -q '^#vpstoolbox-ipv6# ' "$f" 2>/dev/null && files="$files $f"
  done
  local legacy=""
  for f in /etc/network/interfaces /etc/network/interfaces.d/*; do
    [ -f "$f.bak-ipv6" ] && legacy="$legacy $f"
  done
  [ -n "$files$legacy" ] || return 0
  echo
  info "检测到之前注释掉的 inet6 static 配置："
  for f in $files; do dim "  $f（标记注释，可无损恢复）"; done
  for f in $legacy; do dim "  $f.bak-ipv6 -> $f（旧版整文件备份，拷回会覆盖期间的修改）"; done
  if ! confirm "要现在恢复这些 static 段吗？"; then
    dim "  已跳过 —— 备份保留"
    IPV6_STATIC_DECLINED=1
    return 0
  fi
  for f in $files; do
    if _ipv6_uncomment_static "$f"; then
      ok "已恢复 static 段：$f"; IPV6_STATIC_RESTORED=1
    else
      warn "恢复失败：$f"
    fi
  done
  for f in $legacy; do
    if cp -p "$f.bak-ipv6" "$f" 2>/dev/null; then
      ok "已拷回：$f"; IPV6_STATIC_RESTORED=1
      rm -f "$f.bak-ipv6"
    else
      warn "拷回失败：$f —— 备份已保留"
    fi
  done
  return 0
}

_ipv6_restore() {
  _ipv6_cancel_rollback
  IPV6_STATIC_DECLINED=0
  local has_conf=0 has_svc=0 bak=/var/lib/vps-toolbox/ipv6-state.bak
  [ -f /etc/sysctl.d/99-disable-ipv6.conf ] && has_conf=1
  [ -f /etc/systemd/system/disable-ipv6.service ] && has_svc=1
  if [ "$has_conf" = 0 ] && [ "$has_svc" = 0 ]; then
    if _ipv6_is_disabled; then
      info "IPv6 当前是禁用的，但没有永久配置 —— 可能是临时禁用（重启即恢复）"
      if confirm "要现在立刻恢复到禁用前状态吗？"; then
        local snap=/var/lib/vps-toolbox/ipv6-runtime-snapshot diff=""
        if [ -f "$snap" ]; then
          _ipv6_restore_snapshot "$snap"
          diff="$(_ipv6_verify_snapshot "$snap")" || true
        else
          _ipv6_set all 0; _ipv6_set default 0; _ipv6_apply 0 >/dev/null 2>&1 || true
          _ipv6_is_enabled || diff="无快照且未完全启用"
        fi
        if [ -z "$diff" ]; then
          ok "已恢复到禁用前状态（各接口值与快照逐项一致）"
          IPV6_STATIC_RESTORED=0
          _ipv6_restore_static_baks
          _ipv6_cleanup_state
          _ipv6_restore_hint
        else
          warn "恢复后与快照仍有差异："
          printf '%s\n' "$diff" | sed 's/^/    /'
          dim "  快照已保留：$snap，可重试恢复"
        fi
      fi
    else
      dim "IPv6 本来就是启用的，无需操作"
      IPV6_STATIC_RESTORED=0
      _ipv6_restore_static_baks
      [ "${IPV6_STATIC_DECLINED:-0}" = 1 ] || _ipv6_cleanup_state
    fi
    return 0
  fi
  # 同名外国配置不直接删
  if [ "$has_conf" = 1 ] && ! grep -q '由 vps-toolbox 生成' /etc/sysctl.d/99-disable-ipv6.conf 2>/dev/null; then
    warn "/etc/sysctl.d/99-disable-ipv6.conf 不是本工具生成的"
    confirm_explicit "确认删除它并恢复到禁用前状态？" || { info "已取消"; return 0; }
  elif ! confirm "确认取消永久禁用并恢复到禁用前状态？"; then
    info "已取消"; return 0
  fi
  rm -f /etc/sysctl.d/99-disable-ipv6.conf
  [ -f /etc/sysctl.d/99-disable-ipv6.conf.bak-vpstoolbox ] && mv -f /etc/sysctl.d/99-disable-ipv6.conf.bak-vpstoolbox /etc/sysctl.d/99-disable-ipv6.conf
  _ipv6_remove_service
  # 按快照逐项写回原值（原来是 1 的恢复成 1）；无快照才退回全部启用
  local diff="" any_on=1
  if [ -f "$bak" ]; then
    _ipv6_restore_snapshot "$bak"
    diff="$(_ipv6_verify_snapshot "$bak")" || true
    # 快照里物理接口全是禁用时，原本就没有地址，不提示重启网络
    any_on=0
    local i v
    for i in $(_ipv6_ifs); do
      v="$(grep "^${i}=" "$bak" 2>/dev/null | head -1 | cut -d= -f2)"
      [ "$v" = "0" ] && any_on=1
    done
  else
    _ipv6_set all 0; _ipv6_set default 0
    _ipv6_apply 0 >/dev/null 2>&1 || true
    _ipv6_set lo 0
    _ipv6_is_enabled || diff="无快照且未完全启用"
  fi
  echo
  if [ -n "$diff" ]; then
    warn "恢复后与禁用前快照仍有差异："
    printf '%s\n' "$diff" | sed 's/^/    /'
    dim "  排查: grep -rn disable_ipv6 /etc/sysctl.conf /etc/sysctl.d/ 2>/dev/null"
    dim "  快照已保留：$bak"
    # 写回本工具永久配置并重新 enable，保证下次还能走恢复流程
    _ipv6_write_conf >/dev/null 2>&1 || true
    if _ipv6_write_service; then
      systemctl daemon-reload >/dev/null 2>&1 || true
      systemctl enable disable-ipv6.service >/dev/null 2>&1 || true
    fi
    dim "  已恢复本工具的永久配置，下次进菜单可重试恢复"
    return 1
  fi
  ok "已恢复到禁用前状态（文件与各接口值与快照逐项一致）"
  IPV6_STATIC_RESTORED=0
  _ipv6_restore_static_baks
  _ipv6_cleanup_state
  if [ "$any_on" = 1 ]; then
    _ipv6_restore_hint
  else
    dim "  禁用前物理接口本就是禁用状态，无地址属正常"
  fi
  return 0
}

act_ipv6() {
  local a
  step "IPv6 管理 —— 临时/永久禁用或恢复"
  info "适用场景：商家 IPv6 路由不通、只想走 IPv4、或排查双栈带来的连接问题"
  echo

  if [ ! -d /proc/sys/net/ipv6/conf ]; then
    warn "内核未启用 IPv6（无 /proc/sys/net/ipv6），无需禁用"
    return 0
  fi
  if [ -z "$(_ipv6_ifs)" ]; then
    warn "没有识别到物理接口，无法判断 IPv6 状态"
    return 0
  fi
  command -v ip >/dev/null 2>&1 || warn "缺少 ip 命令（iproute2），地址显示可能不准"
  # 状态不能用 all 判断：某些内核里 all=1 但 eth0 仍是 0
  if _ipv6_is_disabled; then
    printf '  当前状态: %s已禁用%s\n' "$RED" "$NC"
  else
    local badif="" anyoff=0 i
    for i in $(_ipv6_ifs); do
      if [ "$(_ipv6_get "$i")" = "1" ]; then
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
  mi 1 "临时禁用      ${DIM}sysctl -w，只改运行时，重启自动恢复${NC}" "$C2"
  mi 2 "永久禁用      ${DIM}写 /etc/sysctl.d/99-disable-ipv6.conf${NC}" "$C2"
  mi 3 "恢复到禁用前  ${DIM}按快照精确恢复文件与各接口值${NC}" "$C2"
  mi 0 "返回"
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
  run_remote "NodeQuality" "https://ba.sh/NodeQuality" bash
}

act_tcpquality() {
  step "TcpQuality —— TCP 质量测试"
  info "默认在临时 Debian rootfs 的 chroot 中运行"
  run_remote "TcpQuality" \
    "https://raw.githubusercontent.com/ningyvu/TcpQuality/main/runTcpQuality.sh?$(date +%s)" \
    bash
}

_iperf3_pidfile=/var/lib/vps-toolbox/iperf3.pid
_iperf3_own_pid() {
  local pid
  [ -f "$_iperf3_pidfile" ] || return 0
  pid="$(cat "$_iperf3_pidfile" 2>/dev/null)"
  case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  if [ -d "/proc/$pid" ] && grep -qa iperf3 "/proc/$pid/cmdline" 2>/dev/null; then
    printf '%s' "$pid"
  fi
}
_iperf3_listening_port() {  # $1=pid，输出其监听端口
  command -v ss >/dev/null 2>&1 || return 0
  ss -tlnp 2>/dev/null | awk -v pid="pid=$1," '
    index($0, pid) { n=split($4, a, ":"); print a[n]; exit }'
}
_iperf3_start() {
  local port="$1" pid i lp=""
  warn "iperf3 服务端无认证、监听所有接口，任何人都能连上来打满带宽；测完请及时停止"
  if ! confirm "确认在端口 $port 启动 iperf3 服务端？"; then warn "已取消"; return 0; fi
  mkdir -p /var/lib/vps-toolbox && chmod 700 /var/lib/vps-toolbox || return 1
  nohup iperf3 -s -p "$port" >/dev/null 2>&1 < /dev/null &
  pid=$!
  printf '%s' "$pid" > "$_iperf3_pidfile"
  for i in 1 2 3 4 5; do
    lp="$(_iperf3_listening_port "$pid")"
    [ "$lp" = "$port" ] && break
    [ -d "/proc/$pid" ] || break
    sleep 1
  done
  if [ "$lp" = "$port" ] && [ -n "$(_iperf3_own_pid)" ]; then
    ok "已启动（PID $pid，端口 $port）"
    dim "  防火墙放行: iptables -I INPUT -p tcp --dport $port -j ACCEPT"
    dim "  ⚠️ 云安全组也要放行 TCP $port"
    return 0
  fi
  err "启动失败 —— 端口 $port 可能被占用或 iperf3 退出"
  kill "$pid" 2>/dev/null || true
  rm -f "$_iperf3_pidfile"
  return 1
}
_iperf3_stop_own() {
  local pid i
  pid="$(_iperf3_own_pid)"
  [ -n "$pid" ] || { rm -f "$_iperf3_pidfile"; return 0; }
  kill "$pid" 2>/dev/null || return 1
  for i in 1 2 3 4 5; do [ -d "/proc/$pid" ] || break; sleep 1; done
  if [ -d "/proc/$pid" ]; then err "停止失败，PID $pid 还在"; return 1; fi
  rm -f "$_iperf3_pidfile"
  ok "已停止本工具启动的 iperf3（PID $pid），端口已释放"
  return 0
}
act_iperf3() {
  step "iperf3 服务端 —— 状态 / 启动 / 停止"
  info "需要测速时才启动，用完可以关掉（不占端口、不随开机启动）"
  echo
  if ! command -v iperf3 >/dev/null 2>&1 || ! command -v ss >/dev/null 2>&1; then
    warn "缺少 iperf3 或 ss（iproute2），需要先装包"
    if ! confirm "现在安装 iperf3 与 iproute2？"; then warn "已取消"; return 0; fi
    local pkgs=""
    command -v iperf3 >/dev/null 2>&1 || pkgs="$pkgs iperf3"
    command -v ss >/dev/null 2>&1 || pkgs="$pkgs iproute2"
    if command -v apt-get >/dev/null 2>&1; then
      DEBIAN_FRONTEND=noninteractive apt-get update -qq < /dev/null >/dev/null 2>&1 || warn "apt 索引更新失败，尝试继续"
      DEBIAN_FRONTEND=noninteractive apt-get install -y $pkgs < /dev/null || { err "安装失败"; return 1; }
    elif command -v dnf >/dev/null 2>&1; then dnf install -y $pkgs < /dev/null || { err "安装失败"; return 1; }
    elif command -v yum >/dev/null 2>&1; then yum install -y $pkgs < /dev/null || { err "安装失败"; return 1; }
    elif command -v apk >/dev/null 2>&1; then apk add --no-cache $pkgs < /dev/null || { err "安装失败"; return 1; }
    elif command -v pacman >/dev/null 2>&1; then
      warn "Arch 需全量升级后装包"; confirm "执行 pacman -Syu 并安装？" || return 0
      pacman -Syu --noconfirm $pkgs < /dev/null || { err "安装失败"; return 1; }
    else err "未识别的包管理器，请手动安装 iperf3 与 iproute2"; return 1; fi
    hash -r 2>/dev/null || true
    command -v iperf3 >/dev/null 2>&1 || { err "iperf3 仍未就位"; return 1; }
    # 包自带服务若被自动 enable，立刻 disable，避免留开机自启的未授权服务端
    if systemctl is-enabled iperf3.service >/dev/null 2>&1; then
      systemctl disable --now iperf3.service >/dev/null 2>&1 \
        && dim "  已 disable 包自带的 iperf3.service（不随开机启动）" \
        || warn "包自带 iperf3.service disable 失败，请手动检查"
    fi
    ok "已安装：$(iperf3 --version 2>&1 | head -1)"
  fi

  local a port myip own_pid curport unit_state unit_active unit_exists other
  while true; do
    own_pid="$(_iperf3_own_pid)"; curport=""
    [ -n "$own_pid" ] && curport="$(_iperf3_listening_port "$own_pid")"
    unit_state=""; unit_active=""; unit_exists=0
    if systemctl list-unit-files iperf3.service 2>/dev/null | grep -q '^iperf3\.service'; then
      unit_exists=1
      unit_state=$(systemctl is-enabled iperf3.service 2>/dev/null || echo unknown)
      unit_active=$(systemctl is-active iperf3.service 2>/dev/null || echo unknown)
    fi
    other="$(pgrep -x iperf3 2>/dev/null | grep -vx "${own_pid:-0}" | tr '
' ' ')"
    echo; hr
    if [ -n "$own_pid" ]; then
      ok "当前状态：本工具启动的 iperf3 【运行中】"
      printf '    PID  : %s
    端口 : %s
' "$own_pid" "${curport:-未知}"
    else
      warn "当前状态：本工具启动的 iperf3 【未运行】"
    fi
    [ -n "${other// }" ] && warn "另有非本工具管理的 iperf3 进程（PID: $other），本工具不会动它们"
    if [ "$unit_exists" = 1 ] && [ "$unit_active" = active ]; then
      warn "iperf3.service 正由 systemd 托管，选 2 可连同 disable 一起关掉"
    elif [ "$unit_state" = enabled ]; then
      warn "iperf3.service 处于 enabled（开机会自动启动），选 2 可 disable"
    fi
    hr; echo
    mi 1 "启动（可指定端口，默认 5201）" "$C4"
    mi 2 "停止（只停本工具启动的 + systemd 托管的）" "$C4"
    mi 3 "重启（换端口）" "$C4"
    mi 4 "显示测速命令" "$C4"
    mi 0 "返回"
    echo
    if ! ask "  请选择 [0-4]: " a; then return 0; fi
    case "${a:-0}" in
      1)
        if [ -n "$own_pid" ]; then warn "已经在运行（端口 ${curport:-?}）。要换端口请选 3。"; continue; fi
        if ! ask "  监听端口 [默认 5201]: " port; then return 0; fi
        port="${port:-5201}"
        case "$port" in *[!0-9]*) err "端口不合法：$port"; continue ;; esac
        port=$((10#$port))
        if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then err "端口不合法：$port"; continue; fi
        _iperf3_start "$port"
        ;;
      2)
        local did=0
        if [ "$unit_exists" = 1 ] && { [ "$unit_active" = active ] || [ "$unit_state" = enabled ]; }; then
          if systemctl disable --now iperf3.service >/dev/null 2>&1; then
            ok "已 disable 并停止 iperf3.service"; did=1
          else err "iperf3.service disable 失败"; fi
        fi
        if [ -n "$own_pid" ]; then _iperf3_stop_own && did=1; fi
        [ "$did" = 0 ] && dim "  本来就没在跑"
        ;;
      3)
        if [ -z "$own_pid" ]; then warn "当前没在运行，请选 1 启动"; continue; fi
        if ! ask "  新端口 [当前 ${curport:-5201}]: " port; then return 0; fi
        port="${port:-${curport:-5201}}"
        case "$port" in *[!0-9]*) err "端口不合法：$port"; continue ;; esac
        port=$((10#$port))
        if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then err "端口不合法：$port"; continue; fi
        _iperf3_stop_own && _iperf3_start "$port"
        ;;
      4)
        if [ -n "$own_pid" ]; then
          myip=""
          if [ "$HAVE_CURL" = 1 ]; then myip=$(curl -4 -fsS --proto '=https' --max-time 5 https://ifconfig.me 2>/dev/null)
          elif [ "$HAVE_WGET" = 1 ]; then myip=$(wget --no-config --https-only -q -4 -T 5 -t 1 -O - https://ifconfig.me 2>/dev/null); fi
          case "$myip" in *[!0-9.]*) myip="<本机IP>" ;; esac
          echo; info "在【另一台机器】上跑："
          dim "  iperf3 -c $myip -p ${curport:-5201} -t 30 -P 8 -R"
          dim "  iperf3 -c $myip -p ${curport:-5201} -t 30 -P 8"
        else warn "iperf3 没在运行，先选 1 启动"; fi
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
    armv7*|armhf) echo armhf ;;
    armv6*|armv5*|armel) echo armel ;;
    i386|i486|i586|i686) echo i386 ;;
    *) echo "" ;;
  esac
}

_speedtest_install() {
  local arch url tmp tgz rc member
  arch="$(_speedtest_arch)"
  [ -n "$arch" ] || { err "不支持的 CPU 架构：$(uname -m)"; return 1; }
  # 已有非本工具的二进制：先确认，不直接覆盖
  if [ -e /usr/local/bin/speedtest ] && [ ! -f /var/lib/vps-toolbox/speedtest.owned ]; then
    warn "/usr/local/bin/speedtest 已存在且不是本工具安装的"
    confirm_explicit "确认覆盖它？" || { warn "已取消"; return 0; }
  fi
  url="https://install.speedtest.net/app/cli/ookla-speedtest-1.2.0-linux-${arch}.tgz"
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/vpst-speedtest.$$.XXXXXX")" || { err "无法创建临时目录"; return 1; }
  _register_tmp "$tmp"
  tgz="$tmp/speedtest.tgz"
  step "下载 Ookla Speedtest CLI（$arch）"
  dim "$url"
  if ! fetch "$url" "$tgz"; then err "下载失败（网络不通 / 地址失效）"; rm -rf "$tmp"; return 1; fi
  if ! gzip -t "$tgz" 2>/dev/null; then
    err "下载内容不是有效的压缩包，拒绝安装"; rm -rf "$tmp"; return 1
  fi
  # 解压前查成员类型：只允许名为 speedtest 的普通文件，拒绝链接/设备/路径穿越
  member="$(tar -tvzf "$tgz" 2>/dev/null | awk '$NF=="speedtest" || $NF=="./speedtest" {print substr($1,1,1)}')"
  if [ "$member" != "-" ]; then
    err "压缩包内 speedtest 不是普通文件（类型 ${member:-缺失}），拒绝安装"
    rm -rf "$tmp"; return 1
  fi
  if ! tar -xzf "$tgz" -C "$tmp" speedtest 2>/dev/null || [ ! -f "$tmp/speedtest" ] || [ -L "$tmp/speedtest" ]; then
    err "解压失败（压缩包内没有 speedtest 二进制）"; rm -rf "$tmp"; return 1
  fi
  local sz; sz=$(wc -c < "$tmp/speedtest" 2>/dev/null || echo 0)
  if [ "${sz:-0}" -gt 20971520 ]; then err "二进制超过 20MB 上限，拒绝安装"; rm -rf "$tmp"; return 1; fi
  chmod 755 "$tmp/speedtest" || { rm -rf "$tmp"; return 1; }
  # 无官方哈希可 pin：明确警告并强确认后才执行 --version 检查
  warn "Ookla 未提供可核对的官方 SHA256，本工具无法做哈希校验；下一步将以 root 执行下载的二进制做版本检查"
  dim "  下载地址：$url"
  if command -v sha256sum >/dev/null 2>&1; then
    dim "  本次下载 SHA256：$(sha256sum "$tgz" | awk '{print $1}')"
  fi
  if ! confirm_explicit "确认信任该下载并继续安装？"; then
    warn "已取消，未执行下载的二进制"; rm -rf "$tmp"; return 0
  fi
  if ! timeout 10 "$tmp/speedtest" --version 2>&1 | grep -qi 'Speedtest by Ookla'; then
    err "内容校验失败：不是 Ookla 官方 CLI，拒绝安装"
    rm -rf "$tmp"; return 1
  fi
  step "安装到 /usr/local/bin/speedtest"
  local itmp
  itmp="$(mktemp /usr/local/bin/.speedtest.XXXXXX)" || { rm -rf "$tmp"; return 1; }
  cat "$tmp/speedtest" > "$itmp" && chmod 755 "$itmp" && mv -f "$itmp" /usr/local/bin/speedtest
  rc=$?
  [ "$rc" -ne 0 ] && rm -f "$itmp"
  rm -rf "$tmp"
  if [ "$rc" -ne 0 ] || [ ! -x /usr/local/bin/speedtest ]; then
    err "安装失败（可能需要 root 权限）"; return 1
  fi
  mkdir -p /var/lib/vps-toolbox && chmod 700 /var/lib/vps-toolbox
  sha256sum /usr/local/bin/speedtest 2>/dev/null | awk '{print $1}' > /var/lib/vps-toolbox/speedtest.owned
  ok "已安装：$(timeout 5 /usr/local/bin/speedtest --version 2>&1 | head -1)"
  dim "  不写 apt 源、不装依赖——卸载时清理二进制与运行产生的配置/缓存"
  return 0
}

_speedtest_region_csv() {
  local q="${1:-}" key csv cache url dir=/var/cache/vps-toolbox tmp
  case "$q" in
    SG|sg|Singapore|singapore|新加坡) key=SG ;;
    HK|hk|HongKong|hongkong|香港)      key=HK ;;
    JP|jp|Japan|japan|日本)            key=JP ;;
    TW|tw|Taiwan|taiwan|台湾)          key=TW ;;
    CN|cn|China|china|中国|大陆)        key=CN ;;
    *) key="$(printf '%s' "$q" | tr '[:lower:]' '[:upper:]' | tr -cd 'A-Z')" ;;
  esac
  [ -n "$key" ] || { err "地区不能为空" >&2; return 1; }
  mkdir -p "$dir" && chmod 700 "$dir" || { err "无法创建缓存目录 $dir" >&2; return 1; }
  cache="$dir/vpst-speedtest-${key}-$(date +%Y%m%d).csv"
  # 缓存命中也校验属主与格式，防投毒
  if [ -s "$cache" ] && [ ! -L "$cache" ] \
     && [ "$(stat -c %u "$cache" 2>/dev/null)" = "0" ] \
     && head -1 "$cache" | grep -qi '^id,'; then
    printf '%s
' "$cache"; return 0
  fi
  rm -f "$cache"
  url="https://raw.githubusercontent.com/spiritLHLS/speedtest.net-CN-ID/main/${key}.csv"
  step "下载 ${key} 地区节点列表" >&2
  dim "$url" >&2
  tmp="$(mktemp "$dir/.csv.XXXXXX")" || return 1
  if ! fetch "$url" "$tmp"; then
    err "节点列表下载失败：地区代码 $key 可能不存在（支持 SG/HK/JP/TW/CN）" >&2
    rm -f "$tmp"; return 1
  fi
  if ! head -1 "$tmp" | grep -qi '^id,'; then
    err "节点列表格式异常，拒绝使用" >&2; rm -f "$tmp"; return 1
  fi
  chmod 600 "$tmp" && mv -f "$tmp" "$cache" || { rm -f "$tmp"; return 1; }
  printf '%s
' "$cache"
  return 0
}

_speedtest_pick_region() {
  local csv q
  if ! ask "  输入地区（SG新加坡/HK香港/JP日本/TW台湾/CN中国大陆，回车默认 SG）: " q; then return 0; fi
  q="${q:-SG}"
  csv="$(_speedtest_region_csv "$q")" || return 0

  echo
  info "节点列表（ID  城市  运营商）—— 输入数字 ID 测速，直接回车取消："
  hr
  # CSV: id,country_code,country,city,ip,host,port,supplier
  awk -F',' 'NR>1 && $1 ~ /^[0-9]+$/ {gsub(/[[:cntrl:]]/, "", $4); gsub(/[[:cntrl:]]/, "", $8); printf "  %-8s %-22s %s\n", $1, $4, $8}' "$csv"
  hr
  local id
  if ! ask "  粘贴要用的服务器 ID（回车取消）: " id; then return 0; fi
  case "$id" in ''|*[!0-9]*) dim "  已取消或 ID 不合法"; return 0 ;; esac
  if ! awk -F',' -v i="$id" 'NR>1 && $1""==i"" {f=1} END{exit !f}' "$csv"; then
    err "ID $id 不在 $q 节点列表里，请从上面复制"; return 0
  fi
  SPEEDTEST_PICKED_ID="$id"
  return 0
}

act_speedtest() {
  step "Speedtest 测速 —— Ookla 官方 CLI"
  info "测下载 / 上传 / 延迟 / 丢包，走 Speedtest 全球服务器网络"
  echo

  local b a sid format ver_cache=""
  # 许可确认：首次测速前明确询问，不再静默自动接受
  _speedtest_license_ok() {
    [ -f /var/lib/vps-toolbox/speedtest-license-accepted ] && return 0
    warn "Speedtest 会把你的 IP 等信息发给 Ookla，并要求接受其许可与隐私条款"
    if confirm "接受 Ookla 许可与 GDPR 条款并继续？"; then
      mkdir -p /var/lib/vps-toolbox && : > /var/lib/vps-toolbox/speedtest-license-accepted
      return 0
    fi
    warn "已取消"
    return 1
  }
  _speedtest_run() {
    _speedtest_license_ok || return 0
    if [ "$HAVE_TTY" = 1 ]; then
      timeout 180 /usr/local/bin/speedtest --accept-license --accept-gdpr "$@" < /dev/tty 2>&1
    else
      timeout 180 /usr/local/bin/speedtest --accept-license --accept-gdpr "$@" < /dev/null 2>&1
    fi
  }
  while true; do
    echo
    hr
    if [ -x /usr/local/bin/speedtest ]; then
      ok "当前状态：已安装"
      [ -z "$ver_cache" ] && ver_cache="$(timeout 5 /usr/local/bin/speedtest --version 2>&1 | head -1)"
      dim "  $ver_cache"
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
    mi 1 "安装 / 更新 Speedtest CLI" "$C4"
    mi 2 "开始测速（自动选最近服务器）" "$C4"
    mi 3 "指定服务器测速（输入 ID，或列出 Ookla 附近节点）" "$C4"
    mi 4 "列出 Ookla 附近服务器（按 IP 定位，可能不准）" "$C4"
    mi 5 "按国家/地区选节点 ★ 推荐（IP 定位不准时用）" "$C4"
    mi 6 "卸载（清二进制 + 许可配置 + 地区节点缓存）" "$C4"
    mi 0 "返回"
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
            _speedtest_run --servers || true
            echo
            if ! ask "  复制上面的 ID 粘贴到这里（直接回车取消）: " sid; then continue; fi
            [ -z "$sid" ] && continue
          fi
        fi
        echo
        info "开始测速，约需 30-40 秒 ..."
        echo
        if [ "$a" = 3 ] && [ -n "$sid" ]; then
          case "$sid" in *[!0-9]*) err "服务器 ID 必须是纯数字"; continue ;; esac
          _speedtest_run --server-id="$sid"
        else
          _speedtest_run
        fi
        ;;
      4)
        if [ ! -x /usr/local/bin/speedtest ]; then
          warn "还没安装本工具管理的 Speedtest，请先选 1"
          continue
        fi
        info "列出附近服务器 ..."
        _speedtest_run --servers || true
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
          _speedtest_run --server-id="$SPEEDTEST_PICKED_ID"
        fi
        ;;
      6)
        if ! confirm_explicit "确认删除 Speedtest（二进制 + 许可配置 + 地区节点缓存）？"; then
          dim "  已取消"; continue
        fi
        if [ -e /usr/local/bin/speedtest ] && [ ! -f /var/lib/vps-toolbox/speedtest.owned ]; then
          warn "/usr/local/bin/speedtest 不是本工具安装的"
          confirm_explicit "仍要删除它？" || { dim "  已取消"; continue; }
        fi
        local left=0
        rm -f /usr/local/bin/speedtest || left=1
        rm -f "${_SSH_ROOT_HOME}/.config/ookla/speedtest-cli.json" "/root/.config/ookla/speedtest-cli.json" \
              "${XDG_CONFIG_HOME:-${_SSH_ROOT_HOME}/.config}/ookla/speedtest-cli.json" || left=1
        rmdir "${_SSH_ROOT_HOME}/.config/ookla" /root/.config/ookla 2>/dev/null || true
        rm -f /var/cache/vps-toolbox/vpst-speedtest-*.csv "${TMPDIR:-/tmp}"/vpst-speedtest-*.csv \
              /var/lib/vps-toolbox/speedtest.owned /var/lib/vps-toolbox/speedtest-license-accepted || left=1
        ver_cache=""
        # 残留自检覆盖全部清理目标
        [ -e /usr/local/bin/speedtest ] && left=1
        [ -e "${_SSH_ROOT_HOME}/.config/ookla/speedtest-cli.json" ] && left=1
        [ -e /root/.config/ookla/speedtest-cli.json ] && left=1
        ls /var/cache/vps-toolbox/vpst-speedtest-*.csv >/dev/null 2>&1 && left=1
        ls "${TMPDIR:-/tmp}"/vpst-speedtest-*.csv >/dev/null 2>&1 && left=1
        if [ "$left" -eq 0 ]; then
          ok "已卸载，残留自检：干净"
          command -v speedtest >/dev/null 2>&1 && warn "系统里还有其它来源的 speedtest：$(command -v speedtest)（未动它）"
        else
          err "卸载不完全，仍有残留，请手动检查 /usr/local/bin/speedtest 与 ookla 配置"
        fi
        ;;
      *) return 0 ;;
    esac
  done
}


act_docker() {
  step "Docker 安装 —— 容器化应用的前置依赖"
  if command -v docker >/dev/null 2>&1; then
    ok "Docker 已安装：$(docker --version 2>/dev/null)"
    docker compose version 2>/dev/null | sed 's/^/    /' || true
    docker info --format '    数据目录: {{.DockerRootDir}}   存储驱动: {{.Driver}}' 2>/dev/null || true
    printf '    服务状态: %s\n' "$(systemctl is-active docker 2>/dev/null || echo unknown)"
    local cnt
    cnt=$(docker ps -q 2>/dev/null | wc -l)
    printf '    运行中容器: %s 个\n' "${cnt:-0}"
    echo
    dim "  已安装，跳过安装（重装会重启 docker 守护进程，把所有容器停掉）"
    dim "  真要重装：先下载到本地检查再执行，不要直接管道给 sh"
    dim "    f=$(mktemp /tmp/get-docker.XXXXXX.sh) && curl -fsSL -o $f $DOCKER_GET_URL && sh $f"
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
  if ! confirm_explicit "确认安装 Docker？"; then warn "已取消"; return 0; fi

  # 走 run_remote：落盘 + 非空 + HTML 检查，不再裸下载执行。
  # 上游 get-docker.sh 标志行已对照源码核对（Docker Engine for Linux installation script.，2026-11-19），REMOTE_MARKERS 里已加。
  step "执行安装（约 1-3 分钟）"
  local rc=0
  run_remote "get-docker.sh" "$DOCKER_GET_URL" sh || rc=$?

  echo
  if [ "$rc" -ne 0 ]; then
    err "Docker 安装脚本失败（退出码 $rc）"
    command -v docker >/dev/null 2>&1 && warn "docker 命令已落盘但安装未完成（守护进程/compose 可能没装好）"
    return "$rc"
  fi
  if command -v docker >/dev/null 2>&1; then
    ok "$(docker --version 2>/dev/null)"
    printf '  服务状态: %s\n' "$(systemctl is-active docker 2>/dev/null || echo unknown)"
    docker compose version 2>/dev/null | sed 's/^/  /' || dim "  (compose 插件可能需单独装)"
    if [ -z "$(docker ps -q 2>/dev/null)" ] && ! docker info >/dev/null 2>&1; then
      warn "docker 命令在但守护进程没起来，试：systemctl enable --now docker"
    fi
  else
    err "安装失败（退出码 $rc）"
    dim "  排查：确认能访问 download.docker.com，或手动下载检查后执行"
    dim "    f=$(mktemp /tmp/get-docker.XXXXXX.sh) && curl -fsSL -o $f $DOCKER_GET_URL && sh $f"
    return 1
  fi
}


act_miaomiaowux() {
  step "妙妙屋X 主控安装 —— 一键安装脚本"
  info "仓库：https://github.com/iluobei/miaomiaowuX"
  echo
  dim "  安装主控（Master），默认端口 12889；装完按脚本输出访问面板"
  dim "  要求: Debian/Ubuntu、RHEL 系或 Alpine + root；需要能访问 github.com"
  echo
  if ! confirm_explicit "确认执行妙妙屋X 主控安装？"; then warn "已取消"; return 0; fi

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
  if ! confirm_explicit "确认执行 DStatus 面板安装？"; then warn "已取消"; return 0; fi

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
  info "CPU     : $(nproc 2>/dev/null || echo 未知) 核   负载: $(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)"
  if command -v free >/dev/null 2>&1; then
    info "内存    : $(free -m | awk '/^Mem:/{printf "%dMB 总 / %dMB 可用", $2, $7}')"
    info "Swap    : $(free -m | awk '/^Swap:/{printf "%dMB 总 / %dMB 已用", $2, $3}')"
  else
    info "内存    : 工具缺失（free），无法显示"
  fi
  info "磁盘 /  : $(df -hP / | awk 'NR==2{printf "%s 总 / %s 已用 (%s)", $2, $3, $5}')"
  info "时区    : $(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo 未知)"
  info "当前时间: $(date '+%Y-%m-%d %H:%M:%S %Z')"
  info "运行时长: $(uptime -p 2>/dev/null || uptime)"
  hr
  info "网络地址:"
  local v4 v6 p4 p6 gw4 gw6 vfilter
  # 过滤掉 docker / 网桥 / 容器 等虚拟网卡，只留真实对外网卡
  vfilter='^(docker|br-|br0|veth|virbr|vmbr|cni|flannel|cali|kube|podman|lxc|wg|tun|tap|tailscale|zt)'
  v4=$(ip -4 -o addr show scope global 2>/dev/null | awk -v re="$vfilter" '$2 !~ re {print $4}' | tr '\n' ' ' | sed 's/ $//')
  v6=$(ip -6 -o addr show scope global 2>/dev/null | awk -v re="$vfilter" '$2 !~ re {print $4}' | tr '\n' ' ' | sed 's/ $//')
  gw4=$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="via"){print $(i+1); exit}}')
  gw6=$(ip -6 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="via"){print $(i+1); exit}}')
  command -v ip >/dev/null 2>&1 || dim "  缺少 ip 命令（iproute2），本地地址/网关无法显示"
  printf '  %s本地 IPv4%s : %s\n' "$DIM" "$NC" "${v4:-无}"
  printf '  %s本地 IPv6%s : %s\n' "$DIM" "$NC" "${v6:-无}"
  printf '  %s默认网关%s : IPv4 %s   IPv6 %s\n' "$DIM" "$NC" "${gw4:-无}" "${gw6:-无}"
  # 出口 IP：best effort，各 5 秒超时，拿不到就写"取不到"
  if command -v curl >/dev/null 2>&1; then
    p4=$(curl -4 -fsS --proto '=https' --max-time 5 https://ifconfig.me 2>/dev/null)
    p6=$(curl -6 -fsS --proto '=https' --max-time 5 https://ifconfig.me 2>/dev/null)
  elif command -v wget >/dev/null 2>&1; then
    p4=$(wget --no-config --https-only -q -4 -T 5 -t 1 -O - https://ifconfig.me 2>/dev/null)
    p6=$(wget --no-config --https-only -q -6 -T 5 -t 1 -O - https://ifconfig.me 2>/dev/null)
  fi
  case "${p4:-}" in *[!0-9.]*) p4="" ;; esac
  case "${p6:-}" in *[!0-9a-fA-F:]*) p6="" ;; esac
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
  if command -v journalctl >/dev/null 2>&1; then
    info "journald: $(journalctl --disk-usage 2>/dev/null | grep -oE '[0-9.]+[KMG]' | head -1)"
  else
    info "journald: 工具缺失"
  fi
  hr
  info "监听端口:"
  if command -v ss >/dev/null 2>&1; then
    ss -tlnp 2>/dev/null | awk 'NR>1 && NR<=15{split($4,a,":"); printf "    %-8s %s\n", a[length(a)], $6}'
  else
    dim "    工具缺失（ss/iproute2）"
  fi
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
    docker ps -a --format '    {{.Names}}: {{.Status}} ({{.Image}})' 2>/dev/null | awk 'NR<=10' 
  else
    dim "Docker: 未安装"
  fi
}

act_reinstall() {
  local url="https://raw.githubusercontent.com/bin456789/reinstall/main/reinstall.sh" tmp
  step "重装系统 —— bin456789/reinstall  (13.5k star)"
  printf '  %s%s⚠  此操作会清空整台机器的所有数据  ⚠%s\n' "$RED" "$BOLD" "$NC"
  warn "重装期间机器完全离线，请先确认服务商控制台 / VNC / 救援模式可用"
  warn "确认无误后再继续，重装失败可能只能让服务商救援"
  if [ "$HAVE_TTY" != 1 ]; then
    err "无 tty，无法交互重装；请用 ssh -t 登录后重试"
    return 1
  fi
  if ! confirm_explicit "确认下载重装脚本并进入交互终端？"; then
    warn "已取消"; return 0
  fi
  # mktemp 随机路径 + 700，防预置软链/校验后被改写
  tmp="$(mktemp /tmp/reinstall.XXXXXX.sh)" || { err "无法创建临时文件"; return 1; }
  chmod 700 "$tmp" || { rm -f "$tmp"; return 1; }
  step "下载 reinstall.sh 到 $tmp"
  if ! fetch "$url?$(date +%s)" "$tmp"; then
    err "下载失败"; rm -f "$tmp"; return 1
  fi
  if [ ! -s "$tmp" ] || ! grep -qF -- '### BEGIN reinstall.sh ###' "$tmp" \
     || ! sh -n "$tmp" 2>/dev/null; then
    err "下载内容不是 reinstall.sh 或语法不通过，拒绝交付"; rm -f "$tmp"; return 1
  fi
  ok "已下载 $(wc -c < "$tmp") 字节  ->  $tmp"
  echo; hr
  printf '  %s终端已交给你，自己敲命令。%s\n' "$BOLD" "$NC"
  printf '  例： %ssh %s debian 12%s\n' "$YELLOW" "$tmp" "$NC"
  dim "  系统版本、用户名、密码、SSH 端口、公钥都由 reinstall.sh 自己问你"
  dim "  敲 exit 回到工具箱菜单；脚本文件保留在 $tmp（700，仅 root），用完请手动删除"
  hr; echo
  bash -i < /dev/tty
}

_clean_qc_alias() {
  local quiet="${1:-}" rc home="${HOME:-/root}" tmp bak
  [ -n "$home" ] || home="/root"
  for rc in "$home/.bashrc" "$home/.zshrc" "$home/.bash_profile" "$home/.profile" \
            "$home/.config/fish/config.fish"; do
    [ -f "$rc" ] || continue
    # 只删指向本工具的 qc 别名（值含 vps-toolbox 或 /usr/local/bin/qc），不动用户自己的
    grep -qE "^[[:space:]]*alias[[:space:]]+${CMD_NAME}=.*(vps-toolbox|/usr/local/bin/${CMD_NAME})" "$rc" 2>/dev/null || continue
    bak="$rc.bak-$(date +%Y%m%d-%H%M%S)-$$"
    if ! cp -a "$rc" "$bak" 2>/dev/null; then
      warn "备份 $rc 失败，未删除其中别名"
      continue
    fi
    tmp="$(mktemp "$(dirname "$rc")/.rc-clean.XXXXXX")" || { warn "无法清理 $rc"; continue; }
    grep -vE "^[[:space:]]*alias[[:space:]]+${CMD_NAME}=.*(vps-toolbox|/usr/local/bin/${CMD_NAME})" "$rc" > "$tmp" || true
    # cat 写回跟随软链，不拆 dotfiles 链接
    if cat "$tmp" > "$rc" 2>/dev/null; then
      if [ "$quiet" = "quiet" ]; then info "已清理 $rc 中的别名（备份 $bak）"
      else warn "已从 $rc 中移除旧的 ${CMD_NAME} 别名（备份 $bak）"; fi
    else
      warn "清理 $rc 失败（备份在 $bak）"
    fi
    rm -f "$tmp"
  done
  return 0
}
# 校验候选 qc 脚本：shebang + marker + 语法 + 尾部分发完整性，输出版本号
_qc_candidate_version() {
  local f="$1"
  [ -s "$f" ] || return 1
  head -n1 "$f" 2>/dev/null | grep -q '^#!' || return 1
  grep -qF -- 'CMD_NAME="qc"' "$f" || return 1
  grep -qF -- 'act_install_self' "$f" || return 1
  bash -n "$f" 2>/dev/null || return 1
  sed -n 's/^VERSION="\([0-9.]*\)".*/\1/p' "$f" | head -1
}

act_install_self() {
  step "安装 ${CMD_NAME} 快捷命令"
  info "安装位置: $INSTALL_PATH"
  info "装好后在任意 shell（bash / zsh / fish 均可）直接输入 ${BOLD}${CMD_NAME}${NC} 即可打开本菜单"
  echo
  mkdir -p /usr/local/bin || { err "无法创建 /usr/local/bin"; return 1; }
  if [ -d "$INSTALL_PATH" ]; then err "$INSTALL_PATH 是目录，拒绝安装"; return 1; fi
  if [ -e "$INSTALL_PATH" ] && ! grep -qF -- 'CMD_NAME="qc"' "$INSTALL_PATH" 2>/dev/null; then
    warn "$INSTALL_PATH 已存在且不是本工具的 qc"
    confirm_explicit "确认覆盖它？" || { warn "已取消"; return 0; }
  fi
  local src=""
  case "$0" in
    */*)
      if [ -f "$0" ] && [ -r "$0" ] && head -n1 "$0" 2>/dev/null | grep -q '^#!'; then
        src="$(readlink -f "$0" 2>/dev/null || printf '%s' "$0")"
        if [ "$src" -ef "$INSTALL_PATH" ] 2>/dev/null; then
          src=""
          info "当前从已安装的 ${CMD_NAME} 运行，正在从网络拉取最新版更新"
        else
          info "来源: 当前文件  $src"
        fi
      fi ;;
  esac
  [ -z "$src" ] && info "从网络下载最新版"
  # 候选先落同目录临时文件，全部校验通过后 rename 原子替换，失败保留旧版
  local tmp ver=""
  tmp="$(mktemp /usr/local/bin/.qc.XXXXXX)" || { err "无法创建临时文件"; return 1; }
  _register_tmp "$tmp"
  if [ -n "$src" ]; then
    cp -f "$src" "$tmp" || { err "复制失败"; rm -f "$tmp"; return 1; }
    ver="$(_qc_candidate_version "$tmp")" || { err "当前文件不是完整的 vps-toolbox 脚本，拒绝安装"; rm -f "$tmp"; return 1; }
  else
    local u got=0
    for u in "${SELF_URLS[@]}"; do
      dim "  尝试 $u"
      if fetch "$u" "$tmp" 2>/dev/null && ver="$(_qc_candidate_version "$tmp")"; then
        ok "  这个源可用（版本 ${ver:-未知}）"; got=1; break
      fi
      dim "  不可用，换下一个"
    done
    if [ "$got" != 1 ]; then
      rm -f "$tmp"; err "所有下载源都失败或内容校验不通过"
      [ -f "$INSTALL_PATH" ] && warn "已保留原有的 $INSTALL_PATH，未做改动"
      return 1
    fi
  fi
  # 版本比较：拒绝静默降级
  if [ -n "$ver" ] && [ "$(printf '%s\n%s\n' "$ver" "$VERSION" | sort -V | head -1)" != "$VERSION" ]; then
    warn "候选版本 $ver 低于当前运行版本 $VERSION"
    if ! confirm_explicit "确认降级安装 $ver？"; then
      warn "已取消，保留现有安装"; rm -f "$tmp"; return 0
    fi
  fi
  chmod 755 "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$INSTALL_PATH" || { err "写入 $INSTALL_PATH 失败"; rm -f "$tmp"; return 1; }
  hash -r 2>/dev/null || true
  ok "已安装：$INSTALL_PATH  ($(wc -c < "$INSTALL_PATH") 字节，版本 ${ver:-$VERSION})"
  _clean_qc_alias
  echo
  if [ "$(command -v "$CMD_NAME" 2>/dev/null)" = "$INSTALL_PATH" ]; then
    ok "验证通过：$INSTALL_PATH"
    info "现在直接输入 ${BOLD}${CMD_NAME}${NC} 就能打开菜单"
  elif command -v "$CMD_NAME" >/dev/null 2>&1; then
    warn "PATH 中更靠前的 $CMD_NAME 是 $(command -v "$CMD_NAME")，敲 $CMD_NAME 跑的不是刚装的这个"
  else
    warn "已安装，但当前 PATH 里找不到 /usr/local/bin，请检查 PATH"
  fi
  return 0
}

act_uninstall_self() {
  step "卸载 ${CMD_NAME} 快捷命令"
  if [ -d "$INSTALL_PATH" ]; then
    err "$INSTALL_PATH 是目录，未删除"; return 1
  fi
  if [ -e "$INSTALL_PATH" ]; then
    if ! grep -qF -- 'CMD_NAME="qc"' "$INSTALL_PATH" 2>/dev/null; then
      warn "$INSTALL_PATH 不是本工具的 qc"
      confirm_explicit "确认删除它？" || { warn "已取消"; return 0; }
    else
      confirm "确认卸载 $CMD_NAME？" || { warn "已取消"; return 0; }
    fi
    rm -f "$INSTALL_PATH" || { err "删除 $INSTALL_PATH 失败"; return 1; }
    [ -e "$INSTALL_PATH" ] && { err "删除 $INSTALL_PATH 失败"; return 1; }
    ok "已删除 $INSTALL_PATH"
  else
    info "$INSTALL_PATH 不存在"
  fi
  _clean_qc_alias quiet
  return 0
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
  mi 1 "安装 / 更新为最新版" "$C5"
  mi 2 "卸载" "$C5"
  mi 0 "返回"
  echo
  if ! ask "  请选择 [0-2]: " a; then return 0; fi
  case "${a:-0}" in
    1) act_install_self ;;
    2) act_uninstall_self ;;
    0|'') return 0 ;;
    *) err "无效选项：$a"; return 0 ;;
  esac
}

# ================================================================ 菜单

# 标题下渐变线：真彩色逐格插值（天蓝→紫），否则三段色
_gradient_line() {
  local w="$1" i r g b out=''
  if [ "${TRUECOLOR:-0}" = 1 ] && [ -n "$NC" ]; then
    for ((i=0;i<w;i++)); do
      r=$(( 56 + (167-56)*i/w )); g=$(( 189 + (139-189)*i/w )); b=$(( 248 + (250-248)*i/w ))
      out+="$(printf '\033[38;2;%d;%d;%dm─' "$r" "$g" "$b")"
    done
    printf '%s%s' "$out" "$NC"
  else
    local a=$((w/3)) b2=$((w/3))
    printf '%s%s%s%s%s%s%s' "$C1" "$(_line "$a")" "$C2" "$(_line "$b2")" "$C5" "$(_line $((w-a-b2)))" "$NC"
  fi
}

# 居中打印一行：_center 显示宽度 文本（已含颜色码）
_center() {
  local w; w="$(term_cols)"; [ "$w" -gt 64 ] && w=64
  local pad=$(( (w - $1) / 2 )); [ "$pad" -lt 2 ] && pad=2
  printf '%*s%s\n' "$pad" '' "$2"
}

banner() {
  [ "$HAVE_TTY" = 1 ] && clear 2>/dev/null || true
  local cols w; cols="$(term_cols)"; w="$cols"; [ "$w" -gt 64 ] && w=64
  echo
  _center 19 "${C1}◆${NC} ${TITLE_C}${BOLD}VPS 工具箱${NC} ${MUTED}v${VERSION}${NC}"
  _center 32 "${MUTED}基础 · 调优 · 安全 · 面板 · 测评${NC}"
  printf '  %s\n' "$(_gradient_line $((w-4)))"
  # 系统名缩短：Debian 13 / Ubuntu 24.04，拿不到就用 PRETTY_NAME
  local os_name
  os_name="$( (. /etc/os-release 2>/dev/null
    if [ -n "${ID:-}" ] && [ -n "${VERSION_ID:-}" ]; then
      printf '%s %s' "$(printf '%s' "$ID" | sed 's/^./\U&/')" "$VERSION_ID"
    else printf '%s' "${PRETTY_NAME:-未知系统}"; fi) )"
  local qc_state
  if [ -f "$INSTALL_PATH" ]; then
    qc_state="${GREEN}●${NC} ${CMD_NAME} 已安装"
  else
    qc_state="${MUTED}○ ${CMD_NAME} 未安装（选 16 安装）${NC}"
  fi
  local host kern
  host="$(hostname)"; kern="$(uname -r | sed 's/[-+].*//')"
  # 显示宽度按组件算（主机名/系统/内核为 ASCII，qc 状态宽度固定），
  # 不依赖 locale：C locale 下 ${#var} 数的是字节，逐字算宽度会算错
  local qc_w=11
  [ -f "$INSTALL_PATH" ] || qc_w=25
  local iw=$(( $(printf %s "$host" | wc -c) + 3 + $(printf %s "$os_name" | wc -c) \
             + 3 + $(printf %s "$kern" | wc -c) + 3 + qc_w ))
  if [ "$iw" -le $((cols-4)) ]; then
    _center "$iw" "${MUTED}${host} · ${os_name} · ${kern} ·${NC} ${qc_state}"
  else
    printf '  %s%s · %s · %s%s\n' "$MUTED" "$host" "$os_name" "$kern" "$NC"
    printf '  %s\n' "$qc_state"
  fi
}

# 主菜单条目对：宽屏双列（左列补空格对齐到 28 格），窄屏单列
# _pair 颜色 编号 名称 名称宽度 [编号2 名称2]；名称宽度手工标注，避开 locale 差异
_pair() {
  local color="$1" n1="$2" t1="$3" w1="$4" n2="${5:-}" t2="${6:-}"
  local cols; cols="$(term_cols)"
  if [ "$cols" -ge 64 ] && [ -n "$n2" ]; then
    local pad=$((28 - 6 - w1)); [ "$pad" -lt 2 ] && pad=2
    if [ "$n1" = "17" ]; then
      printf '  %s%s%2s%s  %s%s%s%*s%s%s%2s%s  %s%s%s\n' \
        "$RED" "$BOLD" "$n1" "$NC" "$RED" "$t1" "$NC" "$pad" '' \
        "$MUTED" "$BOLD" "$n2" "$NC" "$MUTED" "$t2" "$NC"
    else
      printf '  %s%s%2s%s  %s%*s%s%s%2s%s  %s\n' \
        "$color" "$BOLD" "$n1" "$NC" "$t1" "$pad" '' \
        "$color" "$BOLD" "$n2" "$NC" "$t2"
    fi
  else
    if [ "$n1" = "17" ]; then
      printf '  %s%s%2s%s  %s%s%s\n' "$RED" "$BOLD" "$n1" "$NC" "$RED" "$t1" "$NC"
    else
      printf '  %s%s%2s%s  %s\n' "$color" "$BOLD" "$n1" "$NC" "$t1"
    fi
    if [ -n "$n2" ]; then
      if [ "$n2" = "0" ]; then
        printf '  %s%s%2s%s  %s%s%s\n' "$MUTED" "$BOLD" "$n2" "$NC" "$MUTED" "$t2" "$NC"
      else
        printf '  %s%s%2s%s  %s\n' "$color" "$BOLD" "$n2" "$NC" "$t2"
      fi
    fi
  fi
}

menu() {
  grp "基础与调优" "$C1" 10
  _pair "$C1" 1 "一键基础初始化" 14 2 "BBR v3 优化脚本"
  _pair "$C1" 3 "BBRv3 内核" 10 4 "TCP 调优"
  grp "安全与网络" "$C2" 10
  _pair "$C2" 5 "SSH 加固" 8 6 "IPv6 管理"
  grp "面板与代理" "$C3" 10
  _pair "$C3" 7 "Docker 安装" 11 8 "DStatus 面板安装"
  _pair "$C3" 9 "妙妙屋X 安装" 12 10 "Komari Lite"
  grp "测评" "$C4" 4
  _pair "$C4" 11 "NodeQuality" 11 12 "TcpQuality"
  _pair "$C4" 13 "iperf3 服务端" 13 14 "Speedtest 测速"
  grp "系统" "$C5" 4
  _pair "$C5" 15 "系统状态汇总" 12 16 "qc 快捷命令"
  _pair "$C5" 17 "重装系统 DD ⚠" 13 0 "退出"
  echo
  hr
}

main() {
  local choice
  while true; do
    banner
    menu
    if ! ask "  ${C1}❯${NC} ${BOLD}请输入选项${NC} ${MUTED}[0-17]${NC} " choice; then
      if [ "${_INTERRUPTED:-0}" = 1 ]; then printf '\n  %s已中断，退出%s\n\n' "$CYAN" "$NC"; exit 130; fi
      printf '\n  %s输入结束，退出%s\n\n' "$CYAN" "$NC"; exit 0
    fi
    # 容忍前导零输入如 01
    case "$choice" in ''|*[!0-9]*) ;; *) choice=$((10#$choice)) ;; esac
    case "${choice:-}" in
      1)  act_bootstrap ;;
      2)  act_net_tune ;;
      3)  act_bbrv3 ;;
      4)  act_tcpfit ;;
      5)  act_keysh ;;
      6)  act_ipv6 ;;
      7)  act_docker ;;
      8)  act_dstatus ;;
      9)  act_miaomiaowux ;;
      10) act_lite ;;
      11) act_nodequality ;;
      12) act_tcpquality ;;
      13) act_iperf3 ;;
      14) act_speedtest ;;
      15) act_status ;;
      16) act_qc_menu ;;
      17) act_reinstall ;;

      0|q|Q|quit|exit) printf '\n  %s再见%s\n\n' "$CYAN" "$NC"; exit 0 ;;
      "") continue ;;
      *)  err "无效选项" ;;
    esac
    if [ "${_INTERRUPTED:-0}" = 1 ]; then
      _INTERRUPTED=0
      printf '\n  %s已中断，退出%s\n\n' "$CYAN" "$NC"
      exit 130
    fi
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
  lite          Komari Lite Agent
  nodequality   NodeQuality 测评
  tcpquality    TcpQuality 测试
  iperf3        iperf3 服务端（状态 / 启动 / 停止，用完可关）
  speedtest     Speedtest 测速（Ookla 官方 CLI，安装/测速/卸载）
  warp          WARP (warp-go) —— 给纯 IPv6 机器加 IPv4 出口
  ipv6          IPv6 管理 —— 临时/永久禁用或恢复
  mmwx          妙妙屋X 主控安装（一键安装脚本）
  docker        安装 Docker（官方脚本）
  qc            安装/卸载 qc 快捷命令
  dstatus       DStatus 面板安装（Docker 版，端口 5555）
  install       安装 qc 快捷命令，装完自动进入菜单
  uninstall     卸载 qc 快捷命令
  reinstall     重装系统 (会清空机器)
  help          显示本帮助
  --version     显示版本
USAGE
}

# help / --version / status 非 root 可用；其余先过 root 检查
case "${1:-}" in
  -h|--help|help) usage; exit 0 ;;
  --version|-V|version) printf 'vps-toolbox %s\n' "$VERSION"; exit 0 ;;
esac
if [ "${1:-}" != "status" ]; then
  _require_root "$@"
fi
# 多余参数检查（key-init 自行解析参数除外）
case "${1:-}" in
  key-init|ssh-init) ;;
  *)
    if [ "$#" -gt 1 ]; then
      printf '%s\n' "多余参数: ${*:2}（命令 ${1:-menu} 不接受额外参数）" >&2
      usage >&2
      exit 1
    fi ;;
esac

case "${1:-}" in
  ""|-m|--menu|menu)      main ;;
  status)                 act_status ;;
  bootstrap|init)         act_bootstrap ;;
  tunenet|bbr)            act_net_tune ;;
  tcpfit)                 act_tcpfit ;;
  bbrv3|bbr3|kernel)      act_bbrv3 ;;
  key|key.sh)             act_keysh ;;
  key-init|ssh-init)      shift; act_key_init "$@" ;;
  lite|komari)            act_lite ;;
  nodequality|nq)         act_nodequality ;;
  tcpquality|tq)          act_tcpquality ;;
  iperf3|iperf)           act_iperf3 ;;
  speedtest|st)           act_speedtest ;;
  warp|warpgo|warp-go)    act_warpgo ;;
  ipv6|ipv6mgr)           act_ipv6 ;;
  mmwx|miaomiaowux)       act_miaomiaowux ;;
  docker|dockerd)         act_docker ;;
  qc|cmd)                 act_qc_menu ;;
  dstatus|dstatus-install) act_dstatus ;;
  install)
    if act_install_self; then
      if [ "$HAVE_TTY" = 1 ]; then
        printf '\n'
        info "正在打开菜单 ..."
        sleep 1
        exec "$INSTALL_PATH"
      else
        printf '\n  %s已安装。之后输入 %s 即可打开菜单%s\n\n' "$CYAN" "$CMD_NAME" "$NC"
      fi
    else
      exit 1
    fi
    ;;
  uninstall)              act_uninstall_self ;;
  reinstall|dd)           act_reinstall ;;
  *) printf '%s\n' "未知参数: $1"; echo; usage; exit 1 ;;
esac
