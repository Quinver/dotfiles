import QtQuick
import qs.config
import qs.services
import qs.widgets

// AI button (hidden when neither the local LLM nor usage data is available): opens the AI panel (local LLM controls + Claude / opencode usage).
// Middle click toggles the desktop assistant (or the local LLM when the assistant script is missing); the colour shows state.
BarButton {
	property var screen
	visible: Ui.usable("ai")
	width: visible ? implicitWidth : 0
	icon: Icons.robot
	popout: "ai"
	color: Llm.assistantState === "up" ? Theme.ok : Llm.assistantState === "starting" ? Theme.warn : Llm.assistantState === "partial" ? Theme.error : Llm.state === "up" ? Theme.ok : Llm.state === "connecting" ? Theme.warn : Llm.state === "unhealthy" ? Theme.error : Theme.fgDim
	text: Llm.assistantState === "up" ? "VA" : Llm.assistantState === "starting" ? "…" : Llm.assistantState === "partial" ? "!" : Llm.state === "up" ? "LLM" : Llm.state === "connecting" ? "…" : Llm.state === "unhealthy" ? "!" : ""
	onMiddleClicked: if (Llm.assistantAvailable) Llm.assistantToggle(); else if (Llm.available) Llm.toggle()
}
