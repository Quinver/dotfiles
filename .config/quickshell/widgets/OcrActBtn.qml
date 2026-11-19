import QtQuick
import qs.config
import qs.widgets

// Small icon button used in the OCR popup header.
Item {
	id: btn
	property string glyph: ""
	property bool active: false
	signal clicked()
	width: Theme.rowHeight - 8
	height: width
	Rectangle {
		anchors.fill: parent
		radius: Theme.roundingSmall
		color: bm.containsMouse ? Theme.surfaceTop : btn.active ? Theme.surfaceHi : "transparent"
		Behavior on color { ColorAnimation { duration: Theme.animFast } }
	}
	Icon {
		anchors.centerIn: parent
		glyph: btn.glyph
		color: btn.active ? Theme.primary : bm.containsMouse ? Theme.fg : Theme.fgDim
	}
	MouseArea {
		id: bm
		anchors.fill: parent
		hoverEnabled: true
		cursorShape: Qt.PointingHandCursor
		onClicked: btn.clicked()
	}
}
