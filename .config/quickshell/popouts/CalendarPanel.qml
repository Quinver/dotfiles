import QtQuick
import Quickshell
import qs.config
import qs.services
import qs.widgets

// Big clock, full date and a Monday-first month grid with ISO week numbers.
Column {
	id: root
	width: Theme.popoutWidth
	spacing: Theme.spacing

	property int viewYear: Clock.date.getFullYear()
	property int viewMonth: Clock.date.getMonth()
	readonly property var weeks: monthGrid(viewYear, viewMonth)
	readonly property real cellW: (width - weekCol) / 7
	readonly property int weekCol: 28

	// 6 rows of { week, days: [{ d, m, y, inMonth }] }, Monday first.
	function monthGrid(year, month) {
		var first = new Date(year, month, 1);
		var lead = (first.getDay() + 6) % 7;
		var out = [];
		for (var r = 0; r < 6; r++) {
			var days = [];
			for (var c = 0; c < 7; c++) {
				var dt = new Date(year, month, 1 - lead + r * 7 + c);
				days.push({ d: dt.getDate(), m: dt.getMonth(), y: dt.getFullYear(), inMonth: dt.getMonth() === month });
			}
			var mid = days[3];
			out.push({ week: isoWeek(mid.y, mid.m, mid.d), days: days });
		}
		return out;
	}

	function isoWeek(y, m, d) {
		var dt = new Date(Date.UTC(y, m, d));
		var dow = (dt.getUTCDay() + 6) % 7;
		dt.setUTCDate(dt.getUTCDate() - dow + 3);
		var jan4 = new Date(Date.UTC(dt.getUTCFullYear(), 0, 4));
		return 1 + Math.round(((dt - jan4) / 86400000 - 3 + ((jan4.getUTCDay() + 6) % 7)) / 7);
	}

	property date selected: new Date(Clock.date.getFullYear(), Clock.date.getMonth(), Clock.date.getDate())
	readonly property bool cal: Calendar.enabled
	readonly property bool selIsToday: Calendar.key(selected) === Calendar.key(Clock.date)
	readonly property var dayEvents: Calendar.eventsOn(selected)
	// Whole popout stays under ~60% of the screen: the agenda scrolls in what is left.
	readonly property real agendaMax: Math.max(110, (Ui.screen ? Ui.screen.height : 1080) * 0.6 - agendaBox.y)

	function hm(sec) { return Qt.formatTime(new Date(sec * 1000), "HH:mm"); }
	function span(e) { return e.allDay ? "All day" : hm(e.start) + " \u2013 " + hm(e.end); }
	function dayLabel(e) {
		var d = new Date(e.start * 1000);
		var k = Calendar.key(d);
		if (k === Calendar.key(Clock.date)) return "Today";
		if (k === Calendar.key(new Date(Clock.date.getFullYear(), Clock.date.getMonth(), Clock.date.getDate() + 1))) return "Tomorrow";
		return Qt.formatDate(d, "ddd d MMM");
	}
	readonly property string status: {
		if (!Calendar.enabled) return "";
		if (Calendar.loading && !Calendar.ok) return "Loading";
		if (Calendar.error === "no-url") return "No calendar link set";
		if (Calendar.error === "offline" || !Calendar.ok) return "Could not load";
		if (Calendar.stale) return "Offline, showing saved copy";
		return "Updated " + Qt.formatTime(new Date(Calendar.fetched * 1000), "HH:mm");
	}

	Component.onCompleted: {
		if (Calendar.enabled && Date.now() / 1000 - Calendar.fetched > 600) Calendar.refresh();
	}

	function shift(delta) {
		var d = new Date(viewYear, viewMonth + delta, 1);
		viewYear = d.getFullYear();
		viewMonth = d.getMonth();
	}

	function today() {
		viewYear = Clock.date.getFullYear();
		viewMonth = Clock.date.getMonth();
	}

	SystemClock { id: secs; precision: SystemClock.Seconds }

	Txt {
		width: parent.width
		horizontalAlignment: Text.AlignHCenter
		text: Qt.formatTime(secs.date, "HH:mm:ss")
		size: Theme.fontHuge
		mono: true
	}
	Txt {
		width: parent.width
		horizontalAlignment: Text.AlignHCenter
		text: Qt.formatDate(secs.date, "dddd d MMMM yyyy")
		dim: true
	}

	Sep { width: parent.width }

	Header {
		width: parent.width
		implicitHeight: Theme.rowHeight
		title: Qt.locale().monthName(root.viewMonth) + " " + root.viewYear
		Btn { flat: true; icon: Icons.chevronLeft; onClicked: root.shift(-1) }
		Btn { flat: true; text: "Today"; onClicked: root.today() }
		Btn { flat: true; icon: Icons.chevronRight; onClicked: root.shift(1) }
	}

	Row {
		Item { width: root.weekCol; height: 22 }
		Repeater {
			model: [1, 2, 3, 4, 5, 6, 0]
			Txt {
				required property int modelData
				width: root.cellW
				height: 22
				horizontalAlignment: Text.AlignHCenter
				text: Qt.locale().dayName(modelData, Locale.ShortFormat)
				size: Theme.fontSmall
				muted: true
			}
		}
	}

	Column {
		id: grid
		Repeater {
			model: root.weeks
			Row {
				id: weekRow
				required property var modelData
				Txt {
					width: root.weekCol
					height: root.cellW * 0.8
					horizontalAlignment: Text.AlignHCenter
					text: weekRow.modelData.week
					size: Theme.fontSmall
					muted: true
				}
				Repeater {
					model: weekRow.modelData.days
					Rectangle {
						id: cell
						required property var modelData
						readonly property bool isToday: modelData.d === Clock.date.getDate() && modelData.m === Clock.date.getMonth() && modelData.y === Clock.date.getFullYear()
						width: root.cellW
						height: root.cellW * 0.8
						radius: Theme.roundingSmall
						readonly property date day: new Date(modelData.y, modelData.m, modelData.d)
						readonly property bool isSel: root.cal && Calendar.key(day) === Calendar.key(root.selected)
						readonly property bool marked: root.cal && Calendar.hasEvents(day)
						color: isToday ? Theme.primary : hover.hovered ? Theme.surfaceHi : "transparent"
						border.width: isSel ? Theme.border : 0
						border.color: isToday ? Theme.onPrimary : Theme.primary
						HoverHandler { id: hover }
						MouseArea {
							anchors.fill: parent
							cursorShape: Qt.PointingHandCursor
							onClicked: root.selected = cell.day
						}
						Txt {
							anchors.centerIn: parent
							text: cell.modelData.d
							color: cell.isToday ? Theme.onPrimary : cell.modelData.inMonth ? Theme.fg : Theme.fgMuted
							bold: cell.isToday
						}
						Rectangle {
							anchors.horizontalCenter: parent.horizontalCenter
							anchors.bottom: parent.bottom
							anchors.bottomMargin: 4
							width: cell.marked ? 12 : 0
							height: 2
							radius: 0
							color: cell.isToday ? Theme.onPrimary : Theme.primary
							opacity: cell.modelData.inMonth ? 1 : 0.4
							Behavior on width { NumberAnimation { duration: Theme.animFast } }
						}
					}
				}
			}
		}
	}

	Sep { width: parent.width }

	Header {
		width: parent.width
		implicitHeight: Theme.rowHeight
		title: "Timetable"
		Txt {
			visible: root.cal && root.status !== ""
			anchors.verticalCenter: parent.verticalCenter
			text: root.status
			dim: true
			size: Theme.fontSmall
		}
		Btn {
			visible: root.cal
			flat: true
			icon: Icons.refresh
			enabled: !Calendar.loading
			opacity: Calendar.loading ? 0.5 : 1
			onClicked: Calendar.refresh()
			Behavior on opacity { NumberAnimation { duration: Theme.animFast } }
		}
		Toggle {
			anchors.verticalCenter: parent.verticalCenter
			checked: Calendar.enabled
			onToggled: value => Settings.setOption("calendarEvents", value)
		}
	}

	Item {
		id: agendaBox
		visible: root.cal && Calendar.ok
		width: parent.width
		height: visible ? Math.min(agendaCol.implicitHeight, root.agendaMax) : 0
		clip: true

		Flickable {
			anchors.fill: parent
			contentHeight: agendaCol.implicitHeight
			boundsBehavior: Flickable.StopAtBounds
			interactive: contentHeight > height

			Column {
				id: agendaCol
				width: parent.width
				spacing: 2

				Txt {
					width: parent.width
					text: Qt.formatDate(root.selected, "dddd d MMMM")
					bold: true
					height: 24
				}
				Txt {
					visible: root.dayEvents.length === 0
					width: parent.width
					text: "Nothing scheduled"
					muted: true
					height: 26
				}
				Repeater {
					model: root.dayEvents
					EventRow {
						required property var modelData
						width: agendaCol.width
						ev: modelData
						when: root.span(modelData)
					}
				}

				Item { visible: root.selIsToday; width: 1; height: Theme.spacing }
				Txt {
					visible: root.selIsToday
					width: parent.width
					text: "UP NEXT"
					size: Theme.fontSmall
					bold: true
					muted: true
					font.letterSpacing: 1.2
					height: 22
				}
				Txt {
					visible: root.selIsToday && Calendar.upcoming(3).length === 0
					width: parent.width
					text: "Nothing coming up"
					muted: true
					height: 26
				}
				Repeater {
					model: root.selIsToday ? Calendar.upcoming(3) : []
					EventRow {
						required property var modelData
						width: agendaCol.width
						ev: modelData
						when: root.dayLabel(modelData) + "  " + (modelData.allDay ? "All day" : root.hm(modelData.start))
					}
				}
			}
		}
	}

	component EventRow: Rectangle {
		id: er
		property var ev
		property string when: ""
		height: 40
		radius: Theme.roundingSmall
		color: erHover.hovered ? Theme.surfaceHi : "transparent"
		Behavior on color { ColorAnimation { duration: Theme.animFast } }
		HoverHandler { id: erHover }
		Column {
			anchors.left: parent.left
			anchors.right: parent.right
			anchors.leftMargin: 6
			anchors.rightMargin: 6
			anchors.verticalCenter: parent.verticalCenter
			Row {
				width: parent.width
				spacing: Theme.spacing
				Txt {
					id: whenText
					text: er.when
					mono: true
					size: Theme.fontSmall
					color: Theme.primary
					elide: Text.ElideNone
				}
				Txt {
					width: parent.width - whenText.width - Theme.spacing
					text: er.ev ? er.ev.title : ""
				}
			}
			Txt {
				width: parent.width
				visible: er.ev && er.ev.location !== ""
				text: er.ev ? er.ev.location : ""
				dim: true
				size: Theme.fontSmall
			}
		}
	}

	WheelHandler {
		target: null
		onWheel: event => root.shift(event.angleDelta.y < 0 ? 1 : -1)
	}
}
