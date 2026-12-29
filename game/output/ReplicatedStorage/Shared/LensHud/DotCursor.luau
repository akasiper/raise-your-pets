-- Compiled from Luau: ReplicatedStorage/Shared/LensHud/DotCursor.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--[[
	White circular cursor (gray while pressed). Gui overlay aligned to GetMouseLocation.
	Requires ScreenGui.IgnoreGuiInset = true so coords match without inset math.
]]
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")

local DotCursor = {}

local SIZE = 14

function DotCursor.mount(screen: ScreenGui)
    UserInputService.MouseIconEnabled = false

    local root = Instance.new("Frame")
    root.Name = "DotCursor"
    root.BackgroundTransparency = 1
    root.BorderSizePixel = 0
    root.Size = UDim2.fromOffset(SIZE, SIZE)
    root.AnchorPoint = Vector2.new(0.5, 0.5)
    root.Position = UDim2.fromOffset(0, 0)
    root.ZIndex = 1000
    root.Active = false
    root.Selectable = false
    root.Parent = screen

    local ring = Instance.new("Frame")
    ring.Name = "Ring"
    ring.BackgroundColor3 = Color3.new(0, 0, 0)
    ring.BorderSizePixel = 0
    ring.Size = UDim2.fromScale(1, 1)
    ring.ZIndex = 1000
    ring.Active = false
    ring.Parent = root
    local ringCorner = Instance.new("UICorner")
    ringCorner.CornerRadius = UDim.new(1, 0)
    ringCorner.Parent = ring

    local fill = Instance.new("Frame")
    fill.Name = "Fill"
    fill.BackgroundColor3 = Color3.new(1, 1, 1)
    fill.BorderSizePixel = 0
    fill.AnchorPoint = Vector2.new(0.5, 0.5)
    fill.Position = UDim2.fromScale(0.5, 0.5)
    fill.Size = UDim2.fromOffset(SIZE - 4, SIZE - 4)
    fill.ZIndex = 1001
    fill.Active = false
    fill.Parent = root
    local fillCorner = Instance.new("UICorner")
    fillCorner.CornerRadius = UDim.new(1, 0)
    fillCorner.Parent = fill

    local conns = {}

    local function setPressed(p: boolean)
        fill.BackgroundColor3 = if p then Color3.fromRGB(160, 160, 160) else Color3.new(1, 1, 1)
    end

    local function sync()
        local m = UserInputService:GetMouseLocation()
        root.Position = UDim2.fromOffset(m.X, m.Y)
    end

    table.insert(conns, RunService.RenderStepped:Connect(sync))
    table.insert(
        conns,
        UserInputService.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 then
                setPressed(true)
            end
        end)
    )
    table.insert(
        conns,
        UserInputService.InputEnded:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 then
                setPressed(false)
            end
        end)
    )

    sync()

    return {
        root = root,
        destroy = function()
            for _, c in conns do
                pcall(function()
                    c:Disconnect()
                end)
            end
            table.clear(conns)
            if root.Parent then
                root:Destroy()
            end
            UserInputService.MouseIconEnabled = true
        end,
    }
end

return DotCursor
