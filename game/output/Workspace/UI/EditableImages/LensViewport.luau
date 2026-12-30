-- Compiled from Luau: Workspace/UI/EditableImages/LensViewport.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Compiled with roblox-ts v3.0.0
local TS = require(game:GetService("ReplicatedStorage"):WaitForChild("rbxts_include"):WaitForChild("RuntimeLib"))
--[[
	*
	 * Lens Viewport — Closed Dev primary world view (ANC-400).
	 *
	 * 3D+depth in Lens engine; EditableImage is present-only.
	 *   GUI → ImageLabel → EditableImage → WritePixelsBuffer
	 *
	 * This file never builds render data itself: the planet (density terrain, caves, marching
	 * cubes, LOD, terraform), physics, camera, comic shading (halftone / crosshatch / ink,
	 * sun shadows) and the screen matrix all come from the Lens Renderer planet session
	 * (Shared/LensRenderer). It forwards raw input, shows the HUD and writes finished frames.
	 *
	 * Renderer (Display settings): GPU (default) hands the Lens Renderer's chunk meshes to Roblox, which
	 * draws them on the device's graphics chip at native screen resolution (LensHud/GpuPlanet);
	 * Classic comic is the exact halftone software renderer below.
	 *
	 * Frame source for the classic renderer (exactly one fullscreen view):
	 *   1. UDP edge `LensRenderFrame` (kind "render", seq, payload) while frames keep arriving.
	 *   2. Otherwise the Lens Renderer renders the planet locally, split into row
	 *      bands across Parallel Luau Actors (LensHud/LensBands), one thread as fallback.
	 *
	 * Streamed payloads are Lumina Frame Codec (LFC1) containers, encoded by Lumina and only
	 * decoded here (Shared/Codec/LuminaFrameDecoder): ANC-321 chunks are reassembled first,
	 * Base90 strings are unwrapped, and raw RGBA8 buffers are still accepted.
	 *
	 * UDP frames use the stream contract, 384×216: 82,944 px, 331,776 B per frame. The local
	 * render size is Auto (dynamic resolution) or a fixed size picked in Display settings (gear),
	 * up to 4K; sizes above 1024 per side are presented as EditableImage tiles (LensSurface).
	 * The surface crop-scales to fill any aspect ratio without distortion.
	 
]]
local Environment = TS.import(script, game:GetService("ReplicatedStorage"), "Shared", "Constants", "Environment").default
local channelLog = TS.import(script, game:GetService("ReplicatedStorage"), "Shared", "Libs", "LogChannels").channelLog
local assertRealtimeKind = TS.import(script, game:GetService("ReplicatedStorage"), "Shared", "Network", "RealtimeUdpTransport").assertRealtimeKind
local createLensSurface = TS.import(script, game:GetService("Workspace"), "UI", "EditableImages", "LensSurface").createLensSurface
local ContextActionService = game:GetService("ContextActionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local StarterGui = game:GetService("StarterGui")
local Stats = game:GetService("Stats")
local LENS_WIDTH = 384
local LENS_HEIGHT = 216
--* Hold the last UDP frame this long before falling back to the local guest. 
local UDP_STALE_SECONDS = 0.5
local LOOK_SEND_INTERVAL = 0.1
--* Look updates are skipped unless the view turned more than ~2 degrees (or this long passed). 
local LOOK_MIN_DOT = math.cos(math.rad(2))
local LOOK_HEARTBEAT_SECONDS = 2
local STATS_INTERVAL = 0.25
--* Seconds between controls-hint rebuilds while the escape readout (live m/s) is shown. 
local HINT_INTERVAL = 0.1
local TERRAFORM_BRUSH_RADIUS = 2
--* Pixels the mouse must travel with a button held before it becomes a camera drag. 
local DRAG_THRESHOLD = 5
local DRAG_RADIANS_PER_PIXEL = 0.01
local ARROW_RADIANS_PER_SECOND = 1.85
local ZOOM_METERS_PER_NOTCH = 2.5
--* Parallel Luau row bands (one Actor each). More bands than cores lets Roblox balance cheap sky rows against costly ground rows. 
local LENS_BAND_WORKERS = 24
--* Fewest band workers: even one core keeps rendering off the main (physics/input) thread. 
local LENS_BAND_WORKERS_MIN = 2
--* How often the worker count is matched to the cores the device actually gives us. 
local WORKER_CHECK_SECONDS = 4
--* Bands queueing this far behind the slowest one means more workers than cores. 
local WORKER_QUEUEING_HIGH = 2.5
--[[
	*
	 * Dynamic resolution levels (16:9), finest first: smaller pixels make the pixel-art look subtler.
	 * 1024x576 is the largest 16:9 EditableImage (Roblox caps each side at 1024).
	 
]]
local LENS_LEVELS = { { 1024, 576 }, { 960, 540 }, { 896, 504 }, { 768, 432 }, { 640, 360 }, { 576, 324 }, { 512, 288 }, { 448, 252 }, { 384, 216 } }
local LENS_START_LEVEL = 6
local RES_CHECK_SECONDS = 2
--* Drop to a coarser level when the 1 s FPS average falls below this. 
local RES_DOWN_FPS = 52
--* Try a finer level only at full FPS and when the slowest band, scaled to it, fits this budget. 
local RES_UP_FPS = 58
local RES_UP_BAND_MS = 13.5
--* Ignore the spawn/streaming hitch right after joining. 
local RES_WARMUP_SECONDS = 8
--* After dropping a level, wait this long before trying finer ones again. 
local RES_UP_COOLDOWN = 15
--* Fixed sizes offered in Display settings (gear), lowest first; Auto is listed before them. 
local LENS_RESOLUTIONS = { {
	label = "216p",
	width = 384,
	height = 216,
}, {
	label = "288p",
	width = 512,
	height = 288,
}, {
	label = "360p",
	width = 640,
	height = 360,
}, {
	label = "432p",
	width = 768,
	height = 432,
}, {
	label = "540p",
	width = 960,
	height = 540,
}, {
	label = "576p",
	width = 1024,
	height = 576,
}, {
	label = "720p HD",
	width = 1280,
	height = 720,
}, {
	label = "1080p Full HD",
	width = 1920,
	height = 1080,
}, {
	label = "1440p 2K",
	width = 2560,
	height = 1440,
}, {
	label = "2160p 4K",
	width = 3840,
	height = 2160,
} }
--* Fixed size every session starts at (players can still pick Auto or another size). 
local DEFAULT_RESOLUTION_LABEL = "720p HD"
--* Give up on a resolution switch whose band workers have not produced a frame by then. 
local SWITCH_TIMEOUT_SECONDS = 20
--* Lumina comic effects (all drawn by Lumina into the frame; each on by default). 
--* Lumina comic print shading (baked into the resolve; each on by default). 
--* Settings rows for the print shading toggles, in panel order. 
local SHADING_TOGGLES = { {
	id = "hueShift",
	label = "Hue-shifted shadows",
	detail = "cool shadows, warm lights",
}, {
	id = "benDay",
	label = "Ben-Day colour dots",
	detail = "coloured dots in the lighter halftones",
}, {
	id = "misregister",
	label = "Misregistration",
	detail = "colour plates printed slightly off the ink",
}, {
	id = "stipple",
	label = "Stippling",
	detail = "blue-noise dots in the darkest shadows",
}, {
	id = "contour",
	label = "Contour hatching",
	detail = "hatch lines follow the surface",
}, {
	id = "grain",
	label = "Paper grain",
	detail = "riso specks on the page",
}, {
	id = "rim",
	label = "Rim lines",
	detail = "light lines on silhouettes against distance",
} }
--* Lumina's escape readout (m/s) for the controls line; Lumina decides bound / escaped and when to show it. 
local function escapeHint(e)
	if not e or not e.show then
		return ""
	end
	if e.state == "escaped" then
		return "Escaped planet gravity"
	end
	local _velocity = e.velocity
	local _exp = string.format("%.1f", _velocity)
	local _speed = e.speed
	local head = `Escape velocity {_exp} m/s · you {string.format("%.1f", _speed)} m/s`
	local _result
	if e.state == "escaping" then
		_result = `{head} · climb clear of the terrain`
	else
		local _remaining = e.remaining
		_result = `{head} · {string.format("%.1f", _remaining)} m/s to go`
	end
	return _result
end
--* LensHud modules are plain Luau tables: every member is dot-called, never `:`. 
local function sharedModule(...)
	local path = { ... }
	local node = ReplicatedStorage:WaitForChild("Shared")
	for _, name in path do
		node = node:WaitForChild(name)
	end
	return node
end
local function allowLensViewport()
	return Environment:IsDevClose() or Environment:IsDevOpen()
end
local function ensureFrameEvent()
	local folder = ReplicatedStorage:FindFirstChild("LensRealtime")
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "LensRealtime"
		folder.Parent = ReplicatedStorage
	end
	local ev = folder:FindFirstChild("LensRenderFrame")
	if not ev then
		ev = Instance.new("BindableEvent")
		ev.Name = "LensRenderFrame"
		ev.Parent = folder
	end
	return ev
end
--* The Lens view replaces the Roblox 3D view, so the avatar must not move or show. 
local function suppressRobloxAvatar(player)
	pcall(function()
		return StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Backpack, false)
	end)
	local camera = game.Workspace.CurrentCamera
	if camera then
		camera.CameraType = Enum.CameraType.Scriptable
	end
	-- Roblox's own mouse lock sinks both Shift keys (and fights over MouseBehavior); the Lens
	-- has its own shift lock on Right Shift and boosts on Left Shift.
	pcall(function()
		player.DevEnableMouseLock = false
	end)
	task.spawn(function()
		local scripts = player:WaitForChild("PlayerScripts", 8)
		local _result = scripts
		if _result ~= nil then
			_result = _result:FindFirstChild("PlayerModule")
		end
		local playerModule = _result
		if not playerModule then
			return nil
		end
		pcall(function()
			local pm = require(playerModule)
			pm:GetControls():Disable()
		end)
	end)
end
local function mountGui(playerGui)
	local _result = playerGui:FindFirstChild("LensViewportGui")
	if _result ~= nil then
		_result:Destroy()
	end
	local _result_1 = playerGui:FindFirstChild("LensCursorGui")
	if _result_1 ~= nil then
		_result_1:Destroy()
	end
	local screen = Instance.new("ScreenGui")
	screen.Name = "LensViewportGui"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	-- Behind every HUD ScreenGui (portrait, menus) so they stay on top.
	screen.DisplayOrder = -10
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	local label = Instance.new("ImageLabel")
	label.Name = "LensImage"
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundColor3 = Color3.new(0, 0, 0)
	label.BorderSizePixel = 0
	label.ScaleType = Enum.ScaleType.Crop
	label.ResampleMode = Enum.ResamplerMode.Pixelated
	label.Parent = screen
	screen.Parent = playerGui
	-- Dot cursor above every other GUI; IgnoreGuiInset so it sits exactly on the mouse.
	local cursorScreen = Instance.new("ScreenGui")
	cursorScreen.Name = "LensCursorGui"
	cursorScreen.ResetOnSpawn = false
	cursorScreen.IgnoreGuiInset = true
	cursorScreen.DisplayOrder = 1000
	cursorScreen.Parent = playerGui
	return {
		screen = screen,
		label = label,
		cursorScreen = cursorScreen,
	}
end
--* Inverse of the Crop scale: GUI pixel → frame pixel (for picking only). 
local function guiToFrame(label, gx, gy, width, height)
	local size = label.AbsoluteSize
	if size.X <= 0 or size.Y <= 0 then
		return nil
	end
	local scale = math.max(size.X / width, size.Y / height)
	local offX = (size.X - width * scale) / 2
	local offY = (size.Y - height * scale) / 2
	local px = (gx - label.AbsolutePosition.X - offX) / scale
	local py = (gy - label.AbsolutePosition.Y - offY) / scale
	if px < 0 or py < 0 or px >= width or py >= height then
		return nil
	end
	return Vector2.new(px, py)
end
local function keyAxis(positive, negative)
	return (if UserInputService:IsKeyDown(positive) then 1 else 0) - (if UserInputService:IsKeyDown(negative) then 1 else 0)
end
local function networkStats()
	local ping = 0
	local recv = 0
	local send = 0
	pcall(function()
		ping = Players.LocalPlayer:GetNetworkPing() * 1000
	end)
	pcall(function()
		recv = Stats.DataReceiveKbps
		send = Stats.DataSendKbps
	end)
	return {
		ping = ping,
		recv = recv,
		send = send,
	}
end
local started = false
local function startLensViewport()
	if started then
		return nil
	end
	if not allowLensViewport() then
		print(`[LensViewport] skipped (GameId={game.GameId} PlaceId={game.PlaceId}; Closed/Open Dev only)`)
		return nil
	end
	started = true
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui")
	suppressRobloxAvatar(player)
	local _binding = mountGui(playerGui)
	local screen = _binding.screen
	local label = _binding.label
	local cursorScreen = _binding.cursorScreen
	local level = LENS_START_LEVEL
	local _binding_1 = LENS_LEVELS[level + 1]
	local frameW = _binding_1[1]
	local frameH = _binding_1[2]
	local firstSurface = createLensSurface(label, frameW, frameH)
	if not firstSurface then
		error(`[LensViewport] could not create the {frameW}x{frameH} lens image`)
	end
	local surface = firstSurface
	surface:show()
	local lensRenderer = require(sharedModule("LensRenderer"))
	local lfc = require(sharedModule("Codec", "LuminaFrameDecoder"))
	local packets = require(sharedModule("Network", "GamePackets"))
	local statsHudModule = require(sharedModule("LensHud", "StatsHud"))
	local planetHudModule = require(sharedModule("LensHud", "PlanetHud"))
	local dotCursorModule = require(sharedModule("LensHud", "DotCursor"))
	local lensBandsModule = require(sharedModule("LensHud", "LensBands"))
	local settingsHudModule = require(sharedModule("LensHud", "SettingsHud"))
	local gpuPlanetModule = require(sharedModule("LensHud", "GpuPlanet"))
	local shipGaugeModule = require(sharedModule("LensHud", "ShipGauge"))
	local log = channelLog("LensViewport")
	-- The planet is Lumina's (server seed, shared by everyone in the server).
	local session = lensRenderer.newPlanetSession(frameW, frameH)
	--* Workers per pool, matched at runtime to the device's usable cores (phones have few). 
	local bandWorkers = LENS_BAND_WORKERS
	local workersCheckAt = os.clock() + RES_WARMUP_SECONDS
	local startBands = function(w, h)
		local ok, pool = pcall(function()
			return lensBandsModule.start(session, w, h, bandWorkers, player:WaitForChild("PlayerScripts"))
		end)
		if ok then
			if pool then
				log.emit("render", "band_pool_start", {
					width = w,
					height = h,
					band_threads = bandWorkers,
				})
			end
			return pool
		end
		log.warn("band_pool_unavailable", {
			width = w,
			height = h,
			error = tostring(pool),
			fallback = "one_thread",
		})
		return nil
	end
	local bands = startBands(frameW, frameH)
	--* UDP frames always arrive at the transport size. 
	local frameBytes = LENS_WIDTH * LENS_HEIGHT * 4
	local resCheckAt = os.clock() + RES_WARMUP_SECONDS
	local lowChecks = 0
	local resUpAllowedAt = 0
	local terraformTool = "none"
	local statsHud = statsHudModule.mount(screen)
	local planetHud
	planetHud = planetHudModule.mount(screen, {
		onTool = function(tool)
			if tool ~= terraformTool then
				log.emit("ui", "terraform_tool_select", {
					from = terraformTool,
					to = tool,
				})
			end
			terraformTool = tool
		end,
		onSettings = function(settings)
			session:setSettings(settings)
			local applied = session:getSettings()
			planetHud.setSettingsDisplay(applied)
			log.emit("terrain", "terrain_settings", {
				settings = applied,
			})
		end,
	})
	planetHud.setSettingsDisplay(session:getSettings())
	dotCursorModule.mount(cursorScreen)
	--* 1 = Auto (dynamic resolution), n = LENS_RESOLUTIONS[n - 2]. 
	local selected = 1
	--* A message shown in place of the live status for a few seconds. 
	local note = ""
	local noteUntil = 0
	local settingsHud
	local showNote = function(text)
		note = text
		noteUntil = os.clock() + 4
		settingsHud.setStatus(text)
		log.emit("ui", "ui_note", {
			text = text,
		})
	end
	local requestSize = function()
		return false
	end
	local resolutionOptions = { {
		label = "Auto",
		detail = "sharpest that holds 60 FPS",
	} }
	for _, r in LENS_RESOLUTIONS do
		local _arg0 = {
			label = r.label,
			detail = `{r.width}×{r.height}`,
		}
		table.insert(resolutionOptions, _arg0)
	end
	--[[
		*
			 * "cpu": classic comic software renderer (EditableImage, the default); "cel": the same renderer
			 * with flat cel tones (no halftone dots or hatching, cheaper); "gpu": Roblox's 3D engine.
			 
	]]
	local renderer = "cpu"
	local comicStyle = true
	--* Settings toggle (on by default): Right Shift may switch shift lock on and off. 
	local shiftLockEnabled = true
	--* Mouse locked to the centre: it turns the camera, the avatar faces it and the ship flies where it looks. Starts off. 
	local shiftLockActive = false
	--* Lumina comic effects, forwarded to the session as toggled in settings. 
	local effects = {
		krackle = true,
		speedLines = true,
	}
	--* Lumina print shading, forwarded to the session as toggled in settings. 
	local shading = {
		hueShift = true,
		benDay = true,
		misregister = true,
		stipple = true,
		contour = true,
		grain = true,
		rim = true,
	}
	local isShadingToggle = function(id)
		return shading[id] ~= nil
	end
	local gpu
	local setShiftLockActive = function(active)
		local was = shiftLockActive
		shiftLockActive = active and shiftLockEnabled
		if shiftLockActive ~= was then
			log.emit("physics", "shift_lock_toggle", {
				shift_lock = shiftLockActive,
			})
		end
		if not shiftLockActive then
			UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		end
	end
	local refreshModes
	local toggleShiftLockEnabled = function()
		shiftLockEnabled = not shiftLockEnabled
		log.emit("ui", "settings_shift_lock_enabled", {
			enabled = shiftLockEnabled,
		})
		if not shiftLockEnabled then
			setShiftLockActive(false)
		end
		refreshModes()
	end
	refreshModes = function()
		local modes = {
			gpu = renderer == "gpu",
			cpu = renderer == "cpu",
			cel = renderer == "cel",
			comic = comicStyle,
			shiftlock = shiftLockEnabled,
			krackle = effects.krackle,
			speedLines = effects.speedLines,
		}
		local labels = {
			comic = `  Comic style: {if comicStyle then "On" else "Off"}  <font size="11" color="#A8B4CC">cel tones + ink (GPU)</font>`,
			shiftlock = `  Shift lock: {if shiftLockEnabled then "On" else "Off"}  <font size="11" color="#A8B4CC">R-Shift locks the mouse to turn the camera</font>`,
			krackle = `  Kirby krackle: {if effects.krackle then "On" else "Off"}  <font size="11" color="#A8B4CC">black energy dots on particles (not the sun)</font>`,
			speedLines = `  Speed lines: {if effects.speedLines then "On" else "Off"}  <font size="11" color="#A8B4CC">ink streaks when flying fast</font>`,
		}
		for _, t in SHADING_TOGGLES do
			modes[t.id] = shading[t.id]
			labels[t.id] = `  {t.label}: {if shading[t.id] then "On" else "Off"}  <font size="11" color="#A8B4CC">{t.detail}</font>`
		end
		settingsHud.setModes(modes, labels)
	end
	local setRenderer = function(mode)
		if mode == "gpu" then
			if not gpu then
				local ok, handle = pcall(function()
					return gpuPlanetModule.start(session, lensRenderer.PlanetDraw.PALETTE, game:GetService("Workspace"))
				end)
				if not ok then
					log.warn("gpu_renderer_unavailable", {
						error = tostring(handle),
					})
					showNote("GPU renderer isn't available on this device")
					return nil
				end
				gpu = handle
				gpu.setComic(comicStyle)
			else
				gpu.setVisible(true)
			end
			label.Visible = false
		else
			local _result = gpu
			if _result ~= nil then
				_result.setVisible(false)
			end
			label.Visible = true
			session:setStyle(if mode == "cel" then "cel" else "comic")
			session:resize(frameW, frameH)
			resCheckAt = os.clock() + RES_CHECK_SECONDS
		end
		if mode ~= renderer then
			log.emit("render", "renderer_mode_change", {
				from = renderer,
				to = mode,
			})
		end
		renderer = mode
		refreshModes()
	end
	local chooseResolution = function() end
	local _exp = function(index)
		return chooseResolution(index)
	end
	local _array = { {
		id = "cel",
		label = "Cel shading only",
		detail = "flat tones, no halftones (faster)",
	}, {
		id = "cpu",
		label = "Classic comic",
		detail = "Lens Renderer software path (default)",
	}, {
		id = "gpu",
		label = "GPU",
		detail = "Roblox 3D engine + Roblox lighting",
	}, {
		id = "comic",
		label = "Comic style",
		detail = "cel tones + ink (GPU)",
	}, {
		id = "shiftlock",
		label = "Shift lock",
		detail = "R-Shift locks the mouse to turn the camera",
	}, {
		id = "krackle",
		label = "Kirby krackle",
		detail = "black energy dots on particles (not the sun)",
	}, {
		id = "speedLines",
		label = "Speed lines",
		detail = "ink streaks when flying fast",
	} }
	local _length = #_array
	table.move(SHADING_TOGGLES, 1, #SHADING_TOGGLES, _length + 1, _array)
	settingsHud = settingsHudModule.mount(screen, resolutionOptions, _exp, _array, function(id)
		if id == "shiftlock" then
			toggleShiftLockEnabled()
		elseif id == "comic" then
			comicStyle = not comicStyle
			log.emit("ui", "settings_comic_style", {
				comic = comicStyle,
			})
			local _result = gpu
			if _result ~= nil then
				_result.setComic(comicStyle)
			end
			refreshModes()
		elseif id == "krackle" or id == "speedLines" then
			effects[id] = not effects[id]
			session:setEffects(effects)
			log.emit("ui", "settings_comic_effect", {
				effect = id,
				enabled = effects[id],
			})
			refreshModes()
		elseif isShadingToggle(id) then
			shading[id] = not shading[id]
			session:setShading(shading)
			log.emit("ui", "settings_comic_effect", {
				effect = id,
				enabled = shading[id],
				kind = "shading",
			})
			refreshModes()
		else
			setRenderer(id)
		end
	end)
	chooseResolution = function(index)
		local _object = {}
		local _left = "option"
		local _result = resolutionOptions[index]
		if _result ~= nil then
			_result = _result.label
		end
		local _condition = _result
		if _condition == nil then
			_condition = tostring(index)
		end
		_object[_left] = _condition
		_object.from = `{frameW}x{frameH}`
		log.emit("ui", "settings_resolution_select", _object)
		if renderer == "gpu" then
			setRenderer("cpu")
		end
		if index == 1 then
			level = LENS_START_LEVEL
			local _binding_2 = LENS_LEVELS[level + 1]
			local w = _binding_2[1]
			local h = _binding_2[2]
			requestSize(w, h)
			lowChecks = 0
			resUpAllowedAt = 0
			resCheckAt = os.clock() + RES_CHECK_SECONDS
		else
			local r = LENS_RESOLUTIONS[index - 1]
			if not requestSize(r.width, r.height) then
				showNote(`{r.label} ({r.width}×{r.height}) isn't available on this device`)
				return nil
			end
		end
		selected = index
		settingsHud.setSelected(index)
	end
	settingsHud.setSelected(selected)
	setRenderer("cpu")
	local shipHint = Instance.new("TextLabel")
	shipHint.Name = "ShipHint"
	shipHint.AnchorPoint = Vector2.new(0.5, 1)
	shipHint.Position = UDim2.new(0.5, 0, 1, -76)
	-- Sized to its text (two lines in the ship) so it stays clear of the bottom-right speed gauge.
	shipHint.Size = UDim2.new(0, 0, 0, 0)
	shipHint.AutomaticSize = Enum.AutomaticSize.XY
	shipHint.LineHeight = 1.25
	shipHint.BackgroundColor3 = Color3.new(0.06, 0.08, 0.12)
	shipHint.BackgroundTransparency = 0.35
	shipHint.TextColor3 = Color3.new(0.85, 0.93, 1)
	shipHint.Font = Enum.Font.GothamMedium
	shipHint.TextSize = 15
	shipHint.Visible = false
	shipHint.ZIndex = 20
	Instance.new("UICorner", shipHint).CornerRadius = UDim.new(0, 8)
	local hintPad = Instance.new("UIPadding", shipHint)
	hintPad.PaddingLeft = UDim.new(0, 14)
	hintPad.PaddingRight = UDim.new(0, 14)
	hintPad.PaddingTop = UDim.new(0, 6)
	hintPad.PaddingBottom = UDim.new(0, 6)
	shipHint.Parent = screen
	local shipGauge = shipGaugeModule.mount(screen)
	local gaugeAt = 0
	local gaugePiloted = false
	local gaugeGear = 0
	local gaugeBoost = false
	--* "1x/1.4x/1.8x/2.2x" from Lumina's gear multipliers (constant, built once). 
	local gearList = ""
	local yaw = 0
	local pitch = 0
	local zoom = 0
	local jumpQueued = false
	local interactQueued = false
	--* In the ship: E / Q roll right / left, Space / R climb and descend, Left Shift boosts, 1-4 pick the boost gear, Backspace / Delete leaves. 
	local piloting = false
	local shipGear = 1
	local pressButton
	local pressAt = Vector2.new()
	local dragging = false
	--* Input counts since the last input_summary (plain numbers; hot also traces each event). 
	local inJumps = 0
	local inInteracts = 0
	local inClicks = 0
	local inDrags = 0
	local inZoom = 0
	local inGearKeys = 0
	local inShiftLockKeys = 0
	local inDragRadians = 0
	--* Net counters since the last net_client_stats (plain numbers). 
	local netUdpFrames = 0
	local netUdpBytes = 0
	local netUdpDropped = 0
	local netUdpStale = 0
	local netLookSent = 0
	local netTerraformSent = 0
	local netUdpLive = false
	local endDrag = function()
		if dragging then
			log.trace("input", "camera_drag_end", {
				radians = log.round(inDragRadians, 3),
			})
		end
		pressButton = nil
		dragging = false
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	end
	--* Shift lock holds the mouse at the centre, except while the settings panel needs clicking. 
	local mouseLocked = function()
		return shiftLockActive and not settingsHud.isOpen()
	end
	local terraformAt = function(gx, gy)
		if terraformTool ~= "add" and terraformTool ~= "remove" then
			return nil
		end
		local ray
		local camera = game:GetService("Workspace").CurrentCamera
		if renderer == "gpu" and camera then
			-- Native view: pick in viewport pixels (mouse location includes the top bar inset).
			local vp = camera.ViewportSize
			local mouse = UserInputService:GetMouseLocation()
			session:resize(math.floor(vp.X), math.floor(vp.Y))
			ray = { session:pickRay(mouse.X, mouse.Y) }
		else
			local framePx = guiToFrame(label, gx, gy, frameW, frameH)
			ray = if framePx then { session:pickRay(framePx.X, framePx.Y) } else nil
		end
		if not ray then
			return nil
		end
		local _binding_2 = ray
		local eye = _binding_2[1]
		local dir = _binding_2[2]
		local add = terraformTool == "add"
		session:terraformRay(eye, dir, add, TERRAFORM_BRUSH_RADIUS)
		log.emit("terrain", "terrain_terraform", {
			tool = terraformTool,
			eye = log.vec(eye),
			direction = log.vec(dir),
			brush = TERRAFORM_BRUSH_RADIUS,
		})
		netTerraformSent += 1
	end
	local clicked = false
	local click = function(input)
		inClicks += 1
		log.trace("input", "click", {
			tool = terraformTool,
			x = input.Position.X,
			y = input.Position.Y,
		})
		terraformAt(input.Position.X, input.Position.Y)
	end
	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then
			return nil
		end
		local kind = input.UserInputType
		if kind == Enum.UserInputType.MouseButton1 or kind == Enum.UserInputType.MouseButton2 then
			pressButton = kind
			pressAt = Vector2.new(input.Position.X, input.Position.Y)
			dragging = false
			-- A locked mouse looks around without a drag, so the press is already the click.
			clicked = mouseLocked() and kind == Enum.UserInputType.MouseButton1
			if clicked then
				click(input)
			end
		elseif input.KeyCode == Enum.KeyCode.Space and not piloting then
			jumpQueued = true
			inJumps += 1
			log.trace("input", "jump_press", {
				piloting = piloting,
			})
		elseif if piloting then input.KeyCode == Enum.KeyCode.Backspace or input.KeyCode == Enum.KeyCode.Delete else input.KeyCode == Enum.KeyCode.E then
			interactQueued = true
			inInteracts += 1
			log.trace("input", "interact_press", {
				piloting = piloting,
				key = input.KeyCode.Name,
			})
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType ~= pressButton then
			return nil
		end
		local wasDrag = dragging
		local button = pressButton
		endDrag()
		if not wasDrag and not clicked and button == Enum.UserInputType.MouseButton1 then
			click(input)
		end
	end)
	-- Right Shift toggles shift lock (on foot and in the ship) once Settings allows it. Bound
	-- above the PlayerModule's mouse lock so an earlier handler can't sink the key.
	ContextActionService:BindActionAtPriority("LensShiftLock", function(_, state)
		if not shiftLockEnabled or UserInputService:GetFocusedTextBox() then
			return Enum.ContextActionResult.Pass
		end
		if state == Enum.UserInputState.Begin then
			inShiftLockKeys += 1
			setShiftLockActive(not shiftLockActive)
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.ContextActionPriority.High.Value + 1, Enum.KeyCode.RightShift)
	-- 1-4 pick the ship's boost gear; only sunk while piloting so they stay free on foot.
	local gearKeys = { Enum.KeyCode.One, Enum.KeyCode.Two, Enum.KeyCode.Three, Enum.KeyCode.Four }
	ContextActionService:BindActionAtPriority("LensShipGear", function(_, state, input)
		if not piloting or UserInputService:GetFocusedTextBox() then
			return Enum.ContextActionResult.Pass
		end
		local _keyCode = input.KeyCode
		local index = (table.find(gearKeys, _keyCode) or 0) - 1
		if state == Enum.UserInputState.Begin and index >= 0 then
			inGearKeys += 1
			log.trace("input", "gear_key", {
				gear = index + 1,
			})
			shipGear = index + 1
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.ContextActionPriority.High.Value + 1, unpack(gearKeys))
	-- Space climbs in the ship (read with IsKeyDown in the input frame). Sunk only while piloting
	-- so it doesn't also jump the character; on foot it passes through untouched.
	ContextActionService:BindActionAtPriority("LensShipClimb", function()
		if not piloting or UserInputService:GetFocusedTextBox() then
			return Enum.ContextActionResult.Pass
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.ContextActionPriority.High.Value + 1, Enum.KeyCode.Space)
	UserInputService.InputChanged:Connect(function(input, processed)
		if input.UserInputType == Enum.UserInputType.MouseMovement and mouseLocked() then
			yaw += input.Delta.X * DRAG_RADIANS_PER_PIXEL * 0.5
			pitch += input.Delta.Y * DRAG_RADIANS_PER_PIXEL * 0.5
		elseif input.UserInputType == Enum.UserInputType.MouseMovement and pressButton then
			if not dragging then
				local _vector2 = Vector2.new(input.Position.X, input.Position.Y)
				local _pressAt = pressAt
				local moved = (_vector2 - _pressAt).Magnitude
				if moved < DRAG_THRESHOLD then
					return nil
				end
				dragging = true
				inDrags += 1
				inDragRadians = 0
				log.trace("input", "camera_drag_start", {
					button = if pressButton == Enum.UserInputType.MouseButton1 then "left" else "right",
				})
				UserInputService.MouseBehavior = Enum.MouseBehavior.LockCurrentPosition
			end
			yaw += input.Delta.X * DRAG_RADIANS_PER_PIXEL
			pitch += input.Delta.Y * DRAG_RADIANS_PER_PIXEL
			inDragRadians += (math.abs(input.Delta.X) + math.abs(input.Delta.Y)) * DRAG_RADIANS_PER_PIXEL
		elseif input.UserInputType == Enum.UserInputType.MouseWheel and not processed then
			zoom -= input.Position.Z * ZOOM_METERS_PER_NOTCH
			inZoom += input.Position.Z
			log.trace("input", "zoom", {
				notches = input.Position.Z,
			})
		end
	end)
	local udpFrame
	local udpSeq = -1
	local udpPresentedSeq = -1
	local udpAt = 0
	local codecLabel = "raw"
	local frameDecoder = lfc.newDecoder()
	local reassembler = lfc.newReassembler()
	local acceptFrame = function(pixels, seq, codec)
		if seq <= udpSeq then
			netUdpStale += 1
			return nil
		end
		netUdpFrames += 1
		netUdpBytes += buffer.len(pixels)
		udpFrame = pixels
		udpSeq = seq
		udpAt = os.clock()
		codecLabel = codec
	end
	ensureFrameEvent().Event:Connect(function(kind, seq, payload)
		local _kind = kind
		local _condition = typeof(_kind) ~= "string"
		if not _condition then
			local _seq = seq
			_condition = typeof(_seq) ~= "number"
		end
		if _condition then
			return nil
		end
		assertRealtimeKind(kind)
		if kind ~= "render" then
			return nil
		end
		local data
		local _payload = payload
		if typeof(_payload) == "buffer" then
			data = payload
		else
			local _payload_1 = payload
			if typeof(_payload_1) == "string" then
				local ok, decoded = pcall(function()
					return lfc.base90Decode(payload)
				end)
				if not ok then
					return nil
				end
				data = decoded
			else
				return nil
			end
		end
		if lfc.isChunk(data) then
			local whole = reassembler:push(data)
			if not whole then
				return nil
			end
			data = whole
		end
		if lfc.isContainer(data) then
			local pixels, result = frameDecoder:decode(data)
			if not pixels then
				netUdpDropped += 1
				log.warn("lfc_frame_dropped", {
					seq = seq,
					error = result,
				})
				return nil
			end
			local info = result
			if info.width ~= LENS_WIDTH or info.height ~= LENS_HEIGHT then
				netUdpDropped += 1
				return nil
			end
			local ratio = info.rawBytes / math.max(info.payloadBytes, 1)
			local _exp_1 = info.frameId
			local _exp_2 = info.profile
			local _exp_3 = info.kind
			local _arg0 = info.payloadBytes / 1024
			local _exp_4 = `lfc {_exp_2} {_exp_3} {string.format("%.1f", _arg0)}KB `
			local _exp_5 = string.format("%.0f", ratio)
			local _decodeMs = info.decodeMs
			acceptFrame(pixels, _exp_1, _exp_4 .. `{_exp_5}x dec {string.format("%.1f", _decodeMs)}ms`)
			return nil
		end
		if buffer.len(data) == frameBytes then
			acceptFrame(data, seq, "raw")
		end
	end)
	local lookSentAt = 0
	local lookSent = Vector3.zero
	local statsAt = 0
	local fpsFrames = 0
	local fpsWindowAt = os.clock()
	local fps = 0
	local fpsMin = math.huge
	local fpsMinShown = 0
	local frameMsEma = 16
	local physicsMs = 0
	local lastInfo
	local lastBandInfo
	local stepDrawn = false
	local pictures = 0
	local picturesInStep = 0
	local pictureMsEma = 0
	--* Frame source, formatted only when the stats panel or render_stats reads it. 
	local lastSourceKind = "lens-renderer"
	local lastSourceFrameId = 0
	local sourceLabel = function()
		if lastSourceKind == "udp" then
			return `udp seq={udpSeq} {codecLabel}`
		end
		if lastSourceKind == "bands" and bands then
			local _exp_1 = lastSourceFrameId
			local _exp_2 = bands.count
			local _parallelism = bands.load().parallelism
			return `guest #{_exp_1} · {_exp_2} threads (~{string.format("%.1f", _parallelism)} at once)`
		end
		if lastSourceKind == "bands" or lastSourceKind == "guest" then
			return `guest #{lastSourceFrameId}`
		end
		return lastSourceKind
	end
	--* Controls hint: rebuilt at HINT_INTERVAL (the escape readout's numbers) or at once on a discrete change. 
	local hintAt = 0
	local hintKey = ""
	-- Soft-debug log state: discrete events compare plain values each frame; samples build
	-- their fields only when LensLog says the channel is due.
	local logPiloted = false
	local logGear = shipGear
	local logEscape = "bound"
	local logChunks = -1
	local logDrawn = -1
	local logQueue = -1
	local logEdits = 0
	local logSettingsOpen = false
	local sessionWorld = session.world
	local _logSpawn = sessionWorld
	if _logSpawn ~= nil then
		_logSpawn = _logSpawn.spawnInfo
	end
	local logSpawn = _logSpawn
	--* Auto level for the current frame size (sizes the Auto list doesn't have keep the start level). 
	local levelForFrame = function()
		for i = 0, #LENS_LEVELS - 1 do
			local _binding_2 = LENS_LEVELS[i + 1]
			local w = _binding_2[1]
			local h = _binding_2[2]
			if w == frameW and h == frameH then
				return i
			end
		end
		return LENS_START_LEVEL
	end
	-- Resolution switches: the new surface and band pool warm up while the current ones keep
	-- presenting, and the swap happens only once the new size has a finished frame.
	local pending
	local cancelPending = function()
		if not pending then
			return nil
		end
		pending.bands.destroy()
		pending.surface:destroy()
		pending = nil
	end
	--* `fresh` already holds a frame (or gets one this frame), so the swap never shows black. 
	local presentFrom
	local promote = function(fresh, nextBands)
		log.emit("render", "render_resolution_change", {
			from = `{frameW}x{frameH}`,
			to = `{fresh.width}x{fresh.height}`,
			band_threads = if nextBands then nextBands.count else 1,
			auto = selected == 1,
		})
		fresh:show()
		surface:destroy()
		if bands and bands ~= nextBands then
			bands.destroy()
		end
		surface = fresh
		bands = nextBands
		frameW = fresh.width
		frameH = fresh.height
		session:resize(frameW, frameH)
		presentFrom(nextBands)
		lastBandInfo = nil
		lastInfo = nil
		local now = os.clock()
		fpsWindowAt = now
		fpsFrames = 0
		resCheckAt = now
	end
	--* A finished frame goes on the screen at once: in the render step it was made for, if the bands made it. 
	local showBandFrame = function(frame, info)
		surface:write(frame)
		lastBandInfo = info
		lastInfo = nil
		lastSourceKind = "bands"
		lastSourceFrameId = info.frameId
	end
	presentFrom = function(pool)
		if not pool then
			return nil
		end
		pool.present = function(frame, info)
			if pool ~= bands or renderer == "gpu" or (udpFrame and os.clock() - udpAt < UDP_STALE_SECONDS) then
				return nil
			end
			showBandFrame(frame, info)
			pictures += 1
			if not stepDrawn then
				picturesInStep += 1
			end
			pictureMsEma += (info.latencyMs - pictureMsEma) * 0.1
		end
	end
	presentFrom(bands)
	-- Fires after rendering: a frame finished before it was drawn in its own render step.
	RunService.PreAnimation:Connect(function()
		stepDrawn = true
	end)
	requestSize = function(w, h)
		if pending and pending.surface.width == w and pending.surface.height == h then
			return true
		end
		cancelPending()
		if w == frameW and h == frameH and (not bands or bands.count == bandWorkers) then
			return true
		end
		local fresh = createLensSurface(label, w, h)
		if not fresh then
			return false
		end
		local nextBands = if bands then startBands(w, h) else nil
		if nextBands then
			pending = {
				surface = fresh,
				bands = nextBands,
				startedAt = os.clock(),
			}
			return true
		end
		-- One-thread path: render the new size right away and swap in the same frame.
		session:resize(w, h)
		local frame = session:render()
		fresh:write(frame)
		promote(fresh, nil)
		return true
	end
	do
		for i = 0, #LENS_RESOLUTIONS - 1 do
			if LENS_RESOLUTIONS[i + 1].label == DEFAULT_RESOLUTION_LABEL then
				chooseResolution(i + 2)
				break
			end
		end
	end
	RunService.RenderStepped:Connect(function(dt)
		local now = os.clock()
		stepDrawn = false
		fpsFrames += 1
		frameMsEma += (dt * 1000 - frameMsEma) * 0.1
		fpsMin = math.min(fpsMin, 1 / math.max(dt, 1e-3))
		if now - fpsWindowAt >= 1 then
			fps = fpsFrames / (now - fpsWindowAt)
			fpsMinShown = fpsMin
			fpsMin = math.huge
			fpsFrames = 0
			fpsWindowAt = now
		end
		local arrowYaw = keyAxis(Enum.KeyCode.Right, Enum.KeyCode.Left) * ARROW_RADIANS_PER_SECOND * dt
		local arrowPitch = keyAxis(Enum.KeyCode.Down, Enum.KeyCode.Up) * ARROW_RADIANS_PER_SECOND * dt
		local typing = UserInputService:GetFocusedTextBox() ~= nil
		local locked = mouseLocked()
		if locked then
			UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		elseif shiftLockActive and not dragging then
			UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		end
		local physicsAt = os.clock()
		session:sendInput({
			moveX = if typing then 0 else keyAxis(Enum.KeyCode.D, Enum.KeyCode.A),
			moveZ = if typing then 0 else keyAxis(Enum.KeyCode.W, Enum.KeyCode.S),
			jump = jumpQueued,
			ascend = if typing or not piloting then 0 else (if UserInputService:IsKeyDown(Enum.KeyCode.Space) then 1 else 0) - (if UserInputService:IsKeyDown(Enum.KeyCode.R) then 1 else 0),
			roll = if typing or not piloting then 0 else keyAxis(Enum.KeyCode.E, Enum.KeyCode.Q),
			rollSensitivity = shipGauge.rollSensitivity(),
			interact = interactQueued,
			boost = not typing and piloting and UserInputService:IsKeyDown(Enum.KeyCode.LeftShift),
			gear = shipGear,
			shiftLock = locked,
			yaw = yaw + arrowYaw,
			pitch = pitch + arrowPitch,
			zoom = zoom,
		}, dt)
		physicsMs = (os.clock() - physicsAt) * 1000
		yaw = 0
		pitch = 0
		zoom = 0
		jumpQueued = false
		interactQueued = false
		local ship = session:shipStatus()
		piloting = ship.piloted
		local escapeState = if ship.escape then ship.escape.state else "bound"
		if ship.piloted ~= logPiloted then
			logPiloted = ship.piloted
			log.emit("physics", if ship.piloted then "ship_enter" else "ship_exit", {
				gear = ship.gear,
				ship_speed = ship.speed,
			})
		end
		if ship.gear ~= logGear then
			log.emit("physics", "ship_gear_change", {
				from = logGear,
				to = ship.gear,
				gear_mult = ship.gearMult,
				max_speed = ship.maxSpeed,
			})
			logGear = ship.gear
		end
		if escapeState ~= logEscape then
			log.emit("physics", "escape_state_change", {
				from = logEscape,
				to = escapeState,
				v_esc = if ship.escape then log.round(ship.escape.velocity, 2) else 0,
				speed = if ship.escape then log.round(ship.escape.speed, 2) else 0,
				detach = if ship.escape then ship.escape.detach else 0,
				piloted = ship.piloted,
			})
			logEscape = escapeState
		end
		if sessionWorld and sessionWorld.spawnInfo ~= logSpawn then
			logSpawn = sessionWorld.spawnInfo
			if log.on("physics") then
				local sp = session:stats()
				log.emit("physics", "player_respawn", {
					position = log.vec(sp.position),
					altitude = log.round(sp.altitude, 2),
					grounded = sp.grounded,
				})
			end
		end
		local showEscape = ship.escape ~= nil and ship.escape.show
		local key = `{ship.piloted}{ship.near}{ship.boosting}{ship.gear}{shiftLockEnabled}{shiftLockActive}{showEscape}{escapeState}`
		if key ~= hintKey or (showEscape and now >= hintAt) then
			hintKey = key
			hintAt = now + HINT_INTERVAL
			local lockHint = if shiftLockEnabled then `R-Shift · shift lock {if shiftLockActive then "on" else "off"}` else ""
			local escape = escapeHint(ship.escape)
			local footHint = if ship.near then `E · board ship{if lockHint ~= "" then `    {lockHint}` else ""}` else lockHint
			if gearList == "" then
				local parts = {}
				for _, m in ship.gears do
					local _arg0 = `{m}x`
					table.insert(parts, _arg0)
				end
				gearList = table.concat(parts, "/")
			end
			local gearPct = math.round((ship.gearMult - 1) * 100)
			local hint = if ship.piloted then `{if shiftLockActive then "Mouse · aim" else "A / D · turn"}    W · fly    Q / E · roll    Space / R · up / down    {if lockHint ~= "" then `{lockHint}    ` else ""}Backspace · leave\nL-Shift · {if ship.boosting then "BOOST" else "boost"}    1-4 · gear ({gearList} boost)    Gear {ship.gear} ({if gearPct > 0 then `+{gearPct}%` else "base"}){if escape ~= "" then `\n{escape}` else ""}` elseif escape ~= "" then `{if footHint ~= "" then `{footHint}    ` else ""}{escape}` else footHint
			if shipHint.Text ~= hint then
				shipHint.Text = hint
			end
			local visible = hint ~= ""
			if shipHint.Visible ~= visible then
				shipHint.Visible = visible
			end
		end
		-- Speed gauge at ~20 Hz, plus at once when the gear, boost or piloting changes.
		if (ship.piloted and now >= gaugeAt) or ship.piloted ~= gaugePiloted or ship.gear ~= gaugeGear or ship.boosting ~= gaugeBoost then
			gaugeAt = now + 0.05
			gaugePiloted = ship.piloted
			gaugeGear = ship.gear
			gaugeBoost = ship.boosting
			shipGauge.update(ship)
		end
		if renderer == "gpu" and gpu then
			gpu.tick()
			lastSourceKind = "gpu"
		elseif udpFrame and now - udpAt < UDP_STALE_SECONDS then
			if udpSeq ~= udpPresentedSeq then
				if frameW ~= LENS_WIDTH or frameH ~= LENS_HEIGHT then
					cancelPending()
					local fresh = createLensSurface(label, LENS_WIDTH, LENS_HEIGHT)
					if fresh then
						promote(fresh, if bands then startBands(LENS_WIDTH, LENS_HEIGHT) else nil)
					end
				end
				if frameW == LENS_WIDTH and frameH == LENS_HEIGHT then
					surface:write(udpFrame)
				end
				udpPresentedSeq = udpSeq
			end
			lastSourceKind = "udp"
		else
			if pending then
				local p = pending
				if p.bands.hasFailed() or now - p.startedAt > SWITCH_TIMEOUT_SECONDS then
					log.warn("render_resolution_switch_failed", {
						to = `{p.surface.width}x{p.surface.height}`,
						keeping = `{frameW}x{frameH}`,
						reason = if p.bands.hasFailed() then "band_worker_failed" else "timeout",
					})
					cancelPending()
					level = levelForFrame()
					showNote(`Couldn't switch to {p.surface.width}×{p.surface.height} on this device`)
				elseif p.bands.isReady() then
					local frame, info = p.bands.tick()
					if frame and info then
						pending = nil
						p.surface:write(frame)
						promote(p.surface, p.bands)
						lastBandInfo = info
					end
				end
			end
			if bands and bands.hasFailed() then
				log.warn("band_worker_stalled", {
					band_threads = bands.count,
					fallback = "one_thread",
				})
				bands.destroy()
				bands = nil
			end
			if bands and bands.isReady() then
				local frame, info = bands.tick()
				if frame and info then
					showBandFrame(frame, info)
				end
			else
				local frame, info = session:render()
				surface:write(frame)
				lastInfo = info
				lastBandInfo = nil
				lastSourceKind = "guest"
				lastSourceFrameId = info.frameId
			end
		end
		local usingUdp = udpFrame ~= nil and now - udpAt < UDP_STALE_SECONDS
		if usingUdp ~= netUdpLive then
			netUdpLive = usingUdp
			log.emit("net", if usingUdp then "udp_stream_live" else "udp_stream_stale", {
				seq = udpSeq,
				codec = codecLabel,
				fallback = if usingUdp then nil else "lumina_guest",
			})
		end
		if renderer ~= "gpu" and not usingUdp and not pending and bands and now >= workersCheckAt then
			workersCheckAt = now + WORKER_CHECK_SECONDS
			local load = bands.load()
			if load.frames >= 30 then
				local target = bands.count
				if load.queueing > WORKER_QUEUEING_HIGH then
					-- Bands are waiting for cores: keep about 1.5 workers per core that actually ran.
					target = math.ceil(load.parallelism * 1.5)
				elseif load.parallelism > bands.count * 0.8 then
					-- Every worker got a core: try more.
					target = bands.count * 2
				end
				target = math.clamp(target, LENS_BAND_WORKERS_MIN, LENS_BAND_WORKERS)
				if target < bands.count * 0.75 or target > bands.count then
					log.emit("render", "band_workers_retune", {
						from = bands.count,
						to = target,
						parallelism = log.round(load.parallelism, 2),
						queueing = log.round(load.queueing, 2),
					})
					bandWorkers = target
					requestSize(frameW, frameH)
				end
			end
		end
		if renderer ~= "gpu" and not usingUdp and selected == 1 and not pending and fps > 0 and now - resCheckAt >= RES_CHECK_SECONDS then
			resCheckAt = now
			local renderMs = if lastBandInfo then lastBandInfo.renderMs elseif lastInfo then lastInfo.renderMs else 0
			-- Shading grows with pixel count; geometry (per-vertex work) only partly does.
			local predictMs = function(ratio)
				return if lastBandInfo then lastBandInfo.geometryMs * (1 + (ratio - 1) * 0.5) + lastBandInfo.resolveMs * ratio else renderMs * ratio
			end
			lowChecks = if fps < RES_DOWN_FPS then lowChecks + 1 else 0
			if lowChecks >= 2 and level < #LENS_LEVELS - 1 then
				lowChecks = 0
				level += 1
				local _binding_2 = LENS_LEVELS[level + 1]
				local w = _binding_2[1]
				local h = _binding_2[2]
				requestSize(w, h)
				resUpAllowedAt = now + RES_UP_COOLDOWN
				fpsWindowAt = now
				fpsFrames = 0
			elseif fps >= RES_UP_FPS and level > 0 and now >= resUpAllowedAt and renderMs > 0 then
				local _binding_2 = LENS_LEVELS[level]
				local w = _binding_2[1]
				local h = _binding_2[2]
				if predictMs((w * h) / (frameW * frameH)) < RES_UP_BAND_MS then
					level -= 1
					requestSize(w, h)
					fpsWindowAt = now
					fpsFrames = 0
				end
			end
		end
		if now - lookSentAt >= LOOK_SEND_INTERVAL then
			local look = session:lookVector()
			if look:Dot(lookSent) < LOOK_MIN_DOT or now - lookSentAt >= LOOK_HEARTBEAT_SECONDS then
				lookSentAt = now
				lookSent = look
				pcall(function()
					return packets.firePlayerLook(look.X, look.Y, look.Z)
				end)
				netLookSent += 1
			end
		end
		if now - statsAt >= STATS_INTERVAL then
			statsAt = now
			local s = session:stats()
			local net = networkStats()
			local up = if s.position.Magnitude > 1e-3 then s.position.Unit else Vector3.yAxis
			local _result = game:GetService("Workspace").CurrentCamera
			if _result ~= nil then
				_result = _result.ViewportSize
			end
			local _condition = _result
			if _condition == nil then
				_condition = Vector2.new()
			end
			local viewport = _condition
			if now >= noteUntil and renderer == "gpu" and gpu then
				local g = gpu.stats()
				local _exp_1 = math.floor(viewport.X)
				local _exp_2 = math.floor(viewport.Y)
				local _fps = fps
				settingsHud.setStatus(`GPU · native {_exp_1}×{_exp_2} · {string.format("%.0f", _fps)} FPS · ` .. `{g.parts} chunks{if g.queued > 0 then ` ({g.queued} building)` else ""}`)
			elseif now >= noteUntil then
				local _exp_1 = frameW
				local _exp_2 = frameH
				local _exp_3 = surface.tiles
				local _exp_4 = if surface.tiles > 1 then "s" else ""
				local _fps = fps
				settingsHud.setStatus(`Rendering {_exp_1}×{_exp_2} ({_exp_3} image{_exp_4}) · {string.format("%.0f", _fps)} FPS` .. (if pending then ` · switching to {pending.surface.width}×{pending.surface.height}…` else ""))
			end
			local _object = {
				fps = fps,
				fps_min = fpsMinShown,
				frame_ms = frameMsEma,
				render_ms = if lastBandInfo then lastBandInfo.renderMs elseif lastInfo then lastInfo.renderMs else 0,
				geometry_ms = if lastBandInfo then lastBandInfo.geometryMs else s.geometry_ms,
				resolve_ms = if lastBandInfo then lastBandInfo.resolveMs else s.resolve_ms,
				physics_ms = physicsMs,
				stream_ms = s.stream_ms,
				ping_ms = net.ping,
				net_recv_kbs = net.recv,
				net_send_kbs = net.send,
				lua_mb = gcinfo() / 1024,
				lens_frame = if renderer == "gpu" then `GPU native {math.floor(viewport.X)}x{math.floor(viewport.Y)} · comic {if comicStyle then "on" else "off"}` else `{frameW}x{frameH} {if selected == 1 then "auto" else "fixed"} · {sourceLabel()}`,
				chunks = s.chunks,
				chunks_drawn = s.chunks_drawn,
				triangles = if lastBandInfo then lastBandInfo.triangles elseif lastInfo then lastInfo.triangles else 0,
				mesh_queue = s.queue,
				mesh_ms = s.mesh_ms,
				far_mode = s.far_mode,
				cover_reach = s.cover_reach,
				pos = s.position,
				vel = s.velocity,
			}
			local _left = "accel"
			local _arg0 = -s.gravity
			_object[_left] = up * _arg0
			_object.altitude = s.altitude
			_object.radial_m = s.radius_from_core
			_object.escape_velocity = s.escape_velocity
			_object.grounded = s.grounded
			_object.sun_visibility = math.clamp(session:lookVector():Dot(s.sun_dir) * 0.5 + 0.5, 0, 1)
			statsHud.update(_object)
		end
		local terrainDue = log.due("terrain", now)
		local physicsDue = log.due("physics", now)
		if terrainDue or physicsDue then
			local s = session:stats()
			if terrainDue and (s.chunks ~= logChunks or s.chunks_drawn ~= logDrawn or s.queue ~= logQueue) then
				local _object = {
					loaded_chunks = s.chunks,
					loaded_delta = if logChunks < 0 then s.chunks else s.chunks - logChunks,
					meshed_chunks = s.chunks - s.queue,
					drawn_chunks = s.chunks_drawn,
					queue = s.queue,
					mesh_ms = log.round(s.mesh_ms, 2),
					stream_ms = log.round(s.stream_ms, 2),
					far_mode = s.far_mode,
					cover_reach = s.cover_reach,
				}
				local _left = "edits"
				local _condition = s.edits
				if _condition == nil then
					_condition = 0
				end
				_object[_left] = _condition
				_object.renderer = renderer
				local fields = _object
				if gpu and renderer == "gpu" then
					local g = gpu.stats()
					fields.gpu_parts = g.parts
					fields.gpu_queued = g.queued
					fields.gpu_build_ms = log.round(g.buildMs, 2)
				end
				if log.isHot() then
					fields.settings = session:getSettings()
				end
				log.emit("terrain", "terrain_stream", fields)
				logChunks = s.chunks
				logDrawn = s.chunks_drawn
				logQueue = s.queue
			end
			local _condition = terrainDue
			if _condition then
				local _condition_1 = s.edits
				if _condition_1 == nil then
					_condition_1 = 0
				end
				_condition = _condition_1 ~= logEdits
			end
			if _condition then
				local _object = {}
				local _left = "edits"
				local _condition_1 = s.edits
				if _condition_1 == nil then
					_condition_1 = 0
				end
				_object[_left] = _condition_1
				local _left_1 = "delta"
				local _condition_2 = s.edits
				if _condition_2 == nil then
					_condition_2 = 0
				end
				_object[_left_1] = _condition_2 - logEdits
				log.emit("terrain", "terrain_edits", _object)
				local _condition_3 = s.edits
				if _condition_3 == nil then
					_condition_3 = 0
				end
				logEdits = _condition_3
			end
			if physicsDue then
				local up = if s.position.Magnitude > 1e-3 then s.position.Unit else Vector3.yAxis
				local esc = ship.escape
				local _object = {
					mode = if ship.piloted then "ship" else "on_foot",
					position = log.vec(s.position),
					velocity = log.vec(s.velocity),
				}
				local _left = "acceleration"
				local _arg0 = -s.gravity
				_object[_left] = log.vec(up * _arg0)
				local _left_1 = "speed"
				local _condition_1 = s.speed
				if _condition_1 == nil then
					_condition_1 = s.velocity.Magnitude
				end
				_object[_left_1] = log.round(_condition_1, 2)
				_object.radial_speed = log.round(s.velocity:Dot(up), 2)
				_object.grounded = s.grounded
				_object.freefall = not s.grounded and not ship.piloted
				_object.altitude = log.round(s.altitude, 2)
				_object.radius_from_core = log.round(s.radius_from_core, 2)
				_object.gravity = log.round(s.gravity, 3)
				_object.ship_speed = log.round(ship.speed, 2)
				_object.near_ship = ship.near
				_object.gear = ship.gear
				_object.gear_mult = ship.gearMult
				_object.boost = ship.boosting
				_object.shift_lock = shiftLockActive
				_object.escape_state = if esc then esc.state else "bound"
				_object.v_esc = if esc then log.round(esc.velocity, 2) else log.round(s.escape_velocity, 2)
				_object.escape_remaining = if esc then log.round(esc.remaining, 2) else 0
				_object.detach = if esc then esc.detach else 0
				_object.physics_ms = log.round(physicsMs, 3)
				local fields = _object
				if log.isHot() then
					fields.look = log.vec(session:lookVector())
					fields.sun_dir = log.vec(s.sun_dir)
					fields.max_speed = ship.maxSpeed
				end
				log.emit("physics", "physics_snapshot", fields)
			end
		end
		local settingsOpen = settingsHud.isOpen()
		if settingsOpen ~= logSettingsOpen then
			logSettingsOpen = settingsOpen
			log.emit("ui", if settingsOpen then "settings_panel_open" else "settings_panel_close", {
				renderer = renderer,
			})
		end
		if (inJumps + inInteracts + inClicks + inDrags + inGearKeys + inShiftLockKeys > 0 or inZoom ~= 0) and log.due("input", now) then
			log.emit("input", "input_summary", {
				jumps = inJumps,
				interacts = inInteracts,
				clicks = inClicks,
				drags = inDrags,
				zoom_notches = inZoom,
				gear_keys = inGearKeys,
				shift_lock_keys = inShiftLockKeys,
				tool = terraformTool,
				piloting = piloting,
				shift_lock = shiftLockActive,
			})
			inJumps = 0
			inInteracts = 0
			inClicks = 0
			inDrags = 0
			inZoom = 0
			inGearKeys = 0
			inShiftLockKeys = 0
		end
		if log.due("net", now) then
			local net = networkStats()
			log.emit("net", "net_client_stats", {
				ping_ms = log.round(net.ping, 1),
				recv_kbps = log.round(net.recv, 2),
				send_kbps = log.round(net.send, 2),
				udp_live = netUdpLive,
				udp_frames = netUdpFrames,
				udp_kb = log.round(netUdpBytes / 1024, 1),
				udp_dropped = netUdpDropped,
				udp_out_of_order = netUdpStale,
				udp_codec = codecLabel,
				look_packets = netLookSent,
				terraform_packets = netTerraformSent,
			})
			netUdpFrames = 0
			netUdpBytes = 0
			netUdpDropped = 0
			netUdpStale = 0
			netLookSent = 0
			netTerraformSent = 0
		end
		if log.due("render", now) then
			local _result = game:GetService("Workspace").CurrentCamera
			if _result ~= nil then
				_result = _result.ViewportSize
			end
			local _condition = _result
			if _condition == nil then
				_condition = Vector2.new()
			end
			local viewport = _condition
			local fields = {
				fps = log.round(fps, 1),
				fps_min = log.round(if fpsMinShown == math.huge then 0 else fpsMinShown, 1),
				frame_ms = log.round(frameMsEma, 2),
				physics_ms = log.round(physicsMs, 3),
				renderer = renderer,
				style = if renderer == "cel" then "cel" else "comic",
				resolution = if renderer == "gpu" then `{math.floor(viewport.X)}x{math.floor(viewport.Y)}` else `{frameW}x{frameH}`,
				resolution_mode = if selected == 1 then "auto" else "fixed",
				source = sourceLabel(),
				lua_mb = log.round(gcinfo() / 1024, 1),
			}
			if lastBandInfo then
				fields.render_ms = log.round(lastBandInfo.renderMs, 2)
				fields.band_ms = log.round(lastBandInfo.renderMs, 2)
				fields.geometry_ms = log.round(lastBandInfo.geometryMs, 2)
				fields.resolve_ms = log.round(lastBandInfo.resolveMs, 2)
				fields.triangles = lastBandInfo.triangles
			elseif lastInfo then
				fields.render_ms = log.round(lastInfo.renderMs, 2)
				fields.triangles = lastInfo.triangles
			end
			if bands then
				local load = bands.load()
				fields.band_threads = bands.count
				fields.band_parallelism = log.round(load.parallelism, 2)
				fields.band_queueing = log.round(load.queueing, 2)
				fields.picture_ms = log.round(pictureMsEma, 2)
				fields.picture_in_step = log.round(picturesInStep / math.max(pictures, 1), 2)
				pictures = 0
				picturesInStep = 0
			end
			if pending then
				fields.switching_to = `{pending.surface.width}x{pending.surface.height}`
			end
			log.emit("render", "render_stats", fields)
		end
	end)
	print(`[LensViewport] Lens planet mounted (Closed Dev): LensSurface (EditableImage tiles) {frameW}x{frameH} (auto) ` .. `→ WritePixelsBuffer | LensRenderer {lensRenderer.VERSION} comic planet | decoder {lfc.VERSION}`)
	local logCfg = log.config()
	log.info("renderer_boot", {
		lens_renderer_version = lensRenderer.VERSION,
		decoder_version = lfc.VERSION,
		resolution = `{frameW}x{frameH}`,
		resolution_target = if pending then `{pending.surface.width}x{pending.surface.height}` else `{frameW}x{frameH}`,
		resolution_mode = if selected == 1 then "auto" else DEFAULT_RESOLUTION_LABEL,
		band_threads = if bands then bands.count else 1,
		band_workers_max = LENS_BAND_WORKERS,
		renderer = renderer,
		style = if renderer == "cel" then "cel" else "comic",
		gpu_mode = renderer == "gpu",
		gpu_comic = comicStyle,
		seed = game:GetService("Workspace"):GetAttribute("PlanetSeed"),
		log_level = logCfg.level,
		log_channels = logCfg.channels,
		hint = logCfg.hint,
	})
end
return {
	allowLensViewport = allowLensViewport,
	startLensViewport = startLensViewport,
	LENS_WIDTH = LENS_WIDTH,
	LENS_HEIGHT = LENS_HEIGHT,
}
