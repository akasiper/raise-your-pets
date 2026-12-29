-- Compiled from Luau: ReplicatedStorage/Shared/LensStream/Clock.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- Playback clock for things shown from messages (peers, props, particles, light): turns the ticks
-- of messages arriving in bursts over an uneven link into one smooth timeline, a little behind
-- the newest message.

local Clock = {}

local HZ = 30
-- How far behind the newest message to play: how late messages usually are, as mean + 1.5
-- standard deviations over recent arrivals. Messages of one burst count once. Grows fast, eases
-- down slowly.
local DELAY_MIN, DELAY_MAX, DELAY_MARGIN = 0.04, 0.25, 0.01
local BURST, LAG_ALPHA, DELAY_UP, DELAY_DOWN = 0.008, 0.1, 0.5, 0.05
local SNAP, EASE = 0.5, 0.05

export type Clock = {
    newest: number,
    offset: number?, -- message time minus local time
    delay: number,
    lag: number,
    lagVar: number,
    arrivedAt: number,
}

function Clock.new(): Clock
    return { newest = -1, offset = nil, delay = 0.15, lag = 0.15, lagVar = 0, arrivedAt = -1 }
end

function Clock.reset(c: Clock)
    c.newest, c.offset = -1, nil
end

-- A message whose newest content is from `tick` arrived at local time `now`.
function Clock.arrive(c: Clock, tick: number, now: number)
    local offset = c.offset
    if offset and now - c.arrivedAt >= BURST then
        local d = now + offset - c.newest / HZ - c.lag
        c.lag += d * LAG_ALPHA
        c.lagVar += (d * d - c.lagVar) * LAG_ALPHA
        local want =
            math.clamp(c.lag + 1.5 * math.sqrt(c.lagVar) + DELAY_MARGIN, DELAY_MIN, DELAY_MAX)
        c.delay += (want - c.delay) * (if want > c.delay then DELAY_UP else DELAY_DOWN)
    end
    c.arrivedAt = now
    if tick <= c.newest then
        return
    end
    c.newest = tick
    local sample = tick / HZ - now
    if not offset or math.abs(sample - offset) > SNAP then
        c.offset = sample
    else
        c.offset = offset + (sample - offset) * (if sample > offset then EASE * 4 else EASE)
    end
end

-- The tick (with a fraction) to show at local time `now`; nil before the first message.
function Clock.at(c: Clock, now: number): number?
    local offset = c.offset
    return if offset then (now + offset - c.delay) * HZ else nil
end

return Clock
