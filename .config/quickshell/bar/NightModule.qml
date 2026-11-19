import QtQuick
import qs.config
import qs.services
import qs.widgets

// Night light indicator, only visible while the tint is active.
// Click toggles it off, right or middle click cycles off / on / auto.
BarButton {
	property var screen

	visible: NightLight.active
	width: visible ? implicitWidth : 0
	icon: Icons.moon
	iconColor: Theme.warn
	onClicked: NightLight.toggle()
	onRightClicked: NightLight.cycle()
	onMiddleClicked: NightLight.cycle()
}
