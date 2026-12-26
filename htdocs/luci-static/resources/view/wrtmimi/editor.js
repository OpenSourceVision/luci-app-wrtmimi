'use strict';
'require view';
'require rpc';

var callListEditFiles = rpc.declare({ object: 'luci.wrtmimi', method: 'list_edit_files' });
var callReadEditFile = rpc.declare({ object: 'luci.wrtmimi', method: 'read_edit_file', params: ['key'] });
var callWriteEditFile = rpc.declare({ object: 'luci.wrtmimi', method: 'write_edit_file', params: ['key', 'content'] });

/* Keep in step with CSS_VERSION in overview.js, profiles.js and log.js. */
var CSS_VERSION = '21';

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

function formatSize(bytes) {
	var size = Number(bytes);
	if (!isFinite(size) || size <= 0) return '-';
	if (size >= 1024 * 1024) return (size / (1024 * 1024)).toFixed(2) + ' MB';
	if (size >= 1024) return (size / 1024).toFixed(1) + ' KB';
	return Math.round(size) + ' B';
}

return view.extend({
	files: [],
	currentKey: '',
	original: '',
	loadSeq: 0,
	statusEl: null,
	metaTextEl: null,
	dirtyEl: null,
	textareaEl: null,
	selectEl: null,
	saveBtn: null,
	reloadBtn: null,

	load: function() { return callListEditFiles(); },

	findEntry: function(key) {
		for (var i = 0; i < this.files.length; i++)
			if (this.files[i].key === key) return this.files[i];
		return null;
	},

	isDirty: function() {
		return !!this.currentKey && !!this.textareaEl && this.textareaEl.value !== this.original;
	},

	setStatus: function(text, isError) {
		if (!this.statusEl) return;
		this.statusEl.hidden = !text;
		this.statusEl.classList.toggle('error', !!isError);
		this.statusEl.textContent = text || '';
	},

	updateDirty: function() {
		var dirty = this.isDirty();
		if (this.dirtyEl) this.dirtyEl.hidden = !dirty;
		if (this.saveBtn) this.saveBtn.disabled = !dirty;
	},

	updateMeta: function(overrideSize) {
		var entry = this.findEntry(this.currentKey);
		if (!entry) {
			this.metaTextEl.textContent = '';
			return;
		}

		var kind;
		if (entry.kind === 'profile') kind = entry.type === 'subscription' ? _('Subscription') : _('Local');
		else if (entry.kind === 'rule') kind = _('Rule Provider');
		else kind = _('Proxy Provider');

		var parts = [kind, entry.kind === 'profile' ? entry.name + '.yaml' : entry.name];
		parts.push(formatSize(overrideSize != null ? overrideSize : entry.size));
		if (entry.updated_at) parts.push(String(entry.updated_at).replace('T', ' '));
		if (entry.active) parts.push(_('Active'));
		this.metaTextEl.textContent = parts.join(' · ');
	},

	openFile: function(key) {
		var self = this;
		this.setStatus('');
		this.currentKey = key;
		this.saveBtn.disabled = true;

		if (!key) {
			this.original = '';
			this.textareaEl.value = '';
			this.textareaEl.disabled = true;
			this.reloadBtn.disabled = true;
			this.metaTextEl.textContent = '';
			this.updateDirty();
			return Promise.resolve();
		}

		var seq = ++this.loadSeq;
		return callReadEditFile(key).then(function(res) {
			/* A fast second click must not let the slower first reply win. */
			if (seq !== self.loadSeq) return;
			if (!res || !res.ok) {
				self.original = '';
				self.textareaEl.value = '';
				self.updateDirty();
				self.setStatus(_('Failed to load: %s').format((res && res.error) || _('unknown')), true);
				return;
			}
			self.original = res.content || '';
			self.textareaEl.disabled = false;
			self.textareaEl.value = self.original;
			self.reloadBtn.disabled = false;
			self.updateMeta(res.size);
			self.updateDirty();
		}).catch(function(err) {
			if (seq !== self.loadSeq) return;
			self.setStatus(_('Failed to load: %s').format(err.message || String(err)), true);
		});
	},

	handleSelect: function(ev) {
		var self = this;
		var key = ev.target.value;
		if (key === this.currentKey) return;

		if (this.isDirty() && !window.confirm(_('Unsaved changes will be lost if you switch files. Continue?'))) {
			ev.target.value = this.currentKey;
			return;
		}
		this.openFile(key);
	},

	handleReload: function() {
		if (!this.currentKey) return;
		if (this.isDirty() && !window.confirm(_('Reload the file from disk and discard your changes?'))) return;
		this.openFile(this.currentKey);
	},

	saveCurrent: function() {
		var self = this;
		if (!this.currentKey || !this.isDirty()) return Promise.resolve();

		var content = this.textareaEl.value;
		this.saveBtn.disabled = true;
		this.setStatus(_('Saving...'), false);

		return callWriteEditFile(this.currentKey, content).then(function(res) {
			if (!res || !res.ok) {
				self.updateDirty();
				self.setStatus(_('Save failed: %s').format((res && res.error) || _('unknown')), true);
				return;
			}
			self.original = content;
			self.updateDirty();
			self.setStatus(res.reloaded ? _('Saved, service reloaded.') : _('Saved.'), false);
			self.updateMeta(res.size);
			/* The updated_at stamp lives in UCI, so refresh the list entry. */
			return callListEditFiles().then(function(list) {
				if (list && list.files) {
					self.files = list.files;
					self.updateMeta(res.size);
				}
			}).catch(function() {});
		}).catch(function(err) {
			self.updateDirty();
			self.setStatus(_('Save failed: %s').format(err.message || String(err)), true);
		});
	},

	handleTextareaKeydown: function(ev) {
		if ((ev.ctrlKey || ev.metaKey) && (ev.key === 's' || ev.key === 'S')) {
			ev.preventDefault();
			this.saveCurrent();
			return;
		}
		/* Tab indents two spaces instead of leaving the editor. */
		if (ev.key === 'Tab' && !ev.shiftKey && !ev.ctrlKey && !ev.altKey && !ev.metaKey) {
			ev.preventDefault();
			var el = ev.target;
			var start = el.selectionStart || 0;
			var end = el.selectionEnd || 0;
			el.value = el.value.substring(0, start) + '  ' + el.value.substring(end);
			el.selectionStart = el.selectionEnd = start + 2;
			this.updateDirty();
		}
	},

	buildSelect: function(files) {
		var self = this;
		var select = E('select', {
			'id': 'wrtmimi-editor-file',
			'class': 'cbi-input-select wrtmimi-editor-select',
			'change': function(ev) { self.handleSelect(ev); }
		});

		if (!files.length) {
			select.appendChild(E('option', { 'value': '' }, _('No editable files')));
			select.disabled = true;
			return select;
		}

		var groups = [
			{ kind: 'profile', label: _('Profiles') },
			{ kind: 'rule', label: _('Rule Providers') },
			{ kind: 'provider', label: _('Proxy Providers') }
		];

		groups.forEach(function(g) {
			var items = files.filter(function(f) { return f.kind === g.kind; });
			if (!items.length) return;
			var group = E('optgroup', { 'label': g.label });
			items.forEach(function(f) {
				var text;
				if (f.kind === 'profile') {
					text = f.label || f.name;
					if (f.type === 'subscription') text += ' (' + _('Subscription') + ')';
					if (f.active) text += ' · ' + _('Active');
				} else {
					text = f.name;
				}
				group.appendChild(E('option', { 'value': f.key }, text));
			});
			select.appendChild(group);
		});

		return select;
	},

	render: function(data) {
		var self = this;
		loadStylesheet();
		this.files = (data && data.files) || [];

		this.statusEl = E('div', { 'class': 'alert-message', 'hidden': true });
		this.metaTextEl = E('span', { 'class': 'wrtmimi-editor-meta-text' });
		this.dirtyEl = E('span', { 'class': 'wrtmimi-editor-dirty', 'hidden': true }, _('Unsaved'));

		this.selectEl = this.buildSelect(this.files);

		this.reloadBtn = E('button', {
			'type': 'button', 'class': 'cbi-button', 'disabled': '',
			'click': function() { self.handleReload(); }
		}, _('Reload'));

		this.saveBtn = E('button', {
			'type': 'button', 'class': 'cbi-button cbi-button-positive', 'disabled': '',
			'click': function() { self.saveCurrent(); }
		}, _('Save'));

		this.textareaEl = E('textarea', {
			'id': 'wrtmimi-editor-text',
			'class': 'cbi-input-textarea wrtmimi-editor-text',
			'spellcheck': 'false',
			'autocapitalize': 'off',
			'autocomplete': 'off',
			'wrap': 'off',
			'rows': '28',
			'disabled': '',
			'placeholder': _('No editable files yet. Add a profile on the Subscriptions page first.'),
			'input': function() { self.updateDirty(); },
			'keydown': function(ev) { self.handleTextareaKeydown(ev); }
		});

		var page = E('div', { 'class': 'cbi-map wrtmimi-editor-page', 'data-wrtmimi-scheme': themeScheme() }, [
			E('div', { 'class': 'wrtmimi-page-head' }, [
				E('div', { 'class': 'wrtmimi-toolbar' }, [
					this.selectEl,
					this.reloadBtn,
					this.saveBtn
				])
			]),
			this.statusEl,
			E('div', { 'class': 'cbi-section wrtmimi-editor-shell' }, [
				E('div', { 'class': 'wrtmimi-editor-meta' }, [ this.metaTextEl, this.dirtyEl ]),
				this.textareaEl
			])
		]);

		if (this.files.length) {
			this.selectEl.value = this.files[0].key;
			this.openFile(this.files[0].key);
		}

		return page;
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
