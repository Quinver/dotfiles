import QtQuick
import qs.config
import qs.services
import qs.widgets

// Companion status in the bar: icon + state glyph; hovering shows the state line.
// Left click shows/hides the overlay, middle click toggles the mic, right click starts a new chat.
BarButton {
	id: root
	property var screen

	readonly property bool off: !Companion.connected || Companion.state === "muted" || Companion.held
	icon: Icons.robot
	color: !Companion.connected ? Theme.fgMuted : Companion.state === "error" ? Theme.error : Companion.overlayHidden ? Theme.fgDim : Theme.fg
	iconColor: Companion.state === "hearing" || Companion.state === "speaking" ? Theme.primary : color

	Icon {
		anchors.verticalCenter: parent.verticalCenter
		size: Theme.fontSmall
		glyph: !Companion.connected ? Icons.ban : Companion.held || Companion.state === "muted" ? Icons.micOff : Companion.state === "error" ? Icons.warning : Icons.mic
		color: root.off ? Theme.fgMuted : Companion.state === "hearing" ? Theme.primary : Theme.fgDim
	}
	Txt {
		anchors.verticalCenter: parent.verticalCenter
		size: Theme.fontSmall
		dim: true
		text: Companion.stateLine
		visible: width > 0
		width: root.hovered ? implicitWidth : 0
		opacity: root.hovered ? 1 : 0
		clip: true
		Behavior on width { NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic } }
		Behavior on opacity { NumberAnimation { duration: Theme.animFast } }
	}

	onClicked: Companion.run("toggle")
	onMiddleClicked: Companion.listen("toggle")
	onRightClicked: Companion.newChat()
}
