-- Compiled from Luau: StarterPlayer/StarterPlayerScripts/Controllers/LensRenderer.controller.client.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Starts the Lens Renderer for this player when LensConfig.ENABLED is true. Nothing else loads it.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Constants = ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Constants")
local LensConfig = require(Constants:WaitForChild("LensConfig"))

-- This game has no ship, so the shared renderer's ship panels stay hidden whatever Lumina sends.
local SHIP_PANELS = { ShipGauge = true, RollSensitivity = true }

local function hideShipPanel(panel: Instance)
    if not SHIP_PANELS[panel.Name] or not panel:IsA("GuiObject") then
        return
    end
    panel.Visible = false
    panel:GetPropertyChangedSignal("Visible"):Connect(function()
        if panel.Visible then
            panel.Visible = false
        end
    end)
end

local function hideShipHud(gui: Instance)
    if gui.Name ~= "LensViewportGui" then
        return
    end
    gui.ChildAdded:Connect(hideShipPanel)
    for _, panel in gui:GetChildren() do
        hideShipPanel(panel)
    end
end

if LensConfig.ENABLED then
    local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
    playerGui.ChildAdded:Connect(hideShipHud)
    local ui = Workspace:WaitForChild("UI")
    require(ui:WaitForChild("LensViewport")).startLensViewport()
end
