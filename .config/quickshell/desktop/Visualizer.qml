import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.config
import qs.services
import qs.widgets

// Desktop audio spectrum: a wide, low strip along the bottom edge on the
// Bottom layer. Fades out when silent; takes no input (empty mask).
// Options: desktopVisualizer (true), desktopVisualizerBars (56),
// desktopVisualizerHeight (0.14 of screen height), desktopVisualizerMirror (false).
PanelWindow {
	id: root

	required property var modelData
	screen: modelData

	readonly property string onlyScreen: Settings.opt("desktopScreen", "")

	visible: Settings.opt("desktopVisualizer", true) && Cava.available && !Windows.fullscreenOn(screen)
		&& (onlyScreen === "" || (screen && screen.name === onlyScreen))

	WlrLayershell.layer: WlrLayer.Bottom
	WlrLayershell.namespace: "qs-desktop-visualizer"
	WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
	exclusionMode: ExclusionMode.Ignore
	color: "transparent"
	mask: Region {}

	anchors.bottom: true
	margins.bottom: Theme.gap * 2
	implicitWidth: Math.round((screen ? screen.width : 1920) * 0.6)
	implicitHeight: Math.round((screen ? screen.height : 1080) * Settings.opt("desktopVisualizerHeight", 0.14))

	Spectrum {
		visible: root.visible
		anchors.fill: parent
		barCount: Settings.opt("desktopVisualizerBars", 56)
		barColor: Theme.alpha(Theme.primary, 0.55)
		spacing: Math.max(2, Math.round(Theme.spacing / 2))
		mirror: Settings.opt("desktopVisualizerMirror", false)
		minBar: 2
		opacity: Cava.silent ? 0 : 1
		Behavior on opacity { NumberAnimation { duration: Theme.animSlow } }
	}
}
