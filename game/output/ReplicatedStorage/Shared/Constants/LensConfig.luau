-- Compiled from Luau: ReplicatedStorage/Shared/Constants/LensConfig.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- The one switch for the Lens Renderer in Raise Your Pets.
--
-- false: no lens code runs, nothing is sent to Lumina, and the game plays as it always did.
-- true:  the Lens Renderer takes over the screen and the controls and shows Lumina's planet,
--        exactly as in the Experiences Playground.
return table.freeze({
    ENABLED = false,
})
