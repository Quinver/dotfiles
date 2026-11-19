pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import qs.config

// Night light: warm screen tint through the hyprsunset daemon.
//
//   NightLight.mode        "off" | "on" | "auto"  (global option nightLight)
//   NightLight.temp        kelvin 2500..6000      (nightTemp, default 4000)
//   NightLight.start / end "HH:MM" schedule for auto (nightStart 20:00 / nightEnd 07:00)
//   NightLight.active      tint should be applied now
//   NightLight.available   hyprsunset binary exists
//   NightLight.toggle() / cycle() / setMode(m) / setTemp(k)
//
// Nothing is run while the mode is off at shell start. The daemon is started detached
// (outlives reloads) the first time a tint is needed.
Singleton {
	id: root

	readonly property string mode: {
		var m = Settings.opt("nightLight", "off");
		return m === "on" || m === "auto" ? m : "off";
	}
	readonly property int temp: Math.max(2500, Math.min(6000, Math.round(Settings.opt("nightTemp", 4000))))
	readonly property string start: String(Settings.opt("nightStart", "20:00"))
	readonly property string end: String(Settings.opt("nightEnd", "07:00"))
	property bool available: false
	property date now: new Date()
	readonly property bool active: mode === "on" || (mode === "auto" && inWindow(now.getHours() * 60 + now.getMinutes(), minutes(start), minutes(end)))

	// "HH:MM" -> minutes since midnight (NaN when malformed).
	function minutes(s) {
		var m = /^(\d{1,2}):(\d{2})$/.exec(s);
		return m ? Number(m[1]) * 60 + Number(m[2]) : NaN;
	}

	// Is minute-of-day t inside [from, to)? Windows may cross midnight; from == to or bad input = never.
	function inWindow(t, from, to) {
		if (isNaN(from) || isNaN(to) || from === to) return false;
		return from < to ? (t >= from && t < to) : (t >= from || t < to);
	}

	function setMode(m) { Settings.setOption("nightLight", m); }
	function toggle() { setMode(root.active ? "off" : "on"); }
	function cycle() { setMode(mode === "off" ? "on" : mode === "on" ? "auto" : "off"); }
	function setTemp(k) { Settings.setOption("nightTemp", Math.max(2500, Math.min(6000, Math.round(k)))); }

	function _apply() {
		if (!root.available || apply.running) return;
		var up = "pgrep -x hyprsunset >/dev/null";
		var cmd = root.active
			? up + " || { setsid hyprsunset >/dev/null 2>&1 & }; for i in 1 2 3 4 5 6 7 8 9 10; do hyprctl hyprsunset temperature " + root.temp + " >/dev/null 2>&1 && break; sleep 0.2; done"
			: up + " && hyprctl hyprsunset identity";
		apply.command = ["sh", "-c", cmd];
		apply.running = true;
	}

	onActiveChanged: debounce.restart()
	onTempChanged: if (active) debounce.restart()

	Timer {
		id: debounce
		interval: 150
		onTriggered: root._apply()
	}

	// Re-evaluate the schedule once a minute.
	Timer {
		interval: 60000
		running: root.mode === "auto"
		repeat: true
		onTriggered: root.now = new Date()
	}

	// Changing mode/schedule must refresh the clock too.
	onModeChanged: now = new Date()

	Process {
		id: apply
		onRunningChanged: if (!running && debounce.running) debounce.restart()
	}

	// Re-check while missing, so installing hyprsunset later needs no shell restart.
	Timer {
		interval: 10000
		running: !root.available
		repeat: true
		onTriggered: check.running = true
	}

	Process {
		id: check
		command: ["sh", "-c", "command -v hyprsunset"]
		running: true
		onExited: code => {
			root.available = code === 0;
			if (root.available && root.active) root._apply();
		}
	}
}
