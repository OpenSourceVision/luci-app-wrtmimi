'use strict';
'require view';
'require rpc';

var callGetAbout = rpc.declare({ object: 'luci.wrtmimi', method: 'get_about' });
var callCheckUpdate = rpc.declare({ object: 'luci.wrtmimi', method: 'check_plugin_update', params: ['force'] });
var callGetCheck = rpc.declare({ object: 'luci.wrtmimi', method: 'get_plugin_check' });
var callGetTask = rpc.declare({ object: 'luci.wrtmimi', method: 'get_plugin_task' });
var callInstall = rpc.declare({ object: 'luci.wrtmimi', method: 'install_plugin', params: ['tag'] });

/* Keep in step with CSS_VERSION in the other views. */
var CSS_VERSION = '24';

function loadStylesheet() {
	if (document.getElementById('wrtmimi-theme-style')) return;
	var link = document.createElement('link');
	link.id = 'wrtmimi-theme-style';
	link.rel = 'stylesheet';
	link.href = '/luci-static/resources/wrtmimi.css?v=' + CSS_VERSION;
	document.head.appendChild(link);
}

/* Which mode the shell is actually in. Themes say "dark" in two different ways:
 * Argon in auto mode is a prefers-color-scheme media query, Argon in dark mode
 * swaps in dark.css outright and the media query never fires. The page behind
 * the plugin is the ground truth, so sample its background and decide by
 * luminance; only fall back to the media query when that colour is unusable
 * (transparent body, background image only). */
function themeScheme() {
	var bg = '';

	try {
		bg = window.getComputedStyle(document.body || document.documentElement).backgroundColor || '';
	} catch (e) {
		bg = '';
	}

	var match = /rgba?\(([^)]+)\)/.exec(bg);

	if (match) {
		var parts = match[1].split(',').map(function(v) { return parseFloat(v); });

		if (parts.length >= 3 && (parts.length < 4 || parts[3] > 0.5)) {
			var linear = function(c) {
				c = c / 255;
				return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
			};
			var lum = 0.2126 * linear(parts[0]) + 0.7152 * linear(parts[1]) + 0.0722 * linear(parts[2]);

			return lum < 0.42 ? 'dark' : 'light';
		}
	}

	return (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) ? 'dark' : 'light';
}

return view.extend({
	localValEl: null,
	remoteValEl: null,
	checkBtn: null,
	updateBtn: null,
	resultEl: null,
	pollTimer: null,
	installed: '',

	setLocalVersion: function(v) {
		this.installed = (v || '').trim();
		if (this.localValEl) this.localValEl.textContent = this.installed || _('unknown');
	},

	setRemoteVersion: function(v) {
		if (!this.remoteValEl) return;
		var text = (v || '').trim();
		this.remoteValEl.textContent = text || '-';
		this.remoteValEl.classList.toggle('is-new', !!text && text !== this.installed);
	},

	setResult: function(text, kind) {
		if (!this.resultEl) return;
		this.resultEl.hidden = !text;
		this.resultEl.className = 'wrtmimi-update-result' + (kind ? ' is-' + kind : '');
		this.resultEl.textContent = text || '';
	},

	stopPolling: function() {
		if (this.pollTimer) {
			clearTimeout(this.pollTimer);
			this.pollTimer = null;
		}
	},

	load: function() { return callGetAbout(); },

	render: function(data) {
		loadStylesheet();

		var self = this;
		var info = data || {};
		var version = (info.version || '').trim();
		var url = (info.project_url || '').trim() || 'https://github.com/OpenSourceVision/luci-app-wrtmimi';
		var system = (info.system || '').trim();
		this.installed = version;

		var makeRow = function(label, value) {
			return E('div', { 'class': 'wrtmimi-kv' }, [
				E('span', { 'class': 'wrtmimi-kv-label' }, label),
				E('div', { 'class': 'wrtmimi-kv-value' }, value)
			]);
		};

		var link = E('a', {
			'href': url,
			'target': '_blank',
			'rel': 'noopener noreferrer'
		}, url);

		var rows = [
			makeRow(_('Version'), E('span', { 'class': 'wrtmimi-about-version' }, version || _('unknown'))),
			makeRow(_('Project Homepage'), link)
		];
		if (system) rows.push(makeRow(_('System'), system));

		this.localValEl = E('span', { 'class': 'wrtmimi-update-ver' }, version || _('unknown'));
		this.remoteValEl = E('span', { 'class': 'wrtmimi-update-ver' }, '-');

		this.checkBtn = E('button', {
			'type': 'button',
			'class': 'cbi-button cbi-button-action',
			'click': function() { self.handleCheck(); }
		}, _('Check for Updates'));

		this.updateBtn = E('button', {
			'type': 'button',
			'class': 'cbi-button cbi-button-positive',
			'disabled': true,
			'click': function() { self.handleInstall(); }
		}, _('Update Now'));

		this.resultEl = E('div', { 'class': 'wrtmimi-update-result', 'hidden': true });

		return E('div', { 'class': 'cbi-map wrtmimi-about-page', 'data-wrtmimi-scheme': themeScheme() }, [
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('About WrtMiMi')),
				E('div', { 'class': 'wrtmimi-kv-list' }, rows)
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Plugin Update')),
				E('div', { 'class': 'wrtmimi-update-grid' }, [
					E('div', { 'class': 'wrtmimi-update-cell' }, [
						E('span', { 'class': 'wrtmimi-update-label' }, _('Local Version')),
						this.localValEl
					]),
					E('div', { 'class': 'wrtmimi-update-cell' }, [
						E('span', { 'class': 'wrtmimi-update-label' }, _('Remote Version')),
						this.remoteValEl
					])
				]),
				E('div', { 'class': 'wrtmimi-update-actions' }, [ this.checkBtn, this.updateBtn ]),
				this.resultEl
			])
		]);
	},

	handleCheck: function() {
		var self = this;

		this.stopPolling();
		this.checkBtn.disabled = true;
		this.checkBtn.textContent = _('Checking...');
		this.updateBtn.disabled = true;
		this.updateBtn.removeAttribute('data-tag');
		this.setRemoteVersion('');
		this.setResult(_('Checking for updates...'), 'info');

		callCheckUpdate(true).then(function() {
			self.pollCheck();
		}).catch(function(err) {
			self.resetCheck(_('Check failed: %s').format(err.message || String(err)));
		});
	},

	resetCheck: function(errorText) {
		this.checkBtn.disabled = false;
		this.checkBtn.textContent = _('Check for Updates');
		if (errorText) this.setResult(errorText, 'error');
	},

	pollCheck: function() {
		var self = this;

		var tick = function() {
			Promise.all([ callGetCheck(), callGetTask() ]).then(function(res) {
				var check = res[0] || {};
				var task = res[1] || {};

				if (check.pending || task.status === 'running') {
					self.pollTimer = setTimeout(tick, 700);
					return;
				}

				self.checkBtn.disabled = false;
				self.checkBtn.textContent = _('Check for Updates');

				if (check.ok === false || (check.error && !check.tag)) {
					self.setRemoteVersion('');
					self.setResult(_('Check failed: %s').format(check.error || _('unknown')), 'error');
					return;
				}

				if (check.installed) self.setLocalVersion(check.installed);
				self.setRemoteVersion(check.tag || check.version || '');

				if (!check.has_update) {
					self.updateBtn.disabled = true;
					self.setResult(_('You are running the latest version.'), 'ok');
					return;
				}

				self.updateBtn.disabled = false;
				self.updateBtn.setAttribute('data-tag', check.tag || '');
				self.setResult(_('New version %s is available.').format(check.tag || check.version), 'info');
			}).catch(function(err) {
				self.resetCheck(_('Check failed: %s').format(err.message || String(err)));
			});
		};

		tick();
	},

	handleInstall: function() {
		var self = this;
		var tag = this.updateBtn.getAttribute('data-tag') || '';

		this.updateBtn.disabled = true;
		this.updateBtn.textContent = _('Updating...');
		this.checkBtn.disabled = true;
		this.setResult(_('Downloading and installing the update...'), 'info');

		callInstall(tag).then(function(res) {
			if (!res || !res.ok) {
				self.updateBtn.disabled = false;
				self.updateBtn.textContent = _('Update Now');
				self.checkBtn.disabled = false;
				self.setResult(_('Update failed: %s').format((res && res.error) || _('unknown')), 'error');
				return;
			}
			self.pollInstall();
		}).catch(function(err) {
			self.updateBtn.disabled = false;
			self.updateBtn.textContent = _('Update Now');
			self.checkBtn.disabled = false;
			self.setResult(_('Update failed: %s').format(err.message || String(err)), 'error');
		});
	},

	pollInstall: function() {
		var self = this;

		var tick = function() {
			callGetTask().then(function(task) {
				task = task || {};

				if (task.status === 'running') {
					self.setResult(task.message || _('Updating...'), 'info');
					self.pollTimer = setTimeout(tick, 900);
					return;
				}

				self.checkBtn.disabled = false;
				self.updateBtn.textContent = _('Update Now');

				if (task.status === 'error') {
					self.updateBtn.disabled = false;
					self.setResult(_('Update failed: %s').format(task.message || _('unknown')), 'error');
					return;
				}

				self.setLocalVersion(task.installed || task.version || '');
				self.setRemoteVersion(task.installed || task.version || '');
				self.updateBtn.disabled = true;
				self.setResult(_('Updated successfully. Reloading...'), 'ok');
				setTimeout(function() { window.location.reload(); }, 1200);
			}).catch(function(err) {
				self.updateBtn.disabled = false;
				self.setResult(_('Update failed: %s').format(err.message || String(err)), 'error');
			});
		};

		tick();
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
