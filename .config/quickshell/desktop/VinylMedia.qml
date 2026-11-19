import QtQuick
import QtQuick.Effects
import qs.config
import qs.services
import qs.widgets

// Vinyl style for the desktop media widget (opt desktopMediaStyle: "vinyl"):
// a grooved black disc with the album art as round label, spinning while
// playing, beside title/artist, a thin progress line and transport buttons.
Item {
	id: root

	readonly property int disc: Theme.rowHeight * 6
	readonly property bool active: Media.player !== null && Media.title !== ""

	implicitWidth: row.implicitWidth + Theme.pad * 2
	implicitHeight: row.implicitHeight + Theme.pad * 2

	function fmt(s) {
		var t = Math.max(0, Math.floor(s));
		return Math.floor(t / 60) + ":" + (t % 60 < 10 ? "0" : "") + (t % 60);
	}

	Txt {
		visible: !root.active
		x: Theme.pad
		y: Theme.pad
		text: "Nothing playing"
		dim: true
	}

	Row {
		id: row
		visible: root.active
		x: Theme.pad
		y: Theme.pad
		spacing: Theme.pad * 2

		Item {
			id: vinyl
			width: root.disc
			height: root.disc
			anchors.verticalCenter: parent.verticalCenter

			RotationAnimator on rotation {
				from: 0
				to: 360
				duration: 12000
				loops: Animation.Infinite
				running: Media.playing && vinyl.visible && root.visible
			}

			Rectangle {
				anchors.fill: parent
				radius: width / 2
				color: "#0b0b0b"
			}
			Repeater {
				model: 9
				Rectangle {
					required property int index
					readonly property real f: 0.96 - index * 0.055
					anchors.centerIn: parent
					width: root.disc * f
					height: width
					radius: width / 2
					color: "transparent"
					border.width: 1
					border.color: Qt.rgba(1, 1, 1, index % 3 === 0 ? 0.09 : 0.04)
				}
			}

			Rectangle {
				id: labelMask
				anchors.centerIn: parent
				width: root.disc * 0.4
				height: width
				radius: width / 2
				visible: false
				layer.enabled: true
			}
			Rectangle {
				anchors.centerIn: parent
				width: labelMask.width
				height: width
				radius: width / 2
				color: Theme.primaryDim
			}
			Image {
				anchors.centerIn: parent
				width: labelMask.width
				height: width
				source: Media.artUrl
				fillMode: Image.PreserveAspectCrop
				asynchronous: true
				layer.enabled: true
				layer.effect: MultiEffect {
					maskEnabled: true
					maskSource: labelMask
				}
			}
			Rectangle {   // spindle hole
				anchors.centerIn: parent
				width: Math.max(4, root.disc * 0.04)
				height: width
				radius: width / 2
				color: "#0b0b0b"
			}
		}

		Column {
			width: Theme.fontSize * 16
			spacing: Theme.spacing
			anchors.verticalCenter: parent.verticalCenter

			Txt { width: parent.width; text: Media.title; bold: true; size: Theme.fontHuge }
			Txt { width: parent.width; text: Media.artist; dim: true; size: Theme.fontLarge }
			Item {
				width: parent.width
				height: Theme.fontSize * 2
				Rectangle {
					id: track
					width: parent.width
					height: 2
					y: 2
					color: Theme.outlineDim
					Rectangle {
						height: parent.height
						color: Theme.primary
						width: Media.length > 0 ? parent.width * Math.min(1, Media.position / Media.length) : 0
					}
				}
				Txt {
					y: 6
					text: root.fmt(Media.position) + " / " + root.fmt(Media.length)
					dim: true
					size: Theme.fontSmall
				}
			}
			Row {
				spacing: Theme.spacing
				Btn { flat: true; icon: Icons.previous; onClicked: Media.previous() }
				Btn { accent: true; icon: Media.playing ? Icons.pause : Icons.play; onClicked: Media.toggle() }
				Btn { flat: true; icon: Icons.next; onClicked: Media.next() }
			}
		}
	}
}
