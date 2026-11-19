import QtQuick
import qs.config
import qs.services
import qs.widgets

// Now-playing item: icon + "Title - Artist". Middle = play/pause,
// scroll = next/previous (debounced), right = next.
BarButton {
	id: root
	property var screen
	// Width the bar can spare for this module (set by Bar.qml so the clock
	// never gets covered). Icon + spacing + padding come off it for the text.
	property real room: Infinity
	readonly property real textRoom: Math.min(Settings.opt("mediaMaxWidth", 220),
		room - hpad * 2 - (Theme.fontSize + 6))

	visible: Media.player !== null && textRoom >= 40
	popout: "media"
	icon: Media.isSpotifyActive ? Icons.spotify : Icons.music
	text: metrics.elidedText
	color: Media.playing ? Theme.primary : Theme.fgDim

	onMiddleClicked: Media.toggle()
	onRightClicked: Media.next()
	onScrolled: delta => {
		if (wheelLock.running) return;
		wheelLock.start();
		if (delta > 0) Media.previous(); else Media.next();
	}
	Timer { id: wheelLock; interval: 450 }

	// BarButton's label does not elide, so elide the string itself.
	// Max width: option "mediaMaxWidth" (px, default 220).
	TextMetrics {
		id: metrics
		font.family: Theme.font
		font.pixelSize: Theme.fontSize
		elide: Text.ElideRight
		elideWidth: Math.max(40, root.textRoom)
		text: Media.artist !== "" ? Media.title + " \u2014 " + Media.artist : Media.title
	}
}
