import QtQuick
import qs.config
import qs.services
import qs.widgets

// Desktop weather: big condition icon + thin temperature, condition text,
// location label and a row of +3 h forecast columns. Location comes from the
// weatherLat / weatherLon / weatherPlace settings; unset shows a placeholder.
Item {
	id: root

	readonly property string place: Settings.opt("weatherPlace", "")
	readonly property bool shown: Weather.configured && Weather.ready
	readonly property string note: !Weather.configured ? "Set weatherLat/weatherLon to show weather"
		: Weather.error && !Weather.ready ? "Weather unavailable" : "Loading weather..."

	implicitWidth: Math.max(content.implicitWidth, Theme.fontSize * 20) + Theme.pad * 2
	implicitHeight: content.implicitHeight + Theme.pad * 2

	onVisibleChanged: { if (visible) Weather.watchers++; else Weather.watchers--; }
	Component.onCompleted: if (visible) Weather.watchers++
	Component.onDestruction: if (visible) Weather.watchers--

	Rectangle {
		anchors.fill: parent
		visible: Settings.opt("desktopBackdrop", true)
		radius: Theme.rounding
		color: Theme.alpha(Theme.bg, 0.55)
	}

	Txt {
		visible: !root.shown
		x: Theme.pad
		y: Theme.pad
		text: root.note
		dim: true
	}

	Column {
		id: content
		visible: root.shown
		x: Theme.pad
		y: Theme.pad
		spacing: Theme.spacing

		Row {
			spacing: Theme.pad
			Icon { glyph: Weather.icon; size: Theme.fontSize * 5; color: Theme.primary; anchors.verticalCenter: parent.verticalCenter }
			Txt {
				text: Math.round(Weather.temp) + "°"
				size: Theme.fontSize * 6
				font.weight: Font.Thin
				anchors.verticalCenter: parent.verticalCenter
			}
		}

		Txt { text: Weather.desc; size: Theme.fontLarge }
		Txt { visible: root.place !== ""; text: root.place; dim: true; size: Theme.fontSmall }

		Row {
			spacing: Theme.pad * 2
			topPadding: Theme.spacing
			Repeater {
				model: Weather.forecast
				delegate: Column {
					required property var modelData
					spacing: Theme.spacing / 2
					Txt { anchors.horizontalCenter: parent.horizontalCenter; text: modelData.time; dim: true; size: Theme.fontSmall }
					Icon { anchors.horizontalCenter: parent.horizontalCenter; glyph: modelData.icon; size: Theme.fontSize * 2 }
					Txt { anchors.horizontalCenter: parent.horizontalCenter; text: Math.round(modelData.temp) + "°" }
				}
			}
		}
	}
}
