import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.config
import qs.services
import qs.widgets

// OCR overlay: one layer window per screen, click-through everywhere except the
// popup and the status chip (the window `mask`). Draws outlines around the lines
// recognised by the yomud daemon (services/Ocr.qml), highlights the word under the
// pointer (the daemon reports the pointer, we never receive it), shows the
// dictionary popup and a small status chip. Never takes keyboard focus.
Scope {
	id: ocrRoot

	// Mora split for pitch accent: small kana attach to the previous one; っ and ー count.
	function morae(r) {
		var small = "ゃゅょぁぃぅぇぉャュョァィゥェォ", out = [];
		for (var i = 0; i < r.length; i++) {
			if (small.indexOf(r[i]) >= 0 && out.length) out[out.length - 1] += r[i];
			else out.push(r[i]);
		}
		return out;
	}
	function isHigh(i, pos) { return pos === 0 ? i >= 1 : pos === 1 ? i === 0 : (i >= 1 && i < pos); }
	function isKana(r) { return /^[\u3041-\u3096\u30a1-\u30fa\u30fc]+$/.test(r || ""); }

	Variants {
		model: Quickshell.screens

		PanelWindow {
			id: win
			required property var modelData
			screen: modelData

			readonly property real sx: modelData.x
			readonly property real sy: modelData.y
			readonly property real sw: modelData.width       // not `width`: that is 100 until the window is mapped
			readonly property real sh: modelData.height
			readonly property bool showBoxes: Settings.opt("ocrShowBoxes", true)
			readonly property int hitPad: 3

			// Lines whose centre lies on this screen.
			readonly property var myLines: Ocr.lines.filter(function (l) {
				var cx = l.box[0] + l.box[2] / 2 - sx, cy = l.box[1] + l.box[3] / 2 - sy;
				return cx >= 0 && cy >= 0 && cx < sw && cy < sh;
			})

			// The region the chip sits next to, or null (-> top centre of the focused screen).
			readonly property var anchorRegion: Ocr.watching ? Ocr.watchRegion : Ocr.scan ? Ocr.scan.region : null
			readonly property bool regionHere: {
				var r = anchorRegion;
				if (!r) return false;
				var cx = r[0] + r[2] / 2 - sx, cy = r[1] + r[3] / 2 - sy;
				return cx >= 0 && cy >= 0 && cx < sw && cy < sh;
			}
			readonly property bool chipWanted: Ocr.watching || Ocr.chipFlash || Ocr.notice !== ""
			// Whole-screen watch: the chip is inside the captured area, so its content
			// must stay static (no counts/times) and OCR lines on it are ignored (Ocr.chipRect).
			readonly property bool chipInside: Ocr.watching && regionHere && anchorRegion[2] >= sw - 4 && anchorRegion[3] >= sh - 4
			// Rectangles we draw on inside the watched region (global): the daemon ignores them while paused.
			readonly property var fxList: {
				var r = [];
				if (hl) r.push([hl.x + sx - 4, hl.y + sy - 4, hl.w + 8, hl.h + 8]);
				if (popup.shown) r.push([popup.x + sx, popup.y + sy, popup.width, popup.height]);
				var w = Ocr.watchRegion;
				if (chip.visible && w && chip.x + sx < w[0] + w[2] && chip.x + sx + chip.width > w[0]
						&& chip.y + sy < w[1] + w[3] && chip.y + sy + chip.height > w[1])
					r.push([chip.x + sx, chip.y + sy, chip.width, chip.height]);
				return r;
			}
			Binding {
				target: Ocr
				property: "fxRects"
				when: win.onThisScreen
				value: win.fxList
				restoreMode: Binding.RestoreValue
			}
			Binding {
				target: Ocr
				property: "chipRect"
				when: chip.visible && win.chipInside
				value: [chip.x + win.sx, chip.y + win.sy, chip.width, chip.height]
				restoreMode: Binding.RestoreValue
			}
			readonly property bool chipHere: chipWanted && (anchorRegion ? regionHere : modelData === Ui.focusedScreen())

			// Hovered line + the word range being highlighted (screen-local).
			readonly property var hoverLine: Ocr.hover ? Ocr.lineById(Ocr.hover.line) : null
			readonly property var hl: {
				var l = hoverLine;
				if (!l) return null;
				var start = Ocr.hover.index, len = 1;
				if (Ocr.result && Ocr.result.length > 0) { start = Ocr.result.start; len = Ocr.result.length; }
				var x0 = 1e9, y0 = 1e9, x1 = -1e9, y1 = -1e9;
				for (var k = start; k < start + len && k < l.chars.length; k++) {
					var c = l.chars[k];
					if (c.w <= 0 || c.h <= 0) continue;
					x0 = Math.min(x0, c.x); y0 = Math.min(y0, c.y);
					x1 = Math.max(x1, c.x + c.w); y1 = Math.max(y1, c.y + c.h);
				}
				if (x0 > x1) return null;
				return { x: x0 - sx, y: y0 - sy, w: x1 - x0, h: y1 - y0, vertical: l.vertical,
					lx: l.box[0] - sx, ly: l.box[1] - sy, lw: l.box[2], lh: l.box[3] };
			}
			readonly property bool onThisScreen: hl !== null && hl.x >= 0 && hl.y >= 0 && hl.x < sw && hl.y < sh

			// While a scan is pending the window stays mapped (empty) if it was showing something:
			// an unmap would fade out on screen, and the capture could catch the fade.
			readonly property bool hasContent: myLines.length > 0 || (Ocr.watching && regionHere) || chipHere || popup.visible
			property bool hadContent: false
			onHasContentChanged: if (!Ocr.busy) hadContent = hasContent
			visible: hasContent || (Ocr.busy && hadContent)
			color: "transparent"
			WlrLayershell.layer: WlrLayer.Overlay
			WlrLayershell.namespace: "qs-ocr"
			WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
			exclusionMode: ExclusionMode.Ignore
			anchors { top: true; bottom: true; left: true; right: true }

			// Input mask: ONLY the popup (while shown) and the chip. Lines are drawn but take no
			// input, so clicks and scrolling always reach the application underneath.
			readonly property var maskRects: {
				var r = [];
				if (popup.visible) r.push({ x: popup.x, y: popup.y, w: popup.width, h: popup.height });
				if (chip.visible) r.push({ x: chip.x, y: chip.y, w: chip.width, h: chip.height });
				return r;
			}
			Variants {
				id: maskParts
				model: win.maskRects
				Region {
					required property var modelData
					x: Math.floor(modelData.x)
					y: Math.floor(modelData.y)
					width: Math.ceil(modelData.w)
					height: Math.ceil(modelData.h)
				}
			}
			mask: Region { regions: maskParts.instances }

			// ---- line outlines (no input) ----------------------------------------
			Repeater {
				model: win.myLines

				Rectangle {
					id: ln
					required property var modelData
					readonly property bool hot: Ocr.hover !== null && Ocr.hover.line === modelData.i
					x: modelData.box[0] - win.sx - win.hitPad
					y: modelData.box[1] - win.sy - win.hitPad
					width: modelData.box[2] + win.hitPad * 2
					height: modelData.box[3] + win.hitPad * 2
					visible: win.showBoxes
					radius: Theme.rounding
					// Outline only while watching, and it sits hitPad px outside the line box,
					// so the daemon's per-line pixel comparison never sees it.
					color: Ocr.watching ? "transparent" : Theme.alpha(Theme.primary, hot ? 0.14 : 0.04)
					border.width: 1
					border.color: Theme.alpha(Theme.primary, Ocr.watching ? 0.45 : hot ? 0.85 : 0.45)
					Behavior on color { ColorAnimation { duration: Theme.animFast } }
					Behavior on border.color { ColorAnimation { duration: Theme.animFast } }
				}
			}

			// ---- highlight of the matched word ----------------------------------
			Item {
				id: highlight
				visible: win.onThisScreen
				x: win.hl ? win.hl.x : 0
				y: win.hl ? win.hl.y : 0
				width: win.hl ? win.hl.w : 0
				height: win.hl ? win.hl.h : 0

				Rectangle {
					anchors.fill: parent
					radius: Theme.roundingSmall
					color: Theme.alpha(Theme.primary, 0.3)
				}
				Rectangle {
					// underline for horizontal text, side bar for vertical
					color: Theme.primary
					x: win.hl && win.hl.vertical ? parent.width - width : 0
					y: win.hl && win.hl.vertical ? 0 : parent.height - height
					width: win.hl && win.hl.vertical ? 2 : parent.width
					height: win.hl && win.hl.vertical ? parent.height : 2
				}
			}

			// ---- dictionary popup -----------------------------------------------
			Box {
				id: popup
				readonly property bool shown: Ocr.hover !== null && Ocr.result !== null && win.onThisScreen
				readonly property real margin: 8
				readonly property real headH: Theme.rowHeight - 8
				readonly property bool showFurigana: Settings.opt("ocrFurigana", true)
				readonly property bool showKanji: Settings.opt("ocrKanji", true)
				readonly property var tr: Ocr.translation !== null && Ocr.hover !== null && Ocr.translation.line === Ocr.hover.line ? Ocr.translation : null
				// First 3 inflection steps, then "+n more".
				function inflText(list) {
					var l = list || [];
					return l.slice(0, 3).join(" · ") + (l.length > 3 ? "  +" + (l.length - 3) + " more" : "");
				}
				readonly property real maxH: win.sh * 0.45
				width: Math.min(Settings.opt("ocrPopupWidth", 440), win.sw - margin * 2)
				readonly property real naturalH: Math.min(content.implicitHeight + headH + 4 + Theme.pad * 2, maxH)
				height: place.h
				border.color: Theme.outline
				// Fades in only: hiding must be instant so a scan never sees a fading popup.
				visible: shown
				onShownChanged: if (shown) fadeIn.restart()
				NumberAnimation { id: fadeIn; target: popup; property: "opacity"; from: 0; to: 1; duration: Theme.animFast }

				// Placement never covers the matched word or its line.
				readonly property var place: {
					var h = win.hl;
					if (!h) return { x: margin, y: margin, h: naturalH };
					var W = win.sw, H = win.sh, gap = 6, px = 0, py = 0, ph = naturalH;
					if (!h.vertical) {
						px = Math.max(margin, Math.min(h.x, W - margin - width));
						var below = H - margin - (h.ly + h.lh + gap), above = h.ly - gap - margin;
						if (naturalH <= below || (naturalH > above && below >= above)) {
							py = h.ly + h.lh + gap; ph = Math.min(naturalH, below);
						} else {
							ph = Math.min(naturalH, above); py = h.ly - gap - ph;
						}
					} else {
						var left = h.lx - gap - margin, right = W - margin - (h.lx + h.lw + gap);
						if (width <= left || (width > right && left >= right)) px = h.lx - gap - width;
						else px = h.lx + h.lw + gap;
						px = Math.max(margin, Math.min(px, W - margin - width));
						py = Math.max(margin, Math.min(h.y, H - margin - ph));
					}
					return { x: px, y: py, h: ph };
				}
				x: place.x
				y: place.y

				HoverHandler {
					onHoveredChanged: Ocr.popupOver = hovered
				}

				// Actions, top right: save to history, translate the line, copy the line.
				Row {
					id: actions
					anchors.top: parent.top
					anchors.right: parent.right
					anchors.topMargin: Theme.pad / 2
					anchors.rightMargin: Theme.pad
					spacing: 2
					OcrActBtn {
						glyph: Icons.star
						active: popup.visible && Ocr.result !== null && Ocr.result.entries.length > 0 && Ocr.isSaved(Ocr.result.entries[0])
						onClicked: Ocr.save()
					}
					OcrActBtn { glyph: Icons.globe; active: popup.tr !== null; onClicked: Ocr.translateLine() }
					OcrActBtn { glyph: Icons.copy; onClicked: Ocr.copyLine() }
				}

				Flickable {
					id: flick
					anchors.fill: parent
					anchors.margins: Theme.pad
					anchors.topMargin: popup.headH + 4 + Theme.pad / 2
					contentHeight: content.implicitHeight
					clip: true
					boundsBehavior: Flickable.StopAtBounds

					Column {
						id: content
						width: flick.width
						spacing: Theme.spacing

						// Translation of the hovered line.
						Column {
							visible: popup.tr !== null
							width: parent.width
							spacing: 2
							Txt {
								visible: popup.tr !== null && !!popup.tr.pending
								width: parent.width
								dim: true
								text: "Translating…"
							}
							Txt {
								visible: popup.tr !== null && !!popup.tr.error
								width: parent.width
								dim: true
								elide: Text.ElideNone
								wrapMode: Text.WordWrap
								text: popup.tr && popup.tr.error ? popup.tr.error : ""
							}
							Txt {
								visible: popup.tr !== null && !!popup.tr.text
								width: parent.width
								elide: Text.ElideNone
								wrapMode: Text.WordWrap
								text: popup.tr && popup.tr.text ? popup.tr.text : ""
							}
							Txt {
								visible: popup.tr !== null && !!popup.tr.backend
								text: popup.tr && popup.tr.backend ? popup.tr.backend : ""
								size: Theme.fontSmall
								muted: true
							}
							Sep { width: parent.width }
						}

						Txt {
							visible: Ocr.result !== null && Ocr.result.entries.length === 0
							width: parent.width
							dim: true
							text: "No entry for “" + Ocr.hoverChar + "”"
						}

						Repeater {
							model: Ocr.result ? Ocr.result.entries : []

							Column {
								id: entry
								required property var modelData
								required property int index
								readonly property bool ruby: popup.showFurigana && (modelData.furigana || []).length > 0
								width: content.width
								spacing: 4

								Sep { visible: entry.index > 0; width: parent.width }

								Flow {
									width: parent.width
									spacing: Theme.spacing

									// Plain term (no furigana, or furigana turned off).
									Txt {
										id: term
										visible: !entry.ruby
										text: entry.modelData.term
										size: Theme.fontHuge
										elide: Text.ElideNone
										color: termArea.containsMouse ? Theme.primary : Theme.fg
										Behavior on color { ColorAnimation { duration: Theme.animFast } }
										MouseArea {
											id: termArea
											anchors.fill: parent
											hoverEnabled: true
											cursorShape: Qt.PointingHandCursor
											onClicked: Ocr.copy(entry.modelData.term)
										}
									}
									// Ruby: each segment's reading small above its kanji; the readings row has a
									// fixed height (empty for kana segments) so the big term stays on one baseline.
									Item {
										visible: entry.ruby
										implicitWidth: rubyRow.implicitWidth
										implicitHeight: rubyRow.implicitHeight
										width: implicitWidth
										height: implicitHeight
									Row {
										id: rubyRow
										Repeater {
											model: entry.ruby ? entry.modelData.furigana : []
											Item {
												id: seg
												required property var modelData
												implicitWidth: Math.max(rt.implicitWidth, bt.implicitWidth)
												width: implicitWidth
												height: rt.height + bt.implicitHeight
												Txt {
													id: rt
													anchors.horizontalCenter: parent.horizontalCenter
													height: Theme.fontSmall + 4
													text: seg.modelData[1] || ""
													size: Theme.fontSmall
													dim: true
													elide: Text.ElideNone
												}
												Txt {
													id: bt
													anchors.top: rt.bottom
													anchors.horizontalCenter: parent.horizontalCenter
													text: seg.modelData[0] || ""
													size: Theme.fontHuge
													elide: Text.ElideNone
													color: rubyArea.containsMouse ? Theme.primary : Theme.fg
													Behavior on color { ColorAnimation { duration: Theme.animFast } }
												}
											}
										}
									}
										MouseArea {
											id: rubyArea
											anchors.fill: parent
											hoverEnabled: true
											cursorShape: Qt.PointingHandCursor
											onClicked: Ocr.copy(entry.modelData.term)
										}
									}
									Txt {
										visible: !entry.ruby && !!entry.modelData.reading && entry.modelData.reading !== entry.modelData.term
										text: entry.modelData.reading
										size: Theme.fontLarge
										dim: true
										elide: Text.ElideNone
										height: term.height
									}
									Txt {
										visible: !!entry.modelData.ipa
										text: entry.modelData.ipa || ""
										size: Theme.fontSmall
										muted: true
										mono: true
										height: term.height
									}
									Txt {
										visible: entry.modelData.freq !== null && entry.modelData.freq !== undefined && entry.modelData.freq !== ""
										text: "freq " + entry.modelData.freq
										size: Theme.fontSmall
										muted: true
										height: term.height
									}
								}

								// Pitch accent: overline over the high morae, a tick after the downstep.
								Repeater {
									model: (entry.modelData.pitch || []).slice(0, 2)
									Row {
										id: pitchRow
										required property var modelData
										readonly property string rd: entry.modelData.reading || entry.modelData.term
										spacing: 0
										Repeater {
											model: ocrRoot.isKana(pitchRow.rd) ? ocrRoot.morae(pitchRow.rd) : []
											Item {
												id: mora
												required property var modelData
												required property int index
												width: mt.implicitWidth + 1
												height: mt.implicitHeight + 5
												Txt {
													id: mt
													anchors.bottom: parent.bottom
													text: mora.modelData
													dim: true
													elide: Text.ElideNone
												}
												Rectangle {
													visible: ocrRoot.isHigh(mora.index, pitchRow.modelData)
													y: 0
													width: parent.width
													height: 1
													color: Theme.primary
												}
												Rectangle {
													visible: pitchRow.modelData > 0 && mora.index === pitchRow.modelData - 1
													x: parent.width - 1
													y: 0
													width: 1
													height: 6
													color: Theme.primary
												}
											}
										}
										Txt {
											anchors.bottom: parent.bottom
											text: "  [" + pitchRow.modelData + "]"
											size: Theme.fontSmall
											muted: true
										}
									}
								}

								Txt {
									visible: (entry.modelData.inflection || []).length > 0
									width: parent.width
									text: (entry.modelData.matched || entry.modelData.term) + "  ←  " + popup.inflText(entry.modelData.inflection)
									size: Theme.fontSmall
									muted: true
									elide: Text.ElideNone
									wrapMode: Text.WordWrap
								}

								Repeater {
									model: entry.modelData.senses

									Row {
										id: sense
										required property var modelData
										required property int index
										width: entry.width
										spacing: Theme.spacing

										Txt {
											width: 16
											text: (sense.index + 1) + "."
											muted: true
										}
										Column {
											width: sense.width - 16 - sense.spacing
											spacing: 2
											Txt {
												visible: (sense.modelData.pos || []).length > 0
												width: parent.width
												text: (sense.modelData.pos || []).join(" · ")
												size: Theme.fontSmall
												muted: true
											}
											Txt {
												width: parent.width
												text: (sense.modelData.glosses || []).join("; ")
												elide: Text.ElideNone
												wrapMode: Text.WordWrap
											}
											Txt {
												visible: (sense.modelData.notes || []).length > 0
												width: parent.width
												text: (sense.modelData.notes || []).join("; ")
												size: Theme.fontSmall
												dim: true
												elide: Text.ElideNone
												wrapMode: Text.WordWrap
											}
											Repeater {
												model: (sense.modelData.examples || []).filter(ex => ex.text).slice(0, 2)
												Column {
													required property var modelData
													width: parent.width
													Txt {
														width: parent.width
														text: parent.modelData.text
														size: Theme.fontSmall
														dim: true
														elide: Text.ElideNone
														wrapMode: Text.WordWrap
													}
													Txt {
														visible: !!parent.modelData.translation
														width: parent.width
														text: parent.modelData.translation || ""
														size: Theme.fontSmall
														muted: true
														elide: Text.ElideNone
														wrapMode: Text.WordWrap
													}
												}
											}
										}
									}
								}

								Txt {
									visible: !!entry.modelData.dict
									width: parent.width
									text: entry.modelData.dict
									size: Theme.fontSmall
									muted: true
								}
							}
						}

						// Kanji under the pointer.
						Column {
							id: kanjiBlock
							readonly property var k: Ocr.result && Ocr.result.kanji ? Ocr.result.kanji : null
							visible: popup.showKanji && k !== null
							width: parent.width
							spacing: 4
							Sep { width: parent.width }
							Row {
								width: parent.width
								spacing: Theme.pad
								Txt {
									text: kanjiBlock.k ? kanjiBlock.k.char : ""
									size: Theme.fontHuge * 2
									elide: Text.ElideNone
								}
								Column {
									width: parent.width - Theme.fontHuge * 2 - Theme.pad
									spacing: 2
									Txt {
										visible: !!kanjiBlock.k && (kanjiBlock.k.meanings || []).length > 0
										width: parent.width
										text: kanjiBlock.k ? (kanjiBlock.k.meanings || []).join(", ") : ""
										elide: Text.ElideNone
										wrapMode: Text.WordWrap
									}
									Txt {
										visible: !!kanjiBlock.k && (kanjiBlock.k.onyomi || []).length > 0
										width: parent.width
										text: kanjiBlock.k ? "on  " + (kanjiBlock.k.onyomi || []).join("、") : ""
										size: Theme.fontSmall
										dim: true
										elide: Text.ElideNone
										wrapMode: Text.WordWrap
									}
									Txt {
										visible: !!kanjiBlock.k && (kanjiBlock.k.kunyomi || []).length > 0
										width: parent.width
										text: kanjiBlock.k ? "kun  " + (kanjiBlock.k.kunyomi || []).join("、") : ""
										size: Theme.fontSmall
										dim: true
										elide: Text.ElideNone
										wrapMode: Text.WordWrap
									}
									Txt {
										width: parent.width
										text: {
											var k = kanjiBlock.k, p = [];
											if (!k) return "";
											if (k.strokes) p.push(k.strokes + " strokes");
											if (k.grade) p.push("grade " + k.grade);
											if (k.jlpt) p.push("JLPT N" + k.jlpt);
											if (k.freq) p.push("freq " + k.freq);
											return p.join(" · ");
										}
										visible: text !== ""
										size: Theme.fontSmall
										muted: true
										elide: Text.ElideNone
										wrapMode: Text.WordWrap
									}
								}
							}
						}
					}
				}
			}

			// ---- status chip -----------------------------------------------------
			Box {
				id: chip
				border.color: Theme.outline
				visible: win.chipHere
				width: chipRow.implicitWidth + Theme.pad * 2
				height: Theme.rowHeight
				readonly property var pos: {
					var W = win.sw, H = win.sh, g = Theme.gap;
					var r = win.anchorRegion;
					if (!r || !win.regionHere || (r[2] >= W - 4 && r[3] >= H - 4))
						return { x: (W - width) / 2, y: Theme.barHeight + g };
					var rx = r[0] - win.sx, ry = r[1] - win.sy;
					var py = ry - height - 4;
					if (py < 0) py = ry + r[3] + 4;
					if (py + height > H) py = g;
					return { x: Math.max(g, Math.min(rx, W - width - g)), y: py };
				}
				x: pos.x
				y: pos.y

				Row {
					id: chipRow
					anchors.centerIn: parent
					spacing: Theme.spacing

					Icon {
						anchors.verticalCenter: parent.verticalCenter
						glyph: Ocr.notice !== "" ? Icons.info : Ocr.watching ? Icons.eye : Icons.book
						color: Ocr.awaiting ? Theme.fgMuted : Ocr.watching ? Theme.primary : Theme.fgDim
					}
					Txt {
						visible: Ocr.notice !== ""
						anchors.verticalCenter: parent.verticalCenter
						text: Ocr.notice
					}
					Txt {
						visible: Ocr.notice === "" && Ocr.watching
						anchors.verticalCenter: parent.verticalCenter
						text: "auto"
						color: Theme.primary
					}
					Txt {
						visible: Ocr.notice === "" && !win.chipInside
						anchors.verticalCenter: parent.verticalCenter
						dim: true
						text: Ocr.lines.length + (Ocr.lines.length === 1 ? " line" : " lines")
					}
					Txt {
						visible: Ocr.notice === "" && Ocr.scan !== null && !win.chipInside
						anchors.verticalCenter: parent.verticalCenter
						muted: true
						mono: true
						text: Ocr.scan ? Ocr.scan.ms.total + " ms" : ""
					}
					Item {
						anchors.verticalCenter: parent.verticalCenter
						width: Theme.rowHeight - 8
						height: width
						Rectangle {
							anchors.fill: parent
							radius: Theme.roundingSmall
							color: closeArea.containsMouse ? Theme.surfaceTop : "transparent"
							Behavior on color { ColorAnimation { duration: Theme.animFast } }
						}
						Icon {
							anchors.centerIn: parent
							glyph: Icons.close
							color: closeArea.containsMouse ? Theme.error : Theme.fgDim
						}
						MouseArea {
							id: closeArea
							anchors.fill: parent
							hoverEnabled: true
							cursorShape: Qt.PointingHandCursor
							onClicked: Ocr.clear()
						}
					}
				}
			}
		}
	}
}

