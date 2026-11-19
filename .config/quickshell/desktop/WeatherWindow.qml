import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.config
import qs.services

// Desktop weather window: like DesktopWidgets (Bottom layer, sized to content,
// click-through elsewhere) but anchored by its own opts desktopWeatherPosition
// (default "bottom-right"); shown only when desktopWeather is true.
PanelWindow {
	id: root

	required property var modelData
	screen: modelData

	readonly property string position: Settings.opt("desktopWeatherPosition", "bottom-right")
	readonly property string onlyScreen: Settings.opt("desktopScreen", "")
	readonly property bool top: position.indexOf("top") === 0
	readonly property bool center: position.indexOf("center") === 0
	readonly property bool right: position.indexOf("right") >= 0
	readonly property int edge: Theme.gap * 8

	visible: Settings.opt("desktopWeather", false) && (onlyScreen === "" || (screen && screen.name === onlyScreen))

	WlrLayershell.layer: WlrLayer.Bottom
	WlrLayershell.namespace: "qs-desktop"
	WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
	exclusionMode: ExclusionMode.Ignore
	color: "transparent"

	anchors { left: !root.right; right: root.right; top: root.top; bottom: !root.top && !root.center }
	margins {
		left: edge
		right: edge
		top: root.top ? edge + Theme.barHeight : 0
		bottom: root.top || root.center ? 0 : edge
	}

	implicitWidth: widget.implicitWidth
	implicitHeight: widget.implicitHeight

	WeatherWidget { id: widget }
}
