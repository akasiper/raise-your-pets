-- Golden bytes of every wire version 2 message, published by Lumina (src/wire/golden.json):
-- decoding gives the recorded values exactly, encoding gives the recorded bytes exactly.
local Fx, Frame, Sim = lens("LensStream/Fx"), lens("LensStream/Frame"), lens("LensStream/Sim")
local Terrain, Wire = lens("LensStream/TerrainDecode"), lens("LensStream/Wire")

local fixture = FIXTURES["wire-v2.json"]()
local cases = {}
for _, c in fixture.cases do
    cases[c.name] = c
end
local covered = {}
local function case(name)
    covered[name] = true
    return unhex(cases[name].hex), cases[name].decoded, cases[name].hex
end
local function same(name, got, want)
    if type(want) == "table" then
        for k, v in want do
            same(`{name}.{k}`, got[k], v)
        end
        return
    end
    check(name, got == want, `{got} want {want}`)
end
local function near(name, got, want, tolerance)
    check(name, math.abs(got - want) <= tolerance, `{got} want {want}`)
end
local out = buffer.create(4096)

-- Inputs ─────────────────────────────────────────────────────────────────────
local function toInput(j)
    local b = j.buttons
    return {
        tick = j.tick,
        moveX = j.move_x,
        moveZ = j.move_z,
        ascend = j.ascend,
        roll = j.roll,
        rollSens = j.roll_sens,
        gear = bit32.extract(b, 4, 2) + 1,
        zoom = j.zoom,
        yaw = j.yaw,
        pitch = j.pitch,
        jump = bit32.btest(b, 1),
        interact = bit32.btest(b, 2),
        boost = bit32.btest(b, 4),
        shiftLock = bit32.btest(b, 8),
        noKrackle = bit32.btest(b, 64),
    }
end
local function block(name, b, o, want)
    local n = 0
    local stop, control = Sim.readBlock(b, o, Sim.input(), function(i)
        n += 1
        same(`{name}[{n}]`, i, toInput(want.inputs[n]))
    end)
    check(name .. " count", n == #want.inputs)
    same(name .. " control", control, want.control)
    return stop
end
for _, name in { "client_input", "client_input_one" } do
    local b, want, bytes = case(name)
    check(name .. " end", block(name, b, 2, want) == buffer.len(b))
    local list = {}
    for i, j in want.inputs do
        list[i] = toInput(j)
    end
    buffer.fill(out, 0, 255)
    local n = Sim.putClientPacket(out, list, 1, #list)
    same(name .. " encode", hex(out, 0, n), bytes)
end
do
    local b, want, bytes = case("sim_inputs")
    local o = 12
    local at =
        Sim.putInputsHeader(out, 0, buffer.readu32(b, 2), buffer.readu32(b, 6), #want.players)
    for k, p in want.players do
        same("sim_inputs user", Wire.userId(b, o), p.user)
        o = block(`sim_inputs player {k}`, b, o + 8, p)
        local list = {}
        for i, j in p.inputs do
            list[i] = toInput(j)
        end
        Wire.putUserId(out, at, p.user)
        at = Sim.putBlock(out, at + 8, p.control, list, 1, #list)
    end
    check("sim_inputs end", o == buffer.len(b))
    same("sim_inputs encode", hex(out, 0, at), bytes)
end

-- Snapshots ──────────────────────────────────────────────────────────────────
local ORDER = {
    { "flags", 1 },
    { "vel", 3 },
    { "pos", 3 },
    { "rot", 4 },
    { "cam_rot", 4 },
    { "air_ticks", 1 },
    { "ledge_ticks", 1 },
    { "miss_deck", 1 },
    { "phase", 1 },
    { "squash", 1 },
    { "detach", 1 },
    { "cam_pitch", 1 },
    { "cam_dist", 1 },
    { "cam_pull", 1 },
    { "speed_fx", 1 },
    { "atmosphere", 1 },
    { "escape_velocity", 1 },
    { "gravity", 1 },
    { "ship_vel", 3 },
    { "ship_pos", 3 },
    { "ship_rot", 4 },
    { "ship_pitch", 1 },
    { "ship_bank", 1 },
    { "ship_roll", 1 },
    { "ship_roll_rate", 1 },
    { "ship_roll_hold", 1 },
    { "ship_climb", 1 },
    { "ship_thrust", 1 },
}
for _, name in { "snapshot_walking", "snapshot_stalled", "snapshot_flying_far", "snapshot_empty" } do
    local b, want = case(name)
    local s = Sim.snapshot()
    Sim.readSnapshot(b, 0, s)
    same(name .. " server tick", s.serverTick, want.server_tick)
    same(name .. " tick", s.tick, want.server_tick - want.lag)
    same(name .. " status", s.status, want.status)
    same(name .. " epoch", s.epoch, want.epoch)
    same(name .. " ship sent", s.shipSent, want.ship_sent)
    same(name .. " first missed", s.firstMissed, want.first_missed)
    same(name .. " resume", s.resumeTick, want.resume_tick)
    local ack = want.ack_before
    for _, t in want.ticks do
        ack = t.input or ack
    end
    same(name .. " ack", s.ackInput, ack)
    local newest = want.ticks[#want.ticks]
    if newest then
        local rec = newest.record
        local at = 1
        for _, f in ORDER do
            local v = rec[f[1]]
            for k = 1, f[2] do
                local got = s.record[at]
                -- While piloting the ship's place is the player's, so it is not sent again.
                if bit32.btest(s.flags, Sim.ON_SHIP) and at >= 29 and at <= 34 then
                    got = s.record[at - 27]
                end
                same(`{name} {f[1]}`, got, if f[2] == 1 then v else v[k])
                at += 1
            end
        end
        local scale = if bit32.btest(rec.flags, Sim.FAR) then 64 else 1024
        same(name .. " x", s.x, rec.pos[1] / scale)
        same(name .. " y", s.y, rec.pos[2] / scale)
    end
end

-- The exact state of the newest tick, over the snapshot it belongs to.
do
    local kept = buffer.create(Sim.STATE_MAX)
    local function over(name, on)
        local bytes, want = case(name)
        local b, header = case(on)
        local tick = header.server_tick - header.lag
        buffer.copy(kept, 0, bytes)
        buffer.writeu32(kept, 2, (tick + 1) % 4294967296)
        local s = Sim.snapshot()
        Sim.readSnapshot(b, 0, s, nil, kept)
        check(name .. " of another tick is left out", s.exact == false and s.ballX == nil)
        local rounded = s.x
        buffer.writeu32(kept, 2, tick % 4294967296)
        Sim.readSnapshot(b, 0, s, nil, kept)
        check(name .. " is taken", s.exact == true and s.x ~= rounded)
        same(name .. " pos", { s.x, s.y, s.z }, want.pos)
        same(name .. " vel", { s.vx, s.vy, s.vz }, want.vel)
        same(name .. " look", { s.fx, s.fy, s.fz }, want.basis_fwd)
        return s, want
    end
    local s, want = over("state_on_foot", "snapshot_walking")
    local ship = s.ship
    same("state ship", { ship.x, ship.y, ship.z }, want.ship[1])
    same("state ship vel", { ship.vx, ship.vy, ship.vz }, want.ship[2])
    same("state ball", { s.ballX, s.ballY, s.ballZ }, want.ball[1])
    same("state ball vel", { s.ballVx, s.ballVy, s.ballVz }, want.ball[2])
    check("state on foot: no more", s.walkCam == nil and s.radX == nil)
    s, want = over("state_in_space", "snapshot_flying_far")
    ship = s.ship
    same("state pilot", { ship.roll, ship.rollRate, ship.climb, s.walkCam }, want.pilot)
    same("state up", { s.ux, s.uy, s.uz }, want.up[1])
    same("state radial", { s.radX, s.radY, s.radZ }, want.up[2])
    same("state ship is where the pilot is", { ship.x, ship.vx }, { s.x, s.vx })
    check("state in space: no ball", s.ballX == nil)
    -- A snapshot without records leaves the state alone.
    Sim.readSnapshot(case("snapshot_empty"), 0, s, nil, kept)
    check("state without records", s.exact == false)
end

-- Effects ────────────────────────────────────────────────────────────────────
do
    local db, dwant = case("particle_defs")
    local defs = Fx.particleDefs(db, 0)
    for i, d in dwant do
        local got = defs[i - 1]
        same("particle def level", got.level, d.flags % 32)
        same("particle def attached", got.attached, bit32.btest(d.flags, 32))
        for age, l in d.look do
            same("particle colour", got.colour[age], l[1] + l[2] * 256 + l[3] * 65536)
            near("particle radius", got.radius[age], l[4] / 255 * d.size_max, 1e-9)
            same("particle alpha", got.alpha[age], l[5] / 255)
        end
    end
    -- The fixture's particles use more kinds than its definitions: fill the gaps.
    for i = 0, 7 do
        defs[i] = defs[i]
            or { level = i, attached = i % 2 == 1, radius = {}, colour = {}, alpha = {} }
        for age = 1, 32 do
            defs[i].radius[age] = defs[i].radius[age] or age
        end
    end
    local b, want = case("particles")
    local got = Fx.particles(b, 0, defs)
    same("particles tick", got.tick, want.tick)
    same("particles count", got.count, #want.particles)
    for i, p in want.particles do
        local k = (i - 1) * 8
        for a = 1, 3 do
            near("particle position", got.list[k + a], p.pos[a], 1e-6)
        end
        same("particle radius", got.list[k + 4], defs[p.def].radius[p.age + 1])
        same("particle level", got.list[k + 7], if want.krackle then defs[p.def].level else 0)
        same("particle key", got.list[k + 8], p.pick * 16 + p.variant + 4 * p.rot)
    end
    local none = Fx.particles(case("particles_none"), 0, defs, got)
    check("particles none", none.count == 0 and #none.list == 0 and #none.attached == 0)
end
do
    local b, want = case("mesh_def")
    local got = Fx.meshDef(b, 0)
    same("mesh id", got.id, want.id)
    same("mesh version", got.version, want.version)
    near("mesh bound", got.boundRadius, want.bound, 1e-6)
    same("mesh vertices", #got.positions, #want.emissive)
    for i, c in want.albedos do
        same("mesh albedo", got.albedos[i], c[1] + c[2] * 256 + c[3] * 65536)
    end
    for i, p in want.positions do
        for a, k in { "X", "Y", "Z" } do
            near("mesh position", got.positions[i][k], p[a], 1e-6)
            near("mesh normal", got.normals[i][k], want.normals[i][a], 1e-6)
        end
        same("mesh emissive", got.emissive[i], want.emissive[i])
    end
    for i, t in want.tris do
        same("mesh index", got.tris[i], t + 1)
    end
    for i, p in want.parts do
        same("mesh part", got.parts[i], p)
    end
end
do
    local b, want = case("prop_defs")
    local got = Fx.propDefs(b, 0)
    for _, p in want do
        local d = got[p.prop]
        same("prop mesh", d.mesh, p.mesh)
        same("prop box", d.box, bit32.btest(p.flags, 64))
        same("prop scale", d.scale.X, p.scale[1] / 1024)
        same("prop albedo", d.albedo, p.rgb[1] + p.rgb[2] * 256 + p.rgb[3] * 65536)
    end
end
do
    local b, want = case("prop_poses")
    local n = 0
    local ids = want.props
    Fx.poses(b, 0, function(tick, prop, x, y, z, rot)
        local t, i = n // #ids + 1, n % #ids + 1
        n += 1
        local p = want.poses[t][i]
        same("pose tick", tick, want.tick - #want.poses + t)
        same("pose prop", prop, ids[i])
        same("pose x", x, p[1] / 1024)
        same("pose y", y, p[2] / 1024)
        same("pose z", z, p[3] / 1024)
        local r = Sim.rotation({ p[4], p[5], p[6], p[7] }, 1, 10)
        same("pose rotation", (rot.LookVector - r.LookVector).Magnitude, 0)
    end)
    same("pose count", n, #ids * #want.poses)
end
do
    local b, want = case("prop_light")
    local n = 0
    local tick = Fx.light(b, 0, function(id, version, light)
        n += 1
        local p = want.props[n]
        same("light prop", id, p.prop)
        same("light version", version, p.version)
        same("light size", #light, #p.light)
        for i, l in p.light do
            near("light", light[i], l * 255 / 31, 1e-9)
        end
    end)
    same("light tick", tick, want.tick)
end

-- Terrain ────────────────────────────────────────────────────────────────────
do
    local b, want = case("wanted_set")
    local got = Terrain.wanted(b, 0)
    same("wanted far", got.far, want.far)
    same("wanted complete", got.complete, want.complete)
    same("wanted count", #got.coords, #want.coords)
    for i, c in want.coords do
        local g = got.coords[i]
        same("wanted chunk", { g.cx, g.cy, g.cz }, c.c)
        same("wanted lod", g.lod, c.lod)
        same("wanted priority", g.priority, c.priority)
        same("wanted ring", g.ring, c.ring)
        same("wanted dist", g.dist, c.dist)
    end
    local empty, ewant = case("chunk_empty")
    local e = Terrain.chunk(empty, 0, 2)
    same("empty chunk", { e.cx, e.cy, e.cz }, ewant.c)
    same("empty chunk lod", e.lod, ewant.lod)
    check("empty chunk flag", e.empty == true)
    local cb, cwant = case("chunk_mesh")
    local m = Terrain.chunk(cb, 0, cwant.block_size)
    same("chunk", { m.cx, m.cy, m.cz }, cwant.c)
    for _, k in { "light", "mats" } do
        same("chunk " .. k, m[k], cwant[k])
    end
    for i, v in cwant.verts do
        near("chunk vertex", m.verts[i], v, 1e-9)
        near("chunk normal", m.normals[i], cwant.normals[i], 1e-9)
    end
    for i, t in cwant.tris do
        same("chunk index", m.tris[i], t + 1)
    end
    local fb, fwant = case("far_proxy")
    local f = Terrain.far(fb, 0)
    same("far cap", f.cap, fwant.cap)
    same("far light", f.light, fwant.light)
    same("far mats", f.mats, fwant.mats)
    for i, v in fwant.verts do
        near("far vertex", f.verts[i], v, 1e-4)
    end
    for i, t in fwant.tris do
        same("far index", f.tris[i], t + 1)
    end
    local ab, awant = case("terraform_ack")
    local a = Terrain.terraform(ab, 0)
    same("terraform rev", a.rev, awant.rev)
    same("terraform chunks", a.touched, awant.chunks)
    local eb, edits = case("edits")
    local got2 = Terrain.edits(eb, 0)
    same("edits rev", got2.rev, edits.rev)
    same("edits count", #got2.cells, #edits.cells * 4)
    for i, c in edits.cells do
        local k = (i - 1) * 4
        same("edit cell", { got2.cells[k + 1], got2.cells[k + 2], got2.cells[k + 3] }, c[1])
        same("edit value", got2.cells[k + 4], c[2])
    end
    local bb, batch = case("terrain_batch")
    local n = 0
    local h = Terrain.records(bb, 0, function(kind, at, blockSize)
        n += 1
        same("batch record", hex(bb, at, at + #batch.records[n] // 2), batch.records[n])
        same("batch kind", kind, tonumber(string.sub(batch.records[n], 1, 2), 16))
        same("batch block size", blockSize, batch.block_size)
    end)
    same("batch count", n, #batch.records)
    same("batch rev", h.rev, batch.rev)
    same("batch more", h.more, bit32.btest(batch.flags, 1))
    near("batch radius", h.radius, batch.radius, 1e-3)
end
do
    local _, w, bytes = case("planet_stream_request")
    buffer.fill(out, 0, 255)
    local n = Terrain.putStream(
        out,
        0,
        w.world,
        Vector3.new(w.pos[1], w.pos[2], w.pos[3]),
        Vector3.new(w.look_in[1], w.look_in[2], w.look_in[3]),
        w.max_bytes,
        w.have
    )
    same("planet stream encode", hex(out, 0, n), bytes)
    local _, f, fbytes = case("planet_far_request")
    n = Terrain.putFar(out, 0, f.world, Vector3.new(f.pos[1], f.pos[2], f.pos[3]), f.cover_reach)
    same("planet far encode", hex(out, 0, n), fbytes)
end

-- Transport ──────────────────────────────────────────────────────────────────
do
    local _, w, bytes = case("subrequest_numbered")
    local o = Frame.subRequest(out, 0, w.req_id, w.route)
    local body = unhex(w.body)
    buffer.copy(out, o, body)
    same("subrequest encode", hex(out, 0, o + buffer.len(body)), bytes)
    covered.subrequest_path = true -- only the numbered routes are used
    local b, r = case("subresponse")
    local id, status, text, at = Frame.subResponse(b, 0)
    same("subresponse id", id, r.req_id)
    same("subresponse status", status, r.status)
    same("subresponse kind", text, r.kind == 1)
    same("subresponse body", hex(b, at), r.body)
    local eb, e = case("error")
    same("error id", buffer.readu8(eb, 2), e.failed_id)
    same("error text", buffer.readstring(eb, 3, buffer.len(eb) - 3), e.text)

    local _, q, qbytes = case("request_frame")
    local writer = Frame.writer(8)
    Frame.begin(writer, q.seq, q.flags)
    for _, m in q.messages do
        Frame.add(writer, unhex(m))
    end
    same("frame encode", hex(writer.b, 0, Frame.finish(writer)), qbytes)

    local rb, reply = case("reply_frame")
    local f = Frame.decode(rb)
    local n = 0
    Frame.each(f, function(id2, b2, o2)
        if id2 ~= 0x03 then
            return
        end
        n += 1
        local p = reply.for_player[n]
        local user, reliable, count, from = Frame.forPlayer(b2, o2)
        same("for player user", user, p.user)
        same("for player channel", reliable, p.channel == 1)
        same("for player count", count, p.count)
        local k = 0
        Frame.messages(b2, from, count, function(_, b3, o3, stop)
            k += 1
            same("for player message", hex(b3, o3, stop), p.messages[k])
        end)
        same("for player messages", k, #p.messages)
    end)
    same("for player total", n, #reply.for_player)

    local zb, z = case("reply_frame_lz4")
    n = 0
    Frame.each(Frame.decode(zb), function(_, b2, o2, stop)
        n += 1
        same("lz4 message", hex(b2, o2, stop), z.messages[n])
    end)
    same("lz4 count", n, #z.messages)

    local lb, lens2 = case("len_65535_then_u16_1_then_len_65534")
    local len, at2 = Wire.len(lb, 0)
    same("long length", len, lens2[1])
    same("short length", (Wire.len(lb, at2 + 2)), lens2[3])
    covered.tick_notices = true -- Lumina to Metadata Engine only
end
for name in cases do
    check(`case {name} is covered`, covered[name] == true)
end

-- Values only: no message spells out the name of a field. (What is JSON on purpose, and an error's
-- text, is left out: `net` proves that none of it is sent while people just play.)
do
    local names = {}
    local function collect(v)
        if type(v) == "table" then
            for k, x in v do
                if type(k) == "string" and #k >= 4 then
                    names[k] = true
                end
                collect(x)
            end
        end
    end
    for _, c in cases do
        collect(c.decoded)
    end
    local text = { subrequest_numbered = true, subrequest_path = true, subresponse = true }
    text.error, text.request_frame, text.reply_frame = true, true, true
    for name, c in cases do
        if not text[name] then
            local bytes, found = buffer.tostring(unhex(c.hex)), nil
            for k in names do
                found = found or (string.find(bytes, k, 1, true) and k)
            end
            check(name .. " has no field names", found == nil, found)
        end
    end
end

-- Broken frames are refused, never read past their end.
for _, name in { "reply_frame", "request_frame" } do
    local b = case(name)
    for n = 0, buffer.len(b) - 1 do
        check(`{name} cut to {n}`, Frame.decode(Wire.slice(b, 0, n)) == nil)
    end
end

-- Base64: every length, against the RFC 4648 alphabet.
for n = 0, 70 do
    local b = buffer.create(n)
    for i = 0, n - 1 do
        buffer.writeu8(b, i, (i * 97 + n * 31) % 256)
    end
    local text = buffer.create((n + 2) // 3 * 4)
    local len = Wire.base64Into(b, n, text)
    local back = Wire.base64Decode(buffer.readstring(text, 0, len))
    check("base64 round trip", back ~= nil and hex(back) == hex(b), n)
end
check(
    "base64 known",
    hex(Wire.base64Decode("TWFueSBoYW5kcw==")) == hex(buffer.fromstring("Many hands"))
)
check("base64 refuses", Wire.base64Decode("TW!u") == nil and Wire.base64Decode("TWF") == nil)
print("schema " .. fixture.schemaHash)
