pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import qs.config

// Weather from Open-Meteo (no key). Location comes only from the settings opts
// weatherLat / weatherLon; with those unset nothing is fetched. The desktop
// widget increments `watchers` while visible so we only poll when displayed.
// Units are degrees C. Language: opt weatherLang ("en" | "nl").
Singleton {
	id: root

	property int watchers: 0
	readonly property var lat: Settings.opt("weatherLat", null)
	readonly property var lon: Settings.opt("weatherLon", null)
	readonly property bool configured: typeof lat === "number" && typeof lon === "number"
	readonly property string lang: Settings.opt("weatherLang", "en")

	property bool ready: false
	property bool error: false
	property real temp: 0
	property int code: 0
	property bool isDay: true
	property var forecast: []   // [{ time: "HH:mm", temp, icon }]
	property var updatedAt: null

	readonly property string desc: ready ? describe(code) : ""
	readonly property string icon: iconFor(code, isDay)

	readonly property var en: ({
		0: "Clear", 1: "Mostly clear", 2: "Partly cloudy", 3: "Overcast", 45: "Fog", 48: "Rime fog",
		51: "Light drizzle", 53: "Drizzle", 55: "Heavy drizzle", 56: "Freezing drizzle", 57: "Freezing drizzle",
		61: "Light rain", 63: "Rain", 65: "Heavy rain", 66: "Freezing rain", 67: "Freezing rain",
		71: "Light snow", 73: "Snow", 75: "Heavy snow", 77: "Snow grains",
		80: "Light showers", 81: "Showers", 82: "Heavy showers", 85: "Snow showers", 86: "Snow showers",
		95: "Thunderstorm", 96: "Thunderstorm, hail", 99: "Thunderstorm, hail"
	})
	readonly property var nl: ({
		0: "Onbewolkt", 1: "Overwegend helder", 2: "Half bewolkt", 3: "Bewolkt", 45: "Mist", 48: "Rijpmist",
		51: "Lichte motregen", 53: "Motregen", 55: "Zware motregen", 56: "Ijzel", 57: "Ijzel",
		61: "Lichte regen", 63: "Regen", 65: "Zware regen", 66: "Ijzelregen", 67: "Ijzelregen",
		71: "Lichte sneeuw", 73: "Sneeuw", 75: "Zware sneeuw", 77: "Korrelsneeuw",
		80: "Lichte buien", 81: "Buien", 82: "Zware buien", 85: "Sneeuwbuien", 86: "Sneeuwbuien",
		95: "Onweer", 96: "Onweer met hagel", 99: "Onweer met hagel"
	})

	function describe(c) {
		var t = lang === "nl" ? nl : en;
		return t[c] !== undefined ? t[c] : "";
	}

	function iconFor(c, day) {
		if (c === 0 || c === 1) return day ? Icons.wSunny : Icons.wNight;
		if (c === 2) return day ? Icons.wPartly : Icons.wPartlyNight;
		if (c === 3) return Icons.wCloudy;
		if (c === 45 || c === 48) return Icons.wFog;
		if (c === 65 || c === 82 || c === 63 || c === 81) return Icons.wPour;
		if (c >= 51 && c <= 61 || c === 80) return Icons.wRain;
		if (c === 66 || c === 67) return Icons.wSleet;
		if (c >= 71 && c <= 77 || c === 85 || c === 86) return Icons.wSnow;
		if (c >= 95) return Icons.wStorm;
		return Icons.wCloudy;
	}

	function parse(text) {
		try {
			var d = JSON.parse(text);
			var cur = d.current;
			var h = d.hourly;
			// hourly starts at the current hour; steps of 3 h give +3..+12 h.
			var out = [];
			for (var i = 3; i <= 12 && i < h.time.length; i += 3) {
				var hr = parseInt(h.time[i].substring(11, 13), 10);
				out.push({
					time: h.time[i].substring(11, 16),
					temp: h.temperature_2m[i],
					icon: iconFor(h.weather_code[i], hr >= 7 && hr < 20)
				});
			}
			temp = cur.temperature_2m;
			code = cur.weather_code;
			isDay = cur.is_day === 1;
			forecast = out;
			updatedAt = new Date();
			error = false;
			ready = true;
		} catch (e) {
			error = true;
		}
	}

	function refresh() {
		if (configured && !fetcher.running) fetcher.running = true;
	}

	Process {
		id: fetcher
		command: ["curl", "-s", "--max-time", "15",
			"https://api.open-meteo.com/v1/forecast?latitude=" + root.lat + "&longitude=" + root.lon
			+ "&current=temperature_2m,weather_code,is_day&hourly=temperature_2m,weather_code"
			+ "&forecast_hours=13&timezone=auto"]
		stdout: StdioCollector { onStreamFinished: root.parse(text) }
		onExited: code => { if (code !== 0) root.error = true; }
	}

	Timer {
		interval: Math.max(60, Settings.opt("weatherInterval", 1200)) * 1000
		repeat: true
		running: root.configured && root.watchers > 0
		triggeredOnStart: true
		onTriggered: root.refresh()
	}

	onConfiguredChanged: { if (!configured) { ready = false; error = false; } }
	onLatChanged: { ready = false; if (watchers > 0) refresh(); }
	onLonChanged: { ready = false; if (watchers > 0) refresh(); }
}
