pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import qs.config

// Shared audio spectrum from one `cava` process (raw ASCII output).
// Consumers (widgets/Spectrum.qml) increment `users` while visible; cava runs
// only while users > 0 and the binary exists. `values` is a fresh array of
// 0..1 per frame; `silent` goes true after ~2 s of no signal.
Singleton {
	id: root

	property int users: 0
	property int bars: Settings.opt("visualizerBars", 64)
	property var values: new Array(bars).fill(0)
	property bool available: false
	property bool silent: true

	readonly property bool wanted: users > 0 && available
	readonly property string dir: Settings.home + "/.cache/qshell"
	readonly property string conf: dir + "/cava.conf"

	property double lastSignal: 0
	property int failures: 0
	property bool restarting: false

	onWantedChanged: { if (wanted) failures = 0; sync(); }
	onBarsChanged: if (proc.running) { restarting = true; proc.running = false; }

	function sync() { if (wanted !== proc.running && !restarting) proc.running = wanted; }

	function configText() {
		return "[general]\nbars = " + bars + "\nframerate = 30\nautosens = 1\n"
			+ "[input]\nmethod = pipewire\n"
			+ "[output]\nmethod = raw\nraw_target = /dev/stdout\ndata_format = ascii\n"
			+ "ascii_max_range = 100\nbar_delimiter = 59\nframe_delimiter = 10\nchannels = mono\n"
			+ "[smoothing]\nnoise_reduction = 77\n";
	}

	Process {
		running: true
		command: ["sh", "-c", "command -v cava >/dev/null 2>&1 && echo yes"]
		stdout: SplitParser { onRead: line => root.available = line === "yes" }
	}

	Process {
		id: proc
		command: ["sh", "-c", "mkdir -p \"$1\" && printf '%s' \"$2\" > \"$3\" && exec cava -p \"$3\"",
			"sh", root.dir, root.configText(), root.conf]
		stdout: SplitParser {
			onRead: line => {
				var parts = line.split(";");
				var n = parts.length;
				if (parts[n - 1] === "") n--;
				var out = new Array(n);
				var peak = 0;
				for (var i = 0; i < n; i++) {
					var v = Math.min(1, Math.max(0, parseInt(parts[i]) / 100 || 0));
					out[i] = v;
					if (v > peak) peak = v;
				}
				root.failures = 0;
				if (peak > 0.02) { root.lastSignal = Date.now(); root.silent = false; }
				else if (root.silent) return;   // already silent and showing zeros: skip the binding churn
				root.values = out;
			}
		}
		onExited: {
			if (root.restarting) { root.restarting = false; root.sync(); }
			else if (root.wanted && root.failures < 5) { root.failures++; retry.start(); }
		}
	}

	Timer {
		id: retry
		interval: 2000
		onTriggered: root.sync()
	}

	// Cheap silence detection: only ticks while cava runs.
	Timer {
		interval: 500
		repeat: true
		running: proc.running
		onTriggered: if (!root.silent && Date.now() - root.lastSignal > 2000) root.silent = true
	}
}
