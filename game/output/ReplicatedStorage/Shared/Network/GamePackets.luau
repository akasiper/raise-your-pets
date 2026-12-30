-- Compiled from Luau: ReplicatedStorage/Shared/Network/GamePackets.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- Stands in for the Playground's GamePackets, of which the shared LensViewport uses only
-- firePlayerLook. The Playground server counts those packets for its logs and nothing else, so
-- Raise Your Pets does not send them and does not need the Packet package.
local function firePlayerLook(_x: number, _y: number, _z: number) end

return table.freeze({ firePlayerLook = firePlayerLook })
