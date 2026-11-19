import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.config
import qs.services
import qs.widgets

// Models overlay (Ui.overlay === "models"): every local AI model/service from `llm.sh list`
// with start/stop, logs (terminal) and a VRAM meter. Header buttons run the assistant profile
// or stop everything. A model whose port is held by another running model cannot be started
// (the reason is shown instead). Keys: Up/Down/W/S/J/K move, Enter or Space start/stop,
// L logs, A assistant on, Shift+O all off, Esc/Q close. Data comes from services/Llm.qml,
// which polls faster while this overlay holds a watcher.
LazyLoader {
	active: Ui.overlay === "models"

	PanelWindow {
		id: win
		screen: Ui.overlayScreen
		WlrLayershell.layer: WlrLayer.Overlay
		WlrLayershell.namespace: "qs-models"
		WlrLayershell.keyboardFocus: Ui.testMode ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive
		exclusionMode: ExclusionMode.Ignore
		anchors { top: true; bottom: true; left: true; right: true }
		color: Qt.rgba(0, 0, 0, 0.35)

		readonly property int wName: 130
		readonly property int wPort: 70
		readonly property int wStatus: 130
		readonly property int wBtn: 84
		readonly property int stripW: wBtn * 2 + Theme.spacing

		property int sel: 0
		property point lastHover: Qt.point(-10, -10)
		readonly property var rows: Llm.models
		readonly property var cur: sel >= 0 && sel < rows.length ? rows[sel] : null
		readonly property real vramFrac: Llm.vramTotal > 0 ? Llm.vramUsed / Llm.vramTotal : 0

		Component.onCompleted: { Llm.watchers++; Llm.refreshModels(); focusKeys(); }
		Component.onDestruction: Llm.watchers--
		onVisibleChanged: if (visible) focusKeys()
		onWindowConnected: focusKeys()
		function focusKeys() { keys.forceActiveFocus(); }

		function select(i) { if (i >= 0 && i < rows.length) { sel = i; list.positionViewAtIndex(i, ListView.Contain); } }
		function move(d) { select(Math.max(0, Math.min(rows.length - 1, sel + d))); }
		function gib(b) { return (b / 1073741824).toFixed(1); }
		function toggle(m) {
			if (!m) return;
			if (m.running) Llm.modelDown(m.name); else Llm.modelUp(m.name);
		}
		function statusOf(m) {
			var b = Llm.modelBusy[m.name];
			return b ? b + "…" : m.running ? "running" : "stopped";
		}

		MouseArea { anchors.fill: parent; onClicked: Ui.close() }

		Box {
			panel: true
			width: Math.min(960, win.width - Theme.gap * 2)
			height: Math.min(640, win.height * 0.8)
			anchors.centerIn: parent

			MouseArea { anchors.fill: parent }

			Item {
				id: keys
				anchors.fill: parent
				focus: true
				Keys.onPressed: function (ev) {
					var k = ev.key, shift = ev.modifiers & Qt.ShiftModifier;
					if (k === Qt.Key_Escape || k === Qt.Key_Q) Ui.close();
					else if (k === Qt.Key_Up || k === Qt.Key_K || k === Qt.Key_W) win.move(-1);
					else if (k === Qt.Key_Down || k === Qt.Key_J || k === Qt.Key_S) win.move(1);
					else if (k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space) win.toggle(win.cur);
					else if (k === Qt.Key_L) { if (win.cur) Llm.openModelLogs(win.cur.name); }
					else if (k === Qt.Key_A && !shift) Llm.assistantOn();
					else if (k === Qt.Key_O && shift) Llm.assistantOff();
					else return;
					ev.accepted = true;
				}
			}

			Column {
				x: Theme.pad
				y: Theme.pad
				width: parent.width - Theme.pad * 2
				height: parent.height - Theme.pad * 2
				spacing: Theme.spacing

				// ---- header: VRAM + profile buttons ----
				Header { width: parent.width; title: "Models" }
				Row {
					width: parent.width
					spacing: Theme.pad
					Column {
						width: parent.width - btns.width - Theme.pad
						anchors.verticalCenter: parent.verticalCenter
						spacing: 4
						Row {
							width: parent.width
							Txt { width: parent.width / 2; text: "GPU memory"; dim: true; size: Theme.fontSmall }
							Txt {
								width: parent.width / 2
								horizontalAlignment: Text.AlignRight
								mono: true
								size: Theme.fontSmall
								text: Llm.vramTotal > 0 ? win.gib(Llm.vramUsed) + " / " + win.gib(Llm.vramTotal) + " GiB" : "unknown"
							}
						}
						Meter { width: parent.width; value: win.vramFrac }
					}
					Row {
						id: btns
						spacing: Theme.spacing
						anchors.verticalCenter: parent.verticalCenter
						Btn {
							enabled: !Llm.busy && Llm.assistantState !== "up" && Llm.assistantState !== "starting"
							icon: Icons.play
							text: "Assistant on"
							accent: Llm.assistantState === "off" && !Llm.busy
							onClicked: { Llm.assistantOn(); win.focusKeys(); }
						}
						Btn {
							enabled: !Llm.busy && (Llm.anyRunning || Llm.models.some(m => m.running))
							icon: Icons.stop
							text: "All off"
							onClicked: { Llm.assistantOff(); win.focusKeys(); }
						}
					}
				}
				Txt {
					visible: Llm.busy || Llm.lastMessage !== ""
					width: parent.width
					text: Llm.busy ? "Assistant " + Llm.busyWhat + "…" : Llm.lastMessage
					muted: true
					size: Theme.fontSmall
				}
				Txt { visible: Llm.modelError !== ""; width: parent.width; text: Llm.modelError; color: Theme.error; size: Theme.fontSmall; elide: Text.ElideRight }

				// ---- column header ----
				Item {
					id: head
					width: parent.width
					height: Theme.rowHeight - 8
					visible: win.rows.length > 0
					readonly property int x0: Theme.pad + 8 + Theme.pad
					Txt { x: head.x0; width: win.wName; height: head.height; text: "Model"; size: Theme.fontSmall; muted: true }
					Txt { x: head.x0 + win.wName; width: win.wPort; height: head.height; text: "Port"; size: Theme.fontSmall; muted: true }
					Txt { x: head.x0 + win.wName + win.wPort; width: win.wStatus; height: head.height; text: "Status"; size: Theme.fontSmall; muted: true }
					Txt { x: head.x0 + win.wName + win.wPort + win.wStatus; height: head.height; text: "Notes"; size: Theme.fontSmall; muted: true }
				}
				Sep { width: parent.width }

				// ---- list ----
				Item {
					width: parent.width
					height: parent.height - y - hint.height - Theme.spacing

					Txt {
						anchors.centerIn: parent
						visible: win.rows.length === 0
						muted: true
						text: Llm.assistantAvailable ? "Loading…" : "llm.sh not found"
					}

					ListView {
						id: list
						anchors.fill: parent
						visible: win.rows.length > 0
						clip: true
						model: win.rows
						boundsBehavior: Flickable.StopAtBounds
						spacing: 2

						delegate: Item {
							id: row
							required property var modelData
							required property int index
							readonly property var m: modelData
							readonly property bool selected: win.sel === index
							readonly property bool strong: selected || hh.hovered
							readonly property string busy: Llm.modelBusy[m.name] || ""
							readonly property string block: m.running ? "" : Llm.startBlock(m.name)
							width: ListView.view.width
							height: Theme.rowHeight

							Rectangle {
								anchors.fill: parent
								radius: Theme.roundingSmall
								color: row.selected ? Theme.surfaceTop : hh.hovered ? Theme.surfaceHi : "transparent"
								border.width: row.selected ? Math.max(Theme.border, 1) : 0
								border.color: Theme.primary
								Behavior on color { ColorAnimation { duration: Theme.animFast } }
							}
							Rectangle {
								x: Theme.pad
								anchors.verticalCenter: parent.verticalCenter
								width: 8; height: 8
								color: row.busy ? Theme.warn : row.m.running ? Theme.ok : Theme.fgMuted
							}
							Txt {
								x: head.x0; width: win.wName - Theme.pad; height: parent.height
								text: row.m.name
								bold: row.m.running
								color: row.selected ? Theme.primary : Theme.fg
							}
							Txt { x: head.x0 + win.wName; width: win.wPort; height: parent.height; text: ":" + row.m.port; mono: true; size: Theme.fontSmall; dim: true }
							Txt {
								x: head.x0 + win.wName + win.wPort; width: win.wStatus - Theme.pad; height: parent.height
								text: win.statusOf(row.m)
								mono: true; size: Theme.fontSmall
								color: row.busy ? Theme.warn : row.m.running ? Theme.ok : Theme.fgDim
							}
							Txt {
								x: head.x0 + win.wName + win.wPort + win.wStatus
								width: strip.x - x - Theme.pad
								height: parent.height
								elide: Text.ElideRight
								size: Theme.fontSmall
								// a blocked Start explains itself here, in the error colour
								text: row.block !== "" && !row.busy ? row.block : row.m.note
								color: row.block !== "" && !row.busy ? Theme.warn : Theme.fgMuted
							}

							Row {
								id: strip
								width: win.stripW
								anchors { right: parent.right; rightMargin: Theme.spacing; verticalCenter: parent.verticalCenter }
								spacing: Theme.spacing
								opacity: row.strong ? 1 : 0.5
								Behavior on opacity { NumberAnimation { duration: Theme.animFast } }

								Btn {
									width: win.wBtn
									icon: Icons.listView
									text: "Logs"
									flat: true
									onClicked: { win.select(row.index); Llm.openModelLogs(row.m.name); }
								}
								Btn {
									width: win.wBtn
									enabled: !row.busy && (row.m.running || row.block === "")
									icon: row.m.running ? Icons.stop : Icons.play
									text: row.busy ? row.busy : row.m.running ? "Stop" : "Start"
									accent: !row.m.running && row.block === "" && !row.busy
									onClicked: { win.select(row.index); win.toggle(row.m); win.focusKeys(); }
								}
							}

							HoverHandler {
								id: hh
								onPointChanged: {
									var g = row.mapToItem(null, point.position.x, point.position.y);
									if (Math.abs(g.x - win.lastHover.x) + Math.abs(g.y - win.lastHover.y) < 3) return;
									win.lastHover = Qt.point(g.x, g.y);
									win.select(row.index);
								}
							}
							TapHandler {
								gesturePolicy: TapHandler.DragThreshold
								onTapped: { win.select(row.index); win.focusKeys(); }
							}
						}
					}
				}

				Txt {
					id: hint
					width: parent.width
					height: implicitHeight
					text: "Up/Down move   Enter or Space start/stop   L logs   A assistant on   Shift+O all off   Esc close"
					size: Theme.fontSmall
					muted: true
					horizontalAlignment: Text.AlignHCenter
				}
			}
		}
	}
}
