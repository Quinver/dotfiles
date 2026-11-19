import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import qs.config
import qs.services

// Where the companion looks (output `gaze`, -1..1 per axis, y up; the Live2D plugin smooths it).
// Event-driven and cheap, no process spawn:
//   1. a new notification popup: glance at the top-right of the focused screen for 1.5 s (not in do-not-disturb)
//   2. the cursor, while it moved in the last 8 s and is on HER screen: polled through Hyprland's request
//      socket (`j/cursorpos`, Quickshell Socket, one short connection per poll) at 5 Hz while moving, 1.7 Hz
//      afterwards; only while `active` (visible, not held)
//   3. the centre of the focused window (Hyprland.activeToplevel geometry), re-evaluated on window events
// Otherwise centre (0, 0). `center` is the avatar head in global layout coordinates. Option `companionGaze` (default true).
Item {
	id: root

	property bool active: true                 // visible and not held
	property var screen: null                  // her screen (Quickshell screen object)
	property point center: Qt.point(0, 0)      // global px of her head
	property point gaze: Qt.point(0, 0)

	readonly property bool enabled: Settings.opt("companionGaze", true) === true
	readonly property bool run: enabled && active
	readonly property real strength: 0.7       // fraction of the full head turn used at the screen edge
	property bool glancing: false
	property point glanceAt: Qt.point(0, 0)
	property point cursor: Qt.point(-1, -1)
	property bool cursorFresh: false            // the cursor moved in the last 8 s

	visible: false

	function aim(px, py) {
		var dx = px - center.x, dy = py - center.y;
		var gx = Math.max(-1, Math.min(1, dx / 900)) * strength;
		var gy = -Math.max(-1, Math.min(1, dy / 600)) * strength;
		return Qt.point(gx, gy);
	}
	function onHer(p) {
		var s = screen;
		return !!s && p.x >= s.x && p.x < s.x + s.width && p.y >= s.y && p.y < s.y + s.height;
	}
	function windowCenter() {
		var t = Hyprland.activeToplevel;
		var o = t ? t.lastIpcObject : null;
		if (!o || !o.at || !o.size) return null;
		return Qt.point(o.at[0] + o.size[0] / 2, o.at[1] + o.size[1] / 2);
	}

	function recompute() {
		if (!run) { gaze = Qt.point(0, 0); return; }
		var t = null;
		if (glancing) t = glanceAt;
		else if (cursorFresh && onHer(cursor)) t = cursor;
		else t = windowCenter();
		gaze = t ? aim(t.x, t.y) : Qt.point(0, 0);
	}

	onRunChanged: { if (!run) { glancing = false; cursorFresh = false; stale.stop(); } recompute(); }
	onCenterChanged: recompute()
	onScreenChanged: recompute()
	onGlancingChanged: recompute()

	Connections {
		target: Windows
		function onRevChanged() { root.recompute(); }
	}
	Connections {
		target: Hyprland
		function onActiveToplevelChanged() { root.recompute(); }
	}
	Connections {
		target: Notifs
		enabled: root.run
		function onReceived(n) {
			if (Notifs.dnd) return;
			var s = Ui.focusedScreen();
			if (!s) return;
			root.glanceAt = Qt.point(s.x + s.width - 200, s.y + 120);
			root.glancing = true;
			glanceEnd.restart();
		}
	}
	Timer { id: glanceEnd; interval: 1500; onTriggered: root.glancing = false }

	// Moving the cursor away for 8 s: re-evaluate (falls back to the window).
	Timer { id: stale; interval: 8000; onTriggered: { root.cursorFresh = false; root.recompute(); } }

	// ---- cursor poll through Hyprland's request socket ----------------------------------------------
	readonly property string hyprSock: Quickshell.env("XDG_RUNTIME_DIR") + "/hypr/" + Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE") + "/.socket.sock"
	function onCursor(x, y) {
		var moved = Math.abs(x - cursor.x) > 2 || Math.abs(y - cursor.y) > 2;
		cursor = Qt.point(x, y);
		if (moved) { cursorFresh = true; stale.restart(); }
		recompute();
	}
	Socket {
		id: hypr
		path: root.hyprSock
		onConnectedChanged: {
			if (connected) { buf = ""; write("j/cursorpos"); flush(); }
		}
		property string buf: ""
		// The reply is pretty-printed JSON ({ "x": n, "y": n } over several lines); the last line is "}".
		parser: SplitParser {
			onRead: line => {
				hypr.buf += line;
				if (line.trim() !== "}") return;
				var s = hypr.buf;
				hypr.buf = "";
				hypr.connected = false;
				try {
					var o = JSON.parse(s);
					root.onCursor(Number(o.x), Number(o.y));
				} catch (e) {}
			}
		}
	}
	Timer {
		interval: root.cursorFresh ? 200 : 600
		repeat: true
		running: root.run && Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE") !== ""
		onTriggered: if (!hypr.connected) hypr.connected = true
	}
}
