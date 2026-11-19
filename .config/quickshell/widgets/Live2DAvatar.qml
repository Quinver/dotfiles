import QtQuick
import QtQuick.Window
import Live2D

// Live Live2D rendering of the companion (native Cubism plugin, import Live2D).
// Same inputs as CompanionAvatar; CompanionAvatar loads this through a Loader and
// falls back to its sprite mode when the plugin is missing or the model fails.
//
// Framing is computed from the model itself: the plugin's `modelBounds` (visible drawables, default pose, canvas px)
// gives a square crop (the plugin renders into a square viewport) centred on the body with ~4% padding below
// the feet for the idle sway and a 0.9% shift to the side the rig's hair swings to; the item is clipped to `aspect` x 1 so the empty sides cost no space. The constants
// were fitted to snow-bear-girl's former hand-measured crop (-1604,-23,7840,7840 / aspect 0.593). Until the model
// is loaded, or with an older plugin without modelBounds, those fixed numbers are used.
Item {
	id: root
	clip: true
	property string framing: "full"           // "full" body | "upper" (top 55% of the bounds, head and chest)
	readonly property var fallbackFrame: ({ crop: Qt.rect(-1604, -23, 7840, 7840), aspect: 0.593 })
	function frameFor(b, mode) {
		if (!b || !(b.width > 0) || !(b.height > 0)) return fallbackFrame;
		var vis = b.height * (mode === "upper" ? 0.55 : 1);
		var side = vis * 1.042;
		var w = b.width * 1.238;                 // sway padding left/right
		return {
			crop: Qt.rect(b.x + b.width / 2 - side / 2 + side * 0.0088, b.y - b.height * 0.001, side, side),
			aspect: Math.max(0.3, Math.min(1, w / side))
		};
	}
	readonly property var frame: frameFor(view.modelBounds, framing)
	readonly property real aspect: frame ? frame.aspect : fallbackFrame.aspect   // body width / height incl. padding

	property string state: "idle"
	property real level: 0
	property string moodName: "neutral"
	property url modelSource
	property string expression: "neutral"   // semantic expression (see AFFECT.md vocabulary)
	property real intensity: 1              // 0..1, scales the parameter tweaks
	property point lookAt: Qt.point(0, 0)   // gaze target, -1..1 each axis, y up (smoothed in the plugin)

	// Motion vocabulary (server) -> candidate motion group names of the model, first match (case-insensitive)
	// wins. Models without a matching group (e.g. snow-bear-girl has none) get the plugin's built-in procedural
	// head/body motion of the same name. Documented in AGENTS.md.
	readonly property var motionMap: ({
		nod: ["Nod", "TapBody"], shake: ["Shake", "TapBody"], wave: ["Wave", "TapBody"], bounce: ["Bounce", "TapBody"],
		tilt: ["Tilt"], surprised: ["Surprised", "TapBody"], sigh: ["Sigh", "Idle"], stretch: ["Stretch", "Idle"]
	})
	function motionGroup(name) {
		var cands = motionMap[name];
		if (!cands) return "";                       // unknown vocabulary: ignored
		var have = view.motionGroups || [];          // undefined with an older plugin
		for (var i = 0; i < cands.length; i++)
			for (var j = 0; j < have.length; j++)
				if (have[j].toLowerCase() === cands[i].toLowerCase()) return have[j];
		return name;                                 // built-in procedural motion
	}
	function playMotion(name) {
		if (!view.loaded || typeof view.startMotion !== "function") return false;
		var g = motionGroup(name);
		return g !== "" && view.startMotion(g, -1, 2);
	}

	readonly property bool speaking: state === "speaking"
	readonly property bool hearing: state === "hearing"
	readonly property bool thinking: state === "thinking"
	readonly property bool loaded: view.loaded
	readonly property string error: view.error

	// Stops all updating and rendering when hidden (e.g. overlay over a fullscreen game).
	readonly property bool windowVisible: Window.window ? Window.window.visible : true

	property real shown: 0
	Behavior on shown { NumberAnimation { duration: 70 } }
	onLevelChanged: shown = speaking ? level : 0
	onStateChanged: shown = speaking ? level : 0

	// ---- semantic expression -> exp3 list + parameter targets --------------------------
	// exp3 files carry the model's own looks (blush, gloom, heart eyes ...); the others are
	// plain Cubism parameters. The prop expressions 01-05 (hat, phone, ...) are never used.
	// eye: -1 = leave to auto blink, else the cap for eye openness. lookX/lookY and eye are
	// overridden by the speaking/hearing/thinking state where they conflict.
	function pose(name, inten) {
		var s = Math.max(0.2, Math.min(1, inten));
		var p = { exps: [], form: 0, smile: 0, browY: 0, browAngle: 0, angleZ: 0, lookX: 0, lookY: 0, eye: -1, mouth: 0, sway: 1 };
		switch (name) {
		case "calm": p.smile = 0.3; p.form = 0.3; p.sway = 0.6; break;
		case "happy": p.smile = 0.8 * s; p.form = 0.8 * s; break;
		case "excited": p.exps = ["10-star-eyes"]; p.form = 1; p.smile = 0.5; break;
		case "proud": p.exps = ["10-star-eyes"]; p.form = 0.5; p.browY = 0.3; p.angleZ = -4; break;
		case "love": p.exps = ["09-heart-eyes"]; p.form = 0.8; break;
		case "shy": p.exps = ["07-shy"]; p.form = 0.2; p.lookX = 0.35; p.lookY = 0.2; break;
		case "angry": p.exps = ["08-angry"]; p.form = -0.3; break;
		case "annoyed":
			if (inten >= 0.5) p.exps = ["08-angry"];
			else { p.browAngle = -0.7; p.browY = -0.3; }
			p.form = -0.3; p.eye = 0.7; break;
		case "sad":
			if (inten >= 0.6) p.exps = ["06-tears"];
			p.browAngle = 0.6 * s; p.browY = 0.2; p.form = -0.6 * s; p.lookY = 0.15; break;
		case "sleepy": p.eye = 0.35; p.browY = -0.3; p.sway = 0.5; p.form = 0.1; break;
		case "surprised": p.eye = 1; p.browY = 0.9; p.mouth = 0.35; p.form = 0; break;
		case "thinking": p.lookX = 0.5; p.lookY = -0.35; p.browY = 0.2; p.form = -0.1; break;
		case "smug": p.smile = 0.5; p.form = 0.6; p.browAngle = -0.3; p.eye = 0.7; p.angleZ = -6; break;
		case "worried": p.browAngle = 0.8; p.browY = 0.2; p.form = -0.5 * s; break;
		case "curious": p.angleZ = 10; p.lookX = 0.3; p.browY = 0.4; p.form = 0.1; break;
		case "bored": p.eye = 0.5; p.lookX = 0.6; p.form = -0.2; p.sway = 0.5; break;
		case "lonely": p.browAngle = 0.7; p.browY = 0.1; p.form = -0.5; p.eye = 0.7; p.lookY = 0.2; p.sway = 0.6; break;
		default: break;
		}
		return p;
	}
	readonly property var tgt: pose(expression, intensity)

	// Smoothed drivers (~300 ms). Each change calls view.setParameter once per parameter.
	property real cForm: tgt.form
	property real cSmile: tgt.smile
	property real cBrowY: tgt.browY
	property real cBrowAngle: tgt.browAngle
	property real cAngleZ: tgt.angleZ
	property real cLookX: tgt.lookX
	property real cLookY: tgt.lookY
	property real cEyeCap: tgt.eye < 0 ? 0 : 1          // weight of the eye cap
	property real cEye: tgt.eye < 0 ? 1 : tgt.eye
	property real cMouth: tgt.mouth
	property real cSway: tgt.sway
	Behavior on cForm { NumberAnimation { duration: 300 } }
	Behavior on cSmile { NumberAnimation { duration: 300 } }
	Behavior on cBrowY { NumberAnimation { duration: 300 } }
	Behavior on cBrowAngle { NumberAnimation { duration: 300 } }
	Behavior on cAngleZ { NumberAnimation { duration: 300 } }
	Behavior on cLookX { NumberAnimation { duration: 300 } }
	Behavior on cLookY { NumberAnimation { duration: 300 } }
	Behavior on cEyeCap { NumberAnimation { duration: 300 } }
	Behavior on cEye { NumberAnimation { duration: 300 } }
	Behavior on cMouth { NumberAnimation { duration: 300 } }
	Behavior on cSway { NumberAnimation { duration: 300 } }

	function drive(id, v) {
		if (Math.abs(v) < 0.004) view.clearParameter(id);
		else view.setParameter(id, v);
	}
	onCFormChanged: drive("ParamMouthForm", cForm)
	onCSmileChanged: { drive("EYESmile", cSmile); }
	onCBrowYChanged: { drive("ParamBrowLY", cBrowY); drive("ParamBrowRY", cBrowY); }
	onCBrowAngleChanged: { drive("ParamBrowLAngle", cBrowAngle); drive("ParamBrowRAngle", cBrowAngle); }
	onCAngleZChanged: drive("ParamAngleZ", cAngleZ)

	// Binding (not a direct assignment) so an older plugin without `expressions` still loads.
	Binding { target: view; property: "expressions"; value: root.tgt.exps }
	Binding { target: view; property: "lookAt"; value: root.lookAt }

	Live2DView {
		id: view
		anchors.centerIn: parent
		width: parent.height
		height: width
		crop: root.frame ? root.frame.crop : root.fallbackFrame.crop
		source: root.modelSource
		fps: 30
		running: root.visible && root.windowVisible
		mouthOpen: root.speaking ? root.shown : root.cMouth
		// state wins: thinking narrows the eyes; otherwise the expression's cap (1 = no cap) when it has one
		eyeOpen: root.thinking ? 0.45 : (root.cEyeCap < 0.02 ? -1 : 1 - root.cEyeCap * (1 - root.cEye))
		mood: root.moodName
		idle: true
		sway: ((root.speaking || root.hearing) ? 0.3 : 1.0) * root.cSway
		lookX: root.thinking ? 0.3 : root.cLookX
		lookY: root.hearing ? -0.25 : root.thinking ? 0.15 : root.cLookY
	}
}
