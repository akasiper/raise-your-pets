-- Compiled from Luau: Workspace/UI/EditableImages/LensSurface.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Compiled with roblox-ts v3.0.0
--[[
	*
	 * Lens present surface: one frame (any size) shown through 1..N EditableImage tiles.
	 *
	 * Roblox caps each EditableImage side at 1024, so 720p and up are split into a grid of
	 * tiles laid edge to edge (integer pixel edges, so there are no seams). The surface covers
	 * its parent like ScaleType.Crop and stays hidden until shown, so a new resolution can be
	 * written before it replaces the old one (no black frames while switching).
	 
]]
local AssetService = game:GetService("AssetService")
--* Largest EditableImage side Roblox allows. 
local MAX_TILE_SIDE = 1024
local function splits(total, count)
	local edges = {}
	do
		local i = 0
		local _shouldIncrement = false
		while true do
			if _shouldIncrement then
				i += 1
			else
				_shouldIncrement = true
			end
			if not (i <= count) then
				break
			end
			local _arg0 = math.floor((total * i) / count)
			table.insert(edges, _arg0)
		end
	end
	return edges
end
--* Returns undefined when the device cannot allocate the images (memory budget, API off). 
local function createLensSurface(parent, width, height)
	local cols = math.ceil(width / MAX_TILE_SIDE)
	local rows = math.ceil(height / MAX_TILE_SIDE)
	local xs = splits(width, cols)
	local ys = splits(height, rows)
	local root = Instance.new("Frame")
	root.Name = `LensSurface{width}x{height}`
	root.BackgroundTransparency = 1
	root.BorderSizePixel = 0
	root.AnchorPoint = Vector2.new(0.5, 0.5)
	root.Position = UDim2.fromScale(0.5, 0.5)
	root.Visible = false
	root.ZIndex = parent.ZIndex
	local tiles = {}
	local ok, err = pcall(function()
		do
			local ty = 0
			local _shouldIncrement = false
			while true do
				if _shouldIncrement then
					ty += 1
				else
					_shouldIncrement = true
				end
				if not (ty < rows) then
					break
				end
				do
					local tx = 0
					local _shouldIncrement_1 = false
					while true do
						if _shouldIncrement_1 then
							tx += 1
						else
							_shouldIncrement_1 = true
						end
						if not (tx < cols) then
							break
						end
						local x0 = xs[tx + 1]
						local y0 = ys[ty + 1]
						local w = xs[tx + 2] - x0
						local h = ys[ty + 2] - y0
						local image = AssetService:CreateEditableImage({
							Size = Vector2.new(w, h),
						})
						local label = Instance.new("ImageLabel")
						label.Name = `Tile{tx}_{ty}`
						label.BackgroundTransparency = 1
						label.BorderSizePixel = 0
						label.ScaleType = Enum.ScaleType.Stretch
						label.ResampleMode = Enum.ResamplerMode.Pixelated
						label.ImageContent = Content.fromObject(image)
						label.ZIndex = parent.ZIndex
						label.Parent = root
						local single = cols == 1 and rows == 1
						local _arg0 = {
							x0 = x0,
							y0 = y0,
							w = w,
							h = h,
							image = image,
							label = label,
							scratch = if single then nil else buffer.create(w * h * 4),
						}
						table.insert(tiles, _arg0)
					end
				end
			end
		end
	end)
	if not ok then
		for _, tile in tiles do
			tile.image:Destroy()
		end
		root:Destroy()
		warn(`[LensSurface] {width}x{height} unavailable on this device: {err}`)
		return nil
	end
	-- Cover the parent (same math as ScaleType.Crop) with integer tile edges.
	local layout = function()
		local size = parent.AbsoluteSize
		if size.X <= 0 or size.Y <= 0 then
			return nil
		end
		local scale = math.max(size.X / width, size.Y / height)
		local cw = math.round(width * scale)
		local ch = math.round(height * scale)
		root.Size = UDim2.fromOffset(cw, ch)
		for _, tile in tiles do
			local left = math.round(tile.x0 * scale)
			local top = math.round(tile.y0 * scale)
			local right = math.round((tile.x0 + tile.w) * scale)
			local bottom = math.round((tile.y0 + tile.h) * scale)
			tile.label.Position = UDim2.fromOffset(left, top)
			tile.label.Size = UDim2.fromOffset(right - left, bottom - top)
		end
	end
	layout()
	local resized = parent:GetPropertyChangedSignal("AbsoluteSize"):Connect(layout)
	root.Parent = parent
	local stride = width * 4
	return {
		width = width,
		height = height,
		tiles = #tiles,
		show = function(self)
			root.Visible = true
		end,
		write = function(self, pixels)
			for _, tile in tiles do
				local scratch = tile.scratch
				if not scratch then
					tile.image:WritePixelsBuffer(Vector2.new(0, 0), Vector2.new(tile.w, tile.h), pixels)
					continue
				end
				local rowBytes = tile.w * 4
				local src = tile.y0 * stride + tile.x0 * 4
				local dst = 0
				do
					local y = 0
					local _shouldIncrement = false
					while true do
						if _shouldIncrement then
							y += 1
						else
							_shouldIncrement = true
						end
						if not (y < tile.h) then
							break
						end
						buffer.copy(scratch, dst, pixels, src, rowBytes)
						src += stride
						dst += rowBytes
					end
				end
				tile.image:WritePixelsBuffer(Vector2.new(0, 0), Vector2.new(tile.w, tile.h), scratch)
			end
		end,
		destroy = function(self)
			resized:Disconnect()
			for _, tile in tiles do
				tile.image:Destroy()
			end
			root:Destroy()
		end,
	}
end
return {
	createLensSurface = createLensSurface,
	MAX_TILE_SIDE = MAX_TILE_SIDE,
}
