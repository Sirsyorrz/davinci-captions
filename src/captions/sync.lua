-- Keeping the Captions list in step with caption clips edited on the
-- timeline. Every clip this tool places is recorded by its timeline item id;
-- comparing the records with what is on the track shows clips the user
-- deleted, moved or trimmed. Moved and trimmed captions are pinned: their
-- timeline position wins over the timing worked out from the words.
local text = require("captions.text")

local M = {}

-- More deletions than this at once means the track was cleared or removed,
-- not that the user deleted captions one by one.
M.MASS_DELETE = 5

function M.key(s)
  local parts = {}
  for _, w in ipairs(text.words(s or "")) do parts[#parts + 1] = text.key(w) end
  return table.concat(parts, " ")
end

function M.records(state, track)
  state.clips = state.clips or {}
  local k = tostring(track)
  state.clips[k] = state.clips[k] or {}
  return state.clips[k]
end

-- `placed`: { id, s, e, origS, key } per clip just put on the track, plus
-- `seg` for a caption the user added by hand (its words' segment).
function M.record(state, track, placed)
  local records = M.records(state, track)
  for _, p in ipairs(placed or {}) do
    if p.id then records[p.id] = { s = p.s, e = p.e, origS = p.origS, key = p.key, seg = p.seg } end
  end
end

-- `observed`: { id, s, e } for clips on the track. With `window` ({ s, e })
-- only part of the track was looked at, so only records inside it can be
-- reported missing.
function M.diff(records, observed, window)
  local seen, changed, missing = {}, {}, {}
  for _, o in ipairs(observed) do
    local r = records[o.id]
    if r then
      seen[o.id] = true
      if r.s ~= o.s or r.e ~= o.e then changed[#changed + 1] = { id = o.id, rec = r, s = o.s, e = o.e } end
    end
  end
  for id, r in pairs(records) do
    if not seen[id] and (not window or (r.s < window.e and r.e > window.s)) then
      missing[#missing + 1] = { id = id, rec = r }
    end
  end
  table.sort(missing, function(a, b) return a.rec.s < b.rec.s end)
  return missing, changed
end

local function findPin(pins, key, origS)
  for i, p in ipairs(pins) do
    if p.key == key and p.origS == origS then return p, i end
  end
end

-- A recorded clip now sits at s..e. Moving it carries its words along;
-- trimming leaves them where they are spoken.
function M.pin(state, rec, s, e)
  state.pins = state.pins or {}
  local pin = findPin(state.pins, rec.key, rec.origS)
  if not pin then
    pin = { key = rec.key, origS = rec.origS, shift = 0 }
    state.pins[#state.pins + 1] = pin
  end
  if e - s == rec.e - rec.s then pin.shift = (pin.shift or 0) + (s - rec.s) end
  pin.s, pin.e = s, e
  rec.s, rec.e = s, e
  return pin
end

function M.unpin(state, rec)
  local _, i = findPin(state.pins or {}, rec.key, rec.origS)
  if i then table.remove(state.pins, i) end
end

-- The caption's words were edited (in the Inspector): keep its pin and
-- record attached to the new text.
function M.rekey(state, oldKey, origS, newKey)
  local pin = findPin(state.pins or {}, oldKey, origS)
  if pin then pin.key = newKey end
  for _, records in pairs(state.clips or {}) do
    for _, r in pairs(records) do
      if r.key == oldKey and r.origS == origS then r.key = newKey end
    end
  end
end

-- A clip now shows another line of the list: its record and pin follow it.
function M.retarget(state, rec, key, origS)
  local pin = findPin(state.pins or {}, rec.key, rec.origS)
  if pin then pin.key, pin.origS = key, origS end
  rec.key, rec.origS = key, origS
end

-- Put pinned captions where the user left them. `tolerance` (frames) lets a
-- pin survive small timing changes.
-- Captions get `line` (their line in the list) and `origS` (start before
-- pinning) so they can be found again after reordering.
function M.applyPins(captions, pins, tolerance)
  for i, c in ipairs(captions) do
    c.line = c.line or i
    c.origS = c.origS or c.s
  end
  if not pins or #pins == 0 then return captions end
  tolerance = tolerance or 0
  local byKey = {}
  for _, p in ipairs(pins) do
    byKey[p.key] = byKey[p.key] or {}
    table.insert(byKey[p.key], p)
  end
  local used, any = {}, false
  for _, c in ipairs(captions) do
    local best, bestD
    for _, p in ipairs(byKey[M.key(c.text)] or {}) do
      local d = math.abs(p.origS - c.origS)
      if not used[p] and d <= tolerance and (not bestD or d < bestD) then best, bestD = p, d end
    end
    if best then
      used[best], any = true, true
      c.pinned = true
      local shift = best.shift or 0
      for _, w in ipairs(c.words) do
        w.s = math.max(best.s, math.min(best.e - 1, w.s + shift))
        w.e = math.max(w.s, math.min(best.e, w.e + shift))
      end
      c.s, c.e = best.s, best.e
    end
  end
  if not any then return captions end
  table.sort(captions, function(a, b) return a.s < b.s end)
  -- captions the user didn't touch give way to the ones they placed
  for i = 1, #captions - 1 do
    local a, b = captions[i], captions[i + 1]
    if a.e > b.s then
      if a.pinned and not b.pinned then
        b.s = a.e
        if b.e <= b.s then b.e = b.s + 1 end
      else
        a.e = math.max(a.s + 1, b.s)
      end
    end
  end
  return captions
end

-- Index into `list` (sorted by start) of the last clip starting at or
-- before `frame`, using `startOf` to read a clip's start.
function M.bisect(list, frame, startOf)
  local lo, hi, k = 1, #list, 1
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    if startOf(list[mid]) <= frame then k, lo = mid, mid + 1 else hi = mid - 1 end
  end
  return k
end

return M
