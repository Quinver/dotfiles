pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import qs.config

// School timetable from an iCal subscription (scripts/ics_events.py reads the
// private link from ~/.local/state/qshell/calendar.url, never from settings).
Singleton {
	id: root

	readonly property bool enabled: Settings.opt("calendarEvents", true)
	property var events: []
	property bool ok: false
	property bool stale: false
	property string error: ""
	property real fetched: 0          // epoch seconds of the last successful load
	property bool loading: false
	property var byDate: ({})
	readonly property var next: upcoming(1)[0] || null

	function key(d) {
		return d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") + "-" + String(d.getDate()).padStart(2, "0");
	}

	function eventsOn(date) { return byDate[key(date)] || []; }
	function hasEvents(date) { return !!byDate[key(date)]; }

	function upcoming(n) {
		var now = Date.now() / 1000, out = [];
		for (var i = 0; i < events.length && out.length < n; i++)
			if (events[i].end > now || (events[i].end === events[i].start && events[i].start >= now)) out.push(events[i]);
		return out;
	}

	function refresh() {
		if (!enabled || proc.running) return;
		loading = true;
		proc.running = true;
	}

	function clear() {
		events = [];
		byDate = ({});
		ok = false; stale = false; error = ""; fetched = 0;
	}

	function load(text) {
		var d;
		try { d = JSON.parse(text); } catch (e) { error = "offline"; ok = false; return; }
		var evs = d.events || [];
		var map = ({});
		for (var i = 0; i < evs.length; i++) {
			var e = evs[i];
			// Spread multi-day events over every local day they touch.
			var s = new Date(e.start * 1000);
			var last = new Date(Math.max(e.start, e.end - 1) * 1000);
			var day = new Date(s.getFullYear(), s.getMonth(), s.getDate());
			var guard = 0;
			while (day <= last && guard++ < 62) {
				var k = key(day);
				(map[k] = map[k] || []).push(e);
				day = new Date(day.getFullYear(), day.getMonth(), day.getDate() + 1);
			}
		}
		for (var k2 in map)
			map[k2].sort((a, b) => (b.allDay - a.allDay) || (a.start - b.start));
		byDate = map;
		events = evs;
		ok = !!d.ok;
		stale = !!d.stale;
		error = d.error || "";
		fetched = d.fetched || 0;
	}

	onEnabledChanged: {
		if (enabled) refresh();
		else clear();
	}

	Timer {
		interval: 3000
		running: root.enabled
		onTriggered: root.refresh()
	}

	Timer {
		interval: 30 * 60 * 1000
		repeat: true
		running: root.enabled
		onTriggered: root.refresh()
	}

	Process {
		id: proc
		command: ["python3", Quickshell.shellDir + "/scripts/ics_events.py"]
		stdout: StdioCollector {
			onStreamFinished: { if (root.enabled) root.load(text); }
		}
		onExited: root.loading = false
	}
}
