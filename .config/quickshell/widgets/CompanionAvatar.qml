import QtQuick
import Quickshell
import Quickshell.Io
import Qt.labs.folderlistmodel
import qs.config
import qs.services

// The companion's face. Sprite mode renders baked frames from
// assets/companion/<avatarName>/manifest.json (pattern "frames/{mood}_{eye}_m{mouth}.png");
// without a manifest it draws a square-cell level visualizer instead.
// When option `companionLive2d` (default true) is on and <avatar>/model/*.model3.json exists,
// Live2DAvatar.qml (native Live2D plugin) is tried first; sprite mode is the automatic fallback
// when the plugin cannot be imported or the model fails to load.
// The model comes from the server persona (Companion.avatarMode, see services/Companion.qml): the local
// folder named by the persona's `ref`, a downloaded bundle (modelPath of that model3.json), or a static preview
// image; otherwise the local default. A bundle that fails to load falls back to the local default (see bundleFailed).
// Set `state` (daemon state), `level` (0..1) and `mood` ({valence, arousal} or null).
// Cross-device mirroring needs nothing here: the daemon plays other devices' turns through its normal turn path, so `state`
// and `level` already carry them (contract/DAEMON.md, Presence).
Item {
	id: root

	property string state: "idle"
	property real level: 0
	property var mood: null
	property string expression: "neutral"   // semantic expression from the server (Companion.expression)
	property real expressionIntensity: 1
	property string avatarName: Companion.avatarName !== "" ? Companion.avatarName : Settings.opt("companionAvatar", "snow-bear-girl")
	property point lookAt: Qt.point(0, 0)   // gaze, -1..1, y up
	// A persona bundle whose model fails to load (corrupt download, unsupported moc) falls back to the local default
	// model (bundleFailed); if that fails too the usual sprite / grid fallbacks apply. Reset on a new bundle.
	property bool bundleFailed: false
	readonly property bool bundleOn: Companion.avatarMode === "bundle" && Companion.avatarModelPath !== "" && !bundleFailed
	readonly property string l2dError: l2d.item ? l2d.item.error : ""
	onL2dErrorChanged: if (l2dError !== "" && Companion.avatarMode === "bundle" && Companion.avatarModelPath !== "" && !bundleFailed) {
		console.warn("CompanionAvatar: persona bundle model failed (" + l2dError + "), using the local default model");
		bundleFailed = true;
	}
	Connections {
		target: Companion
		function onAvatarModelPathChanged() { root.bundleFailed = false; }
		function onAvatarModeChanged() { if (Companion.avatarMode !== "bundle") root.bundleFailed = false; }
	}
	readonly property bool previewOn: Companion.avatarMode === "preview" && Companion.avatarPreviewPath !== ""
	function playMotion(name) { return live2dOn && l2d.item.playMotion ? l2d.item.playMotion(name) : false; }

	readonly property bool speaking: state === "speaking"
	readonly property bool hearing: state === "hearing"
	readonly property bool muted: state === "muted"
	property var manifest: null
	readonly property bool sprite: manifest !== null && !bundleOn && !previewOn

	// ---- live Live2D mode (preferred) -------------------------------------------
	readonly property bool wantLive2d: Settings.opt("companionLive2d", true) === true
	readonly property string modelDir: Quickshell.shellDir + "/assets/companion/" + avatarName + "/model"
	readonly property string modelPath: bundleOn ? Companion.avatarModelPath : (modelFile !== "" ? modelDir + "/" + modelFile : "")
	readonly property bool localModel: !bundleOn && !previewOn && !bundleFailed   // snapshot upload only for the genuine local model
	readonly property string modelFile: models.count > 0 ? models.get(0, "fileName") : ""
	// width / height of the box this avatar wants (full body is narrow, the sprite bust is not)
	readonly property real aspect: live2dOn ? l2d.item.aspect : (previewOn && previewImg.implicitHeight > 0 ? previewImg.implicitWidth / previewImg.implicitHeight : 0.8)
	readonly property bool live2dOn: l2d.status === Loader.Ready && l2d.item !== null && l2d.item.error === "" && l2d.item.loaded

	FolderListModel {
		id: models
		folder: "file://" + root.modelDir
		nameFilters: ["*.model3.json"]
		showDirs: false
	}

	Loader {
		id: l2d
		anchors.fill: parent
		active: root.wantLive2d && root.modelPath !== "" && !root.previewOn
		source: "Live2DAvatar.qml"
		onStatusChanged: if (status === Loader.Error) console.warn("CompanionAvatar: Live2D plugin unavailable, using sprites")
	}
	Binding { target: l2d.item; property: "state"; value: root.state; when: l2d.item !== null }
	Binding { target: l2d.item; property: "level"; value: root.level; when: l2d.item !== null }
	Binding { target: l2d.item; property: "moodName"; value: root.moodName; when: l2d.item !== null }
	Binding { target: l2d.item; property: "expression"; value: root.expression; when: l2d.item !== null }
	Binding { target: l2d.item; property: "intensity"; value: root.expressionIntensity; when: l2d.item !== null }
	Binding { target: l2d.item; property: "lookAt"; value: root.lookAt; when: l2d.item !== null }
	Binding { target: l2d.item; property: "modelSource"; value: "file://" + root.modelPath; when: l2d.item !== null }

	// Static preview of the persona (server avatar without a bundle we can render).
	Image {
		id: previewImg
		anchors.fill: parent
		visible: root.previewOn
		source: root.previewOn ? "file://" + Companion.avatarPreviewPath : ""
		fillMode: Image.PreserveAspectFit
		asynchronous: true
		cache: false
	}

	// Level smoothed for the mouth / cells.
	property real shown: 0
	Behavior on shown { NumberAnimation { duration: 70 } }
	onLevelChanged: shown = (speaking || hearing) ? level : 0
	onStateChanged: shown = (speaking || hearing) ? level : 0

	readonly property real valence: mood && mood.valence !== undefined ? mood.valence : 0
	// Mood name comes from the server's label (mood.label); the manifest may restrict the set.
	readonly property string moodName: {
		var m = mood && mood.label ? String(mood.label).toLowerCase() : "neutral";
		var list = manifest && manifest.moods ? manifest.moods : [];
		return (list.length === 0 || list.indexOf(m) >= 0) ? m : "neutral";
	}

	FileView {
		id: file
		path: Quickshell.shellDir + "/assets/companion/" + root.avatarName + "/manifest.json"
		printErrors: false
		onPathChanged: root.manifest = null
		onLoaded: {
			try { root.manifest = JSON.parse(text()); } catch (e) { root.manifest = null; }
		}
		onLoadFailed: root.manifest = null
	}

	// ---- sprite mode ---------------------------------------------------------
	property int blinkStep: -1                         // index into blinkSeq, -1 = open
	readonly property var blinkSeq: ["half", "closed", "half", "open"]
	readonly property string eye: state === "thinking" ? "half" : (blinkStep >= 0 && blinkStep < blinkSeq.length ? blinkSeq[blinkStep] : "open")
	readonly property int mouthLevels: manifest && manifest.mouthLevels ? manifest.mouthLevels : 1
	readonly property int mouth: speaking ? Math.round(shown * (mouthLevels - 1)) : 0

	// Baked idle loop (manifest.idle: {fps, frames, pattern "idle/{mood}_{i}.webp"}); blinks are baked in.
	readonly property bool idleState: state === "idle" || state === "listening" || state === "muted"
	readonly property bool idlePlaying: sprite && !live2dOn && !!manifest.idle && idleState
	property int idleFrame: 0
	onIdlePlayingChanged: { idleFrame = 0; if (idlePlaying) { blinkStep = -1; blinkTick.stop(); } }

	function frameUrl(pattern, i) {
		return "file://" + Quickshell.shellDir + "/assets/companion/" + avatarName + "/"
			+ pattern.replace("{mood}", moodName).replace("{i}", i);
	}
	readonly property string src: {
		if (!sprite || live2dOn) return "";
		if (idlePlaying) return frameUrl(manifest.idle.pattern, idleFrame);
		return frameUrl(manifest.pattern.replace("{eye}", eye).replace("{mouth}", mouth), 0);
	}
	readonly property string nextIdleSrc: idlePlaying ? frameUrl(manifest.idle.pattern, (idleFrame + 1) % manifest.idle.frames) : ""

	Timer {
		running: root.idlePlaying
		repeat: true
		interval: 1000 / Math.max(1, root.manifest && root.manifest.idle ? root.manifest.idle.fps : 1) * (root.muted ? 2 : 1)
		onTriggered: root.idleFrame = (root.idleFrame + 1) % root.manifest.idle.frames
	}

	Timer {
		id: blinkWait
		running: root.sprite && !root.live2dOn && !root.idlePlaying
		repeat: false
		interval: 2500 + Math.random() * 3500
		onTriggered: { root.blinkStep = 0; blinkTick.restart(); }
	}
	Timer {
		id: blinkTick
		interval: 40
		repeat: true
		onTriggered: {
			root.blinkStep++;
			if (root.blinkStep >= root.blinkSeq.length) {
				root.blinkStep = -1;
				stop();
				blinkWait.interval = 2500 + Math.random() * 3500;
				blinkWait.restart();
			}
		}
	}

	// Crossfade: `front` always shows the live frame; `back` shows the previous
	// frame and fades out when the mode (idle loop / base frames) or mood changed.
	property string lastSrc: ""
	property string lastKey: ""
	property string oldSrc: ""
	readonly property string modeKey: (idlePlaying ? "idle:" : "base:") + moodName
	onSrcChanged: {
		if (modeKey !== lastKey && lastSrc !== "") {
			oldSrc = lastSrc;
			fade.restart();
		}
		lastKey = modeKey;
		lastSrc = src;
	}

	Item {
		id: body
		visible: root.sprite && !root.live2dOn
		height: parent.height
		width: root.sprite ? height * (root.manifest.width / root.manifest.height) : 0
		anchors.horizontalCenter: parent.horizontalCenter
		transformOrigin: Item.Bottom
		y: root.hearing ? Theme.spacing : root.speaking ? (0.5 - root.shown) * 4 : 0
		rotation: root.state === "thinking" ? -1.5 : root.speaking ? (root.shown - 0.5) * 2.4 : 0
		Behavior on y { NumberAnimation { duration: Theme.animFast; easing.type: Easing.OutCubic } }
		Behavior on rotation { NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic } }

		SequentialAnimation on scale {
			running: root.sprite && !root.live2dOn
			loops: Animation.Infinite
			NumberAnimation { from: 1.0; to: 1.012; duration: 1750; easing.type: Easing.InOutSine }
			NumberAnimation { from: 1.012; to: 1.0; duration: 1750; easing.type: Easing.InOutSine }
		}

		Image {
			anchors.fill: parent
			cache: true
			smooth: true
			asynchronous: false
			fillMode: Image.PreserveAspectFit
			sourceSize: Qt.size(width, height)
			source: root.src
		}
		Image {
			id: back
			anchors.fill: parent
			cache: true
			smooth: true
			asynchronous: false
			fillMode: Image.PreserveAspectFit
			sourceSize: Qt.size(width, height)
			source: root.oldSrc
			opacity: 0
			NumberAnimation on opacity { id: fade; running: false; from: 1; to: 0; duration: Theme.animFast }
		}
		// Preloads the next idle frame so playback does not stutter.
		Image {
			width: 0
			height: 0
			cache: true
			asynchronous: false
			sourceSize: Qt.size(body.width, body.height)
			source: root.nextIdleSrc
		}
	}

	// ---- fallback: square level visualizer -------------------------------------
	property real phase: 0
	NumberAnimation on phase { running: !root.sprite && !root.live2dOn && !root.previewOn; from: 0; to: Math.PI * 2; duration: 6000; loops: Animation.Infinite }

	readonly property int cells: 7
	readonly property color tone: Qt.tint(Theme.primary, Theme.alpha(Theme.tertiary, Math.max(0, Math.min(1, (valence + 1) / 2))))

	Item {
		id: grid
		visible: !root.sprite && !root.live2dOn && !root.previewOn
		anchors.centerIn: parent
		width: Math.min(parent.width, parent.height)
		height: width
		opacity: root.muted ? 0.35 : 1
		Behavior on opacity { NumberAnimation { duration: Theme.anim } }

		Repeater {
			model: root.cells * root.cells
			Rectangle {
				required property int index
				readonly property int col: index % root.cells
				readonly property int row: Math.floor(index / root.cells)           // 0 = top
				readonly property real colLevel: root.shown * (0.45 + 0.55 * Math.abs(Math.sin(root.phase * 2 + col * 0.9)))
				readonly property bool lit: (root.cells - 1 - row) < Math.round(colLevel * root.cells)
				readonly property real shimmer: 0.5 + 0.5 * Math.sin(root.phase + col * 0.7 + row * 0.5)
				readonly property real cell: grid.width / root.cells
				x: col * cell
				y: row * cell
				width: cell - Theme.spacing / 2
				height: width
				radius: Theme.roundingSmall
				color: root.tone
				opacity: lit ? 1 : 0.08 + 0.1 * shimmer
				Behavior on opacity { NumberAnimation { duration: Theme.animFast } }
			}
		}
	}
}
