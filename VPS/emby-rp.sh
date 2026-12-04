#!/usr/bin/env bash
# =============================================================================
#  emby-rp — Emby / Jellyfin 反向代理管理器
#  单文件 · 无外部依赖 · 路径网关（一个域名、多条路径、各反代不同 Emby）
#  引擎：Caddy（自动 HTTPS） | Nginx（配合 certbot）
#
#  设计要点
#   1. path 网关模式：一个域名挂多条路径，每条路径反代到不同 Emby。
#      回源默认 strip 前缀——给「能填路径」的播放器用（SenPlayer / Infuse 等），
#      播放器自己带前缀，源站看到的是干净路径。官方 Emby Web/App 不会带前缀，不适用。
#   2. 前后端分离场景（主站 + 独立推流域）用两条路径 + --rewrite 解决：
#      主站路径反代主域名，推流路径反代推流域，rewrite 把响应里的推流域名
#      替换成「网关域名:端口/推流路径」。
#   3. path 网关会重写 Location / Content-Location 响应头（v1.2.1）：源站绝对 URL
#      与根相对路径都补齐对外前缀，已带前缀的原样保留，避免 302 跳出路径前缀。
#   4. v1.3.0 移除 standalone；v1.3.2 移除 split，只保留 path 一种模式。
#   5. v1.3.1 修复 route 命令族的子 shell 变量丢失 bug：route_gateway_site 用命令
#      替换调用导致 load_site 加载的 SITE_ENGINE/SITE_NAME 丢失，nginx 网关被误判为
#      caddy；改用全局变量 GW_FOUND 在当前 shell 加载。
#   6. v1.3.3 修复卸载残留：日志删除改到引擎 reload 之后，避免旧 worker 写回导致"复活"。
#   7. v1.3.4 修复卸载残留：purge 主包后跑 apt-get autoremove --purge 清掉 certbot 的
#      孤立 python3-* 依赖；残留自检增加包名维度（原先只按文件名扫描，抓不到漏卸的包）。
#   8. v1.3.5/1.3.6 修复卸载残留：python3 核心包被 apt 当作基础包、autoremove 不会删，
#      导致 certbot 引入的 python3/python3.13/libpython3.* 残留。安装 certbot 前记录
#      PY3_EXISTED_BEFORE，卸载时仅当确认安装前无 python3 才显式 purge；1.3.6 兼容旧版
#      升级(缺该 state)场景：python3 为 auto 且无反向依赖即判定为 certbot 引入可清。
#   9. v1.3.7 清理最后的磁盘/包层残留：purge python3 后再跑一次 autoremove 清
#      二阶孤儿(media-types)，删 nginx 默认页文件+空目录、certbot /var/lib 空目录与
#      timer stamp，apt-get clean 清 .deb 缓存；自检同步。
#  10. v1.3.8 修正：nginx 默认页需先 rm -f 文件再 rmdir 空目录（rmdir 删不掉非空目录）。
#  11. 所有落地物登记在 /etc/emby-rp 下，uninstall 按清单清除并自检残留。
#  12. 不使用 set -e，避免单条命令失败导致半途退出留下残局。
# =============================================================================
set -uo pipefail

CMD_NAME="emby-rp"
VERSION="1.3.8"

CONF_DIR="/etc/emby-rp"
SITES_DIR="$CONF_DIR/sites"
ROUTES_DIR="$CONF_DIR/routes"
BACKUP_DIR="$CONF_DIR/backups"
BIN_PATH="/usr/local/bin/${CMD_NAME}"
ALIAS_NAME="emby"
ALIAS_PATH="/usr/local/bin/${ALIAS_NAME}"
STATE_FILE="$CONF_DIR/self.state"
ACME_WEBROOT="/var/www/emby-rp-acme"

CADDYFILE="/etc/caddy/Caddyfile"
NGINX_CONF_D="/etc/nginx/conf.d"

CADDY_BEGIN="# >>> ${CMD_NAME} managed block (do not edit) >>>"
CADDY_END="# <<< ${CMD_NAME} managed block <<<"

# ---------- 颜色 ----------
if [[ -t 1 && "${NO_COLOR:-0}" != "1" ]]; then
	C_R=$'\033[31m'; C_G=$'\033[32m'; C_Y=$'\033[33m'
	C_C=$'\033[36m'; C_D=$'\033[2m'; C_B=$'\033[1m'; C_0=$'\033[0m'
else
	C_R=''; C_G=''; C_Y=''; C_C=''; C_D=''; C_B=''; C_0=''
fi

# ---------- 输出 ----------
info() { printf '%s·%s %s\n' "$C_C" "$C_0" "$*"; }
ok()   { printf '%s✓%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '%s!%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
err()  { printf '%s×%s %s\n' "$C_R" "$C_0" "$*" >&2; }
die()  { err "$*"; exit 1; }
hr()   { printf '%s%s%s\n' "$C_D" "$(printf '─%.0s' $(seq 1 58))" "$C_0"; }
# 提示符走 stderr，答案走 stdout —— 这样 a="$(ask ...)" 只拿到答案
ask()  { local p="$1" d="${2:-}" a; printf '%s?%s %s' "$C_C" "$C_0" "$p" >&2; if [[ -n "$d" ]]; then printf ' %s[%s]%s' "$C_D" "$d" "$C_0" >&2; fi; printf ': ' >&2; read -r a || a=""; printf '%s' "${a:-$d}"; }
ask_secret() { local p="$1" a; printf '%s?%s %s: ' "$C_C" "$C_0" "$p" >&2; read -r a || a=""; printf '%s' "$a"; }
confirm() { local p="$1" d="${2:-n}" a; [[ "${EMBY_RP_YES:-0}" == "1" ]] && return 0; a="$(ask "$p (y/N)" "$d")"; [[ "$a" =~ ^[Yy] ]]; }
# 删证书这种影响其它站点的操作，即使 EMBY_RP_YES=1 也必须显式确认
confirm_explicit() { local p="$1" d="${2:-n}" a; a="$(ask "$p (y/N)" "$d")"; [[ "$a" =~ ^[Yy] ]]; }

# ---------- 基础工具 ----------
need_root() {	[[ "${EUID}" -eq 0 ]] || die "需要 root 权限：sudo ${CMD_NAME} $*"
}

have() { command -v "$1" >/dev/null 2>&1; }

# 站点名会直接拼进路径，必须拒绝 .. 和路径分隔符
valid_site_name() {
	[[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$1" != *".."* ]]
}

version_ge() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" == "$2" ]]; }

strip_trailing_slash() { local v="$1"; while [[ "$v" != "/" && "$v" == */ ]]; do v="${v%/}"; done; printf '%s' "$v"; }

gen_name_from_domain() {
	local d="$1"
	printf '%s' "$d" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9]/-/g; s/--*/-/g; s/^-//; s/-$//' | cut -c1-32
}

default_email_for() { printf 'admin@%s' "$1"; }

detect_pkg_mgr() {
	if have apt-get; then printf 'apt'
	elif have dnf; then printf 'dnf'
	elif have yum; then printf 'yum'
	elif have apk; then printf 'apk'
	else printf 'unknown'
	fi
}

pkg_install() {
	local mgr; mgr="$(detect_pkg_mgr)"
	case "$mgr" in
		apt) DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@" >/dev/null 2>&1 ;;
		dnf) dnf install -y -q "$@" >/dev/null 2>&1 ;;
		yum) yum install -y -q "$@" >/dev/null 2>&1 ;;
		apk) apk add --no-cache "$@" >/dev/null 2>&1 ;;
		*)   return 1 ;;
	esac
}

# ---------- 自记录（卸载用清单） ----------
state_set() {
	local k="$1" v="${2:-}"
	mkdir -p "$CONF_DIR"
	touch "$STATE_FILE"
	if grep -q "^${k}=" "$STATE_FILE" 2>/dev/null; then
		sed -i "s|^${k}=.*|${k}=${v}|" "$STATE_FILE"
	else
		printf '%s=%s\n' "$k" "$v" >> "$STATE_FILE"
	fi
}

state_get() {
	local k="$1" d="${2:-}"
	[[ -f "$STATE_FILE" ]] || { printf '%s' "$d"; return; }
	local v; v="$(sed -n "s|^${k}=||p" "$STATE_FILE" | head -n1)"
	printf '%s' "${v:-$d}"
}

# ---------- 站点元数据 ----------
reset_site_vars() {
	SITE_NAME=""; SITE_DOMAIN=""; SITE_ENGINE="caddy"; SITE_MODE="path"
	SITE_PREFIX="/emby"; SITE_STRIP=0
	SITE_FRONTEND=""; SITE_UPSTREAM=""
	SITE_TLS="auto"; SITE_CERT=""; SITE_KEY=""; SITE_EMAIL=""
	SITE_HTTP_PORT="80"; SITE_HTTPS_PORT="443"
	SITE_CF=0; SITE_UPSTREAM_INSECURE=0; SITE_ACCESS_LOG=1
	SITE_HTTP2="off"
	SITE_HOST_MODE="upstream"; SITE_HOST_VALUE=""; SITE_REWRITES=""
	SITE_CREATED=""; FRONTEND_CREATED=0
}
reset_site_vars

load_site() {
	local name="${1:-}" f
	[[ -n "$name" ]] || return 1
	valid_site_name "$name" || die "非法站点名：$name"
	f="$SITES_DIR/${name}.conf"
	[[ -f "$f" ]] || return 1
	reset_site_vars
	# shellcheck disable=SC1090
	. "$f"
	SITE_NAME="$name"
	return 0
}

save_site() {
	mkdir -p "$SITES_DIR"
	local f="$SITES_DIR/${SITE_NAME}.conf"
	{
		printf 'SITE_NAME=%q\n'      "$SITE_NAME"
		printf 'SITE_DOMAIN=%q\n'    "$SITE_DOMAIN"
		printf 'SITE_ENGINE=%q\n'    "$SITE_ENGINE"
		printf 'SITE_MODE=%q\n'      "$SITE_MODE"
		printf 'SITE_PREFIX=%q\n'    "$SITE_PREFIX"
		printf 'SITE_STRIP=%q\n'     "$SITE_STRIP"
		printf 'SITE_FRONTEND=%q\n'  "$SITE_FRONTEND"
		printf 'SITE_UPSTREAM=%q\n'  "$SITE_UPSTREAM"
		printf 'SITE_TLS=%q\n'       "$SITE_TLS"
		printf 'SITE_CERT=%q\n'      "$SITE_CERT"
		printf 'SITE_KEY=%q\n'       "$SITE_KEY"
		printf 'SITE_EMAIL=%q\n'     "$SITE_EMAIL"
		printf 'SITE_HTTP_PORT=%q\n' "$SITE_HTTP_PORT"
		printf 'SITE_HTTPS_PORT=%q\n' "$SITE_HTTPS_PORT"
		printf 'SITE_HTTP2=%q\n'    "${SITE_HTTP2:-off}"
		printf 'SITE_CF=%q\n'        "$SITE_CF"
		printf 'SITE_UPSTREAM_INSECURE=%q\n' "$SITE_UPSTREAM_INSECURE"
		printf 'SITE_ACCESS_LOG=%q\n' "$SITE_ACCESS_LOG"
		printf 'SITE_HOST_MODE=%q\n' "${SITE_HOST_MODE:-upstream}"
		printf 'SITE_HOST_VALUE=%q\n' "${SITE_HOST_VALUE:-}"
		printf 'SITE_REWRITES=%q\n' "${SITE_REWRITES:-}"
		printf 'SITE_CREATED=%q\n'   "${SITE_CREATED:-$(date '+%F %T')}"
		printf 'FRONTEND_CREATED=%q\n' "$FRONTEND_CREATED"
	} > "$f"
}

list_site_names() {
	[[ -d "$SITES_DIR" ]] || return 0
	local f
	for f in "$SITES_DIR"/*.conf; do
		[[ -e "$f" ]] || continue
		basename "$f" .conf
	done
}

site_count() { list_site_names | grep -c . || true; }

# ---------- path 网关模式的路由表 ----------
# 每个 path 站点有一个路由文件 $ROUTES_DIR/<name>.routes，每行一条路由，字段用 | 分隔：
#   path|upstream|strip|insecure|rewrites|host_mode|host_value|cf
# - path: /zz 这样的对外路径（validate_route_path 保证不含 | 和空格）
# - rewrites: 空格分隔的 from=>to（与 SITE_REWRITES 同格式，不含 |）
routes_file() { printf '%s/%s.routes' "$ROUTES_DIR" "$1"; }

# 校验对外路径：斜杠开头，只允许字母数字和 . _ - /，不与内置路径冲突
validate_route_path() {
	local p="$1"
	[[ "$p" == /* ]] || die "路径必须以 / 开头：$p"
	[[ "$p" =~ ^/[A-Za-z0-9._/-]*$ ]] || die "路径只允许字母、数字和 . _ - /：$p"
	[[ "$p" != "/" ]] || die "路径 / 是网关根路径，请用一个子路径（如 /emby）。"
	case "$p" in
		"/.well-known"|"/.well-known/"*|"/_emby_rp_health"|"/_emby_rp_health"*)
			die "路径 $p 与内置路径冲突，请换一个。" ;;
	esac
	# 禁止子路径互相嵌套歧义：由 add 时检查前缀关系，这里只做基本校验
	return 0
}

normalize_route_path() {
	local p="${1:-}"
	[[ "$p" == /* ]] || p="/$p"
	while [[ "$p" != "/" && "$p" == */ ]]; do p="${p%/}"; done
	printf '%s' "$p"
}

# 精确查找一条路由：找到则把字段解析到 R_* 全局并返回 0
R_PATH=""; R_UPSTREAM=""; R_STRIP=""; R_INSECURE=""
R_REWRITES=""; R_HOST_MODE=""; R_HOST_VALUE=""; R_CF=""
find_route() {
	local name="$1" want="$2" f line
	f="$(routes_file "$name")"
	[[ -f "$f" ]] || return 1
	while IFS= read -r line || [[ -n "$line" ]]; do
		[[ -z "$line" || "$line" == \#* ]] && continue
		IFS='|' read -r R_PATH R_UPSTREAM R_STRIP R_INSECURE R_REWRITES R_HOST_MODE R_HOST_VALUE R_CF <<< "$line"
		[[ "$R_PATH" == "$want" ]] && return 0
	done < "$f"
	return 1
}

list_routes() {
	local name="$1" f line p
	f="$(routes_file "$name")"
	[[ -f "$f" ]] || return 0
	while IFS= read -r line || [[ -n "$line" ]]; do
		[[ -z "$line" || "$line" == \#* ]] && continue
		p="${line%%|*}"
		[[ -n "$p" ]] && printf '%s\n' "$p"
	done < "$f"
}

route_count() { list_routes "$1" | grep -c . || true; }

# 追加一条路由（path|upstream|strip|insecure|rewrites|host_mode|host_value|cf）
append_route() {
	local name="$1" path="$2" upstream="$3" strip="$4" insecure="$5"
	local rewrites="$6" host_mode="$7" host_value="$8" cf="$9"
	# 保险：即使调用方漏检，也不写入重复路径
	if find_route "$name" "$path" >/dev/null 2>&1; then
		err "路径 $path 已存在。"
		return 1
	fi
	mkdir -p "$ROUTES_DIR"
	printf '%s|%s|%s|%s|%s|%s|%s|%s\n' \
		"$path" "$upstream" "$strip" "$insecure" "$rewrites" \
		"$host_mode" "$host_value" "$cf" >> "$(routes_file "$name")"
}

# 删一条路由；删完若文件空了则一并删除文件
delete_route() {
	local name="$1" want="$2" f tmp line p
	f="$(routes_file "$name")"
	[[ -f "$f" ]] || return 0
	tmp="$(mktemp "${f}.tmp.XXXXXX")" || return 1
	local found=0
	while IFS= read -r line || [[ -n "$line" ]]; do
		p="${line%%|*}"
		if [[ "$p" == "$want" ]]; then found=1; continue; fi
		printf '%s\n' "$line" >> "$tmp"
	done < "$f"
	mv -f "$tmp" "$f"
	if [[ $(route_count "$name") -eq 0 ]]; then rm -f "$f"; fi
	return $((1 - found))
}

# 路径前缀冲突检查：新的 $1 与已有路径 $name 里任何一条互为前缀都拒绝
# （nginx 的 ^~ 精确前缀匹配下，/a 和 /a/b 并存会语义混乱）
check_route_overlap() {
	local name="$1" want="$2" existing
	while read -r existing; do
		[[ -n "$existing" ]] || continue
		if [[ "$want" == "$existing" ]]; then
			die "路径 $want 已存在。"
		fi
		if [[ "$want" == "$existing"/* || "$existing" == "$want"/* ]]; then
			die "路径 $want 与已有路径 $existing 存在前缀重叠，请换一个平级路径。"
		fi
	done < <(list_routes "$name")
}

# =============================================================================
#  引擎层
# =============================================================================
CADDY_LOG_DIR="/var/log/caddy"
NGINX_LOG_DIR="/var/log/nginx"

engine_running() {
	case "$1" in
		caddy) systemctl is-active --quiet caddy 2>/dev/null ;;
		nginx) systemctl is-active --quiet nginx 2>/dev/null ;;
		*) return 1 ;;
	esac
}

engine_installed() { have "$1"; }

port_holders() {
	local p="$1"
	ss -lntp 2>/dev/null | awk -v p=":$p" '$4 ~ p"$" {print $4, $6}' | sort -u
}

port_in_use() {
	# 不用 grep -q：pipefail 下 grep 提前退出会让上游 awk 收到 SIGPIPE，导致假阴性
	ss -lnt 2>/dev/null | awk -v p="$1" '$4 ~ ("[:.]" p "$") {f=1} END {exit !f}'
}

install_caddy() {
	if engine_installed caddy; then
		ok "Caddy 已安装：$(caddy version 2>/dev/null | head -n1)"
		# 本工具装的引擎不要再标成「原先已存在」，否则卸载判定自相矛盾
		if [[ "$(state_get ENGINE_CADDY_INSTALLED_BY_US 0)" != "1" ]]; then
			[[ "$(state_get ENGINE_CADDY_PREEXISTING 0)" == "1" ]] || state_set ENGINE_CADDY_PREEXISTING 1
		fi
		return 0
	fi
	local mgr; mgr="$(detect_pkg_mgr)"
	[[ "$mgr" == "apt" ]] || die "自动安装 Caddy 仅支持 apt 系发行版；请先手动安装 caddy。"
	info "添加 Caddy 官方软件源……"
	pkg_install curl gnupg2 ca-certificates debian-keyring debian-archive-keyring apt-transport-https || true
	mkdir -p /usr/share/keyrings
	if curl -fsSL 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' \
		| gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg 2>/dev/null; then
		curl -fsSL 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' \
			> /etc/apt/sources.list.d/caddy-stable.list || true
		state_set CADDY_REPO_ADDED 1
	else
		warn "Cloudsmith GPG 获取失败，尝试发行版自带软件源。"
	fi
	apt-get update -qq || true
	if ! pkg_install caddy; then
		die "Caddy 安装失败。请手动安装后重试，或改用 --engine nginx。"
	fi
	state_set ENGINE_CADDY_INSTALLED_BY_US 1
	systemctl enable --now caddy >/dev/null 2>&1 || true
	caddy_prepare_dirs
	ok "Caddy 安装完成：$(caddy version 2>/dev/null | head -n1)"
}

install_nginx() {
	if engine_installed nginx; then
		ok "Nginx 已安装：$(nginx -v 2>&1)"
		# 本工具装的引擎不要再标成「原先已存在」，否则卸载判定自相矛盾
		if [[ "$(state_get ENGINE_NGINX_INSTALLED_BY_US 0)" != "1" ]]; then
			[[ "$(state_get ENGINE_NGINX_PREEXISTING 0)" == "1" ]] || state_set ENGINE_NGINX_PREEXISTING 1
		fi
		return 0
	fi
	pkg_install nginx || die "Nginx 安装失败。"
	state_set ENGINE_NGINX_INSTALLED_BY_US 1
	systemctl enable --now nginx >/dev/null 2>&1 || true
	ok "Nginx 安装完成：$(nginx -v 2>&1)"
}

install_certbot() {
	engine_installed certbot && { ok "certbot 已安装：$(certbot --version 2>&1)"; return 0; }
	# 记录安装前系统是否已有 python3：certbot 会拉起一整串 python3 依赖，
	# 卸载时只有「安装前没有、由 certbot 引入」的那批才能安全清掉，
	# 否则会误删系统原有的 python3。
	if command -v python3 >/dev/null 2>&1 || dpkg -s python3 >/dev/null 2>&1; then
		state_set PY3_EXISTED_BEFORE 1
	else
		state_set PY3_EXISTED_BEFORE 0
	fi
	pkg_install certbot || die "certbot 安装失败。"
	state_set CERTBOT_INSTALLED_BY_US 1
	ok "certbot 安装完成：$(certbot --version 2>&1)"
}

caddy_site_path() { printf '%s/%s.caddy' "$SITES_DIR" "$1"; }

# caddy 以非 root 用户运行，日志目录必须归它所有，否则启动时打不开日志文件
caddy_service_user() {
	local u; u="$(systemctl show -p User --value caddy 2>/dev/null)"
	[[ -n "$u" ]] || u="caddy"
	id -u "$u" >/dev/null 2>&1 || u="root"
	printf '%s' "$u"
}

caddy_prepare_dirs() {
	mkdir -p "$CADDY_LOG_DIR"
	local u g
	u="$(caddy_service_user)"
	g="$(systemctl show -p Group --value caddy 2>/dev/null)"
	[[ -n "$g" ]] || g="$u"
	if [[ "$u" != "root" ]]; then
		chown "$u:$g" "$CADDY_LOG_DIR" 2>/dev/null || true
		# 之前用 root 跑 validate 可能留下 root 属主的日志文件
		find "$CADDY_LOG_DIR" -maxdepth 1 -name 'emby-rp-*' -exec chown "$u:$g" {} + 2>/dev/null || true
	fi
	chmod 755 "$CADDY_LOG_DIR" 2>/dev/null || true
}
nginx_site_path() { printf '%s/%s-%s.conf' "$NGINX_CONF_D" "emby-rp" "$1"; }

caddy_ensure_block() {
	mkdir -p "$SITES_DIR" "$BACKUP_DIR"
	touch "$CADDYFILE"
	if grep -qF "$CADDY_BEGIN" "$CADDYFILE"; then return 0; fi
	cp -a "$CADDYFILE" "$BACKUP_DIR/Caddyfile.$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
	{
		printf '\n%s\n' "$CADDY_BEGIN"
		printf 'import %s/*.caddy\n' "$SITES_DIR"
		printf '%s\n' "$CADDY_END"
	} >> "$CADDYFILE"
}

caddy_remove_block() {
	[[ -f "$CADDYFILE" ]] || return 0
	grep -qF "$CADDY_BEGIN" "$CADDYFILE" || return 0
	cp -a "$CADDYFILE" "$BACKUP_DIR/Caddyfile.$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
	local tmp
	tmp="$(mktemp "${CADDYFILE}.tmp.XXXXXX")" || { err "无法创建临时文件：$CADDYFILE"; return 1; }
	if awk -v b="$CADDY_BEGIN" -v e="$CADDY_END" '
		index($0,b)==1 {skip=1; next}
		index($0,e)==1 {skip=0; next}
		!skip {print}
	' "$CADDYFILE" > "$tmp"; then
		chmod --reference="$CADDYFILE" "$tmp" 2>/dev/null || chmod 644 "$tmp" 2>/dev/null || true
		mv -f "$tmp" "$CADDYFILE" || { rm -f "$tmp"; return 1; }
	else
		rm -f "$tmp"; return 1
	fi
}

caddyfile_has_content() {
	[[ -f "$CADDYFILE" ]] || return 1
	grep -qvE '^[[:space:]]*(#|$)' "$CADDYFILE"
}

wait_active() {
	local unit="$1" i=0
	while [[ $i -lt 12 ]]; do
		systemctl is-active --quiet "$unit" 2>/dev/null && return 0
		sleep 0.5
		i=$((i + 1))
	done
	return 1
}

apply_caddy() {
	local out u
	if caddyfile_has_content; then
		u="$(caddy_service_user)"
		# 用服务用户跑 validate，否则 root 会顺手创建 root 属主的日志文件，导致 caddy 启动失败
		if [[ "$u" != "root" ]]; then
			local uhome
			uhome="$(getent passwd "$u" | cut -d: -f6)"
			[[ -n "$uhome" ]] || uhome="/var/lib/caddy"
			out="$(su -s /bin/sh "$u" -c "HOME='$uhome' caddy validate --config '$CADDYFILE' --adapter caddyfile" 2>&1)"
		else
			out="$(caddy validate --config "$CADDYFILE" --adapter caddyfile 2>&1)"
		fi
		if [[ $? -ne 0 ]]; then
			printf '%s\n' "$out" >&2
			return 1
		fi
	fi
	out="$(systemctl reload caddy 2>&1)"
	if [[ $? -ne 0 ]]; then
		warn "caddy reload 失败：${out:-无输出}"
		out="$(systemctl restart caddy 2>&1)"
		[[ $? -ne 0 ]] && warn "caddy restart 失败：${out:-无输出}"
	fi
	if wait_active caddy; then return 0; fi
	err "caddy 未能进入 running 状态，最近日志："
	journalctl -u caddy -n 12 --no-pager 2>/dev/null | tail -12 >&2
	return 1
}

apply_nginx() {
	local out
	if ! out="$(nginx -t 2>&1)"; then
		printf '%s\n' "$out" >&2
		return 1
	fi
	out="$(systemctl reload nginx 2>&1)"
	if [[ $? -ne 0 ]]; then
		warn "nginx reload 失败：${out:-无输出}"
		out="$(systemctl restart nginx 2>&1)"
		[[ $? -ne 0 ]] && warn "nginx restart 失败：${out:-无输出}"
	fi
	if wait_active nginx; then return 0; fi
	err "nginx 未能进入 running 状态，最近日志："
	journalctl -u nginx -n 12 --no-pager 2>/dev/null | tail -12 >&2
	return 1
}

nginx_listen_ssl_lines() {
	local v v6="" h2=""
	v="$(nginx -v 2>&1 | sed -n 's#.*nginx/\([0-9][0-9.]*\).*#\1#p')"
	ipv6_enabled && v6="yes"
	[[ "${SITE_HTTP2:-off}" == "on" ]] && h2="yes"
	if [[ -n "$v" ]] && version_ge "$v" "1.25.1"; then
		printf '    listen %s ssl;\n' "$SITE_HTTPS_PORT"
		[[ -n "$v6" ]] && printf '    listen [::]:%s ssl;\n' "$SITE_HTTPS_PORT"
		# 显式写 off：全局 http{} 层若开了 http2 on，server 会继承，省略指令关不掉
		if [[ -n "$h2" ]]; then printf '    http2 on;\n'; else printf '    http2 off;\n'; fi
	elif [[ -n "$h2" ]]; then
		printf '    listen %s ssl http2;\n' "$SITE_HTTPS_PORT"
		[[ -n "$v6" ]] && printf '    listen [::]:%s ssl http2;\n' "$SITE_HTTPS_PORT"
	else
		printf '    listen %s ssl;\n' "$SITE_HTTPS_PORT"
		[[ -n "$v6" ]] && printf '    listen [::]:%s ssl;\n' "$SITE_HTTPS_PORT"
	fi
}

# =============================================================================
#  配置渲染层
# =============================================================================

SITE_HEAD_COMMENT() {
	printf '# ---------------------------------------------------------------\n'
	printf '# %s %s  ·  site: %s  ·  engine: %s  ·  mode: %s\n' \
		"$CMD_NAME" "$VERSION" "$SITE_NAME" "$SITE_ENGINE" "$SITE_MODE"
	printf '# domain:   %s\n' "$SITE_DOMAIN"
	printf '# upstream: (按路径分别指定)\n'
	printf '# tls:      %s\n' "$SITE_TLS"
	[[ "$SITE_ENGINE" == "nginx" ]] && printf '# http2:    %s\n' "${SITE_HTTP2:-off}"
	printf '# generated: %s\n' "$(date '+%F %T')"
	printf '# 手工修改会在下一次 add/remove 时被覆盖\n'
	printf '# ---------------------------------------------------------------\n'
}

# ---------- Caddy ----------
caddy_proxy_block() {
	local ind="$1" upstream="$2" pubprefix="${3:-}"
	local hostport url_scheme ip_expr
	url_scheme="http"
	[[ "$upstream" == https://* ]] && url_scheme="https"
	hostport="${upstream#*://}"
	hostport="$(strip_trailing_slash "$hostport")"
	# 上游未写端口时补全默认端口（否则 https 源站会被误发到 80）
	if [[ "$hostport" != *:* ]]; then
		hostport="${hostport}:$( [[ "$url_scheme" == "https" ]] && printf 443 || printf 80 )"
	fi
	ip_expr='{remote_host}'
	[[ "$SITE_CF" == "1" ]] && ip_expr='{http.request.header.Cf-Connecting-Ip}'

	printf '%sreverse_proxy %s {\n' "$ind" "$hostport"
	printf '%s\tflush_interval -1\n' "$ind"
	printf '%s\ttransport http {\n' "$ind"
	printf '%s\t\tdial_timeout 10s\n' "$ind"
	printf '%s\t\tresponse_header_timeout 0\n' "$ind"
	if [[ "$url_scheme" == "https" ]]; then
		printf '%s\t\ttls\n' "$ind"
		[[ "$SITE_UPSTREAM_INSECURE" == "1" ]] && printf '%s\t\ttls_insecure_skip_verify\n' "$ind"
	fi
	printf '%s\t}\n' "$ind"
	local host_up
	case "${SITE_HOST_MODE:-upstream}" in
		client)        host_up='{host}' ;;
		upstream-port) host_up='{upstream_hostport}' ;;
		value)         host_up="${SITE_HOST_VALUE}" ;;
		*)             host_up="$(upstream_host_only "$SITE_UPSTREAM")" ;;
	esac
	printf '%s\theader_up Host %s\n' "$ind" "$host_up"
	printf '%s\theader_up X-Real-IP %s\n' "$ind" "$ip_expr"
	# X-Forwarded-Proto / Host 由 reverse_proxy 默认透传，无需重复设置
	[[ -n "$pubprefix" ]] && printf '%s\theader_up X-Forwarded-Prefix %s\n' "$ind" "$pubprefix"
	# path 网关：重写 Location / Content-Location，避免 302 跳出路径前缀
	if [[ "${SITE_MODE:-}" == "path" && -n "$pubprefix" ]]; then
		local host eh ep base
		host="$(upstream_host_only "$upstream")"
		eh="$(_escape_host_regex "$host")"
		ep="${pubprefix//./\\.}"
		base="$(site_public_base)"
		printf '%s\theader_down Location "(?i)^https?://%s(?::[0-9]+)?$" "%s%s/"\n' "$ind" "$eh" "$base" "$pubprefix"
		printf '%s\theader_down Location "(?i)^https?://%s(?::[0-9]+)?/(.*)$" "%s%s/$1"\n' "$ind" "$eh" "$base" "$pubprefix"
		printf '%s\theader_down Location "^%s(?:/(.*))?$" "emby-rp-pfx-keep://$1"\n' "$ind" "$ep"
		printf '%s\theader_down Location "^/(.*)$" "%s/$1"\n' "$ind" "$pubprefix"
		printf '%s\theader_down Location "^emby-rp-pfx-keep://(.*)$" "%s/$1"\n' "$ind" "$pubprefix"
		printf '%s\theader_down Content-Location "(?i)^https?://%s(?::[0-9]+)?$" "%s%s/"\n' "$ind" "$eh" "$base" "$pubprefix"
		printf '%s\theader_down Content-Location "(?i)^https?://%s(?::[0-9]+)?/(.*)$" "%s%s/$1"\n' "$ind" "$eh" "$base" "$pubprefix"
		printf '%s\theader_down Content-Location "^%s(?:/(.*))?$" "emby-rp-pfx-keep://$1"\n' "$ind" "$ep"
		printf '%s\theader_down Content-Location "^/(.*)$" "%s/$1"\n' "$ind" "$pubprefix"
		printf '%s\theader_down Content-Location "^emby-rp-pfx-keep://(.*)$" "%s/$1"\n' "$ind" "$pubprefix"
	fi
	printf '%s}\n' "$ind"
}

render_caddy() {
	local site_addr
	if [[ "$SITE_TLS" == "none" ]]; then
		if [[ "$SITE_HTTP_PORT" == "80" ]]; then site_addr="http://${SITE_DOMAIN}"
		else site_addr="http://${SITE_DOMAIN}:${SITE_HTTP_PORT}"; fi
	else
		if [[ "$SITE_HTTPS_PORT" == "443" ]]; then site_addr="${SITE_DOMAIN}"
		else site_addr="${SITE_DOMAIN}:${SITE_HTTPS_PORT}"; fi
	fi

	SITE_HEAD_COMMENT
	printf '%s {\n' "$site_addr"

	if [[ "$SITE_TLS" == "auto" ]]; then
		[[ -n "$SITE_EMAIL" ]] && printf '\ttls %s\n' "$SITE_EMAIL"
	elif [[ "$SITE_TLS" == "file" ]]; then
		printf '\ttls %s %s\n' "$SITE_CERT" "$SITE_KEY"
	fi

	if [[ "$SITE_ACCESS_LOG" == "1" ]]; then
		printf '\tlog {\n'
		printf '\t\toutput file %s/%s-%s.log {\n' "$CADDY_LOG_DIR" "emby-rp" "$SITE_NAME"
		printf '\t\t\troll_size 20MiB\n'
		printf '\t\t\troll_keep 5\n'
		printf '\t\t}\n'
		printf '\t\tlevel INFO\n'
		printf '\t}\n'
	fi

	printf '\tencode zstd gzip\n\n'
	printf '\thandle /_emby_rp_health {\n'
	printf '\t\trespond "ok" 200\n'
	printf '\t}\n\n'

	if [[ "$SITE_MODE" == "path" ]]; then
		caddy_route_body_path
	else
		die "未知站点模式：$SITE_MODE（v1.3.2 起仅支持 path）"
	fi
	printf '}\n'
}

# path 网关模式的 Caddy 渲染：每条路由一个 handle_path（剥前缀）块
caddy_route_body_path() {
	local f line
	local sv si scf shm shv
	f="$(routes_file "$SITE_NAME")"
	if [[ ! -f "$f" || "$(route_count "$SITE_NAME")" -eq 0 ]]; then
		printf '\trespond "emby-rp path gateway: no routes yet." 404\n'
		return 0
	fi
	while IFS= read -r line || [[ -n "$line" ]]; do
		[[ -z "$line" || "$line" == \#* ]] && continue
		IFS='|' read -r R_PATH R_UPSTREAM R_STRIP R_INSECURE R_REWRITES R_HOST_MODE R_HOST_VALUE R_CF <<< "$line"
		[[ -n "$R_PATH" && -n "$R_UPSTREAM" ]] || continue
		sv="$SITE_UPSTREAM"; si="$SITE_UPSTREAM_INSECURE"; scf="$SITE_CF"; shm="$SITE_HOST_MODE"; shv="$SITE_HOST_VALUE"
		SITE_UPSTREAM="$R_UPSTREAM"; SITE_UPSTREAM_INSECURE="$R_INSECURE"; SITE_CF="$R_CF"
		SITE_HOST_MODE="$R_HOST_MODE"; SITE_HOST_VALUE="$R_HOST_VALUE"
		printf '\t# route %s -> %s\n' "$R_PATH" "$R_UPSTREAM"
		printf '\thandle_path %s/* {\n' "$R_PATH"
		caddy_proxy_block $'\t\t' "$R_UPSTREAM" "$R_PATH"
		printf '\t}\n\n'
		printf '\thandle %s {\n\t\tredir * %s/ 308\n\t}\n\n' "$R_PATH" "$R_PATH"
		SITE_UPSTREAM="$sv"; SITE_UPSTREAM_INSECURE="$si"; SITE_CF="$scf"; SITE_HOST_MODE="$shm"; SITE_HOST_VALUE="$shv"
	done < "$f"
	# 兜底：未匹配的路径给 404，不落到任何上游
	printf '\thandle {\n\t\trespond "emby-rp path gateway: append a configured path." 404\n\t}\n'
}

# ---------- 响应头重写（path 网关）----------
# 路径 → nginx map 变量名安全片段：/xjd -> xjd，/a/b -> a_b
_route_varkey() {
	local p="${1#/}"; p="${p%/}"
	[[ -n "$p" ]] || p="root"
	printf '%s' "$p" | tr -c 'A-Za-z0-9_' '_'
}

# upstream host → 正则片段（点号转义，IPv6 加方括号）
_escape_host_regex() {
	local h="$1"
	h="${h//./\\.}"
	[[ "$h" == *:* ]] && h="\\[${h}\\]"
	printf '%s' "$h"
}

# 为 path 网关输出 Location / Content-Location 重写 map（http 上下文，必须在 server 之前）
nginx_emit_path_header_maps() {
	local mapvar="$1" name="$2" f line path upstream _rest key host eh prefix ep base
	f="$(routes_file "$name")"
	[[ -f "$f" && "$(route_count "$name")" -gt 0 ]] || return 0
	base="$(site_public_base)"
	while IFS= read -r line || [[ -n "$line" ]]; do
		[[ -z "$line" || "$line" == \#* ]] && continue
		# 最后一个 read 变量会吞掉剩余字段，加 _rest 占位避免 upstream 被污染
		IFS='|' read -r path upstream _rest <<< "$line"
		[[ -n "$path" && -n "$upstream" ]] || continue
		key="$(_route_varkey "$path")"
		host="$(upstream_host_only "$upstream")"
		eh="$(_escape_host_regex "$host")"
		prefix="$path"; ep="${prefix//./\\.}"
		cat <<EOF
map \$upstream_http_location \$emby_rp_loc_${mapvar}_${key} {
    default \$upstream_http_location;
    "~*^https?://${eh}(?::[0-9]+)?\$" "${base}${prefix}/";
    "~*^https?://${eh}(?::[0-9]+)?/(.*)\$" "${base}${prefix}/\$1";
    "~*^${ep}(?:/|\$)" \$upstream_http_location;
    "~*^/(.*)\$" "${prefix}/\$1";
}
map \$upstream_http_content_location \$emby_rp_cloc_${mapvar}_${key} {
    default \$upstream_http_content_location;
    "~*^https?://${eh}(?::[0-9]+)?\$" "${base}${prefix}/";
    "~*^https?://${eh}(?::[0-9]+)?/(.*)\$" "${base}${prefix}/\$1";
    "~*^${ep}(?:/|\$)" \$upstream_http_content_location;
    "~*^/(.*)\$" "${prefix}/\$1";
}
EOF
	done < "$f"
}

# ---------- Nginx ----------
nginx_proxy_common() {
	local ind="$1" mapvar="$2" pubprefix="${3:-}"
	printf '%sproxy_http_version 1.1;\n' "$ind"
	printf '%sproxy_set_header Upgrade $http_upgrade;\n' "$ind"
	printf '%sproxy_set_header Connection $emby_rp_conn_%s;\n' "$ind" "$mapvar"
	case "${SITE_HOST_MODE:-upstream}" in
		client)        printf '%sproxy_set_header Host $host;\n' "$ind" ;;
		upstream-port) printf '%sproxy_set_header Host $proxy_host;\n' "$ind" ;;
		value)         printf '%sproxy_set_header Host %s;\n' "$ind" "${SITE_HOST_VALUE}" ;;
		*)             printf '%sproxy_set_header Host %s;\n' "$ind" "$(upstream_host_only "$SITE_UPSTREAM")" ;;
	esac
	if [[ "$SITE_CF" == "1" ]]; then
		printf '%sproxy_set_header X-Real-IP $http_cf_connecting_ip;\n' "$ind"
		# CF 场景：以 CF-Connecting-IP 为准，不继承客户端伪造链
		printf '%sproxy_set_header X-Forwarded-For $http_cf_connecting_ip;\n' "$ind"
	else
		printf '%sproxy_set_header X-Real-IP $remote_addr;\n' "$ind"
		# 不继承客户端自带的 X-Forwarded-For，避免伪造来源链
		printf '%sproxy_set_header X-Forwarded-For $remote_addr;\n' "$ind"
	fi
	printf '%sproxy_set_header X-Forwarded-Proto $scheme;\n' "$ind"
	printf '%sproxy_set_header X-Forwarded-Host $host;\n' "$ind"
	[[ -n "$pubprefix" ]] && printf '%sproxy_set_header X-Forwarded-Prefix %s;\n' "$ind" "$pubprefix"
	# path 网关：用 map 重写 Location / Content-Location，避免 302 跳出路径前缀
	if [[ "${SITE_MODE:-}" == "path" && -n "$pubprefix" ]]; then
		local lkey; lkey="$(_route_varkey "$pubprefix")"
		printf '%sproxy_hide_header Location;\n' "$ind"
		printf '%sadd_header Location $emby_rp_loc_%s_%s always;\n' "$ind" "$mapvar" "$lkey"
		printf '%sproxy_hide_header Content-Location;\n' "$ind"
		printf '%sadd_header Content-Location $emby_rp_cloc_%s_%s always;\n' "$ind" "$mapvar" "$lkey"
	fi
	printf '%sproxy_buffering off;\n' "$ind"
	printf '%sproxy_request_buffering off;\n' "$ind"
	printf '%sproxy_read_timeout 3600s;\n' "$ind"
	printf '%sproxy_send_timeout 3600s;\n' "$ind"
	printf '%sproxy_max_temp_file_size 0;\n' "$ind"
	printf '%ssend_timeout 3600s;\n' "$ind"
	if [[ "$SITE_UPSTREAM_INSECURE" == "1" ]]; then
		printf '%sproxy_ssl_verify off;\n' "$ind"
	fi
	# https 上游必须带 SNI，否则 Cloudflare 会回 421 Misdirected Request
	if [[ "$SITE_UPSTREAM" == https://* ]]; then
		printf '%sproxy_ssl_server_name on;\n' "$ind"
	fi
	# 响应体替换（把上游的推流域名/旧域名换成自己的）
	if [[ -n "${SITE_REWRITES:-}" ]]; then
		local pair from to
		printf '%sproxy_set_header Accept-Encoding "";\n' "$ind"
		for pair in $SITE_REWRITES; do
			from="${pair%%=>*}"
			to="${pair#*=>}"
			[[ -n "$from" ]] || continue
			printf "%ssub_filter '%s' '%s';\n" "$ind" "$from" "$to"
			# 同一域名出现在 302 Location 里时也得换，否则客户端会追到原域名
			printf '%sproxy_redirect ~^https?://%s(.*)$ https://%s$1;\n' "$ind" "$(printf '%s' "$from" | sed 's/\./\\./g')" "$to"
		done
		printf '%ssub_filter_once off;\n' "$ind"
		printf '%ssub_filter_types *;\n' "$ind"
	fi
	return 0
}

# path 网关模式：遍历路由表，为每条路由生成一个 location 块。
# 每条路由临时覆盖 SITE_* 全局以复用 nginx_proxy_common 的 header / rewrite 逻辑。
nginx_route_body_path() {
	local ind="$1" mapvar="$2" name="$3" f line
	local sv ss si sr shm shv scf
	f="$(routes_file "$name")"
	if [[ ! -f "$f" || "$(route_count "$name")" -eq 0 ]]; then
		printf '%s# 暂无路由。用 emby route add -d %s -p /路径 -u 上游 添加\n' "$ind" "$SITE_DOMAIN"
		printf '%slocation / {\n' "$ind"
		printf '%s    default_type text/plain;\n' "$ind"
		printf '%s    return 404 "emby-rp path gateway: no routes yet.\\n";\n' "$ind"
		printf '%s}\n' "$ind"
		return 0
	fi
	while IFS= read -r line || [[ -n "$line" ]]; do
		[[ -z "$line" || "$line" == \#* ]] && continue
		IFS='|' read -r R_PATH R_UPSTREAM R_STRIP R_INSECURE R_REWRITES R_HOST_MODE R_HOST_VALUE R_CF <<< "$line"
		[[ -n "$R_PATH" && -n "$R_UPSTREAM" ]] || continue
		sv="$SITE_UPSTREAM"; ss="$SITE_STRIP"; si="$SITE_UPSTREAM_INSECURE"
		sr="$SITE_REWRITES"; shm="$SITE_HOST_MODE"; shv="$SITE_HOST_VALUE"; scf="$SITE_CF"
		SITE_UPSTREAM="$R_UPSTREAM"; SITE_STRIP="$R_STRIP"; SITE_UPSTREAM_INSECURE="$R_INSECURE"
		SITE_REWRITES="$R_REWRITES"; SITE_HOST_MODE="$R_HOST_MODE"; SITE_HOST_VALUE="$R_HOST_VALUE"; SITE_CF="$R_CF"
		printf '%slocation = %s {\n' "$ind" "$R_PATH"
		printf '%s    return 308 %s/;\n' "$ind" "$R_PATH"
		printf '%s}\n\n' "$ind"
		printf '%slocation ^~ %s/ {\n' "$ind" "$R_PATH"
		if [[ "$R_STRIP" == "1" ]]; then
			printf '%s    proxy_pass %s/;\n' "$ind" "$R_UPSTREAM"
		else
			printf '%s    proxy_pass %s;\n' "$ind" "$R_UPSTREAM"
		fi
		nginx_proxy_common "${ind}    " "$mapvar" "$R_PATH"
		printf '%s}\n\n' "$ind"
		SITE_UPSTREAM="$sv"; SITE_STRIP="$ss"; SITE_UPSTREAM_INSECURE="$si"
		SITE_REWRITES="$sr"; SITE_HOST_MODE="$shm"; SITE_HOST_VALUE="$shv"; SITE_CF="$scf"
	done < "$f"
	# 根路径：提示带路径访问，不反代任何上游
	printf '%slocation / {\n' "$ind"
	printf '%s    default_type text/plain;\n' "$ind"
	printf '%s    return 404 "emby-rp path gateway: append a configured path (e.g. /emby/).\\n";\n' "$ind"
	printf '%s}\n' "$ind"
}

nginx_route_body() {
	local ind="$1" mapvar="$2"
	if [[ "$SITE_MODE" == "path" ]]; then
		nginx_route_body_path "$ind" "$mapvar" "$SITE_NAME"
	else
		die "未知站点模式：$SITE_MODE（v1.3.2 起仅支持 path）"
	fi
}

render_nginx() {
	local mapvar
	mapvar="$(printf '%s' "$SITE_NAME" | sed 's/[^a-zA-Z0-9_]/_/g')"

	SITE_HEAD_COMMENT
	printf 'map $http_upgrade $emby_rp_conn_%s {\n' "$mapvar"
	printf '    default upgrade;\n'
	printf "    ''      close;\n"
	printf '}\n\n'
	# path 网关的 Location / Content-Location 重写 map
	[[ "$SITE_MODE" == "path" ]] && nginx_emit_path_header_maps "$mapvar" "$SITE_NAME"

	# ---- HTTP server：仅用于 ACME 校验 / 跳转 ----
	printf 'server {\n'
	printf '    listen %s;\n' "$SITE_HTTP_PORT"
	ipv6_enabled && printf '    listen [::]:%s;\n' "$SITE_HTTP_PORT"
	printf '    server_name %s;\n\n' "$SITE_DOMAIN"
	printf '    location ^~ /.well-known/acme-challenge/ {\n'
	printf '        root %s;\n' "$ACME_WEBROOT"
	printf '        default_type text/plain;\n'
	printf '    }\n\n'
	printf '    location = /_emby_rp_health {\n'
	printf '        access_log off;\n'
	printf '        add_header Content-Type text/plain always;\n'
	printf '        return 200 "ok\\n";\n'
	printf '    }\n\n'
	if [[ "$SITE_TLS" != "none" ]]; then
		printf '    location / {\n'
		if [[ "$SITE_HTTPS_PORT" == "443" ]]; then
			printf '        return 301 https://$host$request_uri;\n'
		else
			printf '        return 301 https://$host:%s$request_uri;\n' "$SITE_HTTPS_PORT"
		fi
		printf '    }\n'
	else
		printf '    client_max_body_size 0;\n'
		if [[ "$SITE_ACCESS_LOG" == "1" ]]; then
			printf '    access_log %s/%s-%s.log;\n' "$NGINX_LOG_DIR" "emby-rp" "$SITE_NAME"
			printf '    error_log  %s/%s-%s.error.log warn;\n' "$NGINX_LOG_DIR" "emby-rp" "$SITE_NAME"
		fi
		printf '\n'
		nginx_route_body '    ' "$mapvar"
	fi
	printf '}\n'

	[[ "$SITE_TLS" == "none" ]] && return 0

	# ---- HTTPS server ----
	printf '\nserver {\n'
	nginx_listen_ssl_lines
	printf '    server_name %s;\n\n' "$SITE_DOMAIN"
	# path 网关：锁定 SNI 与 Host，避免被未知域名/IP 当作通用反代入口
	if [[ "$SITE_MODE" == "path" ]]; then
		printf '    if ($ssl_server_name != %s) { return 421; }\n' "$SITE_DOMAIN"
		printf '    if ($host != %s) { return 421; }\n\n' "$SITE_DOMAIN"
	fi
	if [[ "$SITE_TLS" == "file" ]]; then
		printf '    ssl_certificate     %s;\n' "$SITE_CERT"
		printf '    ssl_certificate_key %s;\n' "$SITE_KEY"
	else
		printf '    ssl_certificate     /etc/letsencrypt/live/%s/fullchain.pem;\n' "$SITE_DOMAIN"
		printf '    ssl_certificate_key /etc/letsencrypt/live/%s/privkey.pem;\n' "$SITE_DOMAIN"
	fi
	printf '    ssl_protocols TLSv1.2 TLSv1.3;\n'
	printf '    ssl_prefer_server_ciphers off;\n'
	printf '    ssl_session_cache shared:emby_rp_ssl:10m;\n'
	printf '    ssl_session_timeout 1d;\n'
	printf '    ssl_session_tickets off;\n\n'
	printf '    client_max_body_size 0;\n'
	if [[ "$SITE_ACCESS_LOG" == "1" ]]; then
		printf '    access_log %s/%s-%s.log;\n' "$NGINX_LOG_DIR" "emby-rp" "$SITE_NAME"
		printf '    error_log  %s/%s-%s.error.log warn;\n' "$NGINX_LOG_DIR" "emby-rp" "$SITE_NAME"
	fi
	printf '\n'
	printf '    location = /_emby_rp_health {\n'
	printf '        access_log off;\n'
	printf '        add_header Content-Type text/plain always;\n'
	printf '        return 200 "ok\\n";\n'
	printf '    }\n\n'
	nginx_route_body '    ' "$mapvar"
	printf '}\n'
}

render_site() {
	case "$SITE_ENGINE" in
		caddy) render_caddy ;;
		nginx) render_nginx ;;
		*)     die "未知引擎：$SITE_ENGINE" ;;
	esac
}

# =============================================================================
#  校验与落地
# =============================================================================
validate_upstream() {
	local u="$1"
	[[ "$u" =~ ^https?://[^/[:space:]]+ ]] || die "源站格式不对：$u（例：https://stream-1.example.com 或 http://127.0.0.1:8096）"
}

# 这些值会被直接写进 nginx/Caddy 配置，必须限制为安全字符
valid_port() {
	[[ "$1" =~ ^[0-9]{1,5}$ ]] || return 1
	local n=$((10#$1))
	(( n >= 1 && n <= 65535 ))
}

valid_host_value() {
	local re='^[A-Za-z0-9._~-]+$'
	[[ "$1" =~ $re ]]
}
valid_rewrite_token() {
	local re='^[A-Za-z0-9._~:/?&=%-]+$'
	[[ "$1" =~ $re ]]
}

# 系统是否开了 IPv6（开了才监听 [::]）
ipv6_enabled() {
	local d
	d="$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null)"
	[[ "$d" == "0" ]]
}

# 从 upstream URL 取纯主机名（无协议/路径/端口）
upstream_host_only() {	local h="${1#*://}"
	h="${h%%/*}"
	case "$h" in
		*:* ) h="${h%:*}" ;;
	esac
	printf '%s' "$h"
}

# 没写协议时自动补：无端口或 :443 → https，其它端口 → http
normalize_upstream() {
	local u="$1" hostport
	case "$u" in
		http://*|https://*) printf '%s' "$u"; return 0 ;;
	esac
	hostport="${u%%/*}"
	if [[ "$hostport" == *:* && "$hostport" != *:443 ]]; then
		printf 'http://%s' "$u"
	else
		printf 'https://%s' "$u"
	fi
}

site_public_base() {
	local scheme="http" port="$SITE_HTTP_PORT"
	if [[ "$SITE_TLS" != "none" ]]; then scheme="https"; port="$SITE_HTTPS_PORT"; fi
	local b="${scheme}://${SITE_DOMAIN}"
	if [[ "$scheme" == "https" && "$port" != "443" ]] || [[ "$scheme" == "http" && "$port" != "80" ]]; then
		b="${b}:${port}"
	fi
	printf '%s' "$b"
}

pick_site() {
	local n; n="$(site_count)"
	[[ "$n" -gt 0 ]] || die "还没有任何站点，先执行：${CMD_NAME} add"
	if [[ "$n" -eq 1 ]]; then list_site_names | head -n1; return 0; fi
	local i=0 x
	while read -r x; do i=$((i + 1)); printf '  %d) %s\n' "$i" "$x" >&2; done < <(list_site_names)
	local sel name
	sel="$(ask "选择站点序号")"
	name="$(list_site_names | sed -n "${sel}p")"
	[[ -n "$name" ]] || die "无效的序号：$sel"
	printf '%s' "$name"
}

site_cert_file() {
	case "$SITE_TLS" in
		file) printf '%s' "$SITE_CERT" ;;
		auto) printf '%s' "/etc/letsencrypt/live/${SITE_DOMAIN}/fullchain.pem" ;;
		*)    printf '' ;;
	esac
}

cert_expiry_of() {
	local f="$1" d
	[[ -n "$f" && -r "$f" ]] || { printf '—'; return 0; }
	d="$(openssl x509 -in "$f" -noout -enddate 2>/dev/null | sed 's/^notAfter=//')"
	printf '%s' "${d:-—}"
}

site_apply() {
	local path prev="" applied=1 tmp=""
	if [[ "$SITE_ENGINE" == "caddy" ]]; then
		caddy_ensure_block
		caddy_prepare_dirs
		path="$(caddy_site_path "$SITE_NAME")"
	else
		mkdir -p "$NGINX_CONF_D" "$NGINX_LOG_DIR" "$BACKUP_DIR"
		path="$(nginx_site_path "$SITE_NAME")"
	fi
	if [[ -f "$path" ]]; then
		prev="$BACKUP_DIR/$(basename "$path").$(date +%Y%m%d-%H%M%S)"
		cp -a "$path" "$prev" 2>/dev/null || prev=""
	fi
	# 先渲染到同目录临时文件，再原子替换；避免渲染失败时把线上配置截断
	tmp="$(mktemp "${path}.tmp.XXXXXX")" || { err "无法创建临时文件：$path"; return 1; }
	if ! render_site > "$tmp"; then
		err "写入配置失败：$path"
		rm -f "$tmp"
		return 1
	fi
	if [[ -f "$path" ]]; then
		chmod --reference="$path" "$tmp" 2>/dev/null || chmod 644 "$tmp" 2>/dev/null || true
	else
		chmod 644 "$tmp" 2>/dev/null || true
	fi
	if ! mv -f "$tmp" "$path"; then
		err "替换配置失败：$path"
		rm -f "$tmp"
		return 1
	fi
	if [[ "$SITE_ENGINE" == "caddy" ]]; then apply_caddy || applied=0; else apply_nginx || applied=0; fi
	if [[ "$applied" == "1" ]]; then
		ok "配置已生效：$path"
		return 0
	fi
	err "引擎拒绝了新配置，正在回滚…"
	if [[ -n "$prev" && -f "$prev" ]]; then
		cp -a "$prev" "$path"
		warn "已回滚到上一版配置：$prev"
	else
		rm -f "$path"
		warn "新配置已删除。"
	fi
	local reapply_rc=0
	if [[ "$SITE_ENGINE" == "caddy" ]]; then apply_caddy || reapply_rc=$?; else apply_nginx || reapply_rc=$?; fi
	if [[ "$reapply_rc" -ne 0 ]]; then
		err "回滚后引擎仍拒绝配置（退出码 $reapply_rc），请手动检查 $path"
	fi
	return 1
}

self_install() {
	local src="$0" quiet="${1:-}" installed=0 cur
	[[ -f "$src" ]] || return 0
	src="$(cd "$(dirname "$src")" 2>/dev/null && pwd)/$(basename "$src")"
	[[ -n "$src" && "$src" == *"/"* ]] || return 0

	cur="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$BIN_PATH" 2>/dev/null | head -n1)"
	if [[ ! -f "$BIN_PATH" || "$cur" != "$VERSION" ]]; then
		mkdir -p "$(dirname "$BIN_PATH")" 2>/dev/null || return 0
		if cp -f "$src" "$BIN_PATH" 2>/dev/null; then
			chmod 755 "$BIN_PATH" 2>/dev/null || true
			installed=1
		fi
	fi

	# 快捷入口：emby -> emby-rp（不覆盖已有同名命令，包括指向别处的软链）
	if [[ -f "$BIN_PATH" && "$ALIAS_PATH" != "$BIN_PATH" ]]; then
		if [[ -L "$ALIAS_PATH" ]]; then
			if [[ "$(readlink "$ALIAS_PATH" 2>/dev/null)" != "$BIN_PATH" ]]; then
				[[ "$quiet" == "quiet" ]] || warn "快捷命令 $ALIAS_PATH 已存在且指向别处，未覆盖。"
			fi
		elif [[ ! -e "$ALIAS_PATH" ]]; then
			ln -s "$BIN_PATH" "$ALIAS_PATH" 2>/dev/null || true
		fi
	fi

	if [[ $installed -eq 1 ]]; then
		[[ "$quiet" == "quiet" ]] || info "已装到 $BIN_PATH（v$VERSION），快捷命令：${ALIAS_NAME}"
	fi
	return 0
}

# ---------- nginx 的 ACME 流程 ----------
nginx_acme_prepare() {
	mkdir -p "${ACME_WEBROOT}/.well-known/acme-challenge" "$NGINX_CONF_D"
	local path; path="$(nginx_site_path "$SITE_NAME")"
	{
		SITE_HEAD_COMMENT
		printf 'server {\n'
		printf '    listen %s;\n' "$SITE_HTTP_PORT"
		ipv6_enabled && printf '    listen [::]:%s;\n' "$SITE_HTTP_PORT"
		printf '    server_name %s;\n\n' "$SITE_DOMAIN"
		printf '    location ^~ /.well-known/acme-challenge/ {\n'
		printf '        root %s;\n' "$ACME_WEBROOT"
		printf '        default_type text/plain;\n'
		printf '    }\n'
		printf '}\n'
	} > "$path"
	apply_nginx
}

cert_obtain_nginx() {
	local mail="$1" out rc
	install_certbot || return 1
	info "先以 HTTP 模式开放 ACME 校验路径…"
	nginx_acme_prepare || warn "临时 HTTP 配置未生效，仍尝试签发。"
	out="$(certbot certonly --webroot -w "$ACME_WEBROOT" -d "$SITE_DOMAIN" \
		--non-interactive --agree-tos --email "$mail" \
		--keep-until-expiring --expand 2>&1)"
	rc=$?
	printf '%s\n' "$out" | sed 's/^/    /'
	if [[ $rc -ne 0 ]]; then
		err "证书签发失败。常见原因：域名未解析到本机、80 端口不通、CDN 未放行 /.well-known。"
		err "如果报错里出现 IPv6 地址（如 2400:...），检查域名的 AAAA 记录：要么让本机 nginx 监听 [::]:80（新版已默认加上），要么暂时删掉 AAAA 记录重试。"
		return 1
	fi
	[[ -f "/etc/letsencrypt/live/${SITE_DOMAIN}/fullchain.pem" ]]
}

# =============================================================================
#  add
# =============================================================================
cmd_add() {
	local interactive=0
	[[ $# -eq 0 ]] && interactive=1
	OVERWRITE_BACKUP_DIR=""  # 本次 add 的旧站备份目录（菜单里连用两次时不串）

	local domain="" engine="" mode="" prefix="" strip="0" frontend="" upstream=""
	local tls="" cert="" key="" email="" name="" http_port="" https_port=""
	local cf="0" insecure="0" access_log="1" yes=0 force=0 pick host_mode="" host_value="" rewrites="" http2=""

	while [[ $# -gt 0 ]]; do
		# 需要值的选项放在最后且没给值时，shift 2 会失败且不移动，导致无限循环
		case "$1" in
			-d|--domain|-e|--engine|-m|--mode|-p|--prefix|-F|--frontend|-u|--upstream|\
			--tls|--cert|--key|--email|-n|--name|--http-port|--https-port|\
			--host-mode|--upstream-host|-R|--rewrite|--http2)
				[[ $# -ge 2 ]] || die "选项 $1 缺少参数值" ;;
		esac
		case "$1" in
			-d|--domain)   domain="${2:-}"; shift 2 ;;
			-e|--engine)   engine="${2:-}"; shift 2 ;;
			-m|--mode)     mode="${2:-}"; shift 2 ;;
			-p|--prefix)   prefix="${2:-}"; shift 2 ;;
			--strip)       strip="1"; shift ;;
			--keep)        strip="0"; shift ;;
			-F|--frontend) frontend="${2:-}"; shift 2 ;;
			-u|--upstream) upstream="${2:-}"; shift 2 ;;
			--tls)         tls="${2:-}"; shift 2 ;;
			--cert)        cert="${2:-}"; shift 2 ;;
			--key)         key="${2:-}"; shift 2 ;;
			--email)       email="${2:-}"; shift 2 ;;
			-n|--name)     name="${2:-}"; shift 2 ;;
			--http-port)   http_port="${2:-}"; shift 2 ;;
			--https-port)  https_port="${2:-}"; shift 2 ;;
			--http2)
				http2="${2:-}"
				case "$http2" in
					on|off) shift 2 ;;
					*) die "--http2 只能是 on 或 off（当前 HTTP/2 有未认证 RCE 风险，默认 off）" ;;
				esac ;;
			--cf)          cf="1"; shift ;;
			--upstream-insecure) insecure="1"; shift ;;
			--no-log)      access_log="0"; shift ;;
			--host-mode)   host_mode="${2:-}"; shift 2 ;;
			--upstream-host) host_mode="value"; host_value="${2:-}"; shift 2 ;;
			-R|--rewrite)
				local rv="${2:-}" rn="${3:-}"
				if [[ "$rn" != "" && "$rn" != -* ]]; then
					rv="$rv=>$rn"; shift 3
				else
					shift 2
				fi
				case "$rv" in
					*=) die "--rewrite 参数被 shell 当成重定向了（末尾的 = 后面那个 > 被吃掉了）。用引号包起来：--rewrite 'old.com=>new.com'" ;;
				esac
				rewrites="${rewrites:+$rewrites }$rv" ;;
			--force)       force=1; shift ;;
			-y|--yes)      yes=1; shift ;;
			-h|--help)     usage; return 0 ;;
			*) die "未知参数：$1（--help 查看帮助）" ;;
		esac
	done

	need_root add

	# ---------- 域名 ----------
	if [[ -z "$domain" ]]; then
		[[ $yes -eq 1 ]] && die "缺少 --domain"
		domain="$(ask "主域名（对外访问用的域名）")"
	fi
	domain="$(printf '%s' "$domain" | tr '[:upper:]' '[:lower:]' | sed 's#^https\?://##; s#/.*##; s#:[0-9]*$##')"
	[[ -n "$domain" ]] || die "域名不能为空"
	[[ "$domain" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?\.[a-z]{2,}$ ]] || die "域名格式不对：$domain"

	# ---------- 站点名冲突（提前检查，别问完全部才失败） ----------
	[[ -n "$name" ]] || name="$(gen_name_from_domain "$domain")"
	[[ -n "$name" ]] || name="site"
	valid_site_name "$name" || die "站点名只能用字母、数字、. _ -，且不能包含 ..：$name"
	if [[ -f "$SITES_DIR/${name}.conf" ]]; then
		local old_domain
		old_domain="$(sed -n 's/^SITE_DOMAIN=//p' "$SITES_DIR/${name}.conf" 2>/dev/null | tr -d "'\"" | head -n1)"
		warn "站点 ${name} 已存在（域名 ${old_domain:-未知}）"
		if [[ $force -eq 1 ]]; then
			info "--force：先拆除旧配置，再按新参数重建"
			site_teardown "$name" || die "拆除旧站点失败"
		elif [[ $yes -eq 1 ]]; then
			die "站点 $name 已存在。加 --force 覆盖，或 -n <名字> 换个站点名，或先 ${CMD_NAME} remove $name"
		elif confirm "覆盖已有站点 $name？（旧配置会被替换）" n; then
			site_teardown "$name" || die "拆除旧站点失败"
		else
			die "已取消。可加 -n <名字> 换个站点名，或先 ${CMD_NAME} remove $name"
		fi
	fi

	# ---------- 引擎 ----------
	if [[ -z "$engine" ]]; then
		engine="caddy"
		if [[ $yes -eq 0 ]]; then
			printf '  1) Caddy   %s自动申请 HTTPS，零额外配置%s\n' "$C_D" "$C_0" >&2
			printf '  2) Nginx   %s配 certbot，适合已有 nginx 的机器%s\n' "$C_D" "$C_0" >&2
			pick="$(ask "选择引擎" "1")"
			case "$pick" in
				1|[Cc]addy) engine="caddy" ;;
				2|[Nn]ginx) engine="nginx" ;;
				*) die "无效选项：$pick" ;;
			esac
		fi
	fi
	case "$engine" in caddy|nginx) ;; *) die "--engine 只能是 caddy 或 nginx" ;; esac

	if [[ -n "${rewrites:-}" && "$engine" != "nginx" ]]; then
		die "--rewrite（修改响应体里的推流域名）依赖 nginx 的 sub_filter，Caddy 原生不支持；请改用 -e nginx"
	fi
	if [[ "${http2:-off}" == "on" && "$engine" != "nginx" ]]; then
		die "--http2 on 仅支持 nginx（Caddy 渲染不使用该选项）；请改用 -e nginx 或 --http2 off"
	fi

	# ---------- 模式（只支持 path 网关）----------
	# 旧脚本的 split（前后端分离）/ standalone（独立反代）已移除。
	# 传 -m path 明确、传 -m split/standalone 会明确报错并提示替代方案，其它值报无效。
	if [[ -n "$mode" && "$mode" != "path" ]]; then
		case "$mode" in
			split|standalone) die "-m $mode 已移除（v1.3.2 起只支持 path 路径网关）。前后端分离请用两条 path + --rewrite。" ;;
			*) die "--mode 只支持 path" ;;
		esac
	fi
	mode="path"

	# 网关本身不绑定上游；每条路径的源站由 `route add` 单独指定
	prefix="/"; frontend=""; upstream=""

	# ---------- TLS ----------
	if [[ -z "$tls" ]]; then
		tls="auto"
		if [[ $yes -eq 0 ]]; then
			printf '  1) auto  Caddy/certbot 自动申请 Let'"'"'s Encrypt%s\n' "" >&2
			printf '  2) file  使用已有证书文件\n' >&2
			printf '  3) none  不启用 HTTPS\n' >&2
			pick="$(ask "TLS 方式" "1")"
			case "$pick" in
				1|auto) tls="auto" ;;
				2|file) tls="file" ;;
				3|none) tls="none" ;;
				*) die "无效选项：$pick" ;;
			esac
		fi
	fi
	case "$tls" in auto|file|none) ;; *) die "--tls 只能是 auto / file / none" ;; esac
	if [[ "$tls" == "file" ]]; then
		[[ -n "$cert" ]] || cert="$(ask "证书 fullchain 路径")"
		[[ -n "$key" ]] || key="$(ask "私钥路径")"
		[[ -r "$cert" ]] || die "证书不存在或不可读：$cert"
		[[ -r "$key" ]] || die "私钥不存在或不可读：$key"
	fi
	if [[ "$tls" == "auto" && -z "$email" ]]; then
		email="$(default_email_for "$domain")"
		[[ $yes -eq 0 ]] && email="$(ask "Let's Encrypt 联系邮箱" "$email")"
	fi
	[[ -z "$http_port" ]] && http_port="80"
	if [[ "$tls" == "none" ]]; then
		[[ -z "$https_port" ]] && https_port="80"
	else
		[[ -z "$https_port" ]] && https_port="443"
	fi
	valid_port "$http_port"  || die "HTTP 端口不合法：$http_port"
	valid_port "$https_port" || die "HTTPS 端口不合法：$https_port"

	[[ -z "$host_mode" ]] && host_mode="upstream"
	case "$host_mode" in
		upstream|client|upstream-port|value) ;;
		*) die "--host-mode 只能是 upstream / client / upstream-port / value" ;;
	esac
	if [[ "$host_mode" == "value" ]]; then
		[[ -n "$host_value" ]] || die "--upstream-host 需要给一个 Host 值"
		valid_host_value "$host_value" || die "--upstream-host 只允许字母、数字、. _ - ~：$host_value"
	fi

	# ---------- 自签源站自动识别 ----------
	if [[ "$upstream" == https://* && "$insecure" == "0" ]]; then
		if ! curl -sS -o /dev/null --max-time 6 "$upstream" 2>/dev/null; then
			if curl -sk -o /dev/null --max-time 6 "$upstream" 2>/dev/null; then
				warn "源站证书不被信任（自签），已自动开启 --upstream-insecure"
				insecure="1"
			fi
		fi
	fi

	# ---------- 端口占用 ----------
	if ! engine_running "$engine"; then
		local p
		for p in "$http_port" "$https_port"; do
			if port_in_use "$p"; then
				warn "端口 $p 已被占用："
				port_holders "$p" | sed 's/^/    /' >&2
				if [[ $yes -eq 0 ]]; then
					confirm "仍然继续？" n || return 1
				fi
			fi
		done
	fi

	# ---------- 引擎 ----------
	hr
	if [[ "$engine" == "caddy" ]]; then install_caddy; else install_nginx; fi

	# ---------- 写入站点元数据 ----------
	reset_site_vars
	SITE_NAME="$name"
	SITE_DOMAIN="$domain"
	SITE_ENGINE="$engine"
	SITE_MODE="$mode"
	SITE_PREFIX="$prefix"
	SITE_STRIP="$strip"
	SITE_FRONTEND="$frontend"
	SITE_UPSTREAM="$upstream"
	SITE_TLS="$tls"
	SITE_CERT="$cert"
	SITE_KEY="$key"
	SITE_EMAIL="$email"
	SITE_HTTP_PORT="$http_port"
	SITE_HTTPS_PORT="$https_port"
	SITE_CF="$cf"
	SITE_UPSTREAM_INSECURE="$insecure"
	SITE_ACCESS_LOG="$access_log"
	SITE_HTTP2="${http2:-off}"
	SITE_HOST_MODE="${host_mode:-upstream}"
	SITE_HOST_VALUE="$host_value"
	# --rewrite from[=>to]，只写 from 时换成本站域名
	SITE_REWRITES=""
	if [[ -n "$rewrites" ]]; then
		local rk rf rt
		for rk in $rewrites; do
			if [[ "$rk" == *"=>"* ]]; then
				rf="${rk%%=>*}"; rt="${rk#*=>}"
			else
				rf="$rk"; rt="$domain"
			fi
			[[ -n "$rf" && -n "$rt" ]] || continue
			valid_rewrite_token "$rf" || die "--rewrite 的旧域名含非法字符：$rf"
			valid_rewrite_token "$rt" || die "--rewrite 的新域名含非法字符：$rt"
			SITE_REWRITES="${SITE_REWRITES:+$SITE_REWRITES }$rf=>$rt"
		done
	fi
	save_site

	# path 网关：初始化空路由表（--force 重建时先清掉旧的）
	if [[ "$mode" == "path" ]]; then
		mkdir -p "$ROUTES_DIR"
		: > "$(routes_file "$name")"
	fi

	# ---------- 证书 ----------
	if [[ "$tls" == "auto" && "$engine" == "nginx" ]]; then
		if ! cert_obtain_nginx "$email"; then
			rm -f "$SITES_DIR/${name}.conf" "$(nginx_site_path "$name")"
			if site_restore_overwrite "$name"; then
				die "证书签发失败，覆盖前的旧站点已恢复。"
			fi
			apply_nginx >/dev/null 2>&1 || true
			die "证书签发失败，已删除站点记录与临时 HTTP 配置。"
		fi
		ok "证书就绪：/etc/letsencrypt/live/${domain}/"
	fi

	# ---------- 落地 ----------
	if ! site_apply; then
		rm -f "$SITES_DIR/${name}.conf"
		if site_restore_overwrite "$name"; then
			die "新配置未生效，覆盖前的旧站点已恢复。"
		fi
		die "站点未写入，已回滚。"
	fi

	hr
	ok "站点 $name 创建完成"
	printf '   访问地址   %s\n' "$(site_public_base)"
	printf '   上游       (按路径分别指定)\n'
	printf '   模式       路径网关（零路由，需继续用 route add 添加）\n'
	printf '\n%s下一步：添加路径%s\n' "$C_B" "$C_0"
	printf '   %s route add -d %s -p /zz -u https://emby.example.com -y\n' "$CMD_NAME" "$domain"
	printf '   %s route add -d %s -p /推流路径 -u https://stream.example.com -y\n' "$CMD_NAME" "$domain"
	printf '   %s route list -d %s\n' "$CMD_NAME" "$domain"
	printf '   %s播放器要填「路径」字段、且会自己带前缀（如 SenPlayer），官方 Emby App 不适用。%s\n' "$C_D" "$C_0"
	printf '\n'
	self_install
	info "自检：${CMD_NAME} check ${name}"
	return 0
}

# =============================================================================
#  list / status
# =============================================================================
cmd_list() {
	local names; names="$(list_site_names)"
	if [[ -z "$names" ]]; then
		info "还没有任何站点。执行 ${CMD_NAME} add 开始创建。"
		return 0
	fi
	printf '%s%-12s %-30s %-6s %-11s %-10s %s%s\n' \
		"$C_B" "NAME" "DOMAIN" "ENGINE" "MODE" "PREFIX" "TLS" "$C_0"
	hr
	local n
	while read -r n; do
		[[ -n "$n" ]] || continue
		load_site "$n" || continue
		local prefix_disp
		prefix_disp="$([[ $(route_count "$SITE_NAME") -gt 0 ]] && printf '%s条路由' "$(route_count "$SITE_NAME")" || printf '空')"
		printf '%-12s %-30s %-6s %-11s %-10s %s\n' \
			"$SITE_NAME" "$SITE_DOMAIN" "$SITE_ENGINE" "$SITE_MODE" "$prefix_disp" "$SITE_TLS"
	done <<< "$names"
	hr
	printf '%s共 %s 个站点%s\n' "$C_D" "$(site_count)" "$C_0"
}

cmd_status() {
	need_root status
	local name="${1:-}"
	[[ -n "$name" ]] || name="$(pick_site)"
	load_site "$name" || die "站点不存在：$name"

	local base; base="$(site_public_base)"
	local cpath; cpath="$(site_cert_file)"
	local cfg
	if [[ "$SITE_ENGINE" == "caddy" ]]; then cfg="$(caddy_site_path "$SITE_NAME")"
	else cfg="$(nginx_site_path "$SITE_NAME")"; fi

	hr
	printf '%s%s%s  ·  %s\n' "$C_B" "$SITE_NAME" "$C_0" "$base"
	hr
	printf '  引擎        %s\n' "$SITE_ENGINE"
	printf '  运行状态    %s\n' "$(engine_running "$SITE_ENGINE" && printf 'running' || printf 'stopped')"
	printf '  模式        路径网关\n'
	printf '  路由数      %s\n' "$(route_count "$SITE_NAME")"
	local line
	while IFS= read -r line; do
		[[ -z "$line" || "$line" == \#* ]] && continue
		IFS='|' read -r R_PATH R_UPSTREAM R_STRIP R_INSECURE R_REWRITES R_HOST_MODE R_HOST_VALUE R_CF <<< "$line"
		printf '    %-12s -> %s\n' "$R_PATH" "$R_UPSTREAM"
	done < <(cat "$(routes_file "$SITE_NAME")" 2>/dev/null)
	printf '  提示        用 %s route list -d %s 管理路径\n' "$CMD_NAME" "$SITE_DOMAIN"
	printf '  TLS         %s\n' "$SITE_TLS"
	printf '  证书到期    %s\n' "$(cert_expiry_of "$cpath")"
	printf '  监听        %s / %s\n' "$SITE_HTTP_PORT" "$SITE_HTTPS_PORT"
	if [[ "$SITE_ENGINE" == "nginx" && "$SITE_TLS" != "none" ]]; then
		# 元数据里的 SITE_HTTP2 是期望值；1.1.3 之前建的站重渲染前，线上配置可能还开着 h2
		local live_h2="off"
		if [[ -f "$cfg" ]] && grep -Eq 'http2 on;|listen [^;]* ssl http2' "$cfg"; then live_h2="on"; fi
		if [[ "${SITE_HTTP2:-off}" == "on" ]]; then
			printf '  HTTP/2      on（注意：nginx 1.9.5–1.31.8 有 CVE-2026-123007 未认证 RCE）\n'
		elif [[ "$live_h2" == "on" ]]; then
			printf '  HTTP/2      off（但线上配置仍开着 h2，请 add --force 重新渲染）\n'
		else
			printf '  HTTP/2      off\n'
		fi
	fi
	printf '  配置文件    %s\n' "$cfg"
	printf '  创建时间    %s\n' "${SITE_CREATED:-—}"
	hr
}

# =============================================================================
#  route（path 网关模式）
# =============================================================================
# 按域名找到 path 网关站点名；找不到或不是 path 模式则报错
find_gateway_by_domain() {
	local want="$1" n
	[[ -n "$want" ]] || die "缺少 -d <域名>（网关的主域名）"
	for n in $(list_site_names); do
		load_site "$n" || continue
		if [[ "$SITE_DOMAIN" == "$want" && "$SITE_MODE" == "path" ]]; then
			printf '%s' "$n"; return 0
		fi
	done
	return 1
}

GW_FOUND=""
route_gateway_site() {
	# 关键：不能用命令替换调用本函数——load_site 设置的 SITE_* 是全局变量，
	# 命令替换会在子 shell 中执行，导致 SITE_ENGINE/SITE_NAME 等丢失（曾误走 caddy 分支）。
	# 改为把网关名与已加载的站点变量都留在当前 shell，调用方读 GW_FOUND。
	local domain="$1" gw
	GW_FOUND=""
	gw="$(find_gateway_by_domain "$domain")" || die "找不到域名 $domain 的 path 网关。先用 ${CMD_NAME} add -d $domain -m path -y 创建网关。"
	load_site "$gw" || die "读取网关 $gw 失败"
	GW_FOUND="$gw"
}

cmd_route_add() {
	need_root "route add"
	local domain="" path="" upstream="" strip="-1" insecure="0" rewrites=""
	local host_mode="" host_value="" cf="0" yes=0 force=0
	local a
	while [[ $# -gt 0 ]]; do
		case "$1" in
			-d|--domain|-p|--path|-u|--upstream|-R|--rewrite|--host-mode|--upstream-host)
				[[ $# -ge 2 ]] || die "选项 $1 缺少参数值" ;;
		esac
		case "$1" in
			-d|--domain)   domain="${2:-}"; shift 2 ;;
			-p|--path)     path="${2:-}"; shift 2 ;;
			-u|--upstream) upstream="${2:-}"; shift 2 ;;
			--strip)       strip="1"; shift ;;
			--keep)        strip="0"; shift ;;
			--upstream-insecure) insecure="1"; shift ;;
			--cf)          cf="1"; shift ;;
			--host-mode)   host_mode="${2:-}"; shift 2 ;;
			--upstream-host) host_mode="value"; host_value="${2:-}"; shift 2 ;;
			-R|--rewrite)
				local rv="${2:-}" rn="${3:-}"
				if [[ "$rn" != "" && "$rn" != -* ]]; then rv="$rv=>$rn"; shift 3; else shift 2; fi
				rewrites="${rewrites:+$rewrites }$rv" ;;
			--force) force=1; shift ;;
			-y|--yes) yes=1; shift ;;
			-h|--help) usage_route; return 0 ;;
			*) die "route add 未知参数：$1" ;;
		esac
	done

	route_gateway_site "$domain" || return 1
	local gw="$GW_FOUND"
	[[ -n "$gw" ]] || return 1

	# 路径：path 模式默认 strip（播放器自己带前缀）
	[[ -n "$path" ]] || die "缺少 -p <路径>，如 -p /emby"
	path="$(normalize_route_path "$path")"
	validate_route_path "$path"
	if [[ "$strip" == "-1" ]]; then strip="1"; fi
	check_route_overlap "$gw" "$path"

	# 上游
	[[ -n "$upstream" ]] || die "缺少 -u <上游 URL>"
	upstream="$(strip_trailing_slash "$upstream")"
	upstream="$(normalize_upstream "$upstream")"
	validate_upstream "$upstream"

	# 自签自动识别
	if [[ "$upstream" == https://* && "$insecure" == "0" ]]; then
		if ! curl -sS -o /dev/null --max-time 6 "$upstream" 2>/dev/null; then
			if curl -sk -o /dev/null --max-time 6 "$upstream" 2>/dev/null; then
				warn "源站证书不被信任（自签），已自动开启 --upstream-insecure"
				insecure="1"
			fi
		fi
	fi

	# rewrite 校验（仅 nginx 网关；Caddy 的 sub_filter 不支持）
	if [[ -n "$rewrites" ]]; then
		if [[ "$SITE_ENGINE" != "nginx" ]]; then
			die "--rewrite 依赖 nginx 的 sub_filter，当前网关引擎是 $SITE_ENGINE。"
		fi
		local rk rf rt
		local normalized=""
		for rk in $rewrites; do
			if [[ "$rk" == *"=>"* ]]; then rf="${rk%%=>*}"; rt="${rk#*=>}"; else rf="$rk"; rt="$domain"; fi
			valid_rewrite_token "$rf" || die "--rewrite 旧域名含非法字符：$rf"
			valid_rewrite_token "$rt" || die "--rewrite 新域名含非法字符：$rt"
			normalized="${normalized:+$normalized }$rf=>$rt"
		done
		rewrites="$normalized"
	fi

	[[ -z "$host_mode" ]] && host_mode="upstream"
	case "$host_mode" in upstream|client|upstream-port|value) ;; *) die "--host-mode 只能是 upstream/client/upstream-port/value" ;; esac
	if [[ "$host_mode" == "value" ]]; then
		[[ -n "$host_value" ]] || die "--upstream-host 需要一个 Host 值"
		valid_host_value "$host_value" || die "--upstream-host 只允许字母数字. _ - ~：$host_value"
	fi

	append_route "$gw" "$path" "$upstream" "$strip" "$insecure" "$rewrites" "$host_mode" "$host_value" "$cf"
	if ! site_apply; then
		delete_route "$gw" "$path" >/dev/null 2>&1 || true
		die "路由未生效，已回滚。"
	fi
	self_install quiet
	hr
	ok "路由已添加：$path -> $upstream"
	printf '   访问地址   %s%s/\n' "$(site_public_base)" "$path"
	printf '   前缀处理   %s\n' "$([[ "$strip" == "1" ]] && printf 'strip 剥离（播放器自己带路径）' || printf 'keep 保留')"
	info "自检：${CMD_NAME} route check -d $domain -p $path"
}

cmd_route_remove() {
	need_root "route remove"
	local domain="" path="" yes=0 a
	while [[ $# -gt 0 ]]; do
		case "$1" in
			-d|--domain|-p|--path) [[ $# -ge 2 ]] || die "选项 $1 缺少参数值" ;;
		esac
		case "$1" in
			-d|--domain) domain="${2:-}"; shift 2 ;;
			-p|--path)   path="${2:-}"; shift 2 ;;
			-y|--yes) yes=1; shift ;;
			-h|--help) usage_route; return 0 ;;
			*) die "route remove 未知参数：$1" ;;
		esac
	done
	route_gateway_site "$domain" || return 1
	local gw="$GW_FOUND"
	[[ -n "$gw" ]] || return 1
	[[ -n "$path" ]] || die "缺少 -p <路径>"
	path="$(normalize_route_path "$path")"
	find_route "$gw" "$path" || die "路径 $path 不存在（route list -d $domain 查看）"
	[[ $yes -eq 1 ]] || { confirm "删除路径 $path（-> $R_UPSTREAM）？" n || { info "已取消。"; return 0; }; }
	delete_route "$gw" "$path" || die "删除路由失败"
	site_apply || warn "配置重载失败，请手动检查"
	ok "已删除路径：$path"
}

cmd_route_list() {
	local domain="" a
	while [[ $# -gt 0 ]]; do
		case "$1" in
			-d|--domain) domain="${2:-}"; shift 2 ;;
			-h|--help) usage_route; return 0 ;;
			*) die "route list 未知参数：$1" ;;
		esac
	done
	route_gateway_site "$domain" || return 1
	local gw="$GW_FOUND"
	[[ -n "$gw" ]] || return 1
	local f; f="$(routes_file "$gw")"
	hr
	printf '%s路径网关：%s  (%s)%s\n' "$C_B" "$SITE_DOMAIN" "$(engine_running "$SITE_ENGINE" && printf running || printf stopped)" "$C_0"
	printf '%s访问根：%s%s\n' "$C_D" "$(site_public_base)" "$C_0"
	hr
	if [[ ! -f "$f" || "$(route_count "$gw")" -eq 0 ]]; then
		info "还没有路由。用 ${CMD_NAME} route add -d $domain -p /路径 -u 上游 添加。"
		hr
		return 0
	fi
	printf '%-14s %-6s %-40s %s\n' "PATH" "STRIP" "UPSTREAM" "REWRITE"
	local line
	while IFS= read -r line || [[ -n "$line" ]]; do
		[[ -z "$line" || "$line" == \#* ]] && continue
		IFS='|' read -r R_PATH R_UPSTREAM R_STRIP R_INSECURE R_REWRITES R_HOST_MODE R_HOST_VALUE R_CF <<< "$line"
		printf '%-14s %-6s %-40s %s\n' "$R_PATH" "$([[ "$R_STRIP" == "1" ]] && printf strip || printf keep)" \
			"$R_UPSTREAM" "${R_REWRITES:-—}"
	done < "$f"
	hr
	printf '%s共 %s 条路由%s\n' "$C_D" "$(route_count "$gw")" "$C_0"
}

# 单条路由自检
cmd_route_check() {
	need_root "route check"
	local domain="" path="" a
	while [[ $# -gt 0 ]]; do
		case "$1" in
			-d|--domain|-p|--path) [[ $# -ge 2 ]] || die "选项 $1 缺少参数值" ;;
		esac
		case "$1" in
			-d|--domain) domain="${2:-}"; shift 2 ;;
			-p|--path)   path="${2:-}"; shift 2 ;;
			-h|--help) usage_route; return 0 ;;
			*) die "route check 未知参数：$1" ;;
		esac
	done
	route_gateway_site "$domain" || return 1
	local gw="$GW_FOUND"
	[[ -n "$gw" ]] || return 1
	local base scheme port
	base="$(site_public_base)"; scheme="http"; port="$SITE_HTTP_PORT"
	if [[ "$SITE_TLS" != "none" ]]; then scheme="https"; port="$SITE_HTTPS_PORT"; fi

	local targets=()
	if [[ -n "$path" ]]; then
		path="$(normalize_route_path "$path")"
		find_route "$gw" "$path" || die "路径 $path 不存在"
		targets+=("$path")
	else
		while read -r p; do [[ -n "$p" ]] && targets+=("$p"); done < <(list_routes "$gw")
	fi
	[[ ${#targets[@]} -gt 0 ]] || die "网关 $domain 还没有路由"

	local p up
	hr
	printf '%s路由自检：%s%s\n' "$C_B" "$domain" "$C_0"
	hr
	if engine_running "$SITE_ENGINE"; then ok "1. $SITE_ENGINE 运行中"; else err "1. $SITE_ENGINE 未运行"; fi
	local i=2 c
	for p in "${targets[@]}"; do
		find_route "$gw" "$p" || continue
		up="${R_UPSTREAM%/}/System/Info/Public"
		c="$(_http_code "$up")"
		case "$c" in 2*) ok "$i. 源站可达 ($c)  $p -> $R_UPSTREAM" ;; *) warn "$i. 源站 $c  $p -> $R_UPSTREAM" ;; esac
		i=$((i+1))
		c="$(_http_code --resolve "${SITE_DOMAIN}:${port}:127.0.0.1" "${base}${p}/System/Info/Public")"
		case "$c" in 2*) ok "$i. 业务路径 $c  ${base}${p}/" ;; *) warn "$i. 业务路径 $c  ${base}${p}/" ;; esac
		i=$((i+1))
	done
	hr
}

cmd_route() {
	local sub="${1:-}"; [[ $# -gt 0 ]] && shift
	case "$sub" in
		add)   cmd_route_add "$@" ;;
		remove|rm|del) cmd_route_remove "$@" ;;
		list|ls)       cmd_route_list "$@" ;;
		check|test)    cmd_route_check "$@" ;;
		-h|--help|"")  usage_route ;;
		*) die "未知 route 子命令：$sub（${CMD_NAME} route --help）" ;;
	esac
}

# =============================================================================
#  check
# =============================================================================
_http_code() {
	local c
	c="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 8 "$@" 2>/dev/null)"
	[[ -n "$c" ]] || c="000"
	printf '%s' "$c"
}

cmd_check() {
	need_root check
	local name="${1:-}"
	[[ -n "$name" ]] || name="$(pick_site)"
	load_site "$name" || die "站点不存在：$name"

	# path 网关的业务路径由 route check 逐条检查，这里只做引擎/健康探针/证书
	if [[ "$SITE_MODE" == "path" ]]; then
		cmd_route_check -d "$SITE_DOMAIN"
		return $?
	fi

	local base scheme port path
	base="$(site_public_base)"
	scheme="http"; port="$SITE_HTTP_PORT"
	if [[ "$SITE_TLS" != "none" ]]; then scheme="https"; port="$SITE_HTTPS_PORT"; fi
	path=""

	local up="${SITE_UPSTREAM%/}/System/Info/Public"
	local local_base="${scheme}://127.0.0.1:${port}"
	hr
	printf '%s自检：%s%s\n' "$C_B" "$SITE_NAME" "$C_0"
	hr

	# 1. 引擎
	if engine_running "$SITE_ENGINE"; then ok "1. $SITE_ENGINE 运行中"; else err "1. $SITE_ENGINE 未运行：systemctl status $SITE_ENGINE"; fi

	# 2. 源站直连
	local c; c="$(_http_code "$up")"
	case "$c" in
		2*) ok "2. 源站可达（$c）$up" ;;
		000) err "2. 源站不通：$up" ;;
		*) warn "2. 源站返回 $c（可能需要 API Key，连通性本身正常）" ;;
	esac

	# 3. 本机健康探针
	c="$(_http_code --resolve "${SITE_DOMAIN}:${port}:127.0.0.1" "${base}/_emby_rp_health")"
	if [[ "$c" == "200" ]]; then ok "3. 健康探针 200（本机 $local_base）"; else err "3. 健康探针异常：$c"; fi

	# 4. 业务路径
	local biz="${base}${path}/System/Info/Public"
	c="$(_http_code --resolve "${SITE_DOMAIN}:${port}:127.0.0.1" "$biz")"
	case "$c" in
		2*) ok "4. 业务路径 $c：$biz" ;;
		000) err "4. 业务路径不可达：$biz" ;;
		*) warn "4. 业务路径返回 $c：$biz" ;;
	esac

	# 5. WebSocket 升级
	local ws="${base}${path}/embywebsocket?api_key=probe&deviceId=probe"
	local wc
	wc="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 8 --http1.1 \
		--resolve "${SITE_DOMAIN}:${port}:127.0.0.1" \
		-H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
		-H 'Sec-WebSocket-Key: ZW1ieS1ycC1wcm9iZS0xMjM0' "$ws" 2>/dev/null || printf '000')"
	case "$wc" in
		101) ok "5. WebSocket 升级成功（101）" ;;
		000) err "5. WebSocket 不可达" ;;
		4*|5*) warn "5. WebSocket 链路已通，上游返回 $wc（API Key 无效时正常）" ;;
		*)    warn "5. WebSocket 返回 $wc" ;;
	esac

	# 6. 证书
	if [[ "$scheme" == "https" ]]; then
		local end
		end="$(openssl s_client -connect "127.0.0.1:${port}" -servername "$SITE_DOMAIN" </dev/null 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | sed 's/^notAfter=//')"
		if [[ -n "$end" ]]; then ok "6. 证书到期：$end"; else warn "6. 未能读取线上证书"; fi
	fi

	hr
	info "路径网关请逐路由自检：${CMD_NAME} route check -d ${SITE_DOMAIN}"
	return 0
}

# =============================================================================
#  logs / remove
# =============================================================================
cmd_logs() {
	local name="" follow=0 a
	for a in "$@"; do
		case "$a" in
			-f|--follow) follow=1 ;;
			-*) die "未知参数：$a" ;;
			*) [[ -z "$name" ]] && name="$a" ;;
		esac
	done
	[[ -n "$name" ]] || name="$(pick_site)"
	load_site "$name" || die "站点不存在：$name"
	local f
	if [[ "$SITE_ENGINE" == "caddy" ]]; then f="$CADDY_LOG_DIR/emby-rp-${SITE_NAME}.log"
	else f="$NGINX_LOG_DIR/emby-rp-${SITE_NAME}.log"; fi
	[[ -f "$f" ]] || die "日志尚未生成：$f"
	info "日志：$f"
	if [[ $follow -eq 1 ]]; then tail -n 40 -F "$f"; else tail -n "${EMBY_RP_TAIL:-80}" "$f"; fi
}

# 拆除一个站点的落地物（不动证书、不重载引擎），供 remove 与 add --force 复用。
# 拆除前先把旧站备份到 $BACKUP_DIR，add 失败时可由 site_restore_overwrite 恢复；
# 备份目录记在 OVERWRITE_BACKUP_DIR（cmd_add 开头会清空，避免菜单里连用两次串了）。
site_teardown() {
	local n="$1" lg
	valid_site_name "$n" || die "非法站点名：$n"
	[[ -f "$SITES_DIR/${n}.conf" ]] || return 0
	local bd="$BACKUP_DIR/overwrite-${n}.$(date +%Y%m%d-%H%M%S)"
	mkdir -p "$bd/nginx" "$bd/caddy" 2>/dev/null || { err "无法创建备份目录：$bd"; return 1; }
	local ok=1
	cp -a "$SITES_DIR/${n}.conf" "$bd/" 2>/dev/null || ok=0
	if [[ -f "$(caddy_site_path "$n")" ]]; then cp -a "$(caddy_site_path "$n")" "$bd/" 2>/dev/null || ok=0; fi
	if [[ -f "$(nginx_site_path "$n")" ]]; then cp -a "$(nginx_site_path "$n")" "$bd/" 2>/dev/null || ok=0; fi
	# 日志也要备份，否则 --force 失败回滚后旧日志永久丢失
	for lg in "$NGINX_LOG_DIR/emby-rp-${n}.log" "$NGINX_LOG_DIR/emby-rp-${n}.error.log"; do
		if [[ -f "$lg" ]]; then cp -a "$lg" "$bd/nginx/" 2>/dev/null || ok=0; fi
	done
	for lg in "$CADDY_LOG_DIR/emby-rp-${n}.log" "$CADDY_LOG_DIR/emby-rp-${n}".log.*; do
		[[ -f "$lg" ]] || continue
		cp -a "$lg" "$bd/caddy/" 2>/dev/null || ok=0
	done
	if [[ "$ok" -ne 1 ]]; then
		err "旧站备份不完整，已中止覆盖，未删除任何旧文件"
		return 1
	fi
	OVERWRITE_BACKUP_DIR="$bd"
	rm -f "$(caddy_site_path "$n")" "$(nginx_site_path "$n")"
	rm -f "$NGINX_LOG_DIR/emby-rp-${n}.log" "$NGINX_LOG_DIR/emby-rp-${n}.error.log"
	rm -f "$CADDY_LOG_DIR/emby-rp-${n}.log" "$CADDY_LOG_DIR/emby-rp-${n}".log.*
	rm -f "$SITES_DIR/${n}.conf"
	# path 网关：路由表随站点一起拆除（--force 重建会初始化空表）
	rm -f "$(routes_file "$n")"
	return 0
}

cmd_remove() {
	need_root remove
	local name="${1:-}" purge_cert=0

	[[ -n "$name" ]] || name="$(pick_site)"
	load_site "$name" || die "站点不存在：$name"
	local domain="$SITE_DOMAIN"
	info "即将删除站点 $SITE_NAME（$SITE_DOMAIN）"
	confirm "确认？" n || { info "已取消。"; return 0; }
	confirm_explicit "同时删除 Let's Encrypt 证书？" n && purge_cert=1

	rm -f "$(caddy_site_path "$SITE_NAME")" "$(nginx_site_path "$SITE_NAME")"
	rm -f "$NGINX_LOG_DIR/emby-rp-${SITE_NAME}.log" "$NGINX_LOG_DIR/emby-rp-${SITE_NAME}.error.log"
	rm -f "$CADDY_LOG_DIR/emby-rp-${SITE_NAME}.log"
	rm -f "$SITES_DIR/${SITE_NAME}.conf"
	rm -f "$(routes_file "$SITE_NAME")"
	ok "已删除站点配置"

	if [[ "$SITE_ENGINE" == "caddy" ]]; then
		if [[ "$(site_count)" -eq 0 ]]; then
			caddy_remove_block
			info "已清理 Caddyfile 托管块（无剩余站点）"
		else
			apply_caddy || warn "Caddy 重载失败，请手动检查"
		fi
		systemctl reload caddy >/dev/null 2>&1 || true
	else
		apply_nginx || warn "Nginx 重载失败，请手动检查"
	fi

	if [[ $purge_cert -eq 1 && -d "/etc/letsencrypt/live/${domain}" ]]; then
		if have certbot && certbot delete --cert-name "$domain" --non-interactive >/dev/null 2>&1; then
			ok "已删除证书：$domain"
		else
			warn "证书删除失败：$domain"
		fi
	fi
	[[ "$domain" == "" ]] || true
}

# 恢复 --force 覆盖前备份的旧站（add 失败时调用；无备份返回 1）
site_restore_overwrite() {
	local n="$1" bd="${OVERWRITE_BACKUP_DIR:-}" lg
	valid_site_name "$n" || die "非法站点名：$n"
	[[ -n "$bd" && -d "$bd" && -f "$bd/${n}.conf" ]] || return 1
	local eng
	eng="$(sed -n 's/^SITE_ENGINE=//p' "$bd/${n}.conf" 2>/dev/null | tr -d "'\"" | head -n1)"
	cp -a "$bd/${n}.conf" "$SITES_DIR/${n}.conf" 2>/dev/null
	[[ -f "$bd/${n}.caddy" ]] && cp -a "$bd/${n}.caddy" "$(caddy_site_path "$n")" 2>/dev/null
	[[ -f "$bd/emby-rp-${n}.conf" ]] && cp -a "$bd/emby-rp-${n}.conf" "$(nginx_site_path "$n")" 2>/dev/null
	# 恢复 teardown 备份的旧日志
	for lg in "$bd/nginx"/emby-rp-"${n}".log "$bd/nginx"/emby-rp-"${n}".error.log; do
		[[ -f "$lg" ]] && cp -a "$lg" "$NGINX_LOG_DIR/" 2>/dev/null || true
	done
	for lg in "$bd/caddy"/emby-rp-"${n}".log "$bd/caddy"/emby-rp-"${n}".log.*; do
		[[ -f "$lg" ]] || continue
		cp -a "$lg" "$CADDY_LOG_DIR/" 2>/dev/null || true
	done
	case "$eng" in
		caddy) apply_caddy >/dev/null 2>&1 || true ;;
		nginx) apply_nginx >/dev/null 2>&1 || true ;;
	esac
	return 0
}

# =============================================================================
#  uninstall
# =============================================================================
# Caddy 自动 HTTPS 证书的数据目录候选（Caddy 不走 Let's Encrypt 目录，证书在这里）
caddy_data_dirs() {
	local u h
	u="$(caddy_service_user 2>/dev/null)"; h="$(getent passwd "$u" 2>/dev/null | cut -d: -f6)"
	[[ -n "$h" ]] || h="/var/lib/caddy"
	printf '%s\n' "${XDG_DATA_HOME:-$h/.local/share}/caddy" "/var/lib/caddy/.local/share/caddy" \
		"/root/.local/share/caddy" | awk '!seen[$0]++'
}

residue_audit() {
	info "残留自检…"
	local hits units
	# 不用 -xdev：跨挂载分区扫描（/var、/home 常单独挂载）。
	# 排除虚拟文件系统与容器/包管理的大目录，避免误报和卡顿。
	hits="$(find / \( -path /proc -o -path /sys -o -path /dev -o -path /run \
		-o -path /var/lib/docker -o -path /var/lib/containerd -o -path /snap \
		-o -path /usr/src -o -path /var/cache -o -path /.oldroot -o -path /ags \
		-o -name overlay-upper \) -prune -o \
		\( -iname '*emby-rp*' -o -iname '*emby_rp*' \) -print 2>/dev/null \
		| grep -vE '^/var/lib/dpkg' || true)"
	units="$(systemctl list-unit-files 2>/dev/null | grep -i 'emby-rp' || true)"
	if [[ -z "$hits" && -z "$units" ]]; then
		ok "未发现文件名/单元残留。"
	else
		if [[ -n "$hits" ]]; then
			warn "磁盘上仍有以下文件："
			printf '%s\n' "$hits" | sed 's/^/    /'
		fi
		if [[ -n "$units" ]]; then
			warn "systemd 单元："
			printf '%s\n' "$units" | sed 's/^/    /'
		fi
	fi

	# 包名残留：文件名扫描抓不到「装了却没卸干净」的软件包。
	# 只认 apt 自己判定为孤立（autoremove 会删）且属于 certbot 生态的包，
	# 避免把系统原本就装、仍被别的组件依赖的包误报成残留。
	if have apt-get && [[ "$purge_pkgs" == "1" || "$purge_cert" == "1" ]]; then
		local autoremove_list extra_pkgs
		autoremove_list="$(apt-get autoremove --dry-run 2>/dev/null | grep -E '^Remv ' | awk '{print $2}' || true)"
		extra_pkgs="$(printf '%s\n' "$autoremove_list" | grep -E '^(python3-certbot|python3-acme|python3-josepy)$' || true)"
		# python3 核心包不在 autoremove 列表里（apt 视其为基础包），单独判定：
		# 只有「certbot 由本工具装的 + 该 python3 属 certbot 引入」时，仍在的才算残留。
		# 兼容旧版升级(New state 缺失)：python3 为 auto 且无反向依赖 = 孤立可清。
		if [[ "$(state_get CERTBOT_INSTALLED_BY_US 0)" == "1" ]]; then
			local py3_state2 py3_check=0
			py3_state2="$(state_get PY3_EXISTED_BEFORE __unset__)"
			if [[ "$py3_state2" == "0" ]]; then
				py3_check=1
			elif [[ "$py3_state2" == "__unset__" ]] && dpkg -s python3 >/dev/null 2>&1; then
				local rd2
				rd2="$(apt-cache rdepends --installed python3 2>/dev/null | grep -vE '^python3$|Reverse Depends:|^$' | head -5)"
				[[ -z "$rd2" ]] && apt-mark showauto 2>/dev/null | grep -qx python3 && py3_check=1
			fi
			if [[ "$py3_check" == "1" ]]; then
				local py3_left py3_list=""
				for py3_left in python3 python3-minimal python3.13 python3.13-minimal \
				                libpython3.13-minimal libpython3.13-stdlib libpython3-stdlib; do
					dpkg -s "$py3_left" >/dev/null 2>&1 && py3_list+=" $py3_left"
				done
				extra_pkgs+="${extra_pkgs:+ }${py3_list# }"
			fi
		fi
		if [[ -n "$extra_pkgs" ]]; then
			warn "仍有 certbot 生态的孤立依赖包未清理："
			printf '%s\n' "$extra_pkgs" | sed 's/^/    /'
			info "可执行 apt-get autoremove --purge 清理；若含 python3 核心包则用 apt-get purge -y <包名>"
		fi
		# media-types 等二阶孤儿：autoremove 列表里出现即报
		local second_orphans
		second_orphans="$(printf '%s\n' "$autoremove_list" | grep -E '^(media-types)$' || true)"
		if [[ -n "$second_orphans" ]]; then
			warn "仍有二阶孤立依赖包未清理："
			printf '%s\n' "$second_orphans" | sed 's/^/    /'
			info "可执行 apt-get autoremove --purge 清理"
		fi
	fi

	# 引擎磁盘残渣（仅本工具装过对应引擎时才查，避免误报系统预装组件）
	local residue_hits=""
	if [[ "$(state_get ENGINE_NGINX_INSTALLED_BY_US 0)" == "1" ]] && \
	   [[ -f /var/www/html/index.nginx-debian.html ]]; then
		residue_hits+=" /var/www/html/index.nginx-debian.html"
	fi
	if [[ "$(state_get CERTBOT_INSTALLED_BY_US 0)" == "1" ]] && \
	   [[ -f /var/lib/systemd/timers/stamp-certbot.timer ]]; then
		residue_hits+=" /var/lib/systemd/timers/stamp-certbot.timer"
	fi
	if [[ -n "$residue_hits" ]]; then
		warn "仍有引擎磁盘残渣："
		printf '%s\n' $residue_hits | sed 's/^/    /'
	fi

	# 按域名查 Caddy 自动证书（名字里没有 emby-rp，上面的扫描抓不到）
	local d dir found=""
	for d in "${DOMAINS_FOR_AUDIT[@]:-}"; do
		[[ -n "$d" ]] || continue
		while read -r dir; do
			[[ -d "$dir/certificates" ]] || continue
			local m; m="$(find "$dir/certificates" -mindepth 2 -maxdepth 2 -type d \
				\( -name "$d" -o -name "*.$d" \) -print 2>/dev/null)"
			[[ -n "$m" ]] && found+="${found:+$'\n'}    $m"
		done < <(caddy_data_dirs)
	done
	if [[ -n "$found" ]]; then
		warn "Caddy 自动证书目录仍存在（本工具域名）："
		printf '%s\n' "$found"
	fi

	if [[ -d /etc/letsencrypt/renewal ]] && ls /etc/letsencrypt/renewal 2>/dev/null | grep -q .; then
		info "/etc/letsencrypt/renewal 下仍有条目（可能属于其它站点）："
		ls /etc/letsencrypt/renewal 2>/dev/null | sed 's/^/    /'
	fi
	if [[ -d /etc/letsencrypt/accounts && -n "$(ls -A /etc/letsencrypt/accounts 2>/dev/null)" ]]; then
		info "/etc/letsencrypt/accounts 仍有账户数据（certbot 全局，删前请确认无其它站点依赖）"
	fi
	if [[ -d /var/log/caddy ]] && ls /var/log/caddy 2>/dev/null | grep -q 'emby-rp'; then
		warn "/var/log/caddy 下仍有 emby-rp 日志"
	fi
	if [[ -f /etc/apt/sources.list.d/caddy-stable.list || -f /usr/share/keyrings/caddy-stable-archive-keyring.gpg ]]; then
		warn "仍有 Caddy 软件源残留：/etc/apt/sources.list.d/caddy-stable.list / keyring"
	fi
	if [[ -d /var/log/caddy ]]; then
		local left; left="$(ls -A /var/log/caddy 2>/dev/null | head -5 | tr '\n' ' ')"
		[[ -n "$left" ]] && info "/var/log/caddy 还有其它内容：$left"
	fi
	if [[ -e "$ALIAS_PATH" || -L "$ALIAS_PATH" ]]; then
		warn "快捷命令仍在：$ALIAS_PATH -> $(readlink "$ALIAS_PATH" 2>/dev/null || printf '非链接')"
	fi
	if [[ -d /var/www/html ]] && [[ -f /var/www/html/index.html ]]; then
		info "/var/www/html 存在（前端目录，常为系统自带，未动）"
	fi
}

cmd_uninstall() {
	need_root uninstall
	local purge_cert=0 purge_pkgs=0 deep=0 yes=0 all=0
	local caddy_by_us nginx_by_us certbot_by_us caddy_repo
	while [[ $# -gt 0 ]]; do
		case "$1" in
			-y|--yes) yes=1; shift ;;
			--all)    all=1; shift ;;
			-h|--help)
				printf '用法：%s uninstall [-y] [--all]\n' "$CMD_NAME"
				printf '  -y     跳过普通确认（删证书、删包仍需分别确认）\n'
				printf '  --all  连同证书、本工具装的软件包及引擎数据目录一并清除\n'
				return 0 ;;
			*) die "uninstall 未知参数：$1" ;;
		esac
	done
	if [[ $all -eq 1 ]]; then purge_cert=1; purge_pkgs=1; deep=1; yes=1; fi

	caddy_by_us="$(state_get ENGINE_CADDY_INSTALLED_BY_US 0)"
	nginx_by_us="$(state_get ENGINE_NGINX_INSTALLED_BY_US 0)"
	certbot_by_us="$(state_get CERTBOT_INSTALLED_BY_US 0)"
	caddy_repo="$(state_get CADDY_REPO_ADDED 0)"

	local names domains=() d n
	names="$(list_site_names)"

	hr
	printf '%s卸载 %s %s%s\n' "$C_B" "$CMD_NAME" "$VERSION" "$C_0"
	hr
	if [[ -n "$names" ]]; then
		printf '将删除这些站点：\n'
		printf '%s\n' "$names" | sed 's/^/  - /'
	fi
	printf '将删除：%s、%s、%s、%s\n' "$CONF_DIR" "$ACME_WEBROOT" "$BIN_PATH" "各站点日志"
	[[ $all -eq 1 ]] && printf '%s--all：连同证书、引擎包与引擎数据目录一并清除%s\n' "$C_Y" "$C_0"

	if [[ $yes -eq 0 ]]; then
		confirm "确认卸载？" n || { info "已取消。"; return 0; }
	fi
	if [[ $all -eq 0 ]]; then
		confirm_explicit "同时删除 Let's Encrypt / Caddy 证书？" n && purge_cert=1
		if [[ "$caddy_by_us" == "1" || "$nginx_by_us" == "1" || "$certbot_by_us" == "1" ]]; then
			confirm "同时卸载本工具装上的软件包（caddy/nginx/certbot）？" n && { purge_pkgs=1; deep=1; }
		fi
	fi

	if [[ -d "$SITES_DIR" ]]; then
		while read -r d; do
			d="$(printf '%s' "$d" | tr -d "'\"")"
			[[ -n "$d" ]] && domains+=("$d")
		done < <(sed -n 's/^SITE_DOMAIN=//p' "$SITES_DIR"/*.conf 2>/dev/null)
	fi
	DOMAINS_FOR_AUDIT=("${domains[@]:-}")

	# 1) 站点配置（日志留到步骤 5.5 再删，避免 reload 时旧 worker 写回导致"复活"）
	if [[ -n "$names" ]]; then
		while read -r n; do
			[[ -n "$n" ]] || continue
			valid_site_name "$n" || { warn "跳过非法站点名：$n"; continue; }
			rm -f "$(caddy_site_path "$n")" "$(nginx_site_path "$n")"
		done <<< "$names"
		ok "站点配置已删除"
	fi

	# 2) Caddyfile 托管块
	if have caddy; then
		caddy_remove_block && info "Caddyfile 托管块已移除"
	fi

	# 3) 证书：Let's Encrypt（certbot）+ Caddy 自动证书
	if [[ $purge_cert -eq 1 ]]; then
		local dir m
		for d in "${domains[@]}"; do
			[[ -n "$d" ]] || continue
			if [[ -d "/etc/letsencrypt/live/$d" ]] && have certbot \
			   && certbot delete --cert-name "$d" --non-interactive >/dev/null 2>&1; then
				ok "已删除 Let's Encrypt 证书：$d"
			else
				[[ -d "/etc/letsencrypt/live/$d" ]] && warn "证书删除失败：$d"
			fi
			# Caddy 自动证书在 data 目录，按域名精确删，不动其它站点
			while read -r dir; do
				[[ -d "$dir/certificates" ]] || continue
				while read -r m; do
					[[ -n "$m" ]] || continue
					rm -rf "$m" && ok "已删除 Caddy 自动证书：$m"
				done < <(find "$dir/certificates" -mindepth 2 -maxdepth 2 -type d \
					\( -name "$d" -o -name "*.$d" \) -print 2>/dev/null)
			done < <(caddy_data_dirs)
		done
	fi

	# 4) 目录与二进制（ROUTES_DIR 在 CONF_DIR 下，一并删除）
	rm -rf "$CONF_DIR" "$ACME_WEBROOT"
	rm -f "$BIN_PATH"
	if [[ -L "$ALIAS_PATH" && "$(readlink "$ALIAS_PATH" 2>/dev/null)" == "$BIN_PATH" ]]; then rm -f "$ALIAS_PATH"; fi
	ok "已删除 $CONF_DIR（含路由表）/ $ACME_WEBROOT / $BIN_PATH / $ALIAS_PATH"

	# 5) 重载引擎
	if engine_running caddy; then systemctl reload caddy >/dev/null 2>&1 || true; fi
	if engine_running nginx; then systemctl reload nginx >/dev/null 2>&1 || true; fi

	# 5.5) 日志清理：必须在引擎 reload 之后做。
	#      若在 reload 前删除，nginx 旧 worker 退出时会把缓冲日志写回，文件"复活"。
	#      不停止整个引擎（避免影响同机其它站点）：reload 让旧配置下线，
	#      短暂等待旧 worker 退出释放 fd，再删除日志。
	if [[ -n "$names" ]]; then
		sleep 2
		while read -r n; do
			[[ -n "$n" ]] || continue
			valid_site_name "$n" || continue
			rm -f "$NGINX_LOG_DIR/emby-rp-${n}.log" "$NGINX_LOG_DIR/emby-rp-${n}.error.log"
			rm -f "$CADDY_LOG_DIR/emby-rp-${n}.log"
			rm -f "$CADDY_LOG_DIR/emby-rp-${n}".log.*
		done <<< "$names"
		ok "站点日志已删除"
	fi

	# 6) 软件包
	if [[ $purge_pkgs -eq 1 ]]; then
		local mgr; mgr="$(detect_pkg_mgr)"
		local pkgs=()
		[[ "$caddy_by_us" == "1" ]] && pkgs+=(caddy)
		if [[ "$nginx_by_us" == "1" ]]; then
			pkgs+=(nginx)
			# Debian 系 purge nginx 会留下 nginx-common（带 /etc/nginx），一并删掉
			if [[ "$mgr" == "apt" ]]; then pkgs+=(nginx-common); fi
		fi
		[[ "$certbot_by_us" == "1" ]] && pkgs+=(certbot)
		if [[ ${#pkgs[@]} -gt 0 ]]; then
			info "卸载软件包：${pkgs[*]}"
			case "$mgr" in
				apt)
					if DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq "${pkgs[@]}" >/dev/null 2>&1; then
						ok "已卸载"
						# certbot/nginx 会留下一串仅它们依赖的 python3-* 孤立包
						# （python3-certbot/acme/josepy/cryptography 等）。
						# autoremove 只删「没有任何已安装包再依赖」的包，不会误伤系统仍在用的库。
						if DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y -qq >/dev/null 2>&1; then
							ok "已清理孤立依赖"
						else
							warn "孤立依赖清理未成功，可手动执行：apt-get autoremove --purge"
						fi
						# python3 核心包被 apt 视为「基础包」，autoremove 不会碰它们，
						# 但它们确实是 certbot 拉进来的。只有确认「安装前系统没有 python3」
						# 才显式清掉，避免误删系统原有的 python3。逐个 dpkg -s 确认存在。
						# 兼容旧版升级：state 缺 PY3_EXISTED_BEFORE 时，用客观条件兜底——
						# python3 是 auto 标记且无任何反向依赖（rdepends 为空）= certbot 引入的孤立包。
						local py3_may_clear=0 py3_state
						py3_state="$(state_get PY3_EXISTED_BEFORE __unset__)"
						if [[ "$py3_state" == "0" ]]; then
							py3_may_clear=1
						elif [[ "$py3_state" == "__unset__" ]]; then
							if dpkg -s python3 >/dev/null 2>&1; then
								local rd
								rd="$(apt-cache rdepends --installed python3 2>/dev/null | grep -vE '^python3$|Reverse Depends:|^$' | head -5)"
								[[ -z "$rd" ]] && apt-mark showauto 2>/dev/null | grep -qx python3 && py3_may_clear=1
							fi
						fi
						if [[ "$certbot_by_us" == "1" ]] && [[ "$py3_may_clear" == "1" ]]; then
							local py3_gone=() py3_pkg
							for py3_pkg in python3 python3-minimal python3.13 python3.13-minimal \
							                libpython3.13-minimal libpython3.13-stdlib libpython3-stdlib \
							                libpython3.13 libpython3.12 libpython3.11; do
								dpkg -s "$py3_pkg" >/dev/null 2>&1 && py3_gone+=("$py3_pkg")
							done
							if [[ ${#py3_gone[@]} -gt 0 ]]; then
								if DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq "${py3_gone[@]}" >/dev/null 2>&1; then
									ok "已清理 certbot 引入的 python3 孤立包"
								else
									warn "python3 孤立包清理未成功，可手动执行：apt-get purge -y ${py3_gone[*]}"
								fi
							fi
						fi
						# 显式 purge python3 后又会释放一批「二阶孤儿」（如 media-types、
						# /etc/mime.types），第一次 autoremove 发生在 purge python3 之前看不到它们。
						# 再跑一次让 apt 自己判定并只清真正无依赖的包，不硬编码包名以免误删系统自有包。
						if DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y -qq >/dev/null 2>&1; then
							ok "已清理二阶孤立依赖"
						fi
					else
						warn "卸载未全部成功"
					fi
					;;
				dnf|yum) "$mgr" remove -y -q "${pkgs[@]}" >/dev/null 2>&1 && ok "已卸载" || warn "卸载未全部成功" ;;
				apk) apk del "${pkgs[@]}" >/dev/null 2>&1 && ok "已卸载" || warn "卸载未全部成功" ;;
				*) warn "未知包管理器，请手动卸载：${pkgs[*]}" ;;
			esac
		fi
	fi

	# 7) 本工具添加的 apt 软件源
	if [[ "$caddy_repo" == "1" ]]; then
		rm -f /etc/apt/sources.list.d/caddy-stable.list \
			/usr/share/keyrings/caddy-stable-archive-keyring.gpg \
			/etc/apt/trusted.gpg.d/caddy-stable-archive-keyring.gpg
		if have apt-get; then apt-get update -qq >/dev/null 2>&1 || true; fi
		ok "已删除 Caddy 软件源与 GPG 密钥"
	fi

	# 8) 引擎数据目录深度清理（仅本工具装的引擎，避免误删用户数据）
	if [[ $deep -eq 1 ]]; then
		local dir
		if [[ "$certbot_by_us" == "1" ]]; then
			rm -rf /etc/letsencrypt/accounts /etc/letsencrypt/archive /etc/letsencrypt/live \
				/etc/letsencrypt/renewal /var/log/letsencrypt
			# certbot 的磁盘残渣：/var/lib/letsencrypt 空目录 + timer 触发戳
			rmdir /var/lib/letsencrypt 2>/dev/null || true
			rm -f /var/lib/systemd/timers/stamp-certbot.timer
			ok "已清理 certbot 账户 / 续期 / 日志目录"
		fi
		if [[ "$nginx_by_us" == "1" ]]; then
			rm -rf /etc/nginx /var/log/nginx
			# nginx 包 purge 后残留的默认站点页：先删 nginx 自带的默认页文件，
			# 再 rmdir 空目录。只删这两个已知默认页文件，不碰用户自己的站点文件。
			rm -f /var/www/html/index.nginx-debian.html /var/www/html/index.html
			rmdir /var/www/html /var/www 2>/dev/null || true
			ok "已清理 nginx 配置与日志目录"
		fi
		# apt 下载缓存里的 .deb（nginx/certbot/python3 全套），彻底卸载时一并清掉
		if have apt-get; then
			apt-get clean >/dev/null 2>&1 && ok "已清理 apt 包缓存"
		fi
		if [[ "$caddy_by_us" == "1" ]]; then
			while read -r dir; do
				[[ -d "$dir" ]] || continue
				rm -rf "$dir" && ok "已清理 Caddy 数据目录：$dir"
			done < <(caddy_data_dirs)
			rm -rf /etc/caddy
			ok "已清理 /etc/caddy"
		fi
	fi

	hr
	residue_audit
	hr
	info "当前会话仍在内存中运行，退出后 ${CMD_NAME} 命令即消失。"
	return 0
}

# =============================================================================
#  usage / menu / main
# =============================================================================
usage_route() {
	cat <<EOF
${CMD_NAME} route — 路径网关（一个域名挂多条路径，各反代不同 Emby）

用法：
  ${CMD_NAME} route add    -d <域名> -p <路径> -u <上游> [选项]
  ${CMD_NAME} route remove -d <域名> -p <路径> [-y]
  ${CMD_NAME} route list   -d <域名>
  ${CMD_NAME} route check  -d <域名> [-p <路径>]

add 选项：
  -d, --domain <域名>       网关主域名（必填）
  -p, --path <路径>         对外路径，如 /emby /zz（必填）
  -u, --upstream <URL>      这条路径的上游 Emby（必填）
      --strip / --keep      回源时剥离/保留前缀，默认 strip（播放器自己带路径）
      --upstream-insecure   上游自签证书时跳过校验（自动检测）
  -R, --rewrite <from=>to>  替换响应体域名（仅 nginx，可重复；带端口与路径）
      --host-mode <模式>    upstream|client|upstream-port
      --upstream-host <host> 传给上游的 Host 头
      --cf                  从 Cf-Connecting-IP 取真实 IP
      --force               已有同名路径时覆盖
  -y, --yes                 跳过确认

说明：
  先建网关：${CMD_NAME} add -d gw.example.com -e nginx --https-port 8443 -y
  再加路径：${CMD_NAME} route add -d gw.example.com -p /zz -u https://emby.example.com -y
  播放器（如 SenPlayer）服务器地址填：主机=gw.example.com、路径=/zz、端口=8443。
  官方 Emby Web/App 不会自动带路径，不适用此模式。
EOF
}

usage() {
	cat <<EOF
${CMD_NAME} ${VERSION} — Emby / Jellyfin 反向代理管理器

用法： ${CMD_NAME} <命令> [选项]

命令：
  （直接敲 ${ALIAS_NAME} 也能进菜单：${ALIAS_NAME} = ${CMD_NAME} 的快捷入口）
  add        新建站点（不带参数进入向导）
  list       列出站点
  status     查看站点详情        $ ${CMD_NAME} status [name]
  check      连通性 / 证书自检    $ ${CMD_NAME} check [name]
  logs       看日志（-f 跟踪）    $ ${CMD_NAME} logs [name] [-f]
  route      路径网关管理（add/remove/list/check）$ ${CMD_NAME} route --help
  remove     删除站点            $ ${CMD_NAME} remove <name>
  uninstall  彻底卸载（含残留自检）  $ ${CMD_NAME} uninstall [--all] [-y]
                                 --all 连证书、引擎包、引擎数据目录一起清（最干净）
  menu       交互菜单（直接执行 ${CMD_NAME} / ${ALIAS_NAME} 无参数也是这个）
             菜单里的 8) 是彻底卸载，等同 uninstall --all；7) 是路径网关管理

add 选项（新建的是空网关，资源站由 route add 添加）：
  -d, --domain <域名>            网关主域名（必填）
  -e, --engine caddy|nginx       默认 caddy
      --tls auto|file|none       默认 auto
      --cert <路径> --key <路径>  tls=file 时必填
      --email <邮箱>             ACME 联系邮箱
      --http-port <端口> --https-port <端口>
      --http2 on|off             仅 nginx，默认 off（CVE-2026-123007）
      --cf                       走 Cloudflare（从 Cf-Connecting-IP 取真实 IP）
      --no-log                   不写访问日志
  -n, --name <名字>              站点名，默认由域名生成
      --force                    同名站点已存在时直接覆盖（先拆旧配置再建）
  -y, --yes                      全部用默认值，不提问

注：v1.3.2 起只支持 path 路径网关一种模式。-m split / -m standalone
    已移除；前后端分离（主站+独立推流域）请用两条 path + --rewrite。

examples:
  # 路径网关：一个域名挂多条路径，各反代不同 Emby（只需一条 A 记录）
  ${CMD_NAME} add -d gw.example.com -e nginx --https-port 8443 -y
  ${CMD_NAME} route add -d gw.example.com -p /zz -u https://emby-a.example.com -y
  ${CMD_NAME} route add -d gw.example.com -p /myg -u https://emby-b.example.com -y
  ${CMD_NAME} route list -d gw.example.com

  # 前后端分离（主站 + 独立推流域）：两条路径 + rewrite 把推流域名换掉
  ${CMD_NAME} route add -d gw.example.com -p /main \\
      -u https://emby.example.com \\
      --rewrite 'stream.example.com=>gw.example.com:8443/stream' -y
  ${CMD_NAME} route add -d gw.example.com -p /stream -u https://stream.example.com -y

播放器要能填「路径」并自己带前缀（SenPlayer / Infuse 等）；官方 Emby Web/App 不适用。

彻底卸载（推荐）：
  sudo ${CMD_NAME} uninstall --all
  除默认清除项外，还会删除 Let's Encrypt / Caddy 证书、本工具装上的
  caddy/nginx/certbot 包及其数据目录（账户、续期、日志、证书）。
  注意：只会删「本工具装上」的引擎与数据，机器上原有的引擎不受影响。

环境变量：
  EMBY_RP_YES=1     所有确认自动为“是”（适合脚本化）
  NO_COLOR=1        关闭颜色
  EMBY_RP_TAIL=<n>  logs 默认显示行数（默认 80）
EOF
}

route_menu() {
	local gw_domain=""
	# 若只有一个 path 网关站点，直接锁定它，省得每次输域名
	local path_gws=() n
	while read -r n; do
		[[ -n "$n" ]] || continue
		load_site "$n" || continue
		[[ "$SITE_MODE" == "path" ]] && path_gws+=("$SITE_DOMAIN")
	done < <(list_site_names)
	if [[ ${#path_gws[@]} -eq 1 ]]; then
		gw_domain="${path_gws[0]}"
	elif [[ ${#path_gws[@]} -eq 0 ]]; then
		die "还没有路径网关。先用菜单 1) 新建站点（现在只有 path 网关一种）。"
	fi

	while true; do
		printf '\n'
		hr
		printf '%s 路径网关管理%s  %s\n' "$C_B" "$C_0" "$([[ -n "$gw_domain" ]] && printf '网关：%s' "$gw_domain" || printf '多网关，请每次指定域名')"
		hr
		printf '  1) 列出所有路径\n'
		printf '  2) 添加路径\n'
		printf '  3) 删除路径\n'
		printf '  4) 路由自检\n'
		printf '  0) 返回\n'
		hr
		local c; c="$(ask "选择")"
		case "$c" in
			1) [[ -n "$gw_domain" ]] && cmd_route_list -d "$gw_domain" || { local d; d="$(ask '网关域名')"; cmd_route_list -d "$d"; } ;;
			2) local d; [[ -n "$gw_domain" ]] && d="$gw_domain" || d="$(ask '网关域名')"
			   local p u; p="$(ask '路径，如 /zz')"; u="$(ask '上游 URL，如 https://emby.example.com')"
			   cmd_route_add -d "$d" -p "$p" -u "$u" ;;
			3) local d; [[ -n "$gw_domain" ]] && d="$gw_domain" || d="$(ask '网关域名')"
			   local p; p="$(ask '要删除的路径')"; cmd_route_remove -d "$d" -p "$p" ;;
			4) [[ -n "$gw_domain" ]] && cmd_route_check -d "$gw_domain" || { local d; d="$(ask '网关域名')"; cmd_route_check -d "$d"; } ;;
			0|q|Q|'') return 0 ;;
			*) warn "无效选项：$c" ;;
		esac
	done
}

menu() {
	while true; do
		printf '\n'
		hr
		printf '%s %s %s %s\n' "$C_B" "$CMD_NAME" "$VERSION" "$C_0"
		hr
		printf '  1) 新建站点\n'
		printf '  2) 列出站点\n'
		printf '  3) 查看站点详情\n'
		printf '  4) 连通性自检\n'
		printf '  5) 查看日志\n'
		printf '  6) 删除站点\n'
		printf '  7) 路径网关管理（route）\n'
		printf '  8) 彻底卸载（证书/引擎包/数据目录全清）\n'
		printf '  0) 退出\n'
		hr
		local c; c="$(ask "选择")"
		case "$c" in
			1) cmd_add ;;
			2) cmd_list ;;
			3) cmd_status ;;
			4) cmd_check ;;
			5) cmd_logs ;;
			6) cmd_remove ;;
			7) route_menu ;;
			8) cmd_uninstall --all; return 0 ;;
			0|q|Q) return 0 ;;
			'') return 0 ;;
			*) warn "无效选项：$c" ;;
		esac
	done
}

main() {
	local cmd="${1:-}"
	[[ $# -gt 0 ]] && shift

	# 只读查询不触发自安装，避免 --version / --help 也写 /usr/local/bin
	case "$cmd" in
		version|-V|--version) printf '%s %s\n' "$CMD_NAME" "$VERSION"; return 0 ;;
		help|-h|--help)       usage; return 0 ;;
	esac

	# 写操作命令在 root 下确保自身已安装 / 已升级（静默）
	[[ "$(id -u)" == "0" ]] && self_install quiet
	case "$cmd" in
		add|new)          cmd_add "$@" ;;
		list|ls)          cmd_list ;;
		status|info)      cmd_status "$@" ;;
		check|test)       cmd_check "$@" ;;
		logs|log)         cmd_logs "$@" ;;
		route)            cmd_route "$@" ;;
		remove|rm|del)    cmd_remove "$@" ;;
		uninstall|purge)  cmd_uninstall "$@" ;;
		menu)             menu ;;
		"")               menu ;;
		*)                die "未知命令：$cmd（${CMD_NAME} --help）" ;;
	esac
}

# 直接执行才跑 main；source 时不执行（便于测试渲染）
if [[ "${BASH_SOURCE[0]:-$0}" == "$0" ]]; then
	main "$@"
fi


