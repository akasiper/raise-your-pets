-- Compiled from Luau: ReplicatedStorage/Shared/Constants/LensConfig.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- The one switch for the Lens Renderer in Raise Your Pets, in Studio and on live servers alike.
--
-- true:  the Lens Renderer takes over the screen and the controls and shows Lumina's planet.
--        Lumina gives this game no ship, cube or ball.
-- false: no lens code runs and nothing is sent to Lumina.
return table.freeze({
    ENABLED = true,
})
