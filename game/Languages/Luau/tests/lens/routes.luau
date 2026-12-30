-- The relay and two clients against Lumina's own HTTP routes (contract, tick, planet), in real time:
-- what net.luau proves with a host of its own holds for the code Lumina serves.

local link = { rtt = 0.1, jitter = 0.02, loss = 0.01 }
local server = newServer({ routes = true })
server.start()
advance(clock + 0.5)
local a, b = server.join(823489021, link), server.join(823489021 + 2 ^ 32, link)
local bots = { [a] = bot(11), [b] = bot(23, true) }

local real, virtual = LUMINA.now(), clock
local function pace()
    LUMINA.sleep((clock - virtual) - (LUMINA.now() - real))
end
playFrames(server, 3, function() end, pace)
playFrames(server, 25, function(c)
    return bots[c]()
end, pace)

for i, c in { a, b } do
    local s, stats = c.Client.prediction.p.stats, c.Client.prediction.stats
    print(
        string.format(
            "player %d: %d of %d answers corrected, %d jumps, %d stalls",
            i,
            s.corrections,
            s.confirms,
            s.snaps,
            stats.stalls
        )
    )
    check(`player {i}: Lumina answers`, s.confirms > 120, s.confirms)
    check(
        `player {i}: corrections stay the exception`,
        s.corrections < s.confirms * 0.1,
        s.corrections
    )
    check(`player {i}: no stall`, stats.stalls == 0 and not c.Client.stalled())
    check(`player {i}: ground arrived`, (c.bytes.Mesh and c.bytes.Mesh.down or 0) > 50000)
end
check("no warnings", #server.warnings == 0, server.warnings[1])
