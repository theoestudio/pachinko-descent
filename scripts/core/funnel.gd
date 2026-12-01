class_name Funnel
extends RefCounted
## The studio funnel's game side (docs/funnel.md in twinspear-internal). Identical in every
## Twinspear web game: copy this file, don't fork it. Funnel.start() once at boot, from the
## same place that decides telemetry may send (production web build on the game's own host);
## Funnel.step("play"), ("goal") and ("tap") where those happen. Each step goes out at most once
## per page load, after the arrival's answer has named the source.
##
## The page does the requests itself (fetch, keepalive), so this needs no node and keeps
## working while the scene changes. Nothing is stored in the browser.

const STEPS := ["play", "goal", "tap"]

static var _enabled := false


## Sends the arrival: the referrer's host and the UTM tags from the address, nothing else.
static func start(host: String) -> void:
	if not OS.has_feature("web") or OS.is_debug_build():
		return
	if str(JavaScriptBridge.eval("location.hostname", true)) != host:
		return
	_enabled = true
	JavaScriptBridge.eval("""(() => {
	if (window.twinspearFunnel) return;
	const cut = (v) => String(v || '').slice(0, 200);
	let ref = '';
	try { ref = document.referrer ? new URL(document.referrer).hostname : ''; } catch (e) {}
	const q = new URLSearchParams(location.search);
	const f = window.twinspearFunnel = { src: 'direct', med: '', cmp: '', sent: {} };
	f.ready = fetch('/api/arrive', {
		method: 'POST', headers: { 'Content-Type': 'application/json' },
		body: JSON.stringify({ ref: cut(ref), utm_source: cut(q.get('utm_source')),
			utm_medium: cut(q.get('utm_medium')), utm_campaign: cut(q.get('utm_campaign')) }),
	}).then((r) => r.ok ? r.json() : null).then((j) => {
		if (j && typeof j.src === 'string') { f.src = j.src; f.med = j.med || ''; f.cmp = j.cmp || ''; }
	}).catch(() => {});
})()""", true)


## Counts a step for this page load, once. Unknown names are ignored.
static func step(name: String) -> void:
	if not _enabled or name not in STEPS:
		return
	JavaScriptBridge.eval("""(() => {
	const f = window.twinspearFunnel;
	if (!f || f.sent['%s']) return;
	f.sent['%s'] = true;
	f.ready.then(() => fetch('/api/step', {
		method: 'POST', keepalive: true, headers: { 'Content-Type': 'application/json' },
		body: JSON.stringify({ step: '%s', src: f.src, med: f.med, cmp: f.cmp }),
	})).catch(() => {});
})()""" % [name, name, name], true)
