-- Compiled from Luau: ReplicatedStorage/Shared/Network/RealtimeUdpTransport.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Compiled with roblox-ts v3.0.0
local TS = require(game:GetService("ReplicatedStorage"):WaitForChild("rbxts_include"):WaitForChild("RuntimeLib"))
--[[
	*
	 * Realtime render/physics transport — UDP family only (ANC-555).
	 *
	 * Lock:
	 *   render frames + physics ticks  → WebRTC DataChannel (unreliable) and/or WebTransport
	 *   world status / evolution / PSA → Kafka/HTTP (NOT this module)
	 *
	 * Roblox Studio itself does not expose raw UDP sockets to Luau. Realtime packets
	 * arrive via the cloud-gaming / HRO edge which terminates WebRTC/WebTransport and
	 * hands decoded frames to Main (EditableImage / React). This module is the
	 * contract + client stub Main uses when talking to that edge / Lumina internal UDP NLB.
	 *
	 * Hosts (web only — never localhost):
	 *   edge hint:  lumina-engine-prod.siperstudios.com
	 *   LB IP:      129.159.173.198 (ops / DNS — prefer hostname)
	 
]]
local luminaApiBase = TS.import(script, game:GetService("ReplicatedStorage"), "Shared", "Constants", "ExperienceHosts").luminaApiBase
local REALTIME_UDP = {
	luminaEngineHost = luminaApiBase(),
	ociLoadBalancerIp = "129.159.173.198",
	webtransportUdpPort = 443,
	webtransportTargetPort = 3443,
	webrtcStunPort = 3478,
}
--[[
	*
	 * Prefer WebTransport for bulk unreliable datagrams (QUIC).
	 * Prefer WebRTC DataChannel when browser/peer already has an ICE session
	 * (lower setup cost if a call is live; higher NAT cost otherwise).
	 
]]
local function preferChannel(hasLivePeerConnection)
	if hasLivePeerConnection then
		return "webrtc-data"
	end
	return "webtransport"
end
local function assertRealtimeKind(kind)
	if kind ~= "render" and kind ~= "physics" then
		error(`RealtimeUdpTransport: kind {kind} must be render|physics — world events use Kafka`)
	end
end
--[[
	*
	 * Studio/Luau cannot open raw UDP. Encode intent for the HRO/edge bridge.
	 * The edge owns the actual WebRTC/WebTransport sockets.
	 
]]
local function buildEdgeForwardHint(kind, seq)
	assertRealtimeKind(kind)
	return `udp://{REALTIME_UDP.luminaEngineHost}/realtime?kind={kind}&seq={seq}&via=webtransport`
end
--* Lumina contract URL (HTTPS control plane — not the datagram socket). 
local function realtimeContractUrl()
	return `{REALTIME_UDP.luminaEngineHost}/api/lumina/realtime/udp/contract`
end
--[[
	*
	 * Apply an RGBA u8 frame buffer onto an EditableImage host.
	 * Callers must already have validated kind === "render" via assertRealtimeKind.
	 
]]
local function applyRenderFrame(host, pixels)
	local expected = host.width * host.height * 4
	if buffer.len(pixels) < expected then
		error(`RealtimeUdpTransport: render frame too small ({buffer.len(pixels)} < {expected})`)
	end
	host:write(pixels)
end
return {
	preferChannel = preferChannel,
	assertRealtimeKind = assertRealtimeKind,
	buildEdgeForwardHint = buildEdgeForwardHint,
	realtimeContractUrl = realtimeContractUrl,
	applyRenderFrame = applyRenderFrame,
	REALTIME_UDP = REALTIME_UDP,
}
