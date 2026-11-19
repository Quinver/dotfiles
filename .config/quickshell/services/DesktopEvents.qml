pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.Notifications
import qs.config
import qs.services

// Raw sensor only; interpretation happens in the server (affect/interpret.rs).
// Forwards desktop happenings to the voice-assistant server through pc-agent: NDJSON lines
// {"kind","data"} on $XDG_RUNTIME_DIR/pc-agent-events.sock (override: PC_AGENT_EVENTS_SOCK).
// Fire-and-forget: nothing is queued, events are dropped while the socket is not connected
// (reconnect every 30 s). Start with DesktopEvents.start().
// Event kinds (data fields):
//   notification.raw {app, summary, body, urgency, desktop_entry?}   every notification, unparsed (caps: summary 300, body 2000);
//                                                  Discord parsing, dedupe, flood guard, app filter and DND live in the server
//   presence.away {}                              no input for companionAwayMinutes
//   presence.back {away_minutes}                  input again (idle timeout counts as away time)
//   calendar.soon {title, minutes, location?}     timetable event starts within companionCalendarLead min
//   shell.state {held, dnd}                       companion held (fullscreen pause) / do-not-disturb; on change (debounced 1 s) and at startup
// Focus/app/session events are NOT derived here: pc-agent sends focus.changed, the server derives the rest.
// Notifications sent by the shell itself or the companion are skipped here (feedback loop).
// Options: companionEvents (true), companionAwayMinutes (10), companionCalendarLead (15),
//   companionRawNotifications (true; false stops forwarding notifications).
// Test hook: COMPANION_TEST_EVENTS=1 shortens idle to 5 s (=2: 300 s).
Singleton {
	id: root

	readonly property bool on: Settings.opt("companionEvents", true)
	readonly property bool testMode: !!Quickshell.env("COMPANION_TEST_EVENTS")
	readonly property real awaySecs: testMode ? (Quickshell.env("COMPANION_TEST_EVENTS") === "2" ? 300 : 5) : Settings.opt("companionAwayMinutes", 10) * 60
	readonly property int calendarLead: Settings.opt("companionCalendarLead", 15)

	// ---- state ----
	property bool started: false
	property real awayAt: 0                  // epoch s the user went away (idle start), 0 = present
	property var reminded: ({})              // "start|title" -> true

	function start() { started = true; }

	readonly property string sockPath: Quickshell.env("PC_AGENT_EVENTS_SOCK") || (Quickshell.env("XDG_RUNTIME_DIR") + "/pc-agent-events.sock")
	readonly property bool connected: sock.connected

	function emit(kind, data) {
		if (!on || !sock.connected) return false;
		sock.write(JSON.stringify({ kind: kind, data: data || {} }) + "\n");
		sock.flush();
		return true;
	}

	// ---- notifications ----
	function onNotification(n) {
		if (!started || !on || !Settings.opt("companionRawNotifications", true)) return;
		var app = n.appName || "";
		if (/^(screenshot|quickshell|qshell|companion)/i.test(app)) return;
		var u = n.urgency === NotificationUrgency.Critical ? "critical" : n.urgency === NotificationUrgency.Low ? "low" : "normal";
		var d = { app: app, summary: String(n.summary || "").slice(0, 300), body: String(n.body || "").slice(0, 2000), urgency: u };
		if (n.desktopEntry) d.desktop_entry = String(n.desktopEntry);
		emit("notification.raw", d);
	}

	// ---- presence ----
	function onIdleChanged(idle) {
		if (!started || !on) return;
		var now = Date.now() / 1000;
		if (idle) {
			awayAt = now - awaySecs;
			emit("presence.away", {});
		} else {
			var away = awayAt > 0 ? now - awayAt : 0;
			awayAt = 0;
			emit("presence.back", { away_minutes: Math.round(away / 60) });
		}
	}

	// ---- calendar ----
	function checkCalendar() {
		var now = Date.now() / 1000, evs = Calendar.events || [];
		var keep = ({});
		for (var i = 0; i < evs.length; i++) {
			var e = evs[i];
			if (e.allDay) continue;
			var key = e.start + "|" + e.title;
			if (reminded[key] && e.start > now - 3600) keep[key] = true;
			var mins = (e.start - now) / 60;
			if (mins > 0 && mins <= calendarLead && !keep[key]) {
				var d = { title: e.title, minutes: Math.max(1, Math.round(mins)) };
				if (e.location) d.location = e.location;
				if (emit("calendar.soon", d)) keep[key] = true;
			}
		}
		reminded = keep;
	}

	// ---- wiring ----
	IdleMonitor {
		enabled: root.started && root.on
		timeout: root.awaySecs
		respectInhibitors: true
		onIsIdleChanged: root.onIdleChanged(isIdle)
	}

	Connections {
		target: Notifs
		function onReceived(n) { root.onNotification(n); }
	}

	// ---- shell.state ----
	readonly property bool stateHeld: Companion.held || Companion.wantHold
	readonly property bool stateDnd: Notifs.dnd
	property string stateSent: ""
	function sendState() {
		if (!started || !on || !sock.connected) return;
		var s = JSON.stringify({ held: stateHeld, dnd: stateDnd });
		if (s === stateSent) return;
		if (emit("shell.state", { held: stateHeld, dnd: stateDnd })) stateSent = s;
	}
	onStateHeldChanged: stateTimer.restart()
	onStateDndChanged: stateTimer.restart()
	onStartedChanged: stateTimer.restart()
	Timer { id: stateTimer; interval: 1000; onTriggered: root.sendState() }

	Socket {
		id: sock
		path: root.sockPath
		onConnectedChanged: { if (connected) root.stateSent = ""; stateTimer.restart(); }
	}
	Timer {
		interval: 30000
		repeat: true
		running: root.started && root.on
		triggeredOnStart: true
		onTriggered: if (!sock.connected) sock.connected = true
	}

	Timer {
		interval: 60000
		repeat: true
		running: root.started && root.on && Calendar.events.length > 0
		onTriggered: root.checkCalendar()
	}
}
