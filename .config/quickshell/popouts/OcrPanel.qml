import QtQuick
import qs.config
import qs.services
import qs.widgets

// OCR settings + saved-word history. Opened with `Ui.toggle("ocr")` (IPC: `ocr panel`).
// Shell-side options go through Settings.setOption; daemon-side options through the
// yomud `config_get` / `config_set` commands; history through `history_*`.
Item {
	id: root
	implicitWidth: 440
	implicitHeight: 500

	property string tab: Ocr.panelTab
	property var cfg: ({})
	property var status: null
	property var items: []
	property int total: 0
	property string query: ""
	property bool confirmClear: false
	property var dictionaries: null   // [{title, lang, kind, enabled}] from config_get / config_set, when the daemon has them

	// Dictionary toggles grouped by language: [{header: "ja"}, {dict: {...}}, ...]
	readonly property var dictRows: {
		var list = (dictionaries || []).slice().sort((a, b) => a.lang === b.lang ? a.title.localeCompare(b.title) : a.lang.localeCompare(b.lang));
		var out = [], last = null;
		list.forEach(d => {
			if (d.lang !== last) { out.push({ header: d.lang }); last = d.lang; }
			out.push({ dict: d });
		});
		return out;
	}

	function applyCfg(r) {
		root.cfg = r.config;
		var d = r.dictionaries || r.config.dictionaries;
		root.dictionaries = d && d.length !== undefined ? d : null;
	}

	function load() {
		if (!Ocr.connected) return;
		Ocr.send({ cmd: "config_get" }, r => { if (r.ok) root.applyCfg(r); });
		Ocr.send({ cmd: "status" }, r => { if (r.ok) root.status = r; });
		loadHistory();
	}
	function loadHistory() {
		if (!Ocr.connected) return;
		var req = { cmd: "history_list", limit: 100 };
		if (root.query !== "") req.q = root.query;
		Ocr.send(req, r => { if (r.ok) { root.items = r.items; root.total = r.total; } });
	}
	function setCfg(key, value) {
		var v = {};
		v[key] = value;
		Ocr.send({ cmd: "config_set", values: v }, r => {
			if (r.ok) root.applyCfg(r);
			else Ocr.flash(r.error || "Could not save setting");
		});
	}
	function num(text, fallback) { var n = parseInt(text); return isNaN(n) ? fallback : n; }

	Component.onCompleted: load()
	Connections { target: Ocr; function onConnectedChanged() { root.load(); } function onHistoryRevChanged() { root.loadHistory(); } }

	component Row2: Item {
		id: r2
		property string label: ""
		default property alias control: slot.data
		width: parent ? parent.width : 200
		height: Theme.rowHeight
		Txt { anchors.verticalCenter: parent.verticalCenter; text: r2.label; elide: Text.ElideRight; width: parent.width - slot.width - Theme.spacing }
		Row { id: slot; anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter; spacing: Theme.spacing }
	}

	Row {
		id: tabs
		spacing: Theme.spacing
		Btn { text: "Settings"; icon: Icons.sliders; checked: root.tab === "settings"; onClicked: root.tab = "settings" }
		Btn { text: "History"; icon: Icons.history; checked: root.tab === "history"; onClicked: { root.tab = "history"; root.loadHistory(); } }
	}

	// ---- settings ------------------------------------------------------------
	Flickable {
		id: settings
		visible: root.tab === "settings"
		anchors { top: tabs.bottom; topMargin: Theme.spacing; left: parent.left; right: parent.right; bottom: parent.bottom }
		contentHeight: sCol.implicitHeight
		clip: true
		boundsBehavior: Flickable.StopAtBounds

		Column {
			id: sCol
			width: settings.width
			spacing: 2

			Header { width: parent.width; title: "Overlay" }
			Row2 { label: "Outline recognised lines"; Toggle { checked: Settings.opt("ocrShowBoxes", true); onToggled: v => Settings.setOption("ocrShowBoxes", v) } }
			Row2 { label: "Furigana"; Toggle { checked: Settings.opt("ocrFurigana", true); onToggled: v => Settings.setOption("ocrFurigana", v) } }
			Row2 {
				label: "Kanji details"
				Toggle { checked: Settings.opt("ocrKanji", true); onToggled: v => Settings.setOption("ocrKanji", v) }
			}
			Row2 {
				label: "Hover delay"
				Slider { width: 150; step: 0.025; value: Settings.opt("ocrHoverDelay", 60) / 400; onMoved: v => Settings.setOption("ocrHoverDelay", Math.round(v * 40) * 10) }
				Txt { width: 52; horizontalAlignment: Text.AlignRight; mono: true; muted: true; text: Settings.opt("ocrHoverDelay", 60) + " ms" }
			}
			Row2 {
				label: "Popup width"
				Slider { width: 150; step: 0.025; value: (Settings.opt("ocrPopupWidth", 440) - 320) / 400; onMoved: v => Settings.setOption("ocrPopupWidth", 320 + Math.round(v * 40) * 10) }
				Txt { width: 52; horizontalAlignment: Text.AlignRight; mono: true; muted: true; text: Settings.opt("ocrPopupWidth", 440) + " px" }
			}

			Item { width: 1; height: Theme.spacing }
			Header { width: parent.width; title: "Daemon" }

			Txt {
				visible: !Ocr.connected
				width: parent.width
				muted: true
				text: "The OCR daemon is not running"
			}

			Column {
				visible: Ocr.connected
				width: parent.width
				spacing: 2

				Row2 {
					label: "Watch interval (ms)"
					Field { width: 90; text: "" + (root.cfg.watch_interval_ms ?? ""); onAccepted: root.setCfg("watch_interval_ms", root.num(text, 150)) }
				}
				Row2 {
					label: "Settle frames"
					Field { width: 90; text: "" + (root.cfg.watch_settle_frames ?? ""); onAccepted: root.setCfg("watch_settle_frames", root.num(text, 1)) }
				}
				Row2 {
					label: "Max wait (ms)"
					Field { width: 90; text: "" + (root.cfg.watch_max_wait_ms ?? ""); onAccepted: root.setCfg("watch_max_wait_ms", root.num(text, 1000)) }
				}
				Row2 {
					label: "Translate to"
					Field { width: 90; text: root.cfg.translate_to ?? ""; onAccepted: root.setCfg("translate_to", text.trim()) }
				}
				Row2 {
					label: "Online translation fallback"
					Toggle { checked: !!root.cfg.translate_online; onToggled: v => root.setCfg("translate_online", v) }
				}

				// Only when the daemon exposes a dictionary list.
				Column {
					visible: root.dictionaries !== null && root.dictionaries.length > 0
					width: parent.width
					spacing: 2
					Item { width: 1; height: Theme.spacing }
					Header { width: parent.width; title: "Dictionaries" }
					Repeater {
						model: root.dictRows
						Item {
							id: drow
							required property var modelData
							width: parent.width
							height: modelData.header !== undefined ? 24 : Theme.rowHeight
							Txt {
								visible: drow.modelData.header !== undefined
								anchors.verticalCenter: parent.verticalCenter
								text: drow.modelData.header !== undefined ? drow.modelData.header.toUpperCase() : ""
								size: Theme.fontSmall
								bold: true
								muted: true
							}
							Row2 {
								visible: drow.modelData.dict !== undefined
								label: drow.modelData.dict ? drow.modelData.dict.title + (drow.modelData.dict.kind ? "  \u00b7  " + drow.modelData.dict.kind : "") : ""
								Toggle {
									checked: drow.modelData.dict ? drow.modelData.dict.enabled : false
									onToggled: v => {
										var t = drow.modelData.dict.title;
										var off = root.dictionaries.filter(d => d.title === t ? !v : !d.enabled).map(d => d.title);
										root.setCfg("dict_disabled", off);
									}
								}
							}
						}
					}
				}

				Item { width: 1; height: Theme.spacing }
				Txt {
					width: parent.width
					size: Theme.fontSmall
					muted: true
					elide: Text.ElideNone
					wrapMode: Text.WordWrap
					text: {
						var s = root.status;
						if (!s) return "No status yet";
						var p = [s.engine || "engine ?"];
						if (s.dict_langs) p.push(s.dict_langs.join(" "));
						if (s.translate)
							p.push("translate: " + (s.translate.local ? "local" : "no local") + ", " + (s.translate.online ? "online" : "no online"));
						if (s.version) p.push("v" + s.version);
						return p.join("  ·  ");
					}
				}
			}
		}
	}

	// ---- history -------------------------------------------------------------
	Item {
		id: history
		visible: root.tab === "history"
		anchors { top: tabs.bottom; topMargin: Theme.spacing; left: parent.left; right: parent.right; bottom: parent.bottom }

		Field {
			id: search
			anchors { top: parent.top; left: parent.left; right: parent.right }
			icon: Icons.search
			placeholder: "Search saved words"
			onEdited: t => { root.query = t; root.loadHistory(); }
		}

		Txt {
			visible: root.items.length === 0
			anchors.centerIn: parent
			muted: true
			text: !Ocr.connected ? "The OCR daemon is not running" : root.query !== "" ? "No matches" : "No saved words yet"
		}

		ListView {
			id: list
			anchors { top: search.bottom; topMargin: Theme.spacing; left: parent.left; right: parent.right; bottom: foot.top; bottomMargin: Theme.spacing }
			clip: true
			model: root.items
			spacing: 2
			boundsBehavior: Flickable.StopAtBounds

			delegate: Item {
				id: row
				required property var modelData
				width: list.width
				height: col.implicitHeight + Theme.spacing * 2

				Rectangle {
					anchors.fill: parent
					radius: Theme.roundingSmall
					color: Theme.surfaceHi
					opacity: rowHover.hovered ? 1 : 0
					Behavior on opacity { NumberAnimation { duration: Theme.animFast } }
				}
				HoverHandler { id: rowHover }

				Column {
					id: col
					anchors { left: parent.left; right: rm.left; leftMargin: Theme.spacing; rightMargin: Theme.spacing; verticalCenter: parent.verticalCenter }
					spacing: 1
					Row {
						spacing: Theme.spacing
						Txt { text: row.modelData.term; size: Theme.fontLarge; elide: Text.ElideNone }
						Txt { visible: !!row.modelData.reading && row.modelData.reading !== row.modelData.term; text: row.modelData.reading || ""; dim: true }
					}
					Txt { visible: !!row.modelData.gloss; width: parent.width; text: row.modelData.gloss || ""; dim: true }
					Txt { visible: !!row.modelData.sentence; width: parent.width; text: row.modelData.sentence || ""; size: Theme.fontSmall; muted: true }
				}
				Btn {
					id: rm
					anchors { right: parent.right; rightMargin: Theme.spacing; verticalCenter: parent.verticalCenter }
					icon: Icons.trash
					flat: true
					danger: true
					opacity: rowHover.hovered ? 1 : 0
					onClicked: Ocr.send({ cmd: "history_remove", history_id: row.modelData.id }, r => root.loadHistory())
				}
			}
		}

		Row {
			id: foot
			anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
			spacing: Theme.spacing
			Btn {
				text: "Export CSV"
				icon: Icons.download
				onClicked: Ocr.send({ cmd: "history_export", format: "csv" }, r => Ocr.flash(r.ok ? "Exported " + r.count + " to " + r.path : (r.error || "Export failed")))
			}
			Btn {
				text: root.confirmClear ? "Click again to clear" : "Clear"
				icon: Icons.trash
				danger: true
				checked: false
				onClicked: {
					if (!root.confirmClear) { root.confirmClear = true; confirmTimer.restart(); return; }
					root.confirmClear = false;
					Ocr.send({ cmd: "history_clear", confirm: true }, r => root.loadHistory());
				}
			}
			Txt { anchors.verticalCenter: parent.verticalCenter; muted: true; size: Theme.fontSmall; text: root.total + " saved" }
		}
		Timer { id: confirmTimer; interval: 3000; onTriggered: root.confirmClear = false }
	}
}
