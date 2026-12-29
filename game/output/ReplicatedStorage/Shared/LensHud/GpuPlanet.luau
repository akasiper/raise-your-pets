-- Compiled from Luau: ReplicatedStorage/Shared/LensHud/GpuPlanet.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- GPU path for the LensRenderer planet: Roblox draws Lumina's chunk meshes on the player's
-- graphics chip at native screen resolution. Lumina still owns terrain, meshing, LOD,
-- physics, camera, baked sun light and every prop's mesh and colours; this module only
-- turns that data into MeshParts and follows its camera. Lumina works in meters; positions
-- and sizes are converted to studs here, the only place they meet Roblox's 3D space.
--
-- Each chunk becomes an EditableMesh with per-corner colours (palette x baked light),
-- converted to read-only content right away so it costs almost no editable memory budget
-- (phones have a small one). Comic style quantises light into the comic tone bands and adds
-- ink outlines; smooth style keeps continuous light.

local AssetService = game:GetService("AssetService")
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- Roblox's published scale: 1 stud = 0.28 m.
local STUDS = 1 / 0.28

local GpuPlanet = {}

local log = require(ReplicatedStorage.Shared.Libs.ChannelLog).scope("GpuPlanet")

-- Comic tone multipliers (average of each band's ink/paper mix in the software renderer).
local AMBIENT, LIT, HALFTONE, HATCH = 0.1, 0.6, 0.36, 0.16
local INK = Color3.fromRGB(18, 14, 26)
-- Spend at most this long per frame building chunk meshes.
local BUILD_BUDGET_SECONDS = 0.004
-- Editable meshes waiting on Roblox at once (each counts against the device's editable
-- memory budget until it becomes read-only content).
local MAX_IN_FLIGHT = 4
-- Rebuild the far planet (minus the triangles around the player) after moving this far (m).
local FAR_REBUILD_METERS = 12
-- The far planet is split into cubic cells this big (m) so each MeshPart stays under Roblox's
-- 2048-stud size limit with room for triangles that stick out of their cell.
local FAR_CELL_METERS = 1600 / STUDS

export type Handle = {
    tick: () -> (),
    setComic: (on: boolean) -> (),
    setVisible: (on: boolean) -> (),
    stats: () -> { parts: number, queued: number, buildMs: number },
    destroy: () -> (),
}

local function toneMul(l: number, comic: boolean): number
    local tone = AMBIENT + (1 - AMBIENT) * l / 255
    if not comic then
        return 0.25 + 0.85 * tone
    end
    if tone > 0.88 then
        return 1.1
    elseif tone > LIT then
        return 1
    elseif tone > HALFTONE then
        return 0.72
    elseif tone > HATCH then
        return 0.57
    end
    return 0.34
end

local function unpackRgb(packed: number): (number, number, number)
    return packed % 256, (packed // 256) % 256, (packed // 65536) % 256
end

-- Builds a centred EditableMesh for `mesh` (skipTri(i) -> true drops triangle i). Returns
-- the mesh, its world centre and triangle count, or nil when there is nothing to draw.
local function buildMesh(
    mesh: any,
    palette: { [number]: number },
    comic: boolean,
    skipTri: ((number) -> boolean)?
): (EditableMesh?, Vector3?, number)
    local verts, light, tris, mats = mesh.verts, mesh.light, mesh.tris, mesh.mats
    local n = #verts // 3
    if n == 0 or #tris == 0 then
        return nil, nil, 0
    end
    local minX, minY, minZ = math.huge, math.huge, math.huge
    local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
    for i = 0, n - 1 do
        local x, y, z = verts[i * 3 + 1], verts[i * 3 + 2], verts[i * 3 + 3]
        minX, maxX = math.min(minX, x), math.max(maxX, x)
        minY, maxY = math.min(minY, y), math.max(maxY, y)
        minZ, maxZ = math.min(minZ, z), math.max(maxZ, z)
    end
    local cx, cy, cz = (minX + maxX) * 0.5, (minY + maxY) * 0.5, (minZ + maxZ) * 0.5

    local em = AssetService:CreateEditableMesh({})
    if not em then
        return nil, nil, 0
    end
    local ids = table.create(n)
    for i = 0, n - 1 do
        ids[i + 1] = em:AddVertex(
            Vector3.new(verts[i * 3 + 1] - cx, verts[i * 3 + 2] - cy, verts[i * 3 + 3] - cz) * STUDS
        )
    end
    -- Colour elements shared per (material, light level): 32 levels are indistinguishable
    -- from 256 after the tone mapping, and far fewer elements are created.
    local colourIds: { [number]: number } = {}
    local function colourId(mat: number, l: number): number
        local level = math.clamp(l // 8, 0, 31)
        local key = mat * 32 + level
        local id = colourIds[key]
        if id then
            return id
        end
        local r, g, b = unpackRgb(palette[mat] or palette[1] or 0x808080)
        local mul = toneMul(level * 8 + 4, comic)
        id = em:AddColor(
            Color3.fromRGB(
                math.clamp(r * mul, 0, 255),
                math.clamp(g * mul, 0, 255),
                math.clamp(b * mul, 0, 255)
            ),
            1
        )
        colourIds[key] = id
        return id
    end
    local triCount = 0
    for t = 1, #tris // 3 do
        if skipTri and skipTri(t) then
            continue
        end
        local a, b, c = tris[t * 3 - 2], tris[t * 3 - 1], tris[t * 3]
        -- Lumina's front faces wind the other way round from Roblox's.
        local face = em:AddTriangle(ids[a], ids[c], ids[b])
        local mat = if mats then mats[t] or 1 else 1
        em:SetFaceColors(face, {
            colourId(mat, light[a] or 0),
            colourId(mat, light[c] or 0),
            colourId(mat, light[b] or 0),
        })
        triCount += 1
    end
    if triCount == 0 then
        em:Destroy()
        return nil, nil, 0
    end
    return em, Vector3.new(cx, cy, cz) * STUDS, triCount
end

-- EditableMesh for a Lumina prop mesh in its local space (m -> studs, centred on its bounds),
-- one flat colour per triangle from the pose's albedos (indexed by mesh.parts) or its single
-- albedo. Also returns the bounds centre (local, m).
local function buildPropMesh(pose: any): (EditableMesh?, Vector3)
    local mesh = pose.mesh
    local lo, hi = Vector3.one * math.huge, -Vector3.one * math.huge
    for _, p in mesh.positions do
        lo, hi = lo:Min(p), hi:Max(p)
    end
    local centre = (lo + hi) * 0.5
    local em = AssetService:CreateEditableMesh({})
    if not em then
        return nil, centre
    end
    local ids = table.create(#mesh.positions)
    for i, p in mesh.positions do
        ids[i] = em:AddVertex((p - centre) * STUDS)
    end
    local colourIds: { [number]: number } = {}
    local function colourId(packed: number): number
        local id = colourIds[packed]
        if not id then
            local r, g, b = unpackRgb(packed)
            id = em:AddColor(Color3.fromRGB(r, g, b), 1)
            colourIds[packed] = id
        end
        return id
    end
    local tris, parts, albedos = mesh.tris, mesh.parts, pose.albedos
    for t = 1, #tris // 3 do
        local a, b, c = tris[t * 3 - 2], tris[t * 3 - 1], tris[t * 3]
        -- Lumina's front faces wind the other way round from Roblox's.
        local face = em:AddTriangle(ids[a], ids[c], ids[b])
        local packed = if albedos and parts then albedos[(parts[t] or 0) + 1] else pose.albedo
        local id = colourId(packed or pose.albedo)
        em:SetFaceColors(face, { id, id, id })
    end
    return em, centre
end

-- EditableMesh -> anchored, non-colliding MeshPart. The editable copy is released once the
-- mesh is read-only content; otherwise it is returned so the caller frees it with the part.
local function toPart(em: EditableMesh, centre: Vector3, name: string): (MeshPart?, EditableMesh?)
    local kept: EditableMesh? = nil
    local ok, part = pcall(function()
        local content = Content.fromObject(em)
        local result, opaque = AssetService:CreateDataModelContentAsync(content)
        local converted = result == Enum.CreateContentResult.Success
        if converted then
            content = opaque
        end
        local mp = AssetService:CreateMeshPartAsync(content, {
            CollisionFidelity = Enum.CollisionFidelity.Box,
            RenderFidelity = Enum.RenderFidelity.Precise,
        })
        if converted then
            em:Destroy()
        else
            kept = em
        end
        return mp
    end)
    if not ok or not part then
        log.warn("gpu_mesh_part_failed", { name = name, error = tostring(part) })
        em:Destroy()
        return nil, nil
    end
    local mp = part :: MeshPart
    mp.Name = name
    mp.Anchored = true
    mp.CanCollide = false
    mp.CanQuery = false
    mp.CanTouch = false
    mp.CastShadow = false
    mp.Material = Enum.Material.SmoothPlastic
    mp.Color = Color3.new(1, 1, 1)
    mp.CFrame = CFrame.new(centre)
    return mp, kept
end

-- palette: Planet palette id -> packed RGB (LensRenderer.PlanetDraw.PALETTE).
function GpuPlanet.start(session: any, palette: { [number]: number }, parent: Instance): Handle
    local root = Instance.new("Folder")
    root.Name = "LensGpuPlanet"
    local terrain = Instance.new("Model")
    terrain.Name = "Terrain"
    terrain.Parent = root
    local ink = Instance.new("Highlight")
    ink.Name = "Ink"
    ink.FillTransparency = 1
    ink.OutlineColor = INK
    ink.OutlineTransparency = 0
    ink.DepthMode = Enum.HighlightDepthMode.Occluded
    ink.Adornee = terrain
    ink.Parent = root
    root.Parent = parent

    local comic = true
    local alive = true
    local state = { published = {}, publishedFar = {} }
    local parts: { [string]: MeshPart } = {}
    local keptMeshes: { [Instance]: EditableMesh } = {}
    local function dropPart(part: MeshPart)
        local em = keptMeshes[part]
        if em then
            keptMeshes[part] = nil
            em:Destroy()
        end
        part:Destroy()
    end
    local latest: { [string]: any } = {} -- key -> newest mesh (queued or built)
    local queue: { string } = {}
    local queued: { [string]: boolean } = {}
    local generation: { [string]: number } = {}
    local building = 0
    local lastBuildMs = 0

    local farMesh: any = nil
    local farParts: { MeshPart } = {}
    local farAt: Vector3? = nil
    local farSkipAt = -1
    local farBuilding = false
    local farDirty = false

    -- Props: MeshParts built once per prop id from Lumina's mesh and colours, then moved and
    -- scaled to Lumina's poses every frame (hidden while Lumina leaves a prop out).
    type PropPart = {
        part: MeshPart?,
        base: Vector3,
        centre: Vector3,
        ink: Highlight?,
        building: boolean,
    }
    local props: { [number]: PropPart } = {}
    -- Saved so leaving the GPU view restores the place's lighting.
    local saved = {
        Ambient = Lighting.Ambient,
        OutdoorAmbient = Lighting.OutdoorAmbient,
        Brightness = Lighting.Brightness,
        GlobalShadows = Lighting.GlobalShadows,
        EnvironmentDiffuseScale = Lighting.EnvironmentDiffuseScale,
        EnvironmentSpecularScale = Lighting.EnvironmentSpecularScale,
        FogColor = Lighting.FogColor,
        FogStart = Lighting.FogStart,
        FogEnd = Lighting.FogEnd,
        ExposureCompensation = Lighting.ExposureCompensation,
    }
    -- Light is baked into vertex colours, so Roblox lighting must leave colours untouched.
    local function applyLighting()
        Lighting.Ambient = Color3.new(1, 1, 1)
        Lighting.OutdoorAmbient = Color3.new(1, 1, 1)
        Lighting.Brightness = 0
        Lighting.GlobalShadows = false
        Lighting.EnvironmentDiffuseScale = 0
        Lighting.EnvironmentSpecularScale = 0
        Lighting.ExposureCompensation = 0
    end
    local function restoreLighting()
        for key, value in saved do
            (Lighting :: any)[key] = value
        end
    end
    applyLighting()

    local function enqueue(key: string)
        if not queued[key] then
            queued[key] = true
            table.insert(queue, key)
        end
    end

    -- false when the editable budget is full right now (the key stays queued).
    local function build(key: string): boolean
        local mesh = latest[key]
        if not mesh then
            queued[key] = nil
            return true
        end
        local okMesh, em, centre, tris = pcall(buildMesh, mesh, palette, comic, nil)
        if not okMesh then
            return false
        end
        queued[key] = nil
        if not em or not centre then
            -- Nothing to draw (or no budget at all): retry later only if there were triangles.
            if (tris :: number) == 0 and #mesh.tris > 0 then
                enqueue(key)
                return false
            end
            return true
        end
        generation[key] = (generation[key] or 0) + 1
        local gen = generation[key]
        building += 1
        task.spawn(function()
            local part, kept = toPart(em, centre, key)
            building -= 1
            if not part then
                enqueue(key)
                return
            end
            if kept then
                keptMeshes[part] = kept
            end
            -- A newer mesh for this key (or a removal) arrived while this one was built.
            if generation[key] ~= gen or latest[key] ~= mesh or not alive then
                dropPart(part)
                return
            end
            local old = parts[key]
            parts[key] = part
            part.Parent = terrain
            if old then
                dropPart(old)
            end
        end)
        return true
    end

    -- Splits the far mesh into per-cell meshes (by triangle centroid), each with only the
    -- vertices it uses, leaving out triangles within `skip` m of `around`.
    local function farCells(skip: number, around: Vector3): { any }
        local verts, light, tris, mats = farMesh.verts, farMesh.light, farMesh.tris, farMesh.mats
        local skip2 = skip * skip
        local px, py, pz = around.X, around.Y, around.Z
        local function near(v: number): boolean
            local o = (v - 1) * 3
            local dx, dy, dz = verts[o + 1] - px, verts[o + 2] - py, verts[o + 3] - pz
            return dx * dx + dy * dy + dz * dz < skip2
        end
        local cells: { [number]: any } = {}
        local list = {}
        for t = 1, #tris // 3 do
            local a, b, c = tris[t * 3 - 2], tris[t * 3 - 1], tris[t * 3]
            if skip > 0 and (near(a) or near(b) or near(c)) then
                continue
            end
            local oa, ob, oc = (a - 1) * 3, (b - 1) * 3, (c - 1) * 3
            local gx = (verts[oa + 1] + verts[ob + 1] + verts[oc + 1]) / (3 * FAR_CELL_METERS)
            local gy = (verts[oa + 2] + verts[ob + 2] + verts[oc + 2]) / (3 * FAR_CELL_METERS)
            local gz = (verts[oa + 3] + verts[ob + 3] + verts[oc + 3]) / (3 * FAR_CELL_METERS)
            local key = (math.floor(gx) + 64) * 16384
                + (math.floor(gy) + 64) * 128
                + math.floor(gz)
                + 64
            local cell = cells[key]
            if not cell then
                cell = { verts = {}, light = {}, tris = {}, mats = {}, remap = {} }
                cells[key] = cell
                table.insert(list, cell)
            end
            for _, v in { a, b, c } do
                local id = cell.remap[v]
                if not id then
                    local o = (v - 1) * 3
                    local cv = cell.verts
                    cv[#cv + 1] = verts[o + 1]
                    cv[#cv + 1] = verts[o + 2]
                    cv[#cv + 1] = verts[o + 3]
                    id = #cv // 3
                    cell.light[id] = light[v] or 0
                    cell.remap[v] = id
                end
                table.insert(cell.tris, id)
            end
            cell.mats[#cell.tris // 3] = if mats then mats[t] or 1 else 1
        end
        return list
    end

    local function rebuildFar(skip: number, around: Vector3)
        if not farMesh or farBuilding or building >= MAX_IN_FLIGHT then
            return
        end
        farBuilding = true
        farDirty = false
        farAt = around
        farSkipAt = skip
        local cells = farCells(skip, around)
        if #cells == 0 then
            farBuilding = false
            return
        end
        building += 1
        -- One cell at a time: each EditableMesh is converted and freed before the next is
        -- made, because the client's EditableMesh budget only fits a handful at once.
        task.spawn(function()
            local parts: { MeshPart } = {}
            local ok = true
            for i, cell in cells do
                local em, centre = buildMesh(cell, palette, comic)
                local part, kept = nil, nil
                if em and centre then
                    part, kept = toPart(em, centre, `FarPlanet{i}`)
                end
                if not part then
                    ok = false
                    break
                end
                if kept then
                    keptMeshes[part] = kept
                end
                table.insert(parts, part)
            end
            building -= 1
            farBuilding = false
            if not ok or not alive then
                -- Keep the previous far planet whole rather than show one with missing cells.
                for _, part in parts do
                    dropPart(part)
                end
                farDirty = alive
                return
            end
            local old = farParts
            farParts = parts
            for _, part in parts do
                part.Parent = terrain
            end
            for _, part in old do
                dropPart(part)
            end
        end)
    end

    local function propFor(pose: any): MeshPart?
        local entry = props[pose.id]
        if entry then
            return entry.part
        end
        local made: PropPart =
            { part = nil, base = Vector3.one, centre = Vector3.zero, ink = nil, building = true }
        props[pose.id] = made
        local em, centre = buildPropMesh(pose)
        made.centre = centre
        if not em then
            props[pose.id] = nil
            return nil
        end
        building += 1
        task.spawn(function()
            local part, kept = toPart(em, Vector3.zero, `Prop{pose.id}`)
            building -= 1
            made.building = false
            if not part then
                props[pose.id] = nil
                return
            end
            if kept then
                keptMeshes[part] = kept
            end
            if not alive then
                dropPart(part)
                return
            end
            -- Size of the mesh at scale 1; Lumina's pose.scale multiplies it.
            made.base = part.Size
            local h = Instance.new("Highlight")
            h.FillTransparency = 1
            h.OutlineColor = INK
            h.DepthMode = Enum.HighlightDepthMode.Occluded
            h.Adornee = part
            h.Enabled = comic
            h.Parent = part
            made.ink = h
            made.part = part
        end)
        return nil
    end

    local camera = workspace.CurrentCamera

    local handle: Handle
    handle = {
        tick = function()
            local update = session:meshUpdateFor(state)
            for _, entry in update.set do
                latest[entry.key] = entry.mesh
                enqueue(entry.key)
            end
            for _, key in update.remove do
                latest[key] = nil
                generation[key] = (generation[key] or 0) + 1
                local part = parts[key]
                if part then
                    dropPart(part)
                    parts[key] = nil
                end
            end
            if update.far then
                farMesh = update.far
                farDirty = true
            end

            local view = session:gpuView()
            local started = os.clock()
            local built = 0
            local px, py, pz = view.player.X, view.player.Y, view.player.Z
            while
                #queue > 0
                and building < MAX_IN_FLIGHT
                and os.clock() - started < BUILD_BUDGET_SECONDS
            do
                -- Nearest chunk first, so the ground under the player appears first.
                local best, bestD = 1, math.huge
                for i, key in queue do
                    local m = latest[key]
                    if m and m.centerX then
                        local dx, dy, dz = m.centerX - px, m.centerY - py, m.centerZ - pz
                        local d = dx * dx + dy * dy + dz * dz
                        if d < bestD then
                            best, bestD = i, d
                        end
                    end
                end
                local key = queue[best]
                queue[best] = queue[#queue]
                queue[#queue] = nil
                queued[key] = nil
                if not build(key) then
                    enqueue(key)
                    break
                end
                built += 1
            end
            if built > 0 then
                lastBuildMs = (os.clock() - started) * 1000
            end

            local skip = view.farSkip
            if
                farMesh
                and (
                    farDirty
                    or not farAt
                    or (farAt - view.player).Magnitude > FAR_REBUILD_METERS
                    or math.abs(skip - farSkipAt) > FAR_REBUILD_METERS
                )
            then
                rebuildFar(skip, view.player)
            end

            local shown: { [number]: boolean } = {}
            for _, pose in view.props do
                local part = propFor(pose)
                shown[pose.id] = true
                if part then
                    local entry = props[pose.id]
                    part.Size = entry.base * pose.scale
                    part.CFrame = (pose.cf.Rotation + pose.cf.Position * STUDS)
                        * CFrame.new(entry.centre * pose.scale * STUDS)
                    if part.Parent ~= root then
                        part.Parent = root
                    end
                end
            end
            for id, entry in props do
                if not shown[id] and entry.part and entry.part.Parent then
                    entry.part.Parent = nil
                end
            end

            if camera then
                camera.CameraType = Enum.CameraType.Scriptable
                camera.FieldOfView = math.deg(view.fovY)
                camera.CFrame = CFrame.lookAt(view.eye * STUDS, view.look * STUDS, view.up)
            end
            Lighting.FogColor = Color3.fromRGB(196, 228, 250)
            if view.atmosphere > 0.02 then
                Lighting.FogStart = view.fogStart * STUDS
                Lighting.FogEnd = (view.fogStart + (view.fogEnd - view.fogStart) / 0.85) * STUDS
            else
                Lighting.FogStart = 1e5
                Lighting.FogEnd = 1e5
            end
        end,
        setComic = function(on: boolean)
            if on == comic then
                return
            end
            comic = on
            ink.Enabled = on
            for _, entry in props do
                if entry.ink then
                    entry.ink.Enabled = on
                end
            end
            -- Recolour every chunk with the new tone mapping.
            for key in latest do
                enqueue(key)
            end
            farDirty = true
        end,
        setVisible = function(on: boolean)
            root.Parent = if on then parent else nil
            if on then
                applyLighting()
            else
                restoreLighting()
            end
        end,
        stats = function()
            local count = 0
            for _ in parts do
                count += 1
            end
            return { parts = count, queued = #queue + building, buildMs = lastBuildMs }
        end,
        destroy = function()
            alive = false
            for _, em in keptMeshes do
                em:Destroy()
            end
            table.clear(keptMeshes)
            restoreLighting()
            root:Destroy()
        end,
    }
    return handle
end

return GpuPlanet
