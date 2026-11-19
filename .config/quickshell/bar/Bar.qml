import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.config
import qs.services

// The bar: one per monitor. Which modules appear, and in what order, comes
// from the barLeft / barCenter / barRight options in settings.json. Every
// name maps to bar/<Name>Module.qml (or bar/<Name>.qml).
PanelWindow {
	id: bar

	required property var modelData
	screen: modelData

	WlrLayershell.namespace: "qs-bar"
	anchors { top: true; left: true; right: true }
	implicitHeight: Theme.barHeight
	exclusiveZone: Theme.barHeight
	color: "transparent"

	Component.onCompleted: Ui.registerBar(bar)
	Component.onDestruction: Ui.unregisterBar(bar)

	Rectangle {
		anchors.fill: parent
		color: Theme.alpha(Theme.bg, Theme.barOpacity)
	}
	Rectangle {
		anchors.bottom: parent.bottom
		width: parent.width
		height: Theme.border
		color: Theme.outlineDim
	}

	// Each side may use at most half the bar minus half the centre block and a
	// gap, so nothing ever slides under the clock. Modules that declare a
	// `room` property (e.g. Media) get the width left for them and shrink to
	// fit; anything still too wide is clipped at the edge facing the centre.
	readonly property real sideRoom: Math.max(0, width / 2 - centerRow.width / 2 - Theme.spacing * 2)

	component Slot: Loader {
		required property string modelData
		property Item rowItem: parent
		// This slot's budget: side room minus what its row-mates use.
		// Summed from the siblings only, never from our own width, so a module
		// that resizes to fit its room cannot feed back into it.
		readonly property real room: {
			if (!rowItem || rowItem === centerRow) return Infinity;
			let used = 0;
			for (const c of rowItem.children)
				if (c !== this && c.visible) used += c.width;
			return Math.max(0, bar.sideRoom - used);
		}
		anchors.verticalCenter: parent ? parent.verticalCenter : undefined
		Component.onCompleted: setSource(Qt.resolvedUrl(modelData + "Module.qml"), { screen: bar.screen })
		onLoaded: if (item && "room" in item) item.room = Qt.binding(() => room)
		onStatusChanged: if (status === Loader.Error) console.warn("bar: module failed to load:", modelData)
	}

	Item {
		anchors.left: parent.left
		height: parent.height
		width: Math.min(leftRow.implicitWidth, bar.sideRoom)
		clip: true
		Row {
			id: leftRow
			anchors.left: parent.left
			anchors.verticalCenter: parent.verticalCenter
			height: parent.height
			Repeater { model: Settings.opt("barLeft", []); Slot {} }
		}
	}

	Row {
		id: centerRow
		anchors.horizontalCenter: parent.horizontalCenter
		anchors.verticalCenter: parent.verticalCenter
		height: parent.height
		Repeater { model: Settings.opt("barCenter", []); Slot {} }
	}

	Item {
		anchors.right: parent.right
		height: parent.height
		width: Math.min(rightRow.implicitWidth, bar.sideRoom)
		clip: true
		Row {
			id: rightRow
			anchors.right: parent.right
			anchors.verticalCenter: parent.verticalCenter
			height: parent.height
			Repeater { model: Settings.opt("barRight", []); Slot {} }
		}
	}
}
