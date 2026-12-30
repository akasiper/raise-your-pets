-- Compiled from Luau: ReplicatedStorage/Shared/LensStream/TerrainIntake.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
--!native
--!optimize 2
-- Terrain batches (0x40) waiting to be decoded. A large batch would cost one long frame, so each
-- rendered frame reads records for BUDGET seconds and leaves the rest to the next one. Strictly in
-- the order they came: a later record may replace an earlier one.

local TerrainDecode = require(script.Parent.TerrainDecode)

local TerrainIntake = {}

local BUDGET = 0.002

type Header = { more: boolean, rev: number, blockSize: number, radius: number }
-- `note`: the newest number `mark` left on it.
type Batch = { b: buffer, header: Header, at: { number }, next: number, note: number? }
export type Intake = { batches: { Batch } }

function TerrainIntake.new(): Intake
    return { batches = {} }
end

-- Takes the batch at `o`; `b` has to stay as it is until the batch is read.
function TerrainIntake.add(q: Intake, b: buffer, o: number)
    local at = {}
    local header = TerrainDecode.records(b, o, function(_, from)
        table.insert(at, from)
    end)
    table.insert(q.batches, { b = b, header = header, at = at, next = 1 })
end

-- Hands `note` to `done` once everything that waits now is read. False when nothing waits.
function TerrainIntake.mark(q: Intake, note: number): boolean
    local last = q.batches[#q.batches]
    if not last then
        return false
    end
    last.note = math.max(last.note or note, note)
    return true
end

-- Reads records until the time is up, everything with `all`: `visit(kind, buffer, offset, header)`
-- for each, `done(note)` after a batch's last one.
function TerrainIntake.read(
    q: Intake,
    all: boolean,
    visit: (number, buffer, number, Header) -> (),
    done: (number?) -> ()
)
    local stop = if all then math.huge else os.clock() + BUDGET
    while q.batches[1] do
        local batch = q.batches[1]
        while batch.next <= #batch.at do
            local at = batch.at[batch.next]
            -- First, so a record that cannot be read is not tried again.
            batch.next += 1
            visit(buffer.readu8(batch.b, at), batch.b, at, batch.header)
            if os.clock() >= stop then
                break
            end
        end
        if batch.next <= #batch.at then
            return
        end
        table.remove(q.batches, 1)
        done(batch.note)
        if os.clock() >= stop then
            return
        end
    end
end

return TerrainIntake
