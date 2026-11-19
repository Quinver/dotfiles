import QtQuick
import qs.config
import qs.services
import qs.widgets

// Compact audio spectrum. Collapses to zero width when there is no sound or
// no cava. Click opens the media popout. Option: visualizerBarCount (12).
BarButton {
	id: root
	property var screen

	readonly property bool shown: Cava.available && !Cava.silent

	popout: "media"
	hoverable: shown
	implicitWidth: shown ? Math.round(Theme.barHeight * 1.6) + hpad * 2 : 0
	Behavior on implicitWidth { NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic } }
	clip: true

	Spectrum {
		visible: !Windows.fullscreenOn(root.screen)   // no cava user while a fullscreen window covers the bar
		width: Math.round(Theme.barHeight * 1.6)
		height: Theme.barHeight - Theme.pad * 2
		barCount: Settings.opt("visualizerBarCount", 12)
		spacing: Math.max(1, Math.round(Theme.spacing / 2))
		minBar: 1
		opacity: root.shown ? 1 : 0
		Behavior on opacity { NumberAnimation { duration: Theme.animFast } }
	}
}
