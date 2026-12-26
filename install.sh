#!/bin/sh
# =============================================================================
#  luci-app-wrtmimi 一键安装脚本（OpenWrt 25+ / apk）— jsDelivr 专用
#
#  一键安装（自动选最快 jsDelivr 镜像：握手 → 过滤 → 测速 → 最快者下载）：
#    wget -qO- https://fastly.jsdelivr.net/gh/OpenSourceVision/luci-app-wrtmimi@latest/install.sh | sh
#    wget -qO- https://gcore.jsdelivr.net/gh/OpenSourceVision/luci-app-wrtmimi@latest/install.sh | sh
#    wget -qO- https://testingcf.jsdelivr.net/gh/OpenSourceVision/luci-app-wrtmimi@latest/install.sh | sh
#
#  所有下载（版本号、清单、APK）只走 jsDelivr：
#    - 版本号：仓库 main 分支 release-version（经 @latest 实时解析）
#    - 清单与 APK：仓库 dist-<版本> 标签（构建工作流自动发布）
#  请使用 @latest 而不是 @main：jsDelivr 会把 @main 缓存最长 12 小时。
#
#  参数：-n 演练、--tag <tag> 指定版本、--cdn <prefix> 指定单一镜像、
#        --no-i18n 跳过中文包、-h 帮助
#  环境变量 WRTMIMI_CDN 与 --cdn 等价。
# =============================================================================

set -u

REPO="OpenSourceVision/luci-app-wrtmimi"
DEFAULT_CDNS="https://fastly.jsdelivr.net/ https://gcore.jsdelivr.net/ https://testingcf.jsdelivr.net/ https://cdn.jsdelivr.net/"
SOURCES="${WRTMIMI_CDN:+$WRTMIMI_CDN }"
SOURCES="${SOURCES:-$DEFAULT_CDNS}"
DRY=0
NO_I18N=0
TAG=""

die() { printf '错误：%s\n' "$*" >&2; exit 1; }

usage() {
	cat <<'EOF'
luci-app-wrtmimi 一键安装（OpenWrt 25+ / apk）

用法：
  wget -qO- <jsdelivr-url>/install.sh | sh [-s -- 参数...]
  sh install.sh [参数...]

参数：
  -n, --dry-run      演练：只打印动作，不下载、不安装
  --tag <tag>        指定 Release 版本（如 261226.1436），默认最新
  --cdn <prefix>     只使用指定 jsDelivr 镜像（如 https://gcore.jsdelivr.net/）
  --no-i18n          不安装中文语言包
  -h, --help         显示本帮助

选源流程：先对默认 jsDelivr 镜像握手，留下可达的再逐个测速，
用最快的镜像下载；某个镜像下载失败时按其余可达镜像回退。
默认镜像：fastly · gcore · testingcf · cdn（均为 jsdelivr.net）。
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		-n|--dry-run) DRY=1; shift ;;
		--tag)
			[ $# -ge 2 ] || die "--tag 需要一个版本标签"
			TAG=$2; shift 2 ;;
		--tag=*) TAG=${1#--tag=}; shift ;;
		--cdn)
			[ $# -ge 2 ] || die "--cdn 需要一个 CDN 前缀"
			SOURCES="$2"; shift 2 ;;
		--cdn=*) SOURCES="${1#--cdn=}"; shift ;;
		--no-i18n) NO_I18N=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) die "未知参数：$1（用 -h 查看用法）" ;;
	esac
done

# jsDelivr 文件地址：<mirror>/gh/<owner>/<repo>@<ref>/<path>
gh_url() {
	printf '%s/gh/%s@%s/%s' "${1%/}" "$REPO" "$2" "$3"
}

fetch() {
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL --connect-timeout 8 --max-time 25 "$1" 2>/dev/null
	else
		wget -q -T 20 -O- "$1" 2>/dev/null
	fi
}

download() {
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL --connect-timeout 15 --max-time 300 "$1"
	else
		wget -q -T 30 -O- "$1"
	fi
}

# 握手：拉取清单的一小段，短超时，只判断镜像是否可达。
probe() {
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL -r 0-1023 -o /dev/null --connect-timeout 4 --max-time 8 "$1" 2>/dev/null
	else
		wget -q --header='Range: bytes=0-1023' -T 8 -O /dev/null "$1" 2>/dev/null
	fi
}

# 测速：把 $1 下载到 $2，输出耗时（秒）；失败返回非 0。
speed_probe() {
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL --connect-timeout 5 --max-time 20 -o "$2" -w '%{time_total}' "$1" 2>/dev/null
	else
		_start=$(date +%s)
		wget -q -T 20 -O "$2" "$1" 2>/dev/null || return 1
		echo $(( $(date +%s) - _start ))
	fi
}

trim_cr() { tr -d '\r' | sed '/^[[:space:]]*$/d'; }

tmp="/tmp/wrtmimi-install.$$"
mkdir -p "$tmp" || die "无法创建临时目录"
trap 'rm -rf "$tmp"' EXIT INT TERM

# 1) 解析目标版本：仓库 main 分支的 release-version，经 @latest 实时解析。
if [ -n "$TAG" ]; then
	TAG="${TAG#dist-}"
	printf '指定版本：%s\n' "$TAG"
else
	for src in $SOURCES; do
		txt="$(fetch "$(gh_url "$src" latest release-version)" | trim_cr)"
		TAG="$(printf '%s\n' "$txt" | sed -n 's/^version=//p' | head -n 1)"
		[ -n "$TAG" ] && break
	done
	[ -n "$TAG" ] || die "无法从 jsDelivr 获取版本列表，请检查网络或更换镜像"
	printf '最新版本：%s\n' "$TAG"
fi
case "$TAG" in
	''|*[!0-9.]*) die "版本号格式无效：$TAG" ;;
esac
REF="dist-${TAG}"

# 2) 握手：留下可达的 jsDelivr 镜像
printf '握手探测：\n'
ALIVE=""
for src in $SOURCES; do
	url="$(gh_url "$src" "$REF" manifest)"
	if probe "$url"; then
		ALIVE="$ALIVE $src"
		printf '  可达：%s\n' "${src%/}"
	else
		printf '  不可达：%s\n' "${src%/}"
	fi
done
[ -n "$ALIVE" ] || die "所有 jsDelivr 镜像握手失败，请检查网络"

# 3) 测速：对可达镜像各拉一次 manifest 计时，最快者胜出
printf '测速：\n'
BEST=""
BEST_T=""
BEST_MANIFEST=""
_i=0
for src in $ALIVE; do
	_i=$((_i + 1))
	t=$(speed_probe "$(gh_url "$src" "$REF" manifest)" "$tmp/manifest-$_i") || {
		printf '  %s：失败\n' "${src%/}"
		continue
	}
	printf '  %s：%s s\n' "${src%/}" "$t"
	if [ -z "$BEST_T" ] || awk "BEGIN{exit !($t < $BEST_T)}"; then
		BEST_T=$t
		BEST=$src
		BEST_MANIFEST=$(cat "$tmp/manifest-$_i")
	fi
done
[ -n "$BEST" ] || die "获取版本清单失败：所有 jsDelivr 镜像测速都失败"
printf '选用最快镜像：%s（%s s）\n' "${BEST%/}" "$BEST_T"

main_name=$(printf '%s\n' "$BEST_MANIFEST" | trim_cr | sed -n 's/^main=//p' | head -n 1)
i18n_name=$(printf '%s\n' "$BEST_MANIFEST" | trim_cr | sed -n 's/^i18n=//p' | head -n 1)
[ -n "$main_name" ] || die "版本 ${TAG} 的清单中未找到主包"
case "$main_name$i18n_name" in
	*/*|*..*) die "版本 ${TAG} 的清单文件名无效" ;;
esac

# 下载顺序：最快的在前，其余可达镜像按序回退
DL_ORDER=$BEST
for src in $ALIVE; do
	[ "$src" = "$BEST" ] && continue
	DL_ORDER="$DL_ORDER $src"
done

# apk-tools 3 的包头是 "ADBd"（APKv3 数据段），不是 gzip tar。
valid_apk() {
	[ "$(head -c 4 "$1" 2>/dev/null)" = "ADBd" ]
}

install_one() {
	file=$1
	if [ "$DRY" = 1 ]; then
		for src in $DL_ORDER; do
			printf '  - 下载 %s\n' "$(gh_url "$src" "$REF" "$file")"
		done
		printf '  - apk add --allow-untrusted /tmp/wrtmimi-install.<pid>/%s\n' "$file"
		return 0
	fi

	ok=0
	for src in $DL_ORDER; do
		url="$(gh_url "$src" "$REF" "$file")"
		printf '下载：%s\n' "$url"
		if download "$url" > "$tmp/$file" && valid_apk "$tmp/$file"; then
			ok=1
			break
		fi
		rm -f "$tmp/$file"
		printf '该镜像失败，换下一个镜像\n' >&2
	done
	[ "$ok" = 1 ] || die "下载失败（所有可达镜像都试过）：$file"

	apk add --allow-untrusted "$tmp/$file" || die "安装失败：$file"
}

install_one "$main_name"
[ "$NO_I18N" = 1 ] || [ -z "$i18n_name" ] || install_one "$i18n_name"

if [ "$DRY" = 0 ] && apk info -e luci-app-wrtmimi >/dev/null 2>&1; then
	printf '完成：打开 LuCI → 服务 → WrtMiMi 即可配置\n'
fi
