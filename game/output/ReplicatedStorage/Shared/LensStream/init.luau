-- Compiled from Luau: ReplicatedStorage/Shared/LensStream/init.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- LensStream: moves Lumina's Lens stream (Lumina WebAssembly/Rust/docs/lens-stream-protocol.md)
-- between the Lumina host, the Roblox server relay and the client Lens Renderer. It encodes,
-- decodes and forwards bytes; every outcome comes from Lumina. Prediction (LensPredict) only
-- fills the time until Lumina's answer arrives.
--
-- Data source flag: ReplicatedStorage attribute LENS_DATA_SOURCE = "lumina" | "local-luau"
-- (default "lumina"; "local-luau" only turns the stream off, there is no local world any more).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LensStream = {}

LensStream.FLAG = "LENS_DATA_SOURCE"
LensStream.LUMINA = "lumina"
LensStream.LOCAL = "local-luau"
LensStream.DEFAULT = LensStream.LUMINA

-- Hash of the wire layout this code reads and writes (Lumina `GET /api/lumina/stream/contract`,
-- WebAssembly/Rust/docs/wire-v2.md). The relay refuses a Lumina that speaks another one.
LensStream.SCHEMA_HASH = "03a6e63727310e65"

LensStream.REMOTES = "LensStream"
LensStream.INPUT = "Input" -- UnreliableRemoteEvent, client -> server, 0x73 CLIENT_INPUT
LensStream.SNAPSHOT = "Snapshot" -- UnreliableRemoteEvent, server -> client, 0x01 FRAME
LensStream.MESH = "Mesh" -- RemoteEvent, server -> client, 0x01 FRAME (terrain, definitions, light)
LensStream.PEERS = "Peers" -- UnreliableRemoteEvent, server -> client, Peers message
LensStream.EDITS = "Edits" -- RemoteEvent, server -> client, (0x45 EDITS?, all of them?, settled)
LensStream.SETTINGS = "Settings" -- RemoteEvent, client -> server, planet settings patch
LensStream.TERRAFORM = "Terraform" -- RemoteEvent, client -> server, (add, brush, pick ray, number)
-- ReplicatedStorage attribute: JSON of Lumina's planet `settings` reply (settings, presets,
-- spawn sun) for the world the relay streams.
LensStream.WORLD = "LENS_WORLD"

function LensStream.source(): string
    local v = ReplicatedStorage:GetAttribute(LensStream.FLAG)
    return if v == LensStream.LUMINA then LensStream.LUMINA else LensStream.LOCAL
end

function LensStream.useLumina(): boolean
    return LensStream.source() == LensStream.LUMINA
end

return LensStream
