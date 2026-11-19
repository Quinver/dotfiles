pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Hyprland
import qs.config

// Read-only state queries for IPC (`qs ipc call shell info <what>`). Only reads
// properties other services already keep; no polling of its own.
Singleton {
	id: root

	readonly property var kinds: ["calendar", "notifications", "weather", "media", "clipboard", "theme", "audio", "network", "system", "screens", "companion", "all"]

	function _clip(s, n) {
		s = String(s === undefined || s === null ? "" : s).replace(/\s+/g, " ").trim();
		return s.length > n ? s.substring(0, n - 1) + "…" : s;
	}
	function _iso(sec) { return new Date(sec * 1000).toISOString(); }
	function _r(v, d) { var m = Math.pow(10, d || 0); return Math.round(v * m) / m; }

	function calendar() {
		if (!Calendar.enabled) return { error: "calendar disabled" };
		if (!Calendar.ok && Calendar.events.length === 0) { Calendar.refresh(); return { error: Calendar.error || "not loaded yet", events: [] }; }
		return { stale: Calendar.stale, events: Calendar.upcoming(10).map(e => ({
			title: _clip(e.title, 100), start: _iso(e.start), end: _iso(e.end), allDay: !!e.allDay, location: _clip(e.location, 100)
		})) };
	}

	function notifications() {
		var out = [];
		for (var i = 0; i < Notifs.list.length && i < 15; i++) {
			var w = Notifs.list[i];
			out.push({ app: _clip(w.n.appName, 60), summary: _clip(w.n.summary, 150), body: _clip(w.n.body, 200), time: w.time.toISOString() });
		}
		return { dnd: Notifs.dnd, count: Notifs.count, notifications: out };
	}

	function weather() {
		if (!Weather.configured) return { error: "not configured" };
		if (!Weather.ready) return { error: Weather.error ? "fetch failed" : "no data yet (weather is only fetched while the desktop widget is visible)" };
		var temps = Weather.forecast.map(f => f.temp).concat([Weather.temp]);
		return { place: Settings.opt("weatherPlace", ""), temp: _r(Weather.temp, 1), condition: Weather.desc, isDay: Weather.isDay,
			next12hMin: _r(Math.min.apply(null, temps), 1), next12hMax: _r(Math.max.apply(null, temps), 1),
			updated: Weather.updatedAt ? Weather.updatedAt.toISOString() : null };
	}

	function media() {
		var p = Media.player;
		if (!p) return { player: null, status: "none" };
		return { player: _clip(p.identity || "", 40), artist: _clip(Media.artist, 100), title: _clip(Media.title, 150), album: _clip(Media.album, 100),
			status: Media.playing ? "playing" : "paused", position: Media.length > 0 ? _r(Media.position, 0) : null, length: Media.length > 0 ? _r(Media.length, 0) : null };
	}

	function clipboard() {
		if (!Clipboard.available) return { error: "cliphist not available" };
		Clipboard.refresh();
		var out = [];
		for (var i = 0; i < Clipboard.entries.length && out.length < 10; i++) {
			var e = Clipboard.entries[i];
			if (e.isImage || /^\[\[ binary data/.test(e.preview)) continue;
			out.push(_clip(e.preview, 200));
		}
		return { entries: out, note: "previews from the cached cliphist list" };
	}

	function theme() {
		return { theme: Settings.themeName, mode: Settings.opt("mode", "dark"), wallpaper: Wallpapers.current, themes: Settings.themeNames,
			safe: Settings.safeActive, nightlight: { mode: NightLight.mode, active: NightLight.active, temp: NightLight.temp, available: NightLight.available } };
	}

	function audio() {
		return { sink: _clip(Audio.label(Audio.sink), 80), volume: _r(Audio.volume, 2), muted: Audio.muted,
			source: _clip(Audio.label(Audio.source), 80), micVolume: _r(Audio.micVolume, 2), micMuted: Audio.micMuted };
	}

	function network() {
		var btDev = Bt.devices.filter(d => d.connected).map(d => _clip(d.name, 60));
		return { network: { type: Net.kind, connected: Net.connected, name: Net.kind === "wifi" ? Net.ssid : Net.iface, ip: Net.ip, vpn: Net.vpnActive || null },
			bluetooth: { available: Bt.available, powered: Bt.enabled, connected: btDev } };
	}

	function system() {
		var d = SysInfo.disks.map(x => ({ mount: x.mount, used: _r(x.frac, 2) }));
		return { cpuPercent: _r(SysInfo.cpu * (SysInfo.cpu <= 1 ? 100 : 1), 0), cpuTemp: _r(SysInfo.cpuTemp, 0), memPercent: _r(SysInfo.mem * 100, 0),
			memUsed: SysInfo.fmtBytes(SysInfo.memUsed), memTotal: SysInfo.fmtBytes(SysInfo.memTotal),
			gpu: _r(SysInfo.gpu, 0), gpuTemp: _r(SysInfo.gpuTemp, 0), disks: d, uptime: SysInfo.uptime, hostname: SysInfo.hostname };
	}

	function screens() {
		var fm = Hyprland.focusedMonitor;
		return Quickshell.screens.map(s => ({ name: s.name, width: s.width, height: s.height,
			focused: !!(fm && fm.name === s.name), fullscreen: Windows.fullscreenOn(s) }));
	}

	function companion() {
		return { state: Companion.state, connected: Companion.connected, server: Companion.server, listening: Companion.listening, held: Companion.held,
			room: Companion.room, overlayHidden: Companion.overlayHidden, expression: Companion.expression };
	}

	function get(what) {
		switch (what) {
		case "calendar": return calendar();
		case "notifications": return notifications();
		case "weather": return weather();
		case "media": return media();
		case "clipboard": return clipboard();
		case "theme": return theme();
		case "audio": return audio();
		case "network": return network();
		case "system": return system();
		case "screens": return screens();
		case "companion": return companion();
		}
		return null;
	}

	function _all() {
		var o = {};
		for (var i = 0; i < kinds.length - 1; i++) {
			try { o[kinds[i]] = get(kinds[i]); } catch (e) { o[kinds[i]] = { error: String(e) }; }
		}
		return o;
	}

	function _json(o) {
		var s = JSON.stringify(o);
		if (s.length <= 8000) return s;
		// shrink the biggest list-like sections until it fits
		if (o.clipboard && o.clipboard.entries) o.clipboard.entries = o.clipboard.entries.slice(0, 3).map(x => _clip(x, 60));
		if (o.notifications && o.notifications.notifications) o.notifications.notifications = o.notifications.notifications.slice(0, 5).map(n => ({ app: n.app, summary: n.summary, time: n.time }));
		if (o.calendar && o.calendar.events) o.calendar.events = o.calendar.events.slice(0, 5);
		s = JSON.stringify(o);
		return s.length <= 8000 ? s : s.substring(0, 7990);
	}

	function info(what) {
		what = String(what || "").trim().toLowerCase();
		if (what === "") return JSON.stringify({ available: kinds });
		try {
			if (what === "all") return _json(_all());
			var r = get(what);
			if (r === null) return JSON.stringify({ error: "unknown: " + what, available: kinds });
			return _json(r);
		} catch (e) {
			return JSON.stringify({ error: String(e) });
		}
	}

	function dnd(arg) {
		arg = String(arg || "status").trim().toLowerCase();
		if (arg === "on" || arg === "off" || arg === "toggle") {
			var want = arg === "toggle" ? !Notifs.dnd : arg === "on";
			if (want !== Notifs.dnd) Notifs.toggleDnd();
			return want ? "on" : "off";
		}
		return Notifs.dnd ? "on" : "off";
	}
}
