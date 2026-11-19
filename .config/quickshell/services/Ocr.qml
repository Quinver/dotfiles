pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import qs.config
import qs.services

// OCR client for the `yomud` daemon (JSON lines over a unix socket, see
// yomu/docs/PROTOCOL.md). Owns the connection and all overlay state; the
// overlay (overlays/Ocr.qml) only draws it.
//   Ocr.toggle() / scanScreen() / scanRegion() / scanWindow()
//   Ocr.autoRegion() / autoWindow() / stop() / clear()
//   Ocr.run("scan" | "region" | "window" | "auto" | "autowindow" | "stop" | "clear" | "toggle" |
//           "copy" | "save" | "translate" | "panel" | "autoscreen" | "probe:<line>:<index>")   (IPC entry point)
// The overlay is click-through over text: the daemon reads the pointer and sends `hover` events.
// All coordinates are global logical layout coordinates.
Singleton {
	id: root

	readonly property string sockPath: Quickshell.env("YOMU_SOCK") || (Quickshell.env("XDG_RUNTIME_DIR") + "/yomu.sock")

	property bool connected: false
	property bool busy: false
	property var scan: null                 // current scan object or null
	property var offset: [0, 0]             // scroll shift of the current scan (daemon `shift` event)
	property var chipRect: null             // [x, y, w, h] of the status chip while it sits inside the watched region
	property var stale: []                  // line indices the daemon invalidated (content moved)
	property bool allStale: false           // every line hidden (invalidate "all", or a wheel notch on a line)
	// Lines to draw: the current scan minus stale ones, moved by the scroll shift, inside the watch region.
	readonly property var lines: {
		if (!scan || allStale) return [];
		var dx = offset[0], dy = offset[1], moved = dx !== 0 || dy !== 0, w = watchRegion, out = [];
		for (var k = 0; k < scan.lines.length; k++) {
			var l = scan.lines[k];
			if (stale.indexOf(l.i) >= 0) continue;
			if (moved) l = Object.assign({}, l, {
				box: [l.box[0] + dx, l.box[1] + dy, l.box[2], l.box[3]],
				chars: l.chars.map(c => ({ x: c.x + dx, y: c.y + dy, w: c.w, h: c.h }))
			});
			if (moved && w && (l.box[0] + l.box[2] <= w[0] || l.box[0] >= w[0] + w[2] || l.box[1] + l.box[3] <= w[1] || l.box[1] >= w[1] + w[3])) continue;
			if (onChip(l.box)) continue;
			out.push(l);
		}
		return out;
	}
	// Watching, but everything is hidden until the daemon re-emits the boxes.
	readonly property bool awaiting: watching && scan !== null && lines.length === 0 && scan.lines.length > 0
	property var fxRects: []                // global rects the overlay draws in (highlight, popup, chip), set by the overlay

	function onChip(b) {
		var c = chipRect;
		return c !== null && b[0] < c[0] + c[2] && b[0] + b[2] > c[0] && b[1] < c[1] + c[3] && b[1] + b[3] > c[1];
	}
	property bool watching: false
	property var watchRegion: null
	property var hover: null                // {line, index} or null
	property var result: null               // lookup reply for `hover`, or null
	property string notice: ""
	property bool chipFlash: false          // chip shown briefly after a manual scan
	property bool wordOver: false           // the daemon says the pointer is on the hovered word
	property bool popupOver: false          // pointer over the popup
	onPopupOverChanged: if (popupOver) closeTimer.stop(); else leave()
	property bool pinned: false             // hover set by probe(): never auto-closes
	property var translation: null          // {line, pending} | {line, text, backend} | {line, error} for the hovered line
	property var savedKeys: []              // history entries saved this session
	property int historyRev: 0              // bumped on every history change (the panel reloads)
	property bool tracking: false
	property string panelTab: "settings"   // tab the settings panel opens on

	// What the overlay should draw: highlight + popup need a hover.
	readonly property bool fxShown: hover !== null
	readonly property string hoverChar: {
		if (!hover) return "";
		var l = lineById(hover.line);
		return l ? l.text.charAt(hover.index) : "";
	}

	function lineById(i) {
		for (var k = 0; k < lines.length; k++) if (lines[k].i === i) return lines[k];
		return null;
	}

	// ---- transport ---------------------------------------------------------
	property int nextId: 0
	property var callbacks: ({})
	property int lookupId: -1

	function send(obj, cb) {
		if (!connected) return false;
		obj.id = ++nextId;
		if (cb) callbacks[obj.id] = cb;
		sock.write(JSON.stringify(obj) + "\n");
		sock.flush();
		return obj.id;
	}

	function onLine(text) {
		var o;
		try { o = JSON.parse(text); } catch (e) { return; }
		if (o.event) { onEvent(o); return; }
		var cb = callbacks[o.id];
		if (!cb) return;
		delete callbacks[o.id];
		cb(o);
	}

	function onEvent(o) {
		if (o.event === "scan") {
			setScan(o);
		} else if (o.event === "invalidate") {
			onInvalidate(o);
		} else if (o.event === "hover") {
			onHover(o);
		} else if (o.event === "shift") {
			onShift(o);
		} else if (o.event === "watch") {
			root.watching = !!o.watching;
			root.watchRegion = o.watching ? shiftRect(o.region) : null;
			if (!o.watching) { paused = false; if (scan && scan.source === "watch") dropVisuals(); }
		}
	}

	function onInvalidate(o) {
		if (!scan || o.scan_id !== scan.scan_id) return;
		var before = lines.length;
		if (o.all) root.allStale = true;
		else if (o.lines && o.lines.length) root.stale = root.stale.concat(o.lines);
		if (!hover) return;
		// Hovered line gone, or most of the page changed (scroll): close the popup now
		// and end the pause at once. A single stale line elsewhere (a clock) leaves it open.
		if (allStale || stale.indexOf(hover.line) >= 0 || lines.length * 2 < before) closeNow();
	}

	// Close the popup immediately and end any pause right away.
	function closeNow() {
		root.pinned = false;
		root.wordOver = false;
		root.hover = null;
		root.result = null;
		resumeTimer.stop();
		if (paused) { send({ cmd: "watch_resume" }, function () {}); root.paused = false; }
	}

	// The content of the current scan moved: show its boxes at the offset again.
	function onShift(o) {
		if (!scan || o.scan_id !== scan.scan_id) return;
		root.stale = [];
		root.allStale = false;
		root.offset = [o.dx || 0, o.dy || 0];
		if (hover) closeNow();
	}

	// Pointer position comes from the daemon; the overlay itself never receives it.
	function onHover(o) {
		if (!scan || o.scan_id !== scan.scan_id) return;
		if (o.line === null || o.line === undefined) { root.wordOver = false; closeTimer.restart(); return; }
		if (popupOver || !lineById(o.line)) return;     // inside the popup: other words are ignored; hidden lines are not hit
		root.wordOver = true;
		setHover(o.line, o.index);
	}

	Socket {
		id: sock
		path: root.sockPath
		parser: SplitParser { onRead: data => root.onLine(data) }
		onConnectedChanged: {
			root.connected = connected;
			if (!connected) {
				root.callbacks = ({});
				root.tracking = false;
				root.busy = false;
				root.paused = false;
				root.watching = false;
				root.watchRegion = null;
			}
		}
	}
	Timer {
		interval: 2000
		repeat: true
		running: true
		triggeredOnStart: true
		onTriggered: if (!sock.connected) sock.connected = true
	}

	// ---- state helpers -----------------------------------------------------
	function flash(msg) { root.notice = msg; noticeTimer.restart(); }
	Timer { id: noticeTimer; interval: 2500; onTriggered: root.notice = "" }
	Timer { id: flashTimer; interval: 1500; onTriggered: root.chipFlash = false }
	Timer { id: autoHide; onTriggered: if (!root.watching) root.dropVisuals() }

	function dropVisuals() {
		if (tracking) { send({ cmd: "pointer_track", scan_id: null }, function () {}); root.tracking = false; }
		root.scan = null;
		root.offset = [0, 0];
		root.translation = null;
		root.wordOver = false;
		root.stale = [];
		root.allStale = false;
		root.hover = null;
		root.result = null;
		root.pinned = false;
		root.chipFlash = false;
	}

	// Test-only: OCR_TEST_SHIFT=<px> (with YOMU_FAKE_CAPTURE, whose fake monitor sits at 0,0)
	// moves everything the daemon returns right by that many px, onto the test screen.
	readonly property int testShift: parseInt(Quickshell.env("OCR_TEST_SHIFT") || "0")
	function shiftRect(r) { return r && testShift ? [r[0] + testShift, r[1], r[2], r[3]] : r; }
	function shifted(s) {
		var d = root.testShift;
		if (!d) return s;
		var o = Object.assign({}, s);
		o.region = [s.region[0] + d, s.region[1], s.region[2], s.region[3]];
		o.lines = s.lines.map(l => Object.assign({}, l, {
			box: [l.box[0] + d, l.box[1], l.box[2], l.box[3]],
			chars: l.chars.map(c => ({ x: c.x + d, y: c.y, w: c.w, h: c.h }))
		}));
		return o;
	}

	function setScan(s) {
		s = shifted(s);
		root.offset = [0, 0];
		root.translation = null;
		root.wordOver = false;
		root.stale = [];
		root.allStale = false;
		root.hover = null;
		root.result = null;
		root.pinned = false;
		root.scan = s;
		send({ cmd: "pointer_track", scan_id: s.scan_id }, function () {});
		root.tracking = true;
	}

	function requireDaemon() {
		if (connected) return true;
		flash("OCR daemon is not running");
		return false;
	}

	// ---- scanning ----------------------------------------------------------
	property var pendingScan: null

	// Clears everything of ours that could end up in the screenshot, then sends
	// the request a moment later so the compositor has repainted without it.
	function manualScan(params) {
		if (!requireDaemon()) return;
		var had = scan !== null || hover !== null;
		root.busy = true;     // set first: keeps the (now empty) overlay windows mapped, since unmapping fades them out on screen
		if (watching) stopWatch();
		dropVisuals();
		root.pendingScan = params;
		if (had) scanDelay.restart(); else scanDelay.triggered();
	}
	Timer {
		id: scanDelay
		interval: 60
		onTriggered: {
			var p = root.pendingScan;
			root.pendingScan = null;
			if (!p) return;
			var ok = root.send(Object.assign({ cmd: "scan" }, p), function (r) {
				root.busy = false;
				if (!r.ok) { root.flash(r.error || "Scan failed"); return; }
				root.setScan(r);
				root.chipFlash = true;
				flashTimer.restart();
				var hide = Settings.opt("ocrAutoHide", 0);
				if (hide > 0) { autoHide.interval = hide * 1000; autoHide.restart(); }
				else autoHide.stop();
			});
			if (!ok) root.busy = false;
		}
	}

	function scanScreen() {
		var s = Ui.focusedScreen();
		if (!s) return;
		manualScan(testShift ? { region: [0, 0, 1920, 1080] } : { output: s.name });
	}
	function scanWindow() { manualScan({ active_window: true }); }
	function scanRegion() { pickRegion("scan"); }

	function startWatch(params) {
		if (!requireDaemon()) return;
		root.busy = true;
		dropVisuals();
		root.paused = false;
		send(Object.assign({ cmd: "watch_start" }, params), function (r) {
			root.busy = false;
			if (!r.ok) { flash(r.error || "Could not start auto mode"); return; }
			root.watching = true;
			root.watchRegion = shiftRect(r.region);
		});
	}
	function autoRegion() { pickRegion("watch"); }
	function autoWindow() { startWatch({ active_window: true }); }
	function autoScreen() {
		var s = Ui.focusedScreen();
		if (s) startWatch(testShift ? { region: [0, 0, 1920, 1080] } : { output: s.name });
	}

	function stopWatch() {
		if (watching) send({ cmd: "watch_stop" }, function () {});
		root.watching = false;
		root.watchRegion = null;
		root.paused = false;
	}
	function stop() {
		if (!watching) return;
		stopWatch();
		if (scan && scan.source === "watch") dropVisuals();
	}
	function clear() {
		stopWatch();
		dropVisuals();
	}
	function toggle() {
		if (scan || watching) clear();
		else scanScreen();
	}

	// ---- region selection --------------------------------------------------
	property string slurpFor: ""
	function pickRegion(mode) {
		if (!requireDaemon()) return;
		root.slurpFor = mode;
		if (watching) stopWatch();
		dropVisuals();
		if (slurp.running) {            // a stale selection that never finished: replace it
			slurp.running = false;
			slurpRestart.restart();
		} else {
			slurp.running = true;
		}
	}
	Timer {
		id: slurpRestart
		interval: 120
		onTriggered: if (!slurp.running) slurp.running = true; else slurpRestart.restart()
	}
	Process {
		id: slurp
		command: ["sh", "-c", "exec slurp -f '%x %y %w %h' </dev/null"]
		stdout: StdioCollector {
			onStreamFinished: {
				var p = text.trim().split(/\s+/).map(Number);
				if (p.length !== 4 || p.some(isNaN) || p[2] < 4 || p[3] < 4) return;
				// Auto mode tracks the TEXT inside the dragged box (daemon watches the whole window under it).
				if (root.slurpFor === "watch") root.startWatch({ track: p });
				else root.manualScan({ region: p });
			}
		}
	}

	// ---- hover / lookup ----------------------------------------------------
	function setHover(lineId, index) {
		closeTimer.stop();
		if (translation && translation.line !== lineId) root.translation = null;
		if (hover && hover.line === lineId) {
			if (hover.index === index) return;
			if (result && result.length > 0 && index >= result.start && index < result.start + result.length) return;
		}
		root.result = null;
		root.hover = { line: lineId, index: index };
		lookupTimer.restart();
	}

	Timer {
		id: lookupTimer
		interval: Settings.opt("ocrHoverDelay", 60)
		onTriggered: if (root.hover) root.lookup(root.hover.line, root.hover.index)
	}

	function lookup(line, index) {
		if (!scan) return;
		var id = send({ cmd: "lookup", scan_id: scan.scan_id, line: line, index: index }, function (r) {
			if (id !== root.lookupId) return;          // stale: a newer lookup is in flight
			root.result = r.ok ? r : { entries: [], start: index, length: 0 };
		});
		root.lookupId = id;
	}

	// Pointer left the word and the popup: close once it is over neither.
	function leave() { closeTimer.restart(); }
	Timer {
		id: closeTimer
		interval: 300
		onTriggered: {
			if (root.wordOver || root.popupOver || root.pinned) return;
			root.hover = null;
			root.result = null;
		}
	}

	function probe(line, index) {
		if (line < 0) { root.pinned = false; leave(); return; }   // probe:-1:0 releases the pin
		root.pinned = true;
		root.wordOver = true;
		setHover(line, index);
	}

	function copy(text) {
		if (text === "") return;
		Quickshell.execDetached(["wl-copy", "--", text]);
		flash("Copied");
	}

	// ---- popup actions ----------------------------------------------------
	function hoveredLine() { return hover ? lineById(hover.line) : null; }

	function copyLine() {
		var l = hoveredLine();
		if (l) copy(l.text); else flash("Hover a line first");
	}

	function translateLine() {
		var l = hoveredLine();
		if (!l) { flash("Hover a line first"); return; }
		var ln = l.i;
		root.translation = { line: ln, pending: true };
		send({ cmd: "translate", scan_id: scan.scan_id, line: ln }, function (r) {
			if (!translation || translation.line !== ln) return;
			root.translation = r.ok ? { line: ln, text: r.text, backend: r.backend || "" } : { line: ln, error: r.error || "Translation failed" };
		});
	}

	function savedKey(e, l) { return e.term + "|" + (e.reading || "") + "|" + l.text; }
	function isSaved(e) {
		var l = hoveredLine();
		return !!l && savedKeys.indexOf(savedKey(e, l)) >= 0;
	}

	function save() {
		var l = hoveredLine();
		if (!l || !result || !result.entries || result.entries.length === 0) { flash("Hover a word first"); return; }
		var e = result.entries[0];
		var req = { cmd: "history_add", entry: e, lang: result.lang || l.lang || "", sentence: l.text };
		if (translation && translation.line === l.i && translation.text) req.translation = translation.text;
		send(req, function (r) {
			if (!r.ok) { flash(r.error || "Could not save"); return; }
			root.savedKeys = root.savedKeys.concat([savedKey(e, l)]);
			root.historyRev++;
			flash(r.duplicate ? "Already saved" : "Saved");
		});
	}

	// ---- own-pixels rule in watch mode -------------------------------------
	property bool paused: false
	function sendPause() { send({ cmd: "watch_pause", rects: fxRects.map(r => testShift ? [r[0] - testShift, r[1], r[2], r[3]] : r) }, function () {}); }
	// Geometry of highlight/popup changed while paused: tell the daemon which pixels to ignore.
	onFxRectsChanged: if (paused && watching) rectTimer.restart()
	Timer { id: rectTimer; interval: 50; onTriggered: if (root.paused && root.watching) root.sendPause() }
	onFxShownChanged: {
		if (fxShown) {
			resumeTimer.stop();
			if (watching && !paused) { sendPause(); paused = true; }
		} else if (paused) {
			resumeTimer.restart();
		}
	}
	Timer {
		id: resumeTimer
		interval: 300
		onTriggered: {
			if (root.hover !== null || !root.paused) return;
			root.send({ cmd: "watch_resume" }, function () {});
			root.paused = false;
		}
	}

	// ---- content moved ----------------------------------------------------
	function refresh() { send({ cmd: "watch_refresh" }, function () {}); }
	// Never stay hidden: if no scan arrives in 3 s, ask once more.
	Timer {
		interval: 3000
		running: root.awaiting
		onTriggered: root.refresh()
	}

	// ---- IPC ----------------------------------------------------------------
	function run(action) {
		if (action.indexOf("probe:") === 0) {
			var p = action.split(":");
			probe(parseInt(p[1]), parseInt(p[2]));
			return;
		}
		if (action === "scan") scanScreen();
		else if (action === "region") scanRegion();
		else if (action === "window") scanWindow();
		else if (action === "auto") autoRegion();
		else if (action === "autowindow") autoWindow();
		else if (action === "autoscreen") autoScreen();   // test path: watches the focused (test) screen
		else if (action === "stop") stop();
		else if (action === "clear") clear();
		else if (action === "toggle") toggle();
		else if (action === "copy") copyLine();
		else if (action === "save") save();
		else if (action === "translate") translateLine();
		else if (action === "panel" || action === "panel:history" || action === "panel:settings") {
			if (action.indexOf(":") > 0) root.panelTab = action.split(":")[1];
			Ui.toggle("ocr");
		}
		else if (action === "popuphover:1" || action === "popuphover:0") root.popupOver = action === "popuphover:1";   // test only: stands in for the pointer entering the popup
	}
}
