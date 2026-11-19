import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Wayland
import qs.config
import qs.services
import qs.widgets

// Voice companion overlay: ONE always-on-top window that stays on her home
// screen (focus changes never move her; see Fullscreen eviction). Compact = avatar
// only; expanded = avatar + transcript/reply card while a turn is active, back
// to compact `companionCollapseDelay` ms after. Click-through except the panel.
// State comes from services/Companion.qml; opts: companion, companionShowOffline,
// companionOverGames, companionSize (default 420), companionPosition (default corner),
// companionCollapseDelay.
//
// Placement: the window is anchored to `corner` with margins mx/my (the avatar's distance to
// that corner); state `companionPos` = { "<screen>": {corner, mx, my} } (none = default corner).
// Size: wheel over the avatar, 8% per notch, state `companionSize` (px height).
//
// The surface is ALWAYS full-screen on its screen (all four anchors, margins 0) and click-through
// except for the avatar row (input mask); the row is placed inside it from corner + margins.
// Resizing or moving a layer surface mid-drag showed stale/stretched buffers for a frame, so the
// surface never changes during a drag: local pointer coords == screen coords, and dragging only
// moves the row. (Hyprland layer anims are off for qs-companion via a layer rule in
// windowRules.lua.) The implicit pointer grab stays on this surface for the whole drag, so over another
// monitor the pointer still reports coords relative to it: global = screen.{x,y} + local. When the
// pointer is on another screen the avatar is hidden here and a click-through ghost (snapshot of
// the avatar) is shown there. On release the avatar rect is converted to the nearest corner +
// margins on the pointer's screen, saved, and the window re-anchors (and changes screen) with no jump.
// Double-click / `ipc companion reset` forget this screen's position.
//
// Fullscreen eviction: when a fullscreen app takes over her screen (and companionOverGames is off) she moves to
// another screen without one (keeping that screen's saved corner, short fade-in), remembers where she came from
// (home screen, persisted state `companionHome`) and returns when it is free again. Focus changes and summons
// never move her; only a drag/drop sets a new home. Dropping her on a screen that is fullscreen pins her there (visible, no eviction) until that fullscreen ends. No free screen: hidden + daemon hold, as before. Driven by a 400 ms debounce Timer, not by bindings.
//
// Room mode (Companion.room; button on the avatar, IPC `qs ipc call shell companion room|room-on|room-off`,
// Esc leaves): a fullscreen view of her own space on her current screen. Background = image from opt
// `companionRoom` (path, ~ expanded; default <shell>/assets/companion/room.jpg), else the screen's wallpaper
// blurred + dimmed, else a gradient. She is large (88% of the screen height) slightly left of centre, the card
// to her right. Drag/wheel/double-click are off; the same avatar item is resized (no second Live2D view).
// Room moves with eviction; with no free screen it ends. Summons do not move her out of the room.
//
// Gaze (widgets/CompanionGaze.qml): eyes + head follow a notification popup, the cursor and the focused window;
// motions (Companion.motion: nod shake wave bounce tilt surprised sigh stretch) play when not held.
// The persona model comes from services/Companion.qml (avatarMode); snapshot/bundle uploads only run for the local model.
//
// Test/debug env hooks (harmless): COMPANION_TEST_POS="bottom-left,300,120" (place through the same
// code as a drag release), COMPANION_TEST_DROP="TABLET,bottom-left,100,100" (drop on that screen),
// COMPANION_TEST_SIZE=300, COMPANION_TEST_GHOST="TABLET,100,100" (show the drag ghost there),
// COMPANION_TEST_ROOM=1 (start in room mode), COMPANION_TEST_FULLSCREEN="HDMI-A-2|HDMI-A-2,HDMI-A-1|" (steps,
// 2 s each, of screen names treated as fullscreen; eviction is then only LOGGED ("EVICT from to" / "RETURN" /
// "EVICT none"), she never really moves),
// COMPANION_TEST_DROPFS="1,HDMI-A-2" (with the above: simulated drop on that screen when that step starts; logs TESTDROP),
// COMPANION_DEBUG_DRAG=1 (log every drag event: local coords, surface size, global, target screen).
Scope {
	id: scope

	// ---- drag ghost (one lightweight click-through window per screen) ----------------------
	property bool ghostOn: false
	property string ghostScreenName: ""
	property real ghostX: 0
	property real ghostY: 0
	property url ghostSnap: ""
	property var ghostResult: null
	Timer {
		id: ghostHide
		interval: 300
		onTriggered: scope.ghostOn = false
	}
	Variants {
		model: Quickshell.screens
		PanelWindow {
			required property var modelData
			screen: modelData
			visible: scope.ghostOn && scope.ghostScreenName === modelData.name
			color: "transparent"
			WlrLayershell.layer: WlrLayer.Overlay
			WlrLayershell.namespace: "qs-companion-ghost"
			WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
			exclusionMode: ExclusionMode.Ignore
			anchors { left: true; right: true; top: true; bottom: true }
			mask: Region {}
			Image {
				x: scope.ghostX
				y: scope.ghostY
				width: avatarBox.width
				height: avatarBox.height
				source: scope.ghostSnap
				cache: false
			}
		}
	}

	PanelWindow {
		id: win

		readonly property bool enabled: Settings.opt("companion", true)
		readonly property bool showOffline: Settings.opt("companionShowOffline", false)
		readonly property bool overGames: Settings.opt("companionOverGames", false)
		readonly property string position: Settings.opt("companionPosition", "bottom-right")
		readonly property bool debugDrag: Quickshell.env("COMPANION_DEBUG_DRAG") === "1"

		// ---- size ---------------------------------------------------------------------------
		property real pendingSize: -1             // wheel value not yet saved
		readonly property real maxSize: screen ? Math.max(120, screen.height - 2 * Theme.gap) : 800
		readonly property int avatarSize: Companion.room && screen ? Math.round(screen.height * 0.88)
			: Math.round(Math.max(120, Math.min(maxSize,
			pendingSize > 0 ? pendingSize : (Settings.state.companionSize || Settings.opt("companionSize", 420)))))
		function setSize(v) {
			pendingSize = Math.max(120, Math.min(maxSize, v));
			sizeSave.restart();
		}
		Timer {
			id: sizeSave
			interval: 400
			onTriggered: {
				if (!Settings.stateLoaded || win.pendingSize <= 0) return;
				Settings.setState("companionSize", Math.round(win.pendingSize));
				win.pendingSize = -1;
			}
		}

		// ---- placement ----------------------------------------------------------------------
		property string corner: "bottom-right"
		property real mx: Theme.gap
		property real my: Theme.gap
		readonly property bool atRight: corner.indexOf("right") >= 0
		readonly property bool atBottom: corner.indexOf("bottom") >= 0
		// Margins actually applied: kept on screen even when the expanded card makes the window wider.
		readonly property real emx: screen ? Math.max(0, Math.min(mx, screen.width - row.width)) : mx
		readonly property real emy: screen ? Math.max(0, Math.min(my, screen.height - row.height)) : my
		// Row top-left inside the (full-screen) surface when not dragging.
		readonly property real restX: !screen ? 0 : Companion.room ? screen.width * 0.45 - avatarBox.width / 2
			: (atRight ? screen.width - emx - row.width : emx)
		readonly property real restY: !screen ? 0 : Companion.room ? screen.height - row.height
			: (atBottom ? screen.height - emy - row.height : emy)

		function loadPos() {
			if (dragging) return;
			var e = screen ? (Settings.state.companionPos || {})[screen.name] : null;
			corner = e ? e.corner : position;
			mx = e ? e.mx : Theme.gap;
			my = e ? e.my : Theme.gap;
		}
		function savePos(remove, name) {
			if (!name || !Settings.stateLoaded) return;
			var m = Object.assign({}, Settings.state.companionPos || {});
			if (remove) delete m[name];
			else m[name] = { corner: corner, mx: mx, my: my };
			Settings.setState("companionPos", m);
		}
		function resetPos() { savePos(true, screen ? screen.name : ""); loadPos(); }

		// Avatar top-left on screen `scr` (screen-local px) for a corner + margins.
		function cornerRect(scr, c, ex, ey) {
			return {
				x: c.indexOf("right") >= 0 ? scr.width - ex - avatarBox.width : ex,
				y: c.indexOf("bottom") >= 0 ? scr.height - ey - avatarBox.height : ey
			};
		}
		// Convert an avatar rect on `scr` (screen-local top-left) to the nearest corner + margins and save it.
		function placeOn(scr, ax, ay) {
			var aw = avatarBox.width, ah = avatarBox.height;
			ax = Math.max(0, Math.min(ax, scr.width - aw));
			ay = Math.max(0, Math.min(ay, scr.height - ah));
			var r = ax + aw / 2 > scr.width / 2, b = ay + ah / 2 > scr.height / 2;
			corner = (b ? "bottom-" : "top-") + (r ? "right" : "left");
			mx = Math.round(r ? scr.width - ax - aw : ax);
			my = Math.round(b ? scr.height - ay - ah : ay);
			savePos(false, scr.name);
		}
		// Place the avatar on `scr` (the drag release and every test hook come through here). Order matters:
		// save, leave drag mode, only then change screen (a screen change reloads the saved position).
		function notePin(scr) { lastDrop = Date.now(); pinnedFs = fsOn(scr) ? scr.name : ""; }
		function dropOn(scr, ax, ay) {
			placeOn(scr, ax, ay);
			setHome(scr.name);
			dragging = false;
			notePin(scr);                             // BEFORE `screen = scr`, so hiddenByGame never flips true mid-change
			if (!screen || scr.name !== screen.name) {
				scope.ghostOn = true;                 // bridge until the real window shows up there
				ghostHide.restart();
				screen = scr;
			}
		}
		function screenByName(n) {
			for (var i = 0; i < Quickshell.screens.length; i++) if (Quickshell.screens[i].name === n) return Quickshell.screens[i];
			return null;
		}

		// ---- drag ---------------------------------------------------------------------------
		property bool dragging: false
		property var dragOrigin: null             // screen the grab lives on
		property var dragTarget: null             // screen under the pointer
		property real gx: 0                       // avatar top-left, global logical px
		property real gy: 0
		property real grabX: 0                    // pointer offset inside the avatar at press
		property real grabY: 0
		// The surface is always full-screen, so local coords == screen coords from the first event.
		readonly property bool dragReady: dragging && screen !== null
		readonly property bool dragOnOrigin: dragOrigin !== null && dragTarget !== null && dragTarget.name === dragOrigin.name

		function beginDrag(pressX, pressY) {
			var o = screen;
			var rx = restX, ry = restY;
			grabX = pressX; grabY = pressY;
			dragOrigin = o; dragTarget = o;
			gx = o.x + rx + avatarBox.x;
			gy = o.y + ry + avatarBox.y;
			avatarBox.grabToImage(function (r) { scope.ghostResult = r; scope.ghostSnap = r.url; },
				Qt.size(avatarBox.width * 2, avatarBox.height * 2));
			dragging = true;
			if (debugDrag) console.log("DRAG begin", o.name, "avatar global", gx, gy, "grab", pressX, pressY);
		}
		function screenAt(px, py) {
			var best = null, bd = 1e9;
			for (var i = 0; i < Quickshell.screens.length; i++) {
				var s = Quickshell.screens[i];
				var dx = Math.max(s.x - px, 0, px - (s.x + s.width)), dy = Math.max(s.y - py, 0, py - (s.y + s.height));
				var d = dx * dx + dy * dy;
				if (d < bd) { bd = d; best = s; }
			}
			return best;
		}
		function dragMove(sx, sy) {
			if (debugDrag) console.log("DRAG move local", sx, sy, "surface", width, height, "ready", dragReady,
				"global", dragOrigin ? dragOrigin.x + sx : "-", dragOrigin ? dragOrigin.y + sy : "-", "target", dragTarget ? dragTarget.name : "-");
			if (!dragReady) return;
			var px = dragOrigin.x + sx, py = dragOrigin.y + sy;
			var t = screenAt(px, py);
			var aw = avatarBox.width, ah = avatarBox.height;
			gx = Math.max(t.x, Math.min(px - grabX, t.x + t.width - aw));
			gy = Math.max(t.y, Math.min(py - grabY, t.y + t.height - ah));
			dragTarget = t;
			if (!dragOnOrigin) {
				scope.ghostScreenName = t.name;
				scope.ghostX = gx - t.x;
				scope.ghostY = gy - t.y;
				scope.ghostOn = true;
				ghostHide.stop();
			} else {
				scope.ghostOn = false;
			}
		}
		// Release or lost grab: finish at the last known position.
		function endDrag() {
			if (!dragging) return;
			var t = dragTarget || dragOrigin;
			if (debugDrag) console.log("DRAG end on", t.name, "avatar global", gx, gy);
			if (dragOnOrigin) scope.ghostOn = false;
			dropOn(t, gx - t.x, gy - t.y);
		}

		Connections {
			target: win
			function onScreenChanged() { if (win.debugDrag) console.log("DRAG screen ->", win.screen ? win.screen.name : "-"); win.loadPos(); }
		}
		Timer {
			running: win.debugDrag
			interval: 1000
			repeat: true
			onTriggered: console.log("DRAG state", win.corner, win.mx, win.my, "em", win.emx, win.emy, "win", win.width, win.height, "size", win.avatarSize, "expanded", win.expanded)
		}
		Connections {
			target: Settings
			function onStateLoadedChanged() { win.loadPos(); win.initTests(); }
		}
		Connections {
			target: Companion
			function onResetPosition() { win.resetPos(); }
		}

		// ---- test hooks (see header) --------------------------------------------------------
		function initTests() {
			if (!screen) return;
			var env = Quickshell.env;
			var t = env("COMPANION_TEST_SIZE");
			if (t) { pendingSize = Number(t); sizeSave.interval = 10; sizeSave.restart(); }
			t = env("COMPANION_TEST_POS");
			if (t) {
				var p = t.split(",");
				var r = cornerRect(screen, p[0], Number(p[1]), Number(p[2]));
				dropOn(screen, r.x, r.y);
			}
			t = env("COMPANION_TEST_DROP");
			if (t) {
				var d = t.split(","), s = screenByName(d[0]);
				if (s) { var q = cornerRect(s, d[1], Number(d[2]), Number(d[3])); dropOn(s, q.x, q.y); }
			}
			t = env("COMPANION_TEST_GHOST");
			if (t) ghostTest.start();
			if (env("COMPANION_TEST_ROOM") === "1") Companion.room = true;
			t = env("COMPANION_TEST_FULLSCREEN");
			if (t) { testSteps = t.split("|"); testStep = 0; testFs = (testSteps[0] || "").split(","); fsStep.start(); }
		}
		property var testSteps: []
		property int testStep: 0
		property var testFs: []
		readonly property bool testMode: testSteps.length > 0
		Timer {
			id: fsStep
			interval: 2000
			repeat: true
			onTriggered: {
				win.testStep++;
				if (win.testStep >= win.testSteps.length) { stop(); return; }
				win.testFs = (win.testSteps[win.testStep] || "").split(",");
				console.log("TESTFS step", win.testStep, JSON.stringify(win.testFs));
				var da = (Quickshell.env("COMPANION_TEST_DROPFS") || "").split(",");   // "step,screen": simulated drop at that step
				var ds = da.length > 1 && Number(da[0]) === win.testStep ? win.screenByName(da[1]) : null;
				if (ds) { win.notePin(ds); win.simScreen = ds.name; win.homeName = ds.name; console.log("TESTDROP", ds.name, "pinned=" + win.pinnedFs); }
			}
		}
		Timer {
			id: ghostTest
			interval: 3000
			onTriggered: {
				var d = Quickshell.env("COMPANION_TEST_GHOST").split(",");
				avatarBox.grabToImage(function (r) {
					scope.ghostResult = r; scope.ghostSnap = r.url;
					scope.ghostScreenName = d[0]; scope.ghostX = Number(d[1]); scope.ghostY = Number(d[2]); scope.ghostOn = true;
				}, Qt.size(avatarBox.width * 2, avatarBox.height * 2));
			}
		}

		// Screen is tracked from a handler (not bound) so visible -> screen -> hiddenByGame -> visible cannot loop.
		property var gameScreen: null
		onScreenChanged: { gameScreen = screen; Companion.overlayScreen = screen; }
		function fsOn(s) { return testMode ? !!s && testFs.indexOf(s.name) >= 0 : Windows.fullscreenOn(s); }
		// Home screen: where she was last placed by the user (drop / IPC), persisted as state `companionHome`.
		// Focus never moves her; only fullscreen eviction does, and she returns home afterwards.
		property string homeName: ""
		function defaultHome() {
			var avoid = Settings.opt("companionAvoidScreens", ["TABLET"]), fb = null;
			for (var i = 0; i < Quickshell.screens.length; i++) {
				var s = Quickshell.screens[i];
				if (avoid.indexOf(s.name) < 0) return s;
				if (!fb) fb = s;
			}
			return fb;
		}
		function homeScreen() {
			var n = homeName || (Settings.state.companionHome || "");
			return screenByName(n) || defaultHome();
		}
		function setHome(n) { homeName = n; if (Settings.stateLoaded) Settings.setState("companionHome", n); }
		// Summons (turn start, IPC show/toggle) never change her screen once she has one.
		function summon() { if (!screen) screen = homeScreen(); }
		// Screen the user deliberately dropped her on while it was fullscreen (session only): no eviction there, and she
		// stays visible, until that fullscreen ends. lastDrop: eviction is skipped for 1 s after a drop.
		property string pinnedFs: ""
		property double lastDrop: 0
		readonly property bool hiddenByGame: !overGames && fsOn(gameScreen) && !(gameScreen && gameScreen.name === pinnedFs)

		// ---- fullscreen eviction (see header) -------------------------------------------------
				property string simScreen: ""             // test mode: where she would be
		property real fade: 1
		NumberAnimation { id: fadeIn; target: win; property: "fade"; from: 0; to: 1; duration: Theme.anim }
		// Changes whenever any screen's fullscreen state does; a change restarts the debounce.
		readonly property string fsSig: { var r = ""; for (var i = 0; i < Quickshell.screens.length; i++) r += fsOn(Quickshell.screens[i]) ? "1" : "0"; return r; }
		onFsSigChanged: evictCheck.restart()
		Connections { target: Settings; function onStateLoadedChanged() { evictCheck.restart(); } }
		Timer { id: evictCheck; interval: 400; onTriggered: win.evaluateEviction() }
		function curScreen() { return testMode && simScreen ? screenByName(simScreen) : screen; }
		function freeScreen() {
			// Screens in companionAvoidScreens (default: the tablet) are only a last resort.
			var cur = curScreen();
			var avoid = Settings.opt("companionAvoidScreens", ["TABLET"]);
			var fallback = null;
			for (var i = 0; i < Quickshell.screens.length; i++) {
				var s = Quickshell.screens[i];
				if (cur && s.name === cur.name) continue;
				if (fsOn(s)) continue;
				if (avoid.indexOf(s.name) < 0) return s;
				if (!fallback) fallback = s;
			}
			return fallback;
		}
		function moveTo(s) {
			if (testMode) { simScreen = s.name; return; }
			if (screen && s.name === screen.name) return;
			fade = 0;
			screen = s;
			fadeIn.restart();
		}
		function evaluateEviction() {
			if (dragging || overGames) return;
			if (pinnedFs && !fsOn(screenByName(pinnedFs))) pinnedFs = "";
			if (Date.now() - lastDrop < 1000 || scope.ghostOn) { evictCheck.restart(); return; }
			var cur = curScreen();
			if (!cur) return;
			if (cur.name === pinnedFs && fsOn(cur)) return;
			if (fsOn(cur)) {
				var dest = freeScreen();
				if (dest) {
					console.log("EVICT", cur.name, dest.name);
					moveTo(dest);
				} else {
					console.log("EVICT none", cur.name);
					Companion.room = false;
				}
			} else {
				var home = homeScreen();
				if (home && home.name !== cur.name && !fsOn(home)) { console.log("RETURN", cur.name, home.name); moveTo(home); }
			}
		}

		readonly property bool active: Companion.state === "hearing" || Companion.state === "thinking"
			|| Companion.state === "speaking" || Companion.state === "error"
		property bool expanded: false
		onActiveChanged: {
			if (active) { expanded = true; collapse.stop(); }
			else collapse.restart();
		}
		Timer {
			id: collapse
			interval: Settings.opt("companionCollapseDelay", 8000)
			onTriggered: win.expanded = false
		}

		Connections {
			target: Companion
			// A reaction with speech does not unhide a hidden overlay, unless it is high priority.
			function onReacted(r) {
				if (r && r.say && r.priority === "high" && Companion.overlayHidden) { Companion.overlayHidden = false; if (!win.dragging) win.summon(); }
			}
			function onSummon() { if (!win.dragging) win.summon(); }
			function onStateChanged() {
				if ((Companion.state === "hearing" || Companion.state === "thinking") && !win.dragging) win.summon();
			}
		}
		Component.onCompleted: { screen = homeScreen(); gameScreen = screen; Companion.overlayScreen = screen; loadPos(); if (Settings.stateLoaded) initTests(); }

		visible: enabled && !Companion.overlayHidden && (Companion.connected || showOffline) && !hiddenByGame
		color: "transparent"
		WlrLayershell.layer: WlrLayer.Overlay
		WlrLayershell.namespace: "qs-companion"
		WlrLayershell.keyboardFocus: Companion.room ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
		exclusionMode: ExclusionMode.Ignore
		anchors { left: true; right: true; top: true; bottom: true }
		mask: Region { item: win.dragging || Companion.room ? dragFill : row }

		// Full-window item: input region while dragging / in room mode; Esc leaves room mode.
		Item {
			id: dragFill
			anchors.fill: parent
			focus: Companion.room
			Keys.onEscapePressed: Companion.room = false
		}

		CompanionGaze {
			id: gaze
			active: win.visible && !Companion.held && !win.dragging && avatar.live2dOn
			screen: win.screen
			center: win.screen ? Qt.point(win.screen.x + row.x + avatarBox.x + avatarBox.width / 2,
				win.screen.y + row.y + avatarBox.y + avatarBox.height * 0.3) : Qt.point(0, 0)
		}

		// Room mode animates the move/resize of the avatar; plain resizes and drags must not lag.
		property bool roomAnim: false
		Connections {
			target: Companion
			function onRoomChanged() { win.roomAnim = true; roomAnimOff.restart(); }
		}
		Timer { id: roomAnimOff; interval: Theme.anim + 80; onTriggered: win.roomAnim = false }

		// ---- room background ------------------------------------------------------------------
		Item {
			id: roomBg
			anchors.fill: parent
			opacity: Companion.room ? win.fade : 0
			visible: opacity > 0
			Behavior on opacity { NumberAnimation { duration: Theme.anim } }
			readonly property string custom: Settings.opt("companionRoom", "")
			readonly property url customSrc: custom !== "" ? "file://" + Settings.expand(custom) : Qt.resolvedUrl("../assets/companion/room.jpg")
			readonly property string wall: Wallpapers.current !== "" ? Wallpapers.url(Wallpapers.current) : ""

			Rectangle {
				anchors.fill: parent
				gradient: Gradient {
					GradientStop { position: 0; color: Theme.surface }
					GradientStop { position: 1; color: Theme.bg }
				}
			}
			Image {
				id: wallImg
				anchors.fill: parent
				visible: roomImg.status !== Image.Ready && status === Image.Ready
				source: roomBg.visible && roomImg.status === Image.Error ? roomBg.wall : ""
				fillMode: Image.PreserveAspectCrop
				asynchronous: true
				sourceSize: win.screen ? Qt.size(win.screen.width, win.screen.height) : Qt.size(1920, 1080)
				layer.enabled: visible
				layer.effect: MultiEffect { blurEnabled: true; blur: 1.0; blurMax: 48; autoPaddingEnabled: false }
			}
			Rectangle {
				anchors.fill: parent
				visible: wallImg.visible
				color: Theme.alpha(Theme.bg, 0.35)
			}
			Image {
				id: roomImg
				anchors.fill: parent
				source: roomBg.visible ? roomBg.customSrc : ""
				fillMode: Image.PreserveAspectCrop
				asynchronous: true
				sourceSize: win.screen ? Qt.size(win.screen.width, win.screen.height) : Qt.size(1920, 1080)
				visible: status === Image.Ready
			}
		}

		// Room mode controls: always visible at the top-right of the screen.
		Row {
			id: roomBar
			anchors.top: parent.top
			anchors.right: parent.right
			anchors.margins: Theme.gap
			spacing: Theme.spacing
			opacity: Companion.room ? win.fade : 0
			visible: opacity > 0
			Behavior on opacity { NumberAnimation { duration: Theme.anim } }
			Txt { anchors.verticalCenter: parent.verticalCenter; size: Theme.fontSmall; muted: true; text: "Esc to leave" }
			Btn { icon: Companion.listening ? Icons.mic : Icons.micOff; checked: Companion.listening; onClicked: Companion.listen("toggle") }
			Btn { icon: Icons.stop; onClicked: Companion.stop() }
			Btn { icon: Icons.plus; onClicked: Companion.newChat() }
			Btn { icon: Icons.compress; onClicked: Companion.room = false }
			Btn { icon: Icons.eyeSlash; onClicked: Companion.overlayHidden = true }
		}

		Row {
			id: row
			spacing: Theme.gap
			layoutDirection: win.atRight && !Companion.room ? Qt.RightToLeft : Qt.LeftToRight
			// At rest: from corner + margins. While dragging: the avatar follows the pointer (gx/gy is the avatar's top-left).
			x: win.dragReady ? win.gx - win.dragOrigin.x - avatarBox.x : win.restX
			y: win.dragReady ? win.gy - win.dragOrigin.y - avatarBox.y : win.restY
			// Hidden here only while the pointer (and the ghost) is on another screen.
			opacity: (win.dragging && !win.dragOnOrigin ? 0 : 1) * win.fade
			Behavior on x { enabled: win.roomAnim; NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic } }
			Behavior on y { enabled: win.roomAnim; NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic } }

			// Avatar with hover actions.
			Item {
				id: avatarBox
				visible: Companion.connected
				width: Math.round(win.avatarSize * avatar.aspect)
				height: win.avatarSize
				Behavior on width { enabled: win.roomAnim; NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic } }
				Behavior on height { enabled: win.roomAnim; NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic } }
				// Not anchors: a conditional anchor leaves a stale y behind when the corner flips.
				y: win.atBottom || Companion.room ? row.height - height : 0

				// Self-snapshot for the server persona (Companion.uploadAvatar): once per shell start, ~5 s after the
				// Live2D model has been visible and idle; IPC `companion snapshot` forces it.
				property bool snapDone: false
				readonly property bool snapReady: avatar.live2dOn && avatar.localModel && win.visible && !Companion.held
					&& (Companion.state === "idle" || Companion.state === "listening" || Companion.state === "muted")
				onSnapReadyChanged: if (snapReady && !snapDone) snapTimer.restart(); else snapTimer.stop()
				function grabSnapshot(force) {
					if (!avatar.live2dOn || !avatar.localModel || !win.visible) return;
					var path = Companion.snapshotPng;
					avatar.grabToImage(function (res) {
						if (!res.saveToFile(path)) { console.warn("Companion: avatar snapshot save failed"); return; }
						Companion.uploadAvatar(avatar.modelPath, avatar.avatarName, force);
					});
				}
				Timer {
					id: snapTimer
					interval: 5000
					onTriggered: { avatarBox.snapDone = true; avatarBox.grabSnapshot(false); }
				}
				Connections {
					target: Companion
					function onSnapshotRequested() { avatarBox.snapDone = true; avatarBox.grabSnapshot(true); }
				}

				CompanionAvatar {
					id: avatar
					anchors.fill: parent
					state: Companion.state
					level: Companion.level
					mood: Companion.mood
					expression: Companion.expression
					expressionIntensity: Companion.emotion !== "" ? Companion.emotionIntensity : 1
					lookAt: gaze.gaze
				}
				Connections {
					target: Companion
					function onMotion(name) { if (!Companion.held && win.visible) avatar.playMotion(name); }
				}

				// Drag to move (6 px threshold), wheel to resize, double-click to reset the position.
				MouseArea {
					id: dragArea
					anchors.fill: parent
					acceptedButtons: Qt.LeftButton
					enabled: !Companion.room
					cursorShape: win.dragging ? Qt.ClosedHandCursor : Qt.OpenHandCursor
					property point pressScene: Qt.point(0, 0)
					property real pressX: 0
					property real pressY: 0
					onPressed: mouse => {
						pressScene = mapToItem(null, mouse.x, mouse.y);
						pressX = mouse.x;
						pressY = mouse.y;
					}
					onPositionChanged: mouse => {
						if (!pressed) return;
						var s = mapToItem(null, mouse.x, mouse.y);
						if (!win.dragging) {
							if (Math.hypot(s.x - pressScene.x, s.y - pressScene.y) < 6) return;
							win.beginDrag(pressX, pressY);
							return;
						}
						win.dragMove(s.x, s.y);
					}
					onReleased: win.endDrag()
					onCanceled: win.endDrag()
					onDoubleClicked: win.resetPos()
					onWheel: wheel => {
						if (win.dragging) return;
						win.setSize(win.avatarSize * Math.pow(1.08, wheel.angleDelta.y / 120));
					}
				}

				HoverHandler { id: avatarHover }
				Grid {
					anchors.bottom: parent.bottom
					anchors.horizontalCenter: parent.horizontalCenter
					columns: avatarBox.width >= 200 ? 5 : 3
					spacing: Theme.spacing
					opacity: avatarHover.hovered && !win.dragging && !Companion.room ? 1 : 0
					visible: opacity > 0
					Behavior on opacity { NumberAnimation { duration: Theme.animFast } }

					Btn { icon: Companion.listening ? Icons.mic : Icons.micOff; checked: Companion.listening; onClicked: Companion.listen("toggle") }
					Btn { icon: Icons.stop; onClicked: Companion.stop() }
					Btn { icon: Icons.plus; onClicked: Companion.newChat() }
					Btn { icon: Icons.expand; onClicked: Companion.room = true }
					Btn { icon: Icons.eyeSlash; onClicked: Companion.overlayHidden = true }
				}
			}

			// Transcript + reply card (expanded) or the offline card.
			Box {
				id: card
				level: 1
				panel: true
				readonly property bool shown: !Companion.connected || win.expanded
				visible: opacity > 0 && !win.dragging
				opacity: shown ? 1 : 0
				Behavior on opacity { NumberAnimation { duration: Theme.anim } }
				width: Companion.room && win.screen ? Math.round(win.screen.width * 0.3) : Theme.popoutWidth
				height: col.implicitHeight + Theme.pad * 2
				y: win.atBottom || Companion.room ? row.height - height : 0

				Column {
					id: col
					x: Theme.pad
					y: Theme.pad
					width: parent.width - Theme.pad * 2
					spacing: Theme.spacing

					Txt {
						visible: Companion.connected && Companion.transcript !== ""
						width: parent.width
						dim: true
						wrapMode: Text.WordWrap
						maximumLineCount: 3
						text: Companion.transcript
					}
					Txt {
						visible: Companion.connected && Companion.reply !== "" && Companion.replyKind !== ""
						width: parent.width
						size: Theme.fontSmall
						muted: true
						elide: Text.ElideRight
						text: Companion.replyKind
					}
					Flickable {
						id: flick
						visible: Companion.connected && Companion.reply !== ""
						width: parent.width
						readonly property real line: replyText.font.pixelSize * 1.4
						height: Math.min(replyText.implicitHeight, line * 8, Math.max(line * 3, win.avatarSize * 0.6))
						contentHeight: replyText.implicitHeight
						contentWidth: width
						clip: true
						interactive: contentHeight > height
						function follow() { contentY = Math.max(0, contentHeight - height); }
						onContentHeightChanged: follow()
						onHeightChanged: follow()
						Txt {
							id: replyText
							width: flick.width
							wrapMode: Text.WordWrap
							elide: Text.ElideNone
							text: Companion.replyDisplay
						}
					}
					Row {
						spacing: Theme.spacing
						Icon {
							size: Theme.fontSmall
							glyph: !Companion.connected ? Icons.ban : Companion.state === "error" ? Icons.warning : Icons.mic
							color: Companion.state === "error" ? Theme.error : Theme.primary
						}
						Txt {
							size: Theme.fontSmall
							muted: true
							text: Companion.toolLine !== "" ? Companion.toolLine : Companion.stateLine
						}
					}
				}
			}
		}
	}
}
