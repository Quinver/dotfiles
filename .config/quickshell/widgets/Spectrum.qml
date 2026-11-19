import QtQuick
import qs.config
import qs.services

// Audio spectrum bars from Cava.values (square bars, short height smoothing).
// `barCount` bars are averaged from the available bins; `mirror` grows bars
// from the vertical centre. Counts as a Cava user while visible.
Item {
	id: root

	property int barCount: 12
	property color barColor: Theme.primary
	property real spacing: 2
	property bool mirror: false
	property real minBar: 1

	readonly property var levels: {
		var src = Cava.values, n = src.length, bc = Math.min(barCount, n), out = new Array(bc);
		for (var i = 0; i < bc; i++) {
			var a = Math.floor(i * n / bc), b = Math.max(a + 1, Math.floor((i + 1) * n / bc)), s = 0;
			for (var j = a; j < b; j++) s += src[j];
			out[i] = s / (b - a);
		}
		return out;
	}

	onVisibleChanged: { if (visible) Cava.users++; else Cava.users--; }
	Component.onCompleted: if (visible) Cava.users++
	Component.onDestruction: if (visible) Cava.users--

	Repeater {
		model: root.levels.length
		Rectangle {
			required property int index
			readonly property real h: Math.max(root.minBar, (root.levels[index] || 0) * root.height)
			width: Math.max(1, (root.width - (root.levels.length - 1) * root.spacing) / root.levels.length)
			x: index * (width + root.spacing)
			height: h
			y: root.mirror ? (root.height - h) / 2 : root.height - h
			color: root.barColor
			Behavior on height { NumberAnimation { duration: 70 } }
			Behavior on y { NumberAnimation { duration: 70 } }
		}
	}
}
