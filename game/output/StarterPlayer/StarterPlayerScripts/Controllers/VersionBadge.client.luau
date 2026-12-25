-- Compiled from Luau: StarterPlayer/StarterPlayerScripts/Controllers/VersionBadge.client.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui") :: PlayerGui

local versionModule = ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Version") :: ModuleScript
local version = require(versionModule) :: string

local screen = Instance.new("ScreenGui")
screen.Name = "VersionBadge"
screen.ResetOnSpawn = false
screen.IgnoreGuiInset = true
screen.DisplayOrder = 120
screen.Parent = playerGui

local label = Instance.new("TextLabel")
label.Name = "VersionText"
label.AnchorPoint = Vector2.new(0, 1)
label.Position = UDim2.new(0, 12, 1, -12)
label.Size = UDim2.fromOffset(92, 24)
label.BackgroundColor3 = Color3.fromRGB(16, 20, 30)
label.BackgroundTransparency = 0.18
label.BorderSizePixel = 0
label.Font = Enum.Font.GothamMedium
label.TextSize = 13
label.TextColor3 = Color3.fromRGB(236, 242, 255)
label.Text = "V" .. version
label.Parent = screen
