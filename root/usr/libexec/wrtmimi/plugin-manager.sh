#!/bin/sh
# WrtMiMi plugin self-update manager (OpenWrt 25+ / apk).
#
# Two actions, both called from the "About" page through luci.wrtmimi:
#   check   [tag]  query GitHub Releases and record whether a newer build exists
#   install [tag]  download the release packages and install them with apk
#
# Results go to JSON state files the UI polls. TASK_LOCK carries the pid of the
# running instance so the RPC layer can tell a busy worker from a dead one.
# CDN handling mirrors core-manager.sh: with acceleration on the configured
# mirrors (cdn_list / prefix_url) are raced, with it off direct GitHub is used.

REPO="OpenSourceVision/luci-app-wrtmimi"
API_URL="https://api.github.com/repos/${REPO}/releases"
ATOM_URL="https://github.com/${REPO}/releases.atom"
PLUGIN_MANAGER_REV="2"
TASK_STATE="/tmp/wrtmimi_plugin_task.json"
CHECK_FILE="/tmp/wrtmimi_plugin_check.json"
TASK_LOG="/tmp/log/wrtmimi-tasks.log"
PKG_DIR="/tmp/wrtmimi_plugin"
DEFAULT_CDNS="https://ghfast.top/ https://gh-proxy.com/ https://gh-proxy.org/ https://ghproxy.net/ https://gh.llkk.cc/ https://ghproxy.cc/ https://mirror.ghproxy.com/ https://gh.ddlc.top/ https://v6.gh-proxy.com/ https://edgeone.gh-proxy.com/"

log_task() {
	mkdir -p /tmp/log
	printf '[%s] [plugin] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$TASK_LOG"
}

get_uci() {
	local key="$1" def="$2" val
	val="$(uci -q get "wrtmimi.main.${key}")"
	if [ -n "$val" ]; then printf '%s' "$val"; else printf '%s' "$def"; fi
}

cdn_enabled() {
	[ "$(get_uci cdn_mode auto)" != "off" ]
}

cdn_list() {
	local custom
	custom="$(get_uci cdn_custom '')"
	printf '%s\n%s\n' "$custom" "$DEFAULT_CDNS" | tr ' ' '\n' | awk 'NF && !seen[$0]++'
}

prefix_url() {
	if [ "$1" = "direct" ]; then printf '%s' "$2"; return 0; fi
	case "$1" in
		*%s*) printf '%s' "$1" | sed "s|%s|$2|g" ;;
		*/) printf '%s%s' "$1" "$2" ;;
		*) printf '%s/%s' "$1" "$2" ;;
	esac
}

set_state() {
	ucode -e '
		let fs = require("fs");
		fs.writefile(ARGV[0], sprintf("%J\n", {
			status: ARGV[1],
			message: ARGV[2],
			tag: ARGV[3],
			version: ARGV[4],
			updated_at: time()
		}));
	' "$TASK_STATE" "$1" "$2" "$3" "$4" 2>/dev/null || true
}

# apk-tools 3 packages start with the "ADBd" magic (APKv3 data section), not a
# gzip tar stream, so a tar listing is the wrong validity check here.
valid_apk() {
	[ "$(head -c 4 "$1" 2>/dev/null)" = "ADBd" ]
}

# Installed package version: apk first, opkg fallback, source-build marker last.
installed_version() {
	local v
	v="$(awk '/^P:luci-app-wrtmimi$/{p=1;next} p && /^V:/{sub(/^V:/,""); print; exit}' /lib/apk/db/installed 2>/dev/null)"
	[ -n "$v" ] || v="$(awk '/^Package: luci-app-wrtmimi$/{p=1;next} p && /^Version:/{sub(/^Version:[ \t]*/,""); print; exit}' /usr/lib/opkg/status 2>/dev/null)"
	[ -n "$v" ] || v="$(tr -d '[:space:]' < /usr/libexec/wrtmimi/version 2>/dev/null)"
	printf '%s' "$v"
}

# Query one release through one source. Plugin updates always go straight to
# GitHub because the package itself is small and the user usually has working
# internet once the core is running. CDN probing is skipped here.
fetch_release() {
	local source="$1" tag="$2" url body file out
	if [ -n "$tag" ]; then
		url="${API_URL}/tags/${tag}"
	else
		url="${API_URL}/latest"
	fi
	url="$(prefix_url "$source" "$url")"
	body="$(curl -fsSL --connect-timeout 6 --max-time 15 -H "User-Agent: luci-app-wrtmimi" "$url" 2>/dev/null)"
	case "$body" in
		'{'*) ;;
		*) return 1 ;;
	esac
	file="/tmp/wrtmimi_plugin_rel.$$.$RANDOM"
	printf '%s' "$body" > "$file"
	out="$(ucode -e '
		let fs = require("fs");
		let raw = fs.readfile($ARGV[0]);
		fs.unlink($ARGV[0]);
		let d;
		try { d = json(raw); } catch (e) { exit(0); }
		if (type(d) != "object" || !d.tag_name) exit(0);
		let tag = d.tag_name;
		let ver = replace(tag, /^[vV]/, "");
		let list = (type(d.assets) == "array") ? d.assets : [];
		let main = null, i18n = null;
		for (let i = 0; i < length(list); i++) {
			let a = list[i];
			if (type(a.name) != "string") continue;
			if (main == null && match(a.name, /^luci-app-wrtmimi-[0-9][^\/]*\.apk$/))
				main = { name: a.name, url: a.browser_download_url, size: a.size };
			else if (i18n == null && match(a.name, /^luci-i18n-wrtmimi-zh-cn-[0-9][^\/]*\.apk$/))
				i18n = { name: a.name, url: a.browser_download_url, size: a.size };
		}
		if (main == null) exit(0);
		printf("%J", { tag: tag, version: ver, main: main, i18n: i18n });
	' "$file" 2>/dev/null)"
	rm -f "$file"
	[ -n "$out" ] || return 1
	printf '%s' "$out"
}

# GitHub's unauthenticated API allows only 60 requests/hour per egress IP, so
# the API is frequently rate-limited (403) on a shared router WAN address. The
# releases.atom feed plus expanded_assets page are served from github.com and
# remain reachable; resolve the tag from the feed and the .apk assets from the
# release's asset fragment, mirroring core-manager.sh.
fetch_release_atom() {
	local tag="$1" atom_tmp assets_tmp resolved_tag rec
	atom_tmp="/tmp/wrtmimi_atom.$$.$RANDOM.xml"
	assets_tmp="/tmp/wrtmimi_assets.$$.$RANDOM.html"

	curl -fsSL --connect-timeout 6 --max-time 15 -H "User-Agent: luci-app-wrtmimi" \
		"$ATOM_URL" -o "$atom_tmp" 2>/dev/null || { rm -f "$atom_tmp"; return 1; }

	resolved_tag="$(ucode -e '
		let fs = require("fs");
		let xml = fs.readfile(ARGV[0]) || "";
		let target = ARGV[1];
		let chunks = split(xml, "<entry>");
		for (let i = 1; i < length(chunks); i++) {
			let raw = chunks[i];
			let e = index(raw, "</entry>");
			let body = (e >= 0) ? substr(raw, 0, e) : raw;
			let p = index(body, "Repository/");
			if (p < 0) continue;
			let rest = substr(body, p + 11);
			let q = index(rest, "</id>");
			let idpart = (q >= 0) ? substr(rest, 0, q) : rest;
			let s = index(idpart, "/");
			if (s < 0 || s + 1 >= length(idpart)) continue;
			let t = substr(idpart, s + 1);
			if (target != "") {
				if (t == target) { print(t); exit(0); }
				continue;
			}
			if (match(t, /-(alpha|beta|rc|dev|test)/i) != null
				|| index(body, "testing</code>") >= 0
				|| index(body, "testing&lt;/code&gt;") >= 0)
				continue;
			print(t);
			exit(0);
		}
	' "$atom_tmp" "$tag")"
	rm -f "$atom_tmp"
	[ -n "$resolved_tag" ] || return 1

	curl -fsSL --connect-timeout 6 --max-time 12 -H "User-Agent: luci-app-wrtmimi" \
		"https://github.com/${REPO}/releases/expanded_assets/${resolved_tag}" -o "$assets_tmp" 2>/dev/null || {
		rm -f "$assets_tmp"; return 1;
	}

	rec="$(ucode -e '
		let fs = require("fs");
		let html = fs.readfile(ARGV[0]) || "";
		let tag = ARGV[1];
		let repo = ARGV[2];
		let chunks = split(html, "/releases/download/");
		let main = null, i18n = null;
		for (let i = 1; i < length(chunks); i++) {
			let raw = chunks[i];
			let q = index(raw, "\"");
			let seg = (q >= 0) ? substr(raw, 0, q) : raw;
			let s = index(seg, "/");
			if (s < 0) continue;
			let name = substr(seg, s + 1);
			if (match(name, /^luci-app-wrtmimi-[0-9][^\/]*\.apk$/)) {
				let m = match(name, /^luci-app-wrtmimi-([0-9][^-]*)\.apk$/);
				let ver = m ? m[1] : replace(tag, /^[vV]/, "");
				main = { name: name, url: "https://github.com/" + repo + "/releases/download/" + tag + "/" + name, size: 0, version: ver };
			} else if (match(name, /^luci-i18n-wrtmimi-zh-cn-[0-9][^\/]*\.apk$/)) {
				i18n = { name: name, url: "https://github.com/" + repo + "/releases/download/" + tag + "/" + name, size: 0 };
			}
		}
		if (main == null) exit(0);
		printf("%J", { tag: tag, version: main.version, main: main, i18n: i18n });
	' "$assets_tmp" "$resolved_tag" "$REPO")"
	rm -f "$assets_tmp"
	[ -n "$rec" ] || return 1
	printf '%s' "$rec"
}

# Try the GitHub API first, then fall back to the atom feed when the shared
# egress IP hits the unauthenticated rate limit. Returns "<source>\t<record>".
find_release() {
	local tag="$1" res
	res="$(fetch_release direct "$tag")"
	if [ -n "$res" ]; then
		printf 'direct\t%s\n' "$res"
		return 0
	fi
	res="$(fetch_release_atom "$tag")"
	if [ -n "$res" ]; then
		printf 'atom\t%s\n' "$res"
		return 0
	fi
	return 1
}

rec_get() {
	ucode -e '
		let d = json(ARGV[0]);
		let k = ARGV[1];
		let v = (k == "main") ? (d.main ? d.main.url : "")
			: (k == "i18n") ? (d.i18n ? d.i18n.url : "")
			: d[k];
		print(v == null ? "" : v);
	' "$1" "$2" 2>/dev/null
}

do_check() {
	local tag="$1" installed hit src rec main_url version has_update
	installed="$(installed_version)"
	set_state "running" "Checking for updates..." "" ""

	hit="$(find_release "$tag")"
	if [ -z "$hit" ]; then
		log_task "update check: no release source reachable"
		ucode -e 'require("fs").writefile(ARGV[0], sprintf("%J\n", { ok: false, error: "No release source reachable. Check the network." }));' "$CHECK_FILE"
		set_state "error" "Check failed: no release source reachable" "" "$installed"
		return 1
	fi
	src="$(printf '%s' "$hit" | cut -f1)"
	rec="$(printf '%s' "$hit" | cut -f2-)"
	log_task "update check: release via ${src}"

	main_url="$(rec_get "$rec" main)"
	version="$(rec_get "$rec" version)"
	if [ -z "$main_url" ]; then
		ucode -e 'require("fs").writefile(ARGV[0], sprintf("%J\n", { ok: false, error: "No release package found for this repository yet." }));' "$CHECK_FILE"
		set_state "error" "Check failed: release has no package" "$tag" ""
		return 1
	fi

	has_update="$(ucode -e '
		let fs = require("fs");
		let d = json(ARGV[0]);
		let installed = ARGV[1];
		let has = false;
		if (installed != "" && d.version != installed) {
			/* apk version -t prints <, = or > to stdout; capture it
			 * instead of letting system() leak into the shell result. */
			function q(s) { return replace(s, /[^0-9A-Za-z._+-]/g, ""); }
			let p = fs.popen(sprintf("apk version -t %s %s 2>/dev/null", q(d.version), q(installed)), "r");
			let out = p ? trim(p.read("all")) : "";
			let rc = p ? p.close() : 1;
			has = (rc == 0 && out == ">");
		}
		d.ok = true;
		d.source = ARGV[2];
		d.installed = installed;
		d.has_update = has;
		d.pending = false;
		d.error = null;
		fs.writefile(ARGV[3], sprintf("%J\n", d));
		print(has ? "1" : "0");
	' "$rec" "$installed" "$src" "$CHECK_FILE" 2>/dev/null)"
	if [ "$has_update" = "1" ]; then
		set_state "done" "Update available" "$(rec_get "$rec" tag)" "$version"
	else
		set_state "done" "Already up to date" "" "$installed"
	fi
	return 0
}

do_install() {
	local tag="$1" hit src rec main_url i18n_url version ok=1 srcs
	set_state "running" "Preparing update..." "$tag" ""

	hit="$(find_release "$tag")"
	if [ -z "$hit" ]; then
		set_state "error" "Install failed: no release source reachable" "$tag" ""
		return 1
	fi
	src="$(printf '%s' "$hit" | cut -f1)"
	rec="$(printf '%s' "$hit" | cut -f2-)"
	main_url="$(rec_get "$rec" main)"
	i18n_url="$(rec_get "$rec" i18n)"
	tag="$(rec_get "$rec" tag)"
	version="$(rec_get "$rec" version)"
	if [ -z "$main_url" ]; then
		set_state "error" "Install failed: release has no package" "$tag" ""
		return 1
	fi

	rm -rf "$PKG_DIR"; mkdir -p "$PKG_DIR"
	set_state "running" "Downloading update..." "$tag" "$version"

	# Direct download only: plugin packages are small and outbound internet is
	# expected to be available.
	srcs="direct"
	local one url dest
	for one in $srcs; do
		url="$(prefix_url "$one" "$main_url")"
		dest="$PKG_DIR/main.apk"
		if curl -fsSL --connect-timeout 10 --max-time 300 -o "$dest" "$url" 2>/dev/null \
		   && valid_apk "$dest"; then
			log_task "downloaded ${main_url##*/} via ${one}"
			main_url=""
			break
		fi
		rm -f "$dest"
	done
	if [ -n "$main_url" ]; then
		set_state "error" "Install failed: download error" "$tag" "$version"
		return 1
	fi
	if [ -n "$i18n_url" ]; then
		for one in $srcs; do
			url="$(prefix_url "$one" "$i18n_url")"
			if curl -fsSL --connect-timeout 10 --max-time 300 -o "$PKG_DIR/i18n.apk" "$url" 2>/dev/null \
			   && valid_apk "$PKG_DIR/i18n.apk"; then
				log_task "downloaded ${i18n_url##*/} via ${one}"
				break
			fi
			rm -f "$PKG_DIR/i18n.apk"
		done
	fi

	set_state "running" "Installing..." "$tag" "$version"
	if apk add --allow-untrusted "$PKG_DIR/main.apk" >/tmp/log/wrtmimi-plugin-install.log 2>&1; then
		ok=0
	fi
	if [ "$ok" = 0 ] && [ -f "$PKG_DIR/i18n.apk" ]; then
		apk add --allow-untrusted "$PKG_DIR/i18n.apk" >>/tmp/log/wrtmimi-plugin-install.log 2>&1 || true
	fi
	rm -rf "$PKG_DIR"
	if [ "$ok" != 0 ]; then
		log_task "install failed: apk add returned non-zero"
		set_state "error" "Install failed: apk add error" "$tag" "$version"
		return 1
	fi

	ucode -e '
		let fs = require("fs");
		fs.writefile(ARGV[0], sprintf("%J\n", { ok: true, pending: false, has_update: false, tag: ARGV[1], version: ARGV[1], installed: ARGV[1], source: "install" }));
	' "$CHECK_FILE" "$version"
	log_task "installed ${tag}"
	set_state "done" "Updated to ${tag}" "$tag" "$(installed_version)"
	return 0
}

case "$1" in
	check) do_check "$2" ;;
	install) do_install "$2" ;;
	diag)
		echo "rev: ${PLUGIN_MANAGER_REV}"
		echo "installed: $(installed_version)"
		echo "direct: yes"
		;;
	*)
		echo "Usage: $0 {check [tag]|install [tag]|diag}" >&2
		exit 1
		;;
esac
