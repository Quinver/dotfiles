pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import qs.config
import qs.services

// Client for the voice companion daemon (NDJSON over a unix socket, see
// contract/DAEMON.md). Owns the connection and all UI state;
// overlays/Companion.qml draws it, bar/CompanionModule.qml shows a glyph.
//   Companion.listen(true|false|"toggle") / talk() / stop() / newChat() / setPersona(id)
//   Companion.hold(on, reason)             shell-side pause; fullscreen hold is automatic
//   Companion.run("show"|"hide"|"toggle"|"listen"|"mute"|"unmute"|"talk"|"stop"|"new"|"reset"|"status")  (IPC entry point)
//   Companion.run("snapshot")              force re-upload of the avatar snapshot to the server persona (see uploadAvatar)
//   Companion.run("snapshot")  also forces the model-bundle upload (see "persona avatar" below)
//   Companion.run("room"|"room-on"|"room-off")   toggle / set room mode (fullscreen view of her space, see overlays/Companion.qml)
// `connected` false means the daemon is not running (retried every 3 s).
Singleton {
	id: root

	readonly property string sockPath: Quickshell.env("COMPANION_SOCK") || (Quickshell.env("XDG_RUNTIME_DIR") + "/companion.sock")

	property bool connected: false
	property string state: "idle"           // idle listening hearing thinking speaking muted error offline
	property bool listening: false          // user hands-free switch
	property bool held: false               // daemon is paused by a shell-side hold
	property real level: 0                  // 0..1 mic (hearing) or playback (speaking) level
	property var persona: null              // {id, name}
	property var mood: null                 // {valence, arousal, energy, label} or null
	property string server: "up"            // "up" | "auth" | "down"
	property string transcript: ""          // current turn
	property string reply: ""               // tokens of the current turn, reset on the next `hearing`
	property string replyKind: ""           // non-empty while `reply` is a spoken reaction (`said`), e.g. "game.started"
	property string lastSentence: ""
	property string error: ""
	// Affect framework (server-owned emotion state, see contract/DAEMON.md)
	property var affect: null               // last `affect` object or null
	property string expression: "neutral"   // vocabulary: neutral happy excited calm sleepy annoyed angry sad shy surprised thinking smug worried curious bored lonely love proud
	property string emotion: ""             // current emotion name ("" = none, expression comes from mood)
	property real emotionIntensity: 0
	property string toolLine: ""            // "tool name" shown briefly after a `tool` event
	// reply without sound tags like [laughter]; the daemon sends `display`, this strips any left in the text
	readonly property string replyDisplay: root.reply.replace(/\[[a-z]+(-[a-z]+)*\]\s*/gi, "")

	// Emotions expire via expires_at (epoch s or ISO); without it they hold 45 s.
	function expiryMs(o, dflt) {
		var e = o.expires_at;
		if (e === undefined || e === null || e === "") return dflt;
		var t = typeof e === "number" ? (e < 1e11 ? e * 1000 : e) : Date.parse(e);
		return isNaN(t) ? dflt : Math.max(0, t - Date.now());
	}
	function clearEmotion() { root.emotion = ""; root.emotionIntensity = 0; root.expression = "neutral"; }
	Timer { id: emotionTimer; onTriggered: root.clearEmotion() }
	Timer { id: toolTimer; interval: 4000; onTriggered: root.toolLine = "" }
	property var lastReaction: null         // last `reaction` object
	property bool overlayHidden: false      // user hid the overlay (IPC / bar / button)
	property bool room: false               // room mode: fullscreen own space on her screen
	onOverlayHiddenChanged: if (overlayHidden) room = false

	signal motion(string name)              // a motion to play (reaction.motion / emotion.motion), vocabulary below
	readonly property var motionVocabulary: ["nod", "shake", "wave", "bounce", "tilt", "surprised", "sigh", "stretch"]
	signal reacted(var r)                   // a server reaction arrived (r.say may be set; the daemon speaks it)
	signal summon()                         // overlay should come to the focused screen
	signal snapshotRequested()              // IPC `snapshot`: the overlay should grab and upload now
	signal resetPosition()                  // overlay should forget this screen's dragged position

	readonly property string stateLine: {
		if (!connected) return "Companion daemon not running";
		if (server === "auth") return "API key missing";
		if (held) return "Paused: fullscreen";
		if (state === "offline" || server === "down") return "Server unreachable";
		if (state === "error") return error !== "" ? error : "Server unreachable";
		if (state === "hearing") return "Hearing you";
		if (state === "thinking") return "Thinking...";
		if (state === "speaking") return "Speaking";
		if (state === "muted") return "Muted";
		if (state === "listening") return "Listening";
		return "Idle";
	}

	// ---- transport ---------------------------------------------------------
	function send(obj) {
		if (!connected) return false;
		sock.write(JSON.stringify(obj) + "\n");
		sock.flush();
		return true;
	}

	function listen(on) { send({ cmd: "listen", on: on }); }
	function talk() { send({ cmd: "talk" }); }
	function stop() { send({ cmd: "stop" }); }
	function newChat() { root.reply = ""; root.replyKind = ""; root.transcript = ""; send({ cmd: "new" }); }
	function setPersona(id) { send({ cmd: "persona", id: id }); }
	function hold(on, reason) { send({ cmd: "hold", on: on, reason: reason || "shell" }); }

	function applySnapshot(o) {
		root.state = o.state || "idle";
		root.listening = !!o.listening;
		root.held = !!o.held;
		root.persona = o.persona || null;
		root.mood = o.mood || null;
		root.server = o.server || "up";
		applyAffect(o.affect);
		if (o.last) { root.transcript = o.last.transcript || ""; root.reply = o.last.reply || ""; }
	}

	function applyAffect(a) {
		root.affect = a || null;
		if (!a) { root.expression = "neutral"; root.emotion = ""; root.emotionIntensity = 0; return; }
		root.expression = a.expression || "neutral";
		root.emotion = a.emotion && a.emotion.name ? a.emotion.name : "";
		root.emotionIntensity = a.emotion && a.emotion.intensity !== undefined ? a.emotion.intensity : 0;
		var m = a.mood;
		if (m && typeof m === "object")
			root.mood = { valence: m.valence, arousal: m.arousal, energy: m.energy, label: m.label };
	}

	function onLine(text) {
		var o;
		try { o = JSON.parse(text); } catch (e) { return; }
		if (o.ev === "snapshot") {
			applySnapshot(o);
		} else if (o.ev === "state") {
			if (o.state === "hearing" && root.state !== "hearing") { root.reply = ""; root.replyKind = ""; root.transcript = ""; root.lastSentence = ""; root.overlayHidden = false; }
			if (o.state !== "error") root.error = "";
			if (o.server) root.server = o.server;
			root.state = o.state;
			if (o.listening !== undefined) root.listening = !!o.listening;
			if (o.held !== undefined) root.held = !!o.held;
			if (o.state !== "hearing" && o.state !== "speaking") root.level = 0;
		} else if (o.ev === "level") {
			root.level = Math.max(0, Math.min(1, o.v || 0));
		} else if (o.ev === "transcript") {
			if (!o.ignored) root.transcript = o.text || "";
		} else if (o.ev === "token") {
			// A real reply never appends to a spoken reaction line.
			if (root.replyKind !== "") { root.reply = ""; root.replyKind = ""; }
			root.reply += (o.display !== undefined ? o.display : o.text) || "";
		} else if (o.ev === "said") {
			// A reaction line the daemon is speaking (only while no turn is in flight): show it like a reply.
			root.transcript = "";
			root.reply = (o.display !== undefined ? o.display : o.text) || "";
			root.replyKind = o.kind || o.source || "reaction";
		} else if (o.ev === "sentence") {
			root.lastSentence = o.text || "";
		} else if (o.ev === "mood") {
			root.mood = { valence: o.valence, arousal: o.arousal, energy: o.energy, label: o.label };
		} else if (o.ev === "affect") {
			applyAffect(o);
		} else if (o.ev === "emotion") {
			if (o.name) {
				root.expression = o.name;
				root.emotion = o.name;
				root.emotionIntensity = o.intensity !== undefined ? o.intensity : 0.7;
				emotionTimer.interval = Math.max(1, expiryMs(o, 45000));
				emotionTimer.restart();
			}
			if (o.motion && motionVocabulary.indexOf(o.motion) >= 0) root.motion(o.motion);
		} else if (o.ev === "reaction") {
			root.lastReaction = o;
			if (o.expression) {
				root.expression = o.expression;
				emotionTimer.interval = Math.max(1, expiryMs(o, 45000));
				emotionTimer.restart();
			}
			root.reacted(o);
			if (o.motion && motionVocabulary.indexOf(o.motion) >= 0) root.motion(o.motion);
		} else if (o.ev === "tool") {
			root.toolLine = (o.ok === false ? "tool failed: " : "tool: ") + (o.name || "");
			toolTimer.restart();
		} else if (o.ev === "persona") {
			root.persona = { id: o.id, name: o.name };
		} else if (o.ev === "error") {
			root.error = o.message || "";
		}
	}

	Socket {
		id: sock
		path: root.sockPath
		parser: SplitParser { onRead: data => root.onLine(data) }
		onConnectedChanged: {
			root.connected = connected;
			if (connected) {
				root.sentHold = false;
				root.send({ cmd: "subscribe" });
				root.syncHold();
			} else {
				root.state = "idle";
				root.level = 0;
				root.held = false;
			}
		}
	}
	Timer {
		interval: 3000
		repeat: true
		running: true
		triggeredOnStart: true
		onTriggered: if (!sock.connected) sock.connected = true
	}

	// ---- fullscreen hold ---------------------------------------------------
	property bool sentHold: false
	// Screen the overlay is on (set by overlays/Companion.qml). Only a fullscreen app on HER screen pauses
	// her; a game fullscreen on another monitor does not.
	property var overlayScreen: null
	readonly property bool wantHold: Settings.opt("companionHoldInFullscreen", true) && Windows.fullscreenOn(overlayScreen || Ui.focusedScreen())
	onWantHoldChanged: syncHold()
	function syncHold() {
		if (!connected || wantHold === sentHold) return;
		sentHold = wantHold;
		hold(wantHold, "fullscreen");
	}

	// ---- IPC ---------------------------------------------------------------
	function run(action) {
		if (action === "show") { overlayHidden = false; summon(); }
		else if (action === "hide") overlayHidden = true;
		else if (action === "toggle") { overlayHidden = !overlayHidden; if (!overlayHidden) summon(); }
		else if (action === "room") room = !room;
		else if (action === "room-on") { overlayHidden = false; room = true; }
		else if (action === "room-off") room = false;
		else if (action === "listen") listen("toggle");
		else if (action === "mute") listen(false);
		else if (action === "unmute") listen(true);
		else if (action === "talk") talk();
		else if (action === "stop") stop();
		else if (action === "new") newChat();
		else if (action === "reset") resetPosition();
		else if (action === "snapshot") { snapshotRequested(); refreshAvatar(true); }
		return connected ? state + (listening ? " (listening)" : "") + ": " + stateLine : stateLine;
	}

	// ---- persona avatar snapshot upload ------------------------------------
	// The overlay grabs the rendered Live2D item to `snapshotPng`; uploadAvatar() then sets the active
	// persona's avatar metadata (kind live2d, ref = model folder) and PUTs the PNG as its preview, which makes
	// the server write the `appearance` text (contract/AVATAR.md). Skipped when the model file (path + mtime + size)
	// is unchanged since the last upload (key in ~/.local/state/qshell/companion-avatar.key) unless forced.
	// The API key never appears in argv: it is piped to `curl -H @-`.
	readonly property string snapshotPng: Settings.home + "/.cache/qshell/companion-avatar.png"
	readonly property string avatarKeyState: Settings.home + "/.local/state/qshell/companion-avatar.key"
	readonly property string avatarKeyFile: Settings.home + "/.local/state/qshell/va.key"
	property bool avatarUploading: false
	property var uploadArgs: []

	function uploadAvatar(modelFile, ref, force) {
		var url = Settings.opt("assistantUrl", "");
		if (avatarUploading || url === "") return;
		avatarUploading = true;
		uploadArgs = [url, avatarKeyFile, snapshotPng, modelFile, ref,
			avatarKeyState, force ? "1" : "0", persona && persona.id ? persona.id : ""];
		uploader.running = true;
	}

	Process {
		running: true
		command: ["mkdir", "-p", root.snapshotPng.substring(0, root.snapshotPng.lastIndexOf("/"))]
	}

	Process {
		id: uploader
		command: ["sh", "-c", `
url=$1; kf=$2; png=$3; m=$4; ref=$5; ks=$6; force=$7; fallback=$8
[ -f "$png" ] && [ -f "$m" ] && [ -r "$kf" ] || { echo "skip: missing input"; exit 0; }
key="$m $(stat -c '%Y %s' "$m")"
if [ "$force" != 1 ] && [ "$(cat "$ks" 2>/dev/null)" = "$key" ]; then echo "unchanged"; exit 0; fi
auth() { printf 'Authorization: Bearer %s\n' "$(tr -d '\r\n ' < "$kf")"; }
id=$(auth | curl -fsS -m 8 -H @- "$url/v1/personas" | jq -r '([.[] | select(.active)][0].id) // empty') || { echo "persona lookup failed"; exit 1; }
[ -n "$id" ] || id=$fallback
[ -n "$id" ] || { echo "no active persona"; exit 1; }
body=$(jq -nc --arg r "$ref" --arg e "$(basename "$m")" '{kind:"live2d",ref:$r,entry:$e}')
auth | curl -fsS -m 10 -o /dev/null -X PUT -H @- -H 'Content-Type: application/json' --data "$body" "$url/v1/personas/$id/avatar" || { echo "meta upload failed"; exit 1; }
auth | curl -fsS -m 30 -o /dev/null -X PUT -H @- -H 'Content-Type: image/png' --data-binary @"$png" "$url/v1/personas/$id/avatar/preview" || { echo "preview upload failed"; exit 1; }
mkdir -p "$(dirname "$ks")" && printf '%s' "$key" > "$ks"
echo "uploaded to $id"
`, "sh"].concat(root.uploadArgs)
		stdout: StdioCollector {
			onStreamFinished: { console.log("Companion avatar snapshot: " + text.trim()); root.avatarUploading = false; }
		}
		onExited: root.avatarUploading = false
	}
	// ---- persona avatar: render from the server (contract/AVATAR.md) ----------------------------------------------------
	// On start and on persona change the active persona's `avatar` is read. Decision, in order:
	//   kind live2d + `ref` equals a local model folder  -> local model (avatarMode "local", avatarName = ref)
	//   bundle                                           -> files downloaded to ~/.cache/qshell/avatars/<id>/<updated_at>/ (avatarMode "bundle", avatarModelPath)
	//   preview                                          -> static image (avatarMode "preview", avatarPreviewPath)
	//   else                                             -> local default (option companionAvatar)
	// A server avatar without a bundle gets the local model folder zipped and PUT once per key (persona id + model
	// folder file list/mtime/size; ~/.local/state/qshell/companion-bundle.key); IPC `snapshot` forces it.
	// The API key is piped to `curl -H @-` and never appears in argv.
	readonly property string avatarCacheDir: Settings.home + "/.cache/qshell/avatars"
	readonly property string bundleKeyState: Settings.home + "/.local/state/qshell/companion-bundle.key"
	readonly property string localAvatarDefault: Settings.opt("companionAvatar", "snow-bear-girl")
	property string avatarMode: "local"        // "local" | "bundle" | "preview"
	property string avatarName: ""             // local model folder to use ("" = the option default)
	property string avatarModelPath: ""        // bundle: absolute path of the downloaded model3.json
	property string avatarPreviewPath: ""      // preview: absolute path of the downloaded image
	property bool avatarBusy: false
	property bool avatarForce: false
	property string avatarPersonaId: ""        // persona the current avatar state was resolved for
	property var avatarArgs: []
	readonly property string personaId: persona && persona.id ? String(persona.id) : ""
	onPersonaIdChanged: if (personaId !== "") refreshAvatar(false)
	onConnectedChanged: if (connected && personaId !== "" && avatarPersonaId === "") refreshAvatar(false)

	function refreshAvatar(force) {
		var url = Settings.opt("assistantUrl", "");
		if (url === "") return;
		if (avatarBusy) { avatarRefreshAgain = true; avatarForce = avatarForce || !!force; return; }
		avatarBusy = true;
		avatarForce = !!force;
		avatarArgs = [url, avatarKeyFile, personaId, Quickshell.shellDir + "/assets/companion"];
		avatarFetch.running = true;
	}
	property bool avatarRefreshAgain: false
	function avatarDone() {
		avatarBusy = false;
		if (avatarRefreshAgain) { avatarRefreshAgain = false; refreshAvatar(avatarForce); }
	}

	function applyAvatarInfo(info) {
		if (!info || info.err || !info.id) { avatarDone(); return; }
		avatarPersonaId = info.id;
		var av = info.avatar || null, locals = info.locals || [];
		var uploadId = info.id;
		if (av && av.kind === "live2d" && av.ref && locals.indexOf(av.ref) >= 0) {
			avatarMode = "local"; avatarName = av.ref;
		} else if (av && av.bundle && av.entry) {
			avatarName = "";
			bundleArgs = [Settings.opt("assistantUrl", ""), avatarKeyFile, info.id, String(av.updated_at || "0"), av.entry, avatarCacheDir];
			bundleDl.running = true;
			return;                                  // avatarDone() after the download
		} else if (av && av.preview) {
			avatarName = "";
			bundleArgs = [Settings.opt("assistantUrl", ""), avatarKeyFile, info.id, String(av.updated_at || "0"), "", avatarCacheDir];
			bundleDl.running = true;
			return;
		} else {
			avatarMode = "local"; avatarName = "";
		}
		// Local model in use and the server has no bundle: publish it (once per key).
		if (avatarMode === "local" && !(av && av.bundle) && locals.indexOf(localAvatarDefault) >= 0) {
			var name = avatarName !== "" ? avatarName : localAvatarDefault;
			bundleUpArgs = [Settings.opt("assistantUrl", ""), avatarKeyFile, info.id,
				Quickshell.shellDir + "/assets/companion/" + name + "/model", bundleKeyState, avatarForce ? "1" : "0", name];
			bundleUp.running = true;
			return;
		}
		avatarDone();
	}

	Process {
		id: avatarFetch
		command: ["sh", "-c", `
url=$1; kf=$2; pid=$3; assets=$4
[ -r "$kf" ] || { echo '{"err":"nokey"}'; exit 0; }
auth() { printf 'Authorization: Bearer %s\n' "$(tr -d '\r\n ' < "$kf")"; }
list=$(auth | curl -fsS -m 8 -H @- "$url/v1/personas") || { echo '{"err":"lookup"}'; exit 0; }
id=$(printf '%s' "$list" | jq -r '([.[] | select(.active)][0].id) // empty')
[ -n "$id" ] || id=$pid
[ -n "$id" ] || { echo '{"err":"nopersona"}'; exit 0; }
rec=$(auth | curl -fsS -m 8 -H @- "$url/v1/personas/$id") || { echo '{"err":"persona"}'; exit 0; }
locals=$(for d in "$assets"/*/model; do ls "$d"/*.model3.json >/dev/null 2>&1 && basename "$(dirname "$d")"; done | jq -Rsc 'split("\n") | map(select(. != ""))')
printf '%s' "$rec" | jq -c --arg id "$id" --argjson locals "$locals" '{id: $id, avatar: (.avatar // null), locals: $locals}'
`, "sh"].concat(root.avatarArgs)
		stdout: StdioCollector {
			onStreamFinished: {
				var info = null;
				try { info = JSON.parse(text.trim().split("\n").pop()); } catch (e) { console.warn("Companion avatar: bad fetch output"); }
				root.applyAvatarInfo(info);
			}
		}
		onExited: code => { if (code !== 0) root.avatarDone(); }
	}

	// Downloads the bundle listed by the entry model3.json (or the preview image when entry is empty) into the cache.
	property var bundleArgs: []
	Process {
		id: bundleDl
		command: ["sh", "-c", `
url=$1; kf=$2; id=$3; ua=$4; entry=$5; cache=$6
case "$id$ua$entry" in *..*|/*) echo "ERR bad path"; exit 0;; esac
auth() { printf 'Authorization: Bearer %s\n' "$(tr -d '\r\n ' < "$kf")"; }
enc() { printf '%s' "$1" | jq -Rr 'split("/") | map(@uri) | join("/")'; }
base="$cache/$id/$ua"
if [ -z "$entry" ]; then
  mkdir -p "$base" || exit 0
  if [ ! -s "$base/preview" ]; then
    auth | curl -fsS -m 30 -H @- -o "$base/preview.tmp" "$url/v1/personas/$id/avatar/preview" && mv -f "$base/preview.tmp" "$base/preview" || { echo "ERR preview"; exit 0; }
  fi
  echo "OK preview $base/preview"; exit 0
fi
if [ -f "$base/.complete" ]; then echo "OK model $base/$entry"; exit 0; fi
tmp="$cache/$id/.tmp-$$"; rm -rf "$tmp"; mkdir -p "$tmp"
trap 'rm -rf "$tmp"' EXIT
get() { mkdir -p "$tmp/$(dirname "$1")" && auth | curl -fsS -m 120 -H @- -o "$tmp/$1" "$url/v1/personas/$id/avatar/files/$(enc "$1")"; }
get "$entry" || { echo "ERR entry"; exit 0; }
edir=$(dirname "$entry")
jq -r '.FileReferences | [.Moc, .Physics, .Pose, .DisplayInfo, (.Textures[]?), (.Expressions[]?.File), (.Motions[]?[]?.File)] | .[] | select(. != null and . != "")' "$tmp/$entry" > "$tmp/.list" || { echo "ERR model3"; exit 0; }
while IFS= read -r f; do
  case "$f" in *..*|/*) continue;; esac
  rel=$f; [ "$edir" = . ] || rel="$edir/$f"
  get "$rel" || { echo "ERR file $rel"; exit 0; }
done < "$tmp/.list"
rm -f "$tmp/.list"; touch "$tmp/.complete"
rm -rf "$base"; mkdir -p "$(dirname "$base")"; mv "$tmp" "$base" || { echo "ERR mv"; exit 0; }
trap - EXIT
find "$cache/$id" -mindepth 1 -maxdepth 1 ! -name "$ua" -exec rm -rf {} +
echo "OK model $base/$entry"
`, "sh"].concat(root.bundleArgs)
		stdout: StdioCollector {
			onStreamFinished: {
				var line = text.trim().split("\n").pop();
				var m = line.match(/^OK (model|preview) (.+)$/);
				if (m && m[1] === "model") { root.avatarModelPath = m[2]; root.avatarMode = "bundle"; }
				else if (m) { root.avatarPreviewPath = m[2]; root.avatarMode = "preview"; }
				else { console.warn("Companion avatar download: " + line); root.avatarMode = "local"; }
				root.avatarDone();
			}
		}
		onExited: code => { if (code !== 0) root.avatarDone(); }
	}

	// Zips the local model folder (files at the zip root) and PUTs it as the persona's bundle, then sets the metadata.
	property var bundleUpArgs: []
	Process {
		id: bundleUp
		command: ["sh", "-c", `
url=$1; kf=$2; id=$3; dir=$4; ks=$5; force=$6; ref=$7
[ -d "$dir" ] && [ -r "$kf" ] || { echo "skip: missing input"; exit 0; }
entry=$(cd "$dir" && ls ./*.model3.json 2>/dev/null | head -1 | sed 's|^\./||')
[ -n "$entry" ] || { echo "skip: no model3.json"; exit 0; }
key="$id $dir $(cd "$dir" && find . -type f -printf '%p %T@ %s\n' | sort | sha1sum | cut -d' ' -f1)"
if [ "$force" != 1 ] && [ "$(cat "$ks" 2>/dev/null)" = "$key" ]; then echo "unchanged"; exit 0; fi
z=$(mktemp --suffix=.zip -u); trap 'rm -f "$z"' EXIT
if command -v zip >/dev/null 2>&1; then (cd "$dir" && zip -qr "$z" . -x '*.orig')
elif command -v bsdtar >/dev/null 2>&1; then (cd "$dir" && bsdtar -a -cf "$z" --exclude '*.orig' *)
else echo "skip: no zip or bsdtar"; exit 0; fi
[ "$(stat -c %s "$z")" -le 67108864 ] || { echo "skip: bundle over 64 MB"; exit 0; }
auth() { printf 'Authorization: Bearer %s\n' "$(tr -d '\r\n ' < "$kf")"; }
auth | curl -fsS -m 180 -o /dev/null -X PUT -H @- -H 'Content-Type: application/zip' --data-binary @"$z" "$url/v1/personas/$id/avatar/bundle" || { echo "bundle upload failed"; exit 1; }
body=$(jq -nc --arg r "$ref" --arg e "$entry" '{kind:"live2d",ref:$r,entry:$e}')
auth | curl -fsS -m 10 -o /dev/null -X PUT -H @- -H 'Content-Type: application/json' --data "$body" "$url/v1/personas/$id/avatar" || { echo "meta upload failed"; exit 1; }
mkdir -p "$(dirname "$ks")" && printf '%s' "$key" > "$ks"
echo "bundle uploaded to $id"
`, "sh"].concat(root.bundleUpArgs)
		stdout: StdioCollector {
			onStreamFinished: { console.log("Companion avatar bundle: " + text.trim()); root.avatarDone(); }
		}
		onExited: code => { if (code !== 0) root.avatarDone(); }
	}
}
