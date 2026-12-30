-- Compiled from Luau: ReplicatedStorage/Shared/LensHud/StallNotice.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Small notice while the connection to Lumina is lost and the controls are locked.
local RunService = game:GetService("RunService")
local LensClient = require(script.Parent.Parent.LensStream.Client)

local StallNotice = {}

function StallNotice.mount(screen: Instance)
    local label = Instance.new("TextLabel")
    label.Name = "StallNotice"
    label.AnchorPoint = Vector2.new(0.5, 0)
    label.Position = UDim2.new(0.5, 0, 0, 16)
    label.Size = UDim2.fromOffset(230, 30)
    label.BackgroundColor3 = Color3.fromRGB(12, 14, 20)
    label.BackgroundTransparency = 0.1
    label.BorderSizePixel = 0
    label.Font = Enum.Font.GothamBold
    label.TextColor3 = Color3.fromRGB(255, 255, 255)
    label.TextSize = 13
    label.Text = "Connection lost. Reconnecting..."
    label.Visible = false
    label.ZIndex = 90
    Instance.new("UICorner", label).CornerRadius = UDim.new(0, 8)
    label.Parent = screen
    local watch = RunService.Heartbeat:Connect(function()
        local stalled = LensClient.stalled()
        if label.Visible ~= stalled then
            label.Visible = stalled
        end
    end)
    return {
        destroy = function()
            watch:Disconnect()
            label:Destroy()
        end,
    }
end

return StallNotice
