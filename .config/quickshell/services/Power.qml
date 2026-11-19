pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import qs.config

// Laptop battery (UPower) + power profiles (PowerProfiles DBus API, served by tlp-pd here)
// + the shell's own battery-saver mode. `saving` is read by Theme and the polling services
// so the shell does less while unplugged.
// Options (global or per-theme): batterySaver (true), batteryAnimSpeed (2), batteryRotate (false),
// batteryWarn (0.2), batteryCritical (0.08).
Singleton {
	id: root

	readonly property var dev: UPower.displayDevice
	readonly property bool available: dev.ready && dev.isLaptopBattery && dev.isPresent
	readonly property bool onBattery: UPower.onBattery
	readonly property real level: available ? dev.percentage : 1           // 0..1
	readonly property int percent: Math.round(level * 100)
	readonly property int state: dev.state
	readonly property bool charging: state === UPowerDeviceState.Charging || state === UPowerDeviceState.PendingCharge
	readonly property bool full: state === UPowerDeviceState.FullyCharged
	readonly property real rate: Math.abs(dev.changeRate)                   // W
	readonly property real energy: dev.energy                               // Wh
	readonly property real energyFull: dev.energyCapacity                   // Wh
	readonly property real health: dev.healthSupported ? dev.healthPercentage / 100 : -1
	readonly property int secondsLeft: charging ? dev.timeToFull : onBattery ? dev.timeToEmpty : 0

	readonly property real warnAt: Settings.opt("batteryWarn", 0.2)
	readonly property real critAt: Settings.opt("batteryCritical", 0.08)
	readonly property bool low: available && !charging && level <= warnAt
	readonly property bool critical: available && !charging && level <= critAt

	// Battery saver: on automatically while unplugged unless disabled in settings.
	readonly property bool saverEnabled: Settings.opt("batterySaver", true)
	readonly property bool saving: available && onBattery && saverEnabled
	function setSaverEnabled(v) { Settings.setOption("batterySaver", v); }

	// ---- Hyprland battery mode: internal panel at 60 Hz, blur/shadows/animations off ----
	// Restores the config defaults (blur/shadow/animations on, preferred mode) when saving ends.
	// Options: batteryHypr (true), batteryMonitor ("eDP-1"), batteryRefresh (60).
	readonly property bool hyprSaving: saving && Settings.opt("batteryHypr", true)
	property bool _hyprApplied: false
	function _applyHypr() {
		var on = hyprSaving;
		if (on === _hyprApplied) return;
		_hyprApplied = on;
		var mon = Settings.opt("batteryMonitor", "eDP-1");
		var mode = on ? "1920x1080@" + Settings.opt("batteryRefresh", 60) : "preferred";
		var en = on ? "false" : "true";
		hypr.command = ["hyprctl", "eval",
			"hl.config({ decoration = { blur = { enabled = " + en + " }, shadow = { enabled = " + en + " } }, animations = { enabled = " + en + " } })"
			+ " hl.monitor({ output = \"" + mon + "\", mode = \"" + mode + "\", position = \"auto\", scale = 1.0 })"];
		hypr.running = true;
	}
	onHyprSavingChanged: hyprDebounce.restart()
	Timer { id: hyprDebounce; interval: 1500; onTriggered: { root._applyHypr(); root._applyDim(); root._applyProfile(); } }   // ride out UPower's ready/plug flicker
	Process { id: hypr; stdout: StdioCollector { onStreamFinished: if (text.trim() !== "ok") console.warn("Power: hyprctl eval:", text.trim()) } }

	// ---- power profiles (absent when no daemon owns org.freedesktop.UPower.PowerProfiles) ----
	readonly property int profile: PowerProfiles.profile
	readonly property bool hasPerformance: PowerProfiles.hasPerformanceProfile
	function setProfile(p) { PowerProfiles.profile = p; }

	// ---- battery dimming: cap the backlight while saving, restore on AC if untouched ----
	// Option batteryBrightness (0.6; 0 disables). Uses logind SetBrightness (no root needed).
	// Remembers {prev, set} in state so a shell reload mid-battery still restores correctly.
	readonly property real dimTo: Settings.opt("batteryBrightness", 0.6)
	property bool _dimApplied: false
	function _applyDim() {
		var on = saving && dimTo > 0;
		if (on === _dimApplied) return;
		_dimApplied = on;
		var mem = Settings.state.dimMemo;
		var bl = "b=$(ls -d /sys/class/backlight/* | head -1); [ -n \"$b\" ] || exit 0; n=$(basename $b); cur=$(cat $b/brightness);"
			+ " setb() { busctl call org.freedesktop.login1 /org/freedesktop/login1/session/auto org.freedesktop.login1.Session SetBrightness ssu backlight \"$n\" \"$1\"; };";
		if (on) {
			if (mem && mem.prev > 0) return;   // already dimmed before a reload
			dim.command = ["sh", "-c", bl + " t=$(( $(cat $b/max_brightness) * " + Math.round(dimTo * 100) + " / 100 ));"
				+ " if [ $cur -gt $t ]; then setb $t && echo $cur $t; fi"];
		} else {
			if (!mem || !(mem.prev > 0)) return;
			// only restore if the user hasn't changed brightness since we dimmed
			dim.command = ["sh", "-c", bl + " [ $cur -eq " + mem.set + " ] && setb " + mem.prev + "; echo clear"];
		}
		dim.running = true;
	}
	Process {
		id: dim
		stdout: StdioCollector {
			onStreamFinished: {
				var t = text.trim();
				if (t === "clear") Settings.setState("dimMemo", null);
				else if (t !== "") { var p = t.split(" "); Settings.setState("dimMemo", { prev: Number(p[0]), set: Number(p[1]) }); }
			}
		}
	}

	// ---- automatic power-saver profile at low battery; previous profile comes back on AC ----
	// Option batteryAutoSaverAt (0.25; 0 disables).
	readonly property real autoSaverAt: Settings.opt("batteryAutoSaverAt", 0.25)
	readonly property bool autoSaver: available && onBattery && autoSaverAt > 0 && level <= autoSaverAt
	function _applyProfile() {
		var prev = Settings.state.profileBeforeAuto;
		var hasPrev = prev !== undefined && prev !== null && prev >= 0;
		if (autoSaver && !hasPrev && profile !== PowerProfile.PowerSaver) {
			Settings.setState("profileBeforeAuto", profile);
			setProfile(PowerProfile.PowerSaver);
		} else if (!onBattery && hasPrev) {
			if (profile === PowerProfile.PowerSaver) setProfile(prev);
			Settings.setState("profileBeforeAuto", -1);
		}
	}
	onAutoSaverChanged: hyprDebounce.restart()
	onSavingChanged: hyprDebounce.restart()
	Component.onCompleted: hyprDebounce.restart()   // after a reload UPower may already be ready, so no change signal fires

	// ---- NVIDIA dGPU runtime state, polled only while the battery panel is open ----
	property string dgpu: ""     // "suspended" | "active" | "" (no dGPU)
	Process {
		id: dgpuProc
		command: ["sh", "-c", "cat " + Settings.opt("dgpuStatusPath", "/sys/bus/pci/devices/0000:01:00.0/power/runtime_status") + " 2>/dev/null"]
		stdout: StdioCollector { onStreamFinished: root.dgpu = text.trim() }
	}
	Timer { interval: 5000; repeat: true; triggeredOnStart: true; running: Ui.popout === "battery"; onTriggered: if (!dgpuProc.running) dgpuProc.running = true }

	// ---- NVIDIA driver health: warn once per boot per problem ----
	// Catches what updates can break: the patched DKMS module failing to build (no module),
	// a driver update waiting for a reboot (module/userspace mismatch), and runtime D3 lost
	// (the 7.3 sysfs patch skipped or no longer effective). Option dgpuCheck (true).
	property string dgpuHealth: ""   // ok | nomod | mismatch | d3 | none
	Process {
		id: healthProc
		command: ["sh", "-c",
			"dev=/sys/bus/pci/devices/0000:01:00.0; [ -e $dev ] && [ \"$(cat $dev/vendor)\" = 0x10de ] || { echo none; exit; };"
			+ " b=$(cat /proc/sys/kernel/random/boot_id);"
			+ " [ -d /sys/module/nvidia ] || { echo \"$b nomod\"; exit; };"
			+ " k=$(cat /sys/module/nvidia/version); l=$(readlink /usr/lib/libGLX_nvidia.so.0); l=${l#libGLX_nvidia.so.};"
			+ " [ -n \"$l\" ] && [ \"$k\" != \"$l\" ] && { echo \"$b mismatch $k $l\"; exit; };"
			+ " s=$(grep -h 'Runtime D3 status' /proc/driver/nvidia/gpus/*/power 2>/dev/null | head -1 | sed 's/.*: *//');"
			+ " case \"$s\" in Enabled*) echo \"$b ok\";; *) echo \"$b d3 $s\";; esac"]
		stdout: StdioCollector { onStreamFinished: root._onHealth(text.trim()) }
	}
	function _onHealth(line) {
		if (line === "none" || line === "") { dgpuHealth = "none"; return; }
		var parts = line.split(" "), boot = parts[0], kind = parts[1], rest = parts.slice(2).join(" ");
		dgpuHealth = kind;
		if (kind === "ok") return;
		var key = boot + ":" + kind;
		if (Settings.state.dgpuWarned === key) return;
		Settings.setState("dgpuWarned", key);
		var title = "", body = "";
		if (kind === "nomod") {
			title = "NVIDIA driver not loaded";
			body = "The DKMS module probably failed to build for this kernel. HDMI and NVIDIA games won't work. Check: dkms status";
		} else if (kind === "mismatch") {
			var v = rest.split(" ");
			title = "NVIDIA driver updated";
			body = "Loaded " + v[0] + ", installed " + v[1] + ". Reboot to use the NVIDIA GPU again; games run on AMD until then.";
		} else {
			title = "NVIDIA GPU can't sleep";
			body = "Runtime D3: " + (rest || "unknown") + ". It will draw ~5 W all the time. Check the last pacman log for nvidia-rtd3 / DKMS messages.";
		}
		Quickshell.execDetached(["notify-send", "-u", kind === "d3" ? "normal" : "critical", "-a", "Power", title, body]);
	}
	Timer {
		interval: 20000      // first check shortly after login, then every 30 min
		repeat: true
		running: Settings.opt("dgpuCheck", true)
		onTriggered: { interval = 1800000; if (!healthProc.running) healthProc.running = true; }
	}

	readonly property string glyph: charging || (!onBattery && available) ? Icons.plug
		: level > 0.85 ? Icons.batteryFull
		: level > 0.6 ? Icons.batteryThreeQuarters
		: level > 0.35 ? Icons.batteryHalf
		: level > 0.1 ? Icons.batteryQuarter
		: Icons.batteryEmpty

	function duration(s) {
		if (s <= 0) return "";
		var h = Math.floor(s / 3600), m = Math.round((s % 3600) / 60);
		if (m === 60) { h++; m = 0; }
		return h > 0 ? h + "h " + m + "m" : m + "m";
	}
	readonly property string status: !available ? ""
		: full ? "Fully charged"
		: charging ? (secondsLeft > 0 ? duration(secondsLeft) + " until full" : "Charging")
		: onBattery ? (secondsLeft > 0 ? duration(secondsLeft) + " left" : "Discharging")
		: "Plugged in, not charging"

	// ---- low battery warnings: one notification per threshold crossing ----
	property int _warned: 0      // 0 none, 1 low sent, 2 critical sent
	function _checkWarn() {
		if (!available || charging || !onBattery) { _warned = 0; return; }
		if (critical && _warned < 2) {
			_warned = 2;
			Quickshell.execDetached(["notify-send", "-u", "critical", "-a", "Battery", "Battery critical", percent + "% left — plug in now"]);
		} else if (low && _warned < 1) {
			_warned = 1;
			Quickshell.execDetached(["notify-send", "-a", "Battery", "Battery low", percent + "% left" + (secondsLeft > 0 ? " (" + duration(secondsLeft) + ")" : "")]);
		}
	}
	onPercentChanged: _checkWarn()
	onChargingChanged: _checkWarn()
	onOnBatteryChanged: _checkWarn()
}
