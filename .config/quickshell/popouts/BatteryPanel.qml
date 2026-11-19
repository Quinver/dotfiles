import QtQuick
import Quickshell.Services.UPower
import qs.config
import qs.services
import qs.widgets

// Battery details, power profile and the shell's battery saver. State lives in Power.
Column {
	id: root
	width: Theme.popoutWidth
	spacing: Theme.spacing

	component StatRow: Item {
		property string label: ""
		property string value: ""
		width: root.width
		height: 18
		Txt { text: parent.label; dim: true; anchors.verticalCenter: parent.verticalCenter }
		Txt { text: parent.value; mono: true; size: Theme.fontSmall; anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter }
	}

	Txt {
		visible: !Power.available
		width: parent.width
		horizontalAlignment: Text.AlignHCenter
		muted: true
		text: "No battery found"
	}

	// ---- header ----
	Row {
		visible: Power.available
		spacing: Theme.pad
		Icon {
			glyph: Power.glyph
			size: Theme.fontHuge
			color: Power.critical ? Theme.error : Power.low ? Theme.warn : Power.charging ? Theme.ok : Theme.primary
			anchors.verticalCenter: parent.verticalCenter
		}
		Column {
			anchors.verticalCenter: parent.verticalCenter
			Txt { text: Power.percent + "%"; size: Theme.fontLarge; bold: true; mono: true }
			Txt { text: Power.status; dim: true; size: Theme.fontSmall }
		}
	}

	Meter {
		visible: Power.available
		width: parent.width
		value: Power.level
		fill: Power.critical ? Theme.error : Power.low ? Theme.warn : Power.charging ? Theme.ok : Theme.primary
	}

	Column {
		visible: Power.available
		width: parent.width
		spacing: 2
		StatRow { label: Power.charging ? "Charge rate" : "Power draw"; value: Power.rate > 0.05 ? Power.rate.toFixed(1) + " W" : "–" }
		StatRow { label: "Energy"; value: Power.energy.toFixed(1) + " / " + Power.energyFull.toFixed(1) + " Wh" }
		StatRow { visible: Power.health >= 0; label: "Health"; value: Math.round(Power.health * 100) + "%" }
		StatRow { visible: Power.dgpu !== "" || Power.dgpuHealth === "nomod"; label: "NVIDIA GPU"; value: Power.dgpuHealth === "nomod" ? "driver not loaded" : Power.dgpuHealth === "mismatch" ? "reboot needed" : Power.dgpu === "suspended" ? "asleep" : Power.dgpuHealth === "d3" ? "awake (can't sleep)" : "awake" }
	}

	// ---- power profile ----
	Sep { width: parent.width }
	Header { width: parent.width; title: "Power profile" }
	Row {
		width: parent.width
		spacing: Theme.spacing
		Repeater {
			model: [
				{ p: PowerProfile.PowerSaver, label: "Saver", icon: Icons.leaf },
				{ p: PowerProfile.Balanced, label: "Balanced", icon: Icons.power },
				{ p: PowerProfile.Performance, label: "Performance", icon: Icons.bolt }
			]
			Btn {
				required property var modelData
				visible: modelData.p !== PowerProfile.Performance || Power.hasPerformance
				width: (root.width - Theme.spacing * 2) / 3
				icon: modelData.icon
				text: modelData.label
				checked: Power.profile === modelData.p
				onClicked: Power.setProfile(modelData.p)
			}
		}
	}

	// ---- battery saver ----
	Sep { width: parent.width }
	Header {
		width: parent.width
		title: "Battery saver"
		Txt { text: Power.saving ? "Active" : "Idle"; size: Theme.fontSmall; color: Power.saving ? Theme.ok : Theme.fgMuted; anchors.verticalCenter: parent.verticalCenter }
		Toggle { anchors.verticalCenter: parent.verticalCenter; checked: Power.saverEnabled; onToggled: v => Power.setSaverEnabled(v) }
	}
	Txt {
		width: parent.width
		wrapMode: Text.WordWrap
		size: Theme.fontSmall
		muted: true
		text: "While unplugged: screen drops to 60 Hz and dims to " + Math.round(Power.dimTo * 100) + "%, Hyprland blur, shadows and animations turn off, wallpaper rotation pauses and background polling slows down. Below " + Math.round(Power.autoSaverAt * 100) + "% the Saver profile switches on until you plug in."
	}
}
