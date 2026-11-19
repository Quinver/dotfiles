import QtQuick
import qs.config
import qs.services
import qs.widgets

// Battery level; a leaf shows while battery saver is active. Click opens the panel,
// middle click toggles battery saver. Hidden on machines without a laptop battery.
BarButton {
	property var screen
	visible: Power.available
	width: visible ? implicitWidth : 0
	popout: "battery"
	icon: Power.glyph
	text: Power.percent + "%"
	color: Power.critical ? Theme.error : Power.low ? Theme.warn : Theme.fg
	iconColor: Power.charging ? Theme.ok : color
	onMiddleClicked: Power.setSaverEnabled(!Power.saverEnabled)

	Icon {
		visible: Power.saving
		glyph: Icons.leaf
		size: Theme.fontSmall
		color: Theme.ok
		anchors.verticalCenter: parent.verticalCenter
	}
}
