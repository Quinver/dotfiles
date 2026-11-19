pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import qs.config
import qs.services

// Local llama.cpp server (docker container) status + controls.
// state: "off" | "connecting" | "up" | "unhealthy". `available` is false when
// docker or the toggle script is missing. toggle() runs the user's script,
// restart() does `docker compose restart`. Never called from tests.
//
// Desktop assistant stack (voice LLM + Whisper, via `llm.sh assistant|off`):
// assistantState "off" | "starting" | "up" | "partial", serverUp (LAN API
// /health), busy while an on/off command runs, lastMessage (result of `off`).
// assistantOn/Off/Toggle() run the script through a Process so the UI never blocks.
//
// Per-model control (`llm.sh list|up|down`): models [{name, port, running, note, conflict}],
// vramUsed/vramTotal (bytes, the biggest GPU), modelBusy {name: "starting"|"stopping"},
// modelError (last failure line), modelUp/modelDown(name), openModelLogs(name). Consumers
// (AiPanel, overlays/Models) hold `watchers` while visible: 4 s polling, else every 30 s.
Singleton {
	id: root

	readonly property string container: Settings.opt("llmContainer", "qwen-llamacpp")
	readonly property string script: Settings.expand(Settings.opt("llmToggle", "~/projects/local-llm/main/toggle-llama.sh"))
	property string state: "off"
	readonly property bool available: Deps.has("docker") && Deps.exists(script)
	property int _fast: 0           // fast polls left after a toggle/restart

	// ---- assistant stack ----
	readonly property string assistantScript: Settings.expand(Settings.opt("assistantScript", "~/projects/local-llm/llm.sh"))
	readonly property string assistantUrl: Settings.opt("assistantUrl", "http://192.168.0.22:8420")
	readonly property var assistantContainers: Settings.opt("assistantContainers", ["qwen-voice", "whisper-gpu"])
	property bool assistantAvailable: false
	property string assistantState: "off"
	property bool serverUp: false
	property bool busy: false
	property string busyWhat: ""    // "starting" | "stopping" while busy
	property string lastMessage: ""
	readonly property bool anyRunning: state !== "off" || assistantState !== "off"

	function assistantOn() {
		if (busy || !assistantAvailable) return;
		busyWhat = "starting"; busy = true; lastMessage = "";
		onProc.running = true;
		_kick();
	}

	function assistantOff() {
		if (busy || !assistantAvailable) return;
		busyWhat = "stopping"; busy = true; lastMessage = "";
		offProc.running = true;
		_kick();
	}

	function assistantToggle() {
		if (assistantState === "off") assistantOn(); else assistantOff();
	}

	function toggle() { Quickshell.execDetached([script]); _kick(); }

	function restart() {
		Quickshell.execDetached(["sh", "-c", "cd \"$(dirname \"$1\")\" && docker compose restart", "sh", script]);
		_kick();
	}

	function _kick() {
		_fast = 5; poll.interval = 3000; poll.restart();
		aPoll.interval = 3000; aPoll.restart();
		if (!health.running) health.running = true;
	}

	function _done() { busy = false; busyWhat = ""; _kick(); }

	Process {
		id: onProc
		command: [root.assistantScript, "assistant"]
		onExited: root._done()
	}

	Process {
		id: offProc
		command: [root.assistantScript, "off"]
		stdout: StdioCollector {
			onStreamFinished: {
				var lines = text.split("\n");
				var n = lines.filter(l => /^\s+stopped /.test(l)).length;
				var used = lines.filter(l => /Used/.test(l))[0];
				var m = used ? used.match(/(\d+)\s*$/) : null;
				var msg = n + " stopped";
				if (m) msg += " · VRAM in use " + (Number(m[1]) / 1073741824).toFixed(1) + " GiB";
				root.lastMessage = msg;
			}
		}
		onExited: root._done()
	}

	// ---- individual models ----
	property int watchers: 0
	property var models: []
	property real vramUsed: 0
	property real vramTotal: 0
	property var modelBusy: ({})
	property string modelError: ""

	function modelByName(name) { return models.find(m => m.name === name) || null; }

	// Reason a model cannot be started right now ("" = it can).
	function startBlock(name) {
		var m = modelByName(name);
		if (!m || !assistantAvailable) return "unavailable";
		if (modelBusy[name]) return modelBusy[name] + "…";
		return m.conflict ? "port :" + m.port + " used by " + m.conflict : "";
	}

	function _setBusy(name, what) {
		var b = Object.assign({}, modelBusy);
		if (what) b[name] = what; else delete b[name];
		modelBusy = b;
	}

	function _run(name, verb, what) {
		if (modelBusy[name] || !assistantAvailable || !/^[a-z-]+$/.test(name)) return;
		_setBusy(name, what);
		modelError = "";
		var p = runner.createObject(root, { command: [assistantScript, verb, name], busyName: name });
		p.running = true;
	}

	function modelUp(name) { if (startBlock(name) === "") _run(name, "up", "starting"); }
	function modelDown(name) { _run(name, "down", "stopping"); }

	function openModelLogs(name) {
		if (!/^[a-z-]+$/.test(name)) return;
		Quickshell.execDetached([Settings.opt("terminal", "alacritty"), "-e", assistantScript, "logs", name]);
	}

	Component {
		id: runner
		Process {
			property string busyName: ""
			stdout: StdioCollector { id: so }
			stderr: StdioCollector { id: se }
			onExited: code => {
				root._setBusy(busyName, "");
				if (code !== 0) {
					var lines = (se.text + "\n" + so.text).split("\n").map(l => l.trim()).filter(l => l.length > 0);
					root.modelError = busyName + ": " + (lines.length ? lines[lines.length - 1] : "failed (exit " + code + ")");
				}
				root.refreshModels();
				root._kick();
				destroy();
			}
		}
	}

	function refreshModels() { if (assistantAvailable && !listProc.running) listProc.running = true; }

	// llm.sh list + running container names + VRAM of the largest GPU, split by marker lines.
	Process {
		id: listProc
		command: ["sh", "-c", "\"$1\" list 2>/dev/null; echo '##names'; docker ps --format '{{.Names}}' 2>/dev/null; echo '##vram'; "
			+ "for d in /sys/class/drm/card?/device; do t=$(cat $d/mem_info_vram_total 2>/dev/null) || continue; echo \"$(cat $d/mem_info_vram_used) $t\"; done", "sh", root.assistantScript]
		stdout: StdioCollector {
			onStreamFinished: {
				var parts = text.split("##names");
				var rest = (parts[1] || "").split("##vram");
				var names = rest[0].split("\n").map(l => l.trim()).filter(l => l);
				var rows = parts[0].split("\n").slice(1).map(l => l.trim().match(/^(\S+)\s+(\d+)\s+(\S+)\s*(.*)$/)).filter(m => m);
				var out = rows.map(m => ({ name: m[1], port: Number(m[2]), running: m[3] === "running", note: m[4].replace(/\s+/g, " ") }));
				// voice and main share :8080 and llm.sh reports both as running; tell them apart by container
				var voiceUp = names.indexOf("qwen-voice") >= 0;
				out.forEach(m => {
					if (m.name === "voice") m.running = voiceUp;
					else if (m.name === "main" && voiceUp) m.running = false;
				});
				out.forEach(m => {
					var other = out.find(o => o.running && o.port === m.port && o.name !== m.name);
					m.conflict = !m.running && other ? other.name : "";
				});
				root.models = out;
				var best = (rest[1] || "").split("\n").map(l => l.trim().split(" ").map(Number)).filter(v => v.length === 2 && v[1] > 0).sort((a, b) => b[1] - a[1])[0];
				if (best) { root.vramUsed = best[0]; root.vramTotal = best[1]; }
			}
		}
	}

	Timer {
		interval: root.watchers > 0 ? 4000 : 30000
		repeat: true
		running: root.assistantAvailable
		triggeredOnStart: true
		onTriggered: root.refreshModels()
	}

	// One-off check that docker and the script exist.
	Process {
		running: true
		command: ["sh", "-c", "command -v docker >/dev/null && [ -x \"$1\" ] && echo yes || echo no", "sh", root.assistantScript]
		stdout: StdioCollector { onStreamFinished: root.assistantAvailable = text.trim() === "yes" }
	}

	// One docker inspect for every assistant container: "<name> <status> <health|none>".
	Process {
		id: aProbe
		command: ["sh", "-c", "docker inspect --format '{{.Name}} {{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' \"$@\" 2>/dev/null; true", "sh"].concat(root.assistantContainers)
		stdout: StdioCollector {
			onStreamFinished: {
				var rows = text.trim().split("\n").filter(l => l.length > 0).map(l => l.split(" "));
				var running = rows.filter(r => r[1] === "running");
				var up = running.filter(r => r[2] === "none" || r[2] === "healthy").length;
				var total = root.assistantContainers.length;
				root.assistantState = up === total ? "up"
					: running.length > up || (root.busy && root.busyWhat === "starting") ? "starting"
					: up > 0 ? "partial" : "off";
				if (root._fast > 0) root._fast--;
				aPoll.interval = root.assistantState === "starting" || root._fast > 0 ? 2500 : root.assistantState === "off" ? 30000 : 10000;
			}
		}
	}

	Process {
		id: health
		command: ["curl", "-s", "-m", "2", "-o", "/dev/null", "-w", "%{http_code}", root.assistantUrl + "/health"]
		stdout: StdioCollector { onStreamFinished: root.serverUp = text.trim() === "200" }
	}

	Timer {
		id: aPoll
		interval: 10000
		repeat: true
		running: root.assistantAvailable
		triggeredOnStart: true
		onTriggered: if (!aProbe.running) aProbe.running = true
	}

	Timer {
		interval: 30000
		repeat: true
		running: root.assistantAvailable
		triggeredOnStart: true
		onTriggered: if (!health.running) health.running = true
	}

	Process {
		id: probe
		command: ["sh", "-c",
			"if [ -n \"$(docker ps -q --filter name=^$1\\$ --filter status=running 2>/dev/null)\" ]; then "
			+ "docker inspect --format '{{.State.Health.Status}}' \"$1\" 2>/dev/null || echo healthy; else echo off; fi",
			"sh", root.container]
		stdout: StdioCollector {
			onStreamFinished: {
				var s = text.trim();
				root.state = s === "off" ? "off" : s === "starting" ? "connecting" : s === "unhealthy" ? "unhealthy" : "up";
				if (root._fast > 0) root._fast--;
				poll.interval = root.state === "connecting" || root._fast > 0 ? 2500 : root.state === "off" ? 30000 : Power.saving ? 30000 : 10000;
			}
		}
	}

	Timer {
		id: poll
		interval: 10000
		repeat: true
		running: root.available
		triggeredOnStart: true
		onTriggered: if (!probe.running) probe.running = true
	}
}
