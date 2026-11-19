import QtQuick
import QtQuick.Particles
import Quickshell
import Quickshell.Wayland
import qs.config
import qs.services

// Desktop effects layer: falling snow and a twinkling string of fairy lights
// under the bar. Click-through, Bottom layer, stops while a fullscreen window
// is active on this monitor.
// Options: snow (false), snowDensity (1.0), fairyLights (false),
// fairyLightsTwinkle (true).
PanelWindow {
	id: root

	required property var modelData
	screen: modelData

	readonly property bool wantSnow: Settings.opt("snow", false)
	readonly property bool wantLights: Settings.opt("fairyLights", false)
	readonly property bool twinkle: Settings.opt("fairyLightsTwinkle", true)
	readonly property real density: Math.max(0, Settings.opt("snowDensity", 1.0))
	readonly property bool fullscreen: Windows.fullscreenOn(screen)
	readonly property bool screenOk: Ui.testScreen === "" || (screen && screen.name === Ui.testScreen)

	visible: (wantSnow || wantLights) && !fullscreen && screenOk

	WlrLayershell.layer: WlrLayer.Bottom
	WlrLayershell.namespace: "qs-snow"
	WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
	exclusionMode: ExclusionMode.Ignore
	color: "transparent"
	mask: Region {}

	anchors { top: true; bottom: true; left: true; right: true }

	// Soft white dot, generated inline (radial gradient SVG).
	readonly property url flake: "data:image/svg+xml;utf8,"
		+ "<svg xmlns='http://www.w3.org/2000/svg' width='32' height='32'>"
		+ "<defs><radialGradient id='g'><stop offset='0' stop-color='white' stop-opacity='1'/>"
		+ "<stop offset='0.45' stop-color='white' stop-opacity='0.7'/>"
		+ "<stop offset='1' stop-color='white' stop-opacity='0'/></radialGradient></defs>"
		+ "<circle cx='16' cy='16' r='16' fill='url(#g)'/></svg>"

	// ---- Snow ----
	ParticleSystem {
		id: sys
		running: root.visible && root.wantSnow
		paused: !running
	}

	Repeater {
		model: [
			{ g: "far",  rate: 28, vy: 60,  vv: 10, size: 3, sv: 1, alpha: 0.6 },
			{ g: "mid",  rate: 16, vy: 95,  vv: 12, size: 4, sv: 2, alpha: 0.8 },
			{ g: "near", rate: 8,  vy: 140, vv: 15, size: 5, sv: 2, alpha: 0.95 }
		]
		delegate: Item {
			required property var modelData
			Emitter {
				system: sys
				group: modelData.g
				enabled: root.wantSnow
				x: 0
				y: -20
				width: root.width
				height: 1
				emitRate: modelData.rate * root.density
				lifeSpan: (root.height + 40) / (modelData.vy - modelData.vv) * 1000
				size: modelData.size
				sizeVariation: modelData.sv
				velocity: AngleDirection { angle: 90; angleVariation: 12; magnitude: modelData.vy; magnitudeVariation: modelData.vv }
			}
			Wander {
				system: sys
				groups: [modelData.g]
				anchors.fill: parent
				xVariance: 30 + modelData.vy / 3
				pace: 100
			}
			ImageParticle {
				system: sys
				groups: [modelData.g]
				source: root.flake
				alpha: 0
				opacity: modelData.alpha
			}
		}
	}

	// ---- Fairy lights: one string of scalloped swags ----
	readonly property var bulbColors: [Theme.error, Theme.ok, Theme.primary, Theme.warn, Theme.fg]
	readonly property real wireTop: Theme.barHeight + Theme.gap
	readonly property int swagCount: Math.max(1, Math.round(width / 240))
	readonly property real swagW: width / swagCount
	readonly property real sag: 24
	readonly property int perSwag: Math.max(1, Math.round(swagW / 34))

	// Wire height at x: a parabolic swag between hook points.
	function wireY(x) {
		var t = (x % swagW) / swagW;
		return wireTop + sag * 4 * t * (1 - t);
	}

	Item {
		id: lights
		visible: root.wantLights
		anchors.fill: parent

		Canvas {
			anchors.fill: parent
			renderTarget: Canvas.Image
			// Colour is read at paint time; repaint when it or the size changes.
			readonly property color wireCol: Theme.alpha(Theme.bg, 0.8)
			onWireColChanged: requestPaint()
			onWidthChanged: requestPaint()
			onHeightChanged: requestPaint()
			Component.onCompleted: requestPaint()
			onPaint: {
				var c = getContext("2d");
				c.reset();
				c.strokeStyle = wireCol;
				c.lineWidth = 1.5;
				var step = 6;
				for (var k = 0; k < root.swagCount; k++) {
					c.beginPath();
					for (var x = 0; x <= root.swagW + 0.1; x += step) {
						var px = k * root.swagW + x;
						var py = root.wireTop + root.sag * 4 * (x / root.swagW) * (1 - x / root.swagW);
						if (x === 0) c.moveTo(px, py); else c.lineTo(px, py);
					}
					c.stroke();
				}
			}
		}

		// Five phase groups; only each group's container animates.
		Repeater {
			model: [1700, 2300, 2900, 3400, 4100]
			delegate: Item {
				id: grp
				required property int index
				required property int modelData
				readonly property int total: root.swagCount * root.perSwag
				anchors.fill: parent
				layer.enabled: false

				SequentialAnimation on opacity {
					running: root.visible && root.wantLights && root.twinkle
					loops: Animation.Infinite
					NumberAnimation { to: 0.45; duration: grp.modelData; easing.type: Easing.InOutSine }
					NumberAnimation { to: 1.0; duration: grp.modelData; easing.type: Easing.InOutSine }
				}

				Repeater {
					model: Math.max(0, Math.ceil((grp.total - grp.index) / 5))
					delegate: Item {
						id: bulb
						required property int index
						readonly property int n: grp.index + index * 5
						readonly property int sw: Math.floor(n / root.perSwag)
						readonly property int k: n % root.perSwag
						readonly property real bx: sw * root.swagW + (k + 0.5) * root.swagW / root.perSwag
						readonly property color col: root.bulbColors[(n + Math.floor(n / 5)) % root.bulbColors.length]
						x: bx
						y: root.wireY(bx)

						Rectangle {
							anchors.horizontalCenter: parent.horizontalCenter
							y: -2
							width: 12; height: 18
							radius: 6
							color: Theme.alpha(bulb.col, 0.2)
						}
						Rectangle {
							anchors.horizontalCenter: parent.horizontalCenter
							y: 1
							width: 5; height: 8
							radius: 2
							color: bulb.col
						}
					}
				}
			}
		}
	}
}
