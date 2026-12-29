-- What the stream costs: bytes per player, time spent on messages and frames, and how long a key
-- takes to show. Uses only what every version of the code has, so an older checkout can be measured
-- the same way (LENS_CODE, see run.py).

local link = { rtt = 0.15, jitter = 0.02, loss = 0 }
local server = newServer({ routes = true }) -- Lumina's routes answer every version, in real time
server.start()
advance(clock + 0.5)
local real, virtual = LUMINA.now(), clock
local function pace()
    LUMINA.sleep((clock - virtual) - (LUMINA.now() - real))
end
local a, b = server.join(823489021, link), server.join(823489022, link)
playFrames(server, 5, function() end, pace)

-- From a real stand only: who still slides moves without any key.
local waits, tries = {}, 0
while #waits < 15 and tries < 60 do
    tries += 1
    local rest, quiet = a.world:frame().pos, 0
    playFrames(server, 1.5 + tries * 0.013, function() end, function()
        pace()
        local p = a.world:frame().pos
        quiet = if (p - rest).Magnitude < 0.002 then quiet + 1 else 0
        rest = p
    end)
    local from, seen = clock, nil
    playFrames(server, 0.8, function(c)
        local keys = idle()
        keys.moveZ = if c == a then (if tries % 2 == 0 then 1 else -1) else 0
        return keys
    end, function()
        pace()
        if not seen and (a.world:frame().pos - rest).Magnitude > 0.02 then
            seen = clock - from
        end
    end)
    if quiet >= 45 then
        table.insert(waits, (seen or 0.8) * 1000)
    end
end
table.sort(waits)
print(
    string.format(
        "%d steps from a stand, shown after %.0f ms (median), %.0f to %.0f ms; one frame is %.0f ms",
        #waits,
        waits[(#waits + 1) // 2] or 0,
        waits[1] or 0,
        waits[#waits] or 0,
        FRAME * 1000
    )
)

for _, c in { a, b } do
    c.bytes, c.cost, c.frameCost, c.frames = {}, {}, 0, 0
end
local posts, up, down = server.posts, server.httpUp, server.httpDown
local bots = { [a] = bot(11), [b] = bot(23, true) }
playFrames(server, 60, function(c)
    return bots[c]()
end, pace)
for name, n in a.bytes do
    local m, cost = b.bytes[name] or n, (a.cost[name] or 0) + (b.cost[name] or 0)
    local packets = n.packets + m.packets
    print(
        string.format(
            "%-9s %6.2f KB/s per player, %4.1f packets/s, %4.0f bytes each, %4.0f us to handle one",
            name,
            (n.up + n.down + m.up + m.down) / 120000,
            packets / 120,
            (n.up + n.down + m.up + m.down) / packets,
            cost / packets * 1e6
        )
    )
end
print(
    string.format(
        "HTTP: %.1f posts/s, %.2f KB/s out, %.2f KB/s in (as base64); input and picture of a frame: %.0f us",
        (server.posts - posts) / 60,
        (server.httpUp - up) / 60000,
        (server.httpDown - down) / 60000,
        (a.frameCost + b.frameCost) / (a.frames + b.frames) * 1e6
    )
)
print(string.format("memory of the relay and two clients: %.1f MB", LUMINA.memory() / 1048576))
