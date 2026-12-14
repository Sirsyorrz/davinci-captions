-- The steps the panel runs, kept free of UI so they can be driven headless.
local util = require("captions.util")
local timing = require("captions.timing")
local chunk = require("captions.chunk")
local rapi = require("captions.resolve")
local sync = require("captions.sync")
local text = require("captions.text")
local style = require("captions.style")

local M = {}

function M.assets()
  local here = debug.getinfo(1, "S").source:gsub("^@", "")
  local dir = here:match("^(.*)[/\\][^/\\]+$") or "."
  return {
    drb = util.join(dir, "assets", "captions.drb"),
    base = util.join(dir, "assets", "base.comp"),
  }
end

function M.load(timeline, subtitleTrack)
  local segments = rapi.readSubtitles(timeline, subtitleTrack)
  return { segments = segments, words = timing.estimate(segments) }
end

local function inRange(seg, range)
  return seg.s < range.e and seg.e > range.s
end

function M.regroup(state, fps, preset)
  local caps = chunk.segment(state.words, fps, preset.layout)
  return chunk.toEditorText(state.words, caps)
end

-- The captions the editor text describes, limited to In/Out when set.
function M.allCaptions(timeline, state, editorText, preset)
  local words, caps = chunk.fromEditorText(editorText, state.words)
  if #caps == 0 then return {} end
  return rapi.buildCaptions(words, caps, rapi.fps(timeline), preset, state.pins)
end

function M.captions(timeline, state, editorText, preset)
  local captions = M.allCaptions(timeline, state, editorText, preset)
  if #captions == 0 then return nil, "There are no captions to place" end
  local range = rapi.markRange(timeline)
  if range then
    local inside = {}
    for _, c in ipairs(captions) do
      if inRange(c, range) then inside[#inside + 1] = c end
    end
    captions = inside
    if #captions == 0 then return nil, "There are no captions between In and Out" end
  end
  return captions, range
end

function M.generate(resolve, project, timeline, state, editorText, preset, onProgress)
  local a = M.assets()
  local template, err = rapi.ensureTemplate(project, a.drb)
  if not template then return nil, err end
  local captions
  captions, err = M.captions(timeline, state, editorText, preset)
  if not captions then return nil, err end
  resolve:OpenPage("edit")
  local track, failed, placed = rapi.place(project, timeline, template, captions, preset, a.base, onProgress)
  if not track then return nil, failed end
  rapi.colourTrack(timeline, track, rapi.freeColour(timeline, track))
  sync.record(state, track, placed)
  return track, failed, #captions
end

-- Tagged caption clips on `track` that nothing records (records lost, or
-- placed by an older version) and match one of `captions` (same words,
-- overlapping time) are recorded as placed by this tool, so Apply keeps
-- them instead of placing a second copy beside them. Returns the ids taken.
function M.reclaim(timeline, state, track, captions, dryRun)
  local recorded = {}
  for _, recs in pairs(state.clips or {}) do
    for id in pairs(recs) do recorded[id] = true end
  end
  local byKey = {}
  for _, c in ipairs(captions) do
    local k = sync.key(c.text)
    byKey[k] = byKey[k] or {}
    table.insert(byKey[k], c)
  end
  local taken, reclaimed, stale = {}, {}, 0
  for _, it in ipairs(timeline:GetItemListInTrack("video", track) or {}) do
    local id = it:GetUniqueId()
    if not recorded[id] and it:GetFusionCompCount() > 0 then
      local data = it:GetFusionCompByIndex(1):GetData(style.DATA_KEY)
      if type(data) == "table" and data.text and not data.handMade then
        local s, e = it:GetStart(), it:GetEnd()
        local list = byKey[sync.key(data.text)] or {}
        for n, c in ipairs(list) do
          if c.s < e and c.e > s then
            reclaimed[#reclaimed + 1] = { id = id, s = s, e = e, origS = c.origS or c.s, key = sync.key(c.text) }
            taken[id] = true
            table.remove(list, n)
            break
          end
        end
        if not taken[id] then stale = stale + 1 end
      end
    end
  end
  if #reclaimed > 0 and not dryRun then sync.record(state, track, reclaimed) end
  return taken, #reclaimed, stale
end

-- Bring an existing caption track in line with the editor text and preset.
function M.update(resolve, project, timeline, track, state, editorText, preset, onProgress)
  local a = M.assets()
  local template, err = rapi.ensureTemplate(project, a.drb)
  if not template then return nil, err end
  -- a track this tool isn't following (records lost, an older version, a
  -- restored timeline): its clips that match a caption are taken back, any
  -- other Text+ joins the list as the user's own. The list is never replaced.
  local claimed = 0
  if not next(sync.records(state, track)) then
    local all = M.allCaptions(timeline, state, editorText, preset)
    local _, matched, stale = M.reclaim(timeline, state, track, all, true)
    -- mostly captions from a different version of the list: adding the
    -- list's captions around them would make a second, overlapping set
    if stale > 10 and stale > matched then
      return nil, string.format("V%d has %d captions made from a different version of the Captions list (only %d match it), so nothing was changed. "
        .. "To work on what's on that track, click Read from timeline on the Captions tab first; to use the list, apply it to an empty track or Generate.",
        track, stale + matched, matched)
    end
    local taken = M.reclaim(timeline, state, track, all)
    local leftover = {}
    for _, it in ipairs(timeline:GetItemListInTrack("video", track) or {}) do
      local id = it:GetUniqueId()
      if not taken[id] then leftover[#leftover + 1] = { item = it, id = id, s = it:GetStart(), e = it:GetEnd(), track = track } end
    end
    editorText, claimed = M.adopt(state, editorText, leftover)
  end
  local skip, synced
  editorText, skip, synced = M.syncManual(timeline, state, editorText)
  local all, range = M.captions(timeline, state, editorText, preset)
  if not all then
    if claimed == 0 then return nil, range end
    return { editor = editorText, claimed = claimed, synced = synced, handMade = 0, dropped = 0, restyled = 0, added = 0, removed = 0, failed = 0 }
  end
  local dropped
  editorText, dropped = M.dropTombstones(state, editorText, all, rapi.fps(timeline))
  if dropped > 0 then
    editorText, skip = M.syncManual(timeline, state, editorText)
    all, range = M.captions(timeline, state, editorText, preset)
    if not all then return nil, range end
  end
  -- captions whose clip is on another track stay there
  local elsewhere = {}
  for key, recs in pairs(state.clips or {}) do
    if key ~= tostring(track) then
      for _, rec in pairs(recs) do
        if not rec.seg then
          elsewhere[rec.key] = elsewhere[rec.key] or {}
          table.insert(elsewhere[rec.key], rec.origS)
        end
      end
    end
  end
  local function onOtherTrack(c)
    for _, origS in ipairs(elsewhere[sync.key(c.text)] or {}) do
      if math.abs((c.origS or c.s) - origS) <= 1 then return true end
    end
    return false
  end
  local captions, manualItems = {}, {}
  for _, c in ipairs(all) do
    if not skip[c.line] and not onOtherTrack(c) then captions[#captions + 1] = c end
  end
  local onTrack = rapi.itemIds(timeline, track)
  for _, it in pairs(skip) do
    local id = it:GetUniqueId()
    local inside = not range or (it:GetStart() < range.e and it:GetEnd() > range.s)
    if onTrack[id] and inside then manualItems[#manualItems + 1] = it end
  end
  M.reclaim(timeline, state, track, captions)
  resolve:OpenPage("edit")
  local records = sync.records(state, track)
  local owned
  if next(records) then
    owned = {}
    for id, rec in pairs(records) do
      if not rec.seg then owned[id] = rec end
    end
  end
  local r, uerr = rapi.update(project, timeline, track, template, captions, preset, a.base, range, onProgress, owned)
  if not r then return nil, uerr end
  for _, id in ipairs(r.removedIds) do records[id] = nil end
  sync.record(state, track, r.kept)
  sync.record(state, track, r.placed)
  r.editor, r.synced, r.handMade, r.dropped, r.claimed = editorText, synced, 0, dropped, claimed
  -- new clips take the track's colour
  local colour = rapi.trackColour(timeline, track)
  if colour then rapi.colourTrack(timeline, track, colour) end
  for _, it in ipairs(manualItems) do
    if rapi.restyleItem(it, preset, a.base) then r.handMade = r.handMade + 1 end
  end
  return r
end

-- Catch up with what the user did to recorded caption clips on the
-- timeline. With `frame`, only clips near it are checked (fast); without, the
-- whole track. Deleted clips are forgotten, moved or trimmed ones pinned and
-- their animation refitted. A track that lost all its recorded clips was
-- cleared or removed, so it is forgotten without touching the list.
-- Clips on those tracks that weren't placed by this tool (added or copied by
-- hand) are returned in `found` for M.adopt.
function M.reconcile(timeline, state, frame, radius)
  local result = { deleted = {}, changed = {}, cleared = {}, found = {}, moved = 0 }
  local recordedAnywhere = {}
  for _, records in pairs(state.clips or {}) do
    for id in pairs(records) do recordedAnywhere[id] = true end
  end
  -- every clip on the timeline, built only when a recorded clip went missing
  local everywhere
  local function locate(id)
    if not everywhere then
      everywhere = {}
      for t = 1, timeline:GetTrackCount("video") do
        for _, it in ipairs(timeline:GetItemListInTrack("video", t) or {}) do
          everywhere[it:GetUniqueId()] = { item = it, track = t }
        end
      end
    end
    return everywhere[id]
  end
  -- unrecorded tagged clips by original start and text: a clip whose id
  -- Resolve changed is found again through the tag on its comp
  local byTag
  local function retag(rec)
    if not byTag then
      byTag = {}
      locate("")
      for id, w in pairs(everywhere) do
        if not recordedAnywhere[id] and w.item:GetFusionCompCount() > 0 then
          local data = w.item:GetFusionCompByIndex(1):GetData(style.DATA_KEY)
          if type(data) == "table" and data.origS and data.text then
            byTag[data.origS .. "|" .. sync.key(data.text)] = { item = w.item, track = w.track, id = id }
          end
        end
      end
    end
    local hit = byTag[rec.origS .. "|" .. rec.key]
    if hit then byTag[rec.origS .. "|" .. rec.key] = nil end
    return hit
  end

  local relocations = {}
  for trackKey, records in pairs(state.clips or {}) do
    local track = tonumber(trackKey)
    if track and next(records) then
      local observed, window = rapi.observe(timeline, track, frame, radius or 8)
      local missing, changed = sync.diff(records, observed, window)
      local byId = {}
      for _, o in ipairs(observed) do
        byId[o.id] = o.item
        if not recordedAnywhere[o.id] then result.found[#result.found + 1] = { item = o.item, id = o.id, s = o.s, e = o.e, track = track } end
      end
      if #missing > 0 then
        local gone = {}
        for _, m in ipairs(missing) do
          local w = locate(m.id)
          local newId = m.id
          if not w then
            w = retag(m.rec)
            newId = w and w.id
          end
          if w and w.track == track and newId == m.id then
            -- moved out of the window: a change, not a deletion
            local s, e = w.item:GetStart(), w.item:GetEnd()
            if s ~= m.rec.s or e ~= m.rec.e then
              byId[m.id] = w.item
              changed[#changed + 1] = { id = m.id, rec = m.rec, s = s, e = e }
            end
          elseif w then
            -- moved to another track (or the tracks shifted), or Resolve
            -- gave it a new id: the record follows the clip
            relocations[#relocations + 1] = { from = records, oldId = m.id, id = newId, track = w.track, item = w.item, rec = m.rec }
          else
            gone[#gone + 1] = m
          end
        end
        local total = 0
        for _ in pairs(records) do total = total + 1 end
        if #gone > 0 and #gone == total then
          state.clips[trackKey] = nil
          result.cleared[#result.cleared + 1] = track
          gone, changed = {}, {}
        end
        for _, m in ipairs(gone) do
          records[m.id] = nil
          sync.unpin(state, m.rec)
          -- until its line is removed from the list (a hand-made clip's line
          -- is found through its words, dropped along with it)
          state.tombstones = state.tombstones or {}
          state.tombstones[#state.tombstones + 1] = m.rec
          result.deleted[#result.deleted + 1] = m.rec
        end
      end
      for _, c in ipairs(changed) do
        sync.pin(state, c.rec, c.s, c.e)
        if byId[c.id] then rapi.refitItem(byId[c.id]) end
        result.changed[#result.changed + 1] = c.rec
      end
    end
  end
  -- applied after the loop: adding keys to state.clips while iterating it
  -- isn't allowed
  for _, r in ipairs(relocations) do
    r.from[r.oldId] = nil
    local key = tostring(r.track)
    state.clips[key] = state.clips[key] or {}
    state.clips[key][r.id] = r.rec
    local s, e = r.item:GetStart(), r.item:GetEnd()
    if s ~= r.rec.s or e ~= r.rec.e then
      sync.pin(state, r.rec, s, e)
      rapi.refitItem(r.item)
      result.changed[#result.changed + 1] = r.rec
    end
    result.moved = result.moved + 1
  end
  if #relocations > 0 then
    for i = #result.found, 1, -1 do
      for _, r in ipairs(relocations) do
        if result.found[i] and result.found[i].id == r.id then table.remove(result.found, i) end
      end
    end
  end
  for key, records in pairs(state.clips or {}) do
    if not next(records) then state.clips[key] = nil end
  end
  return result
end

-- Words of a caption added by hand, removed when its clip is deleted.
function M.dropWords(state, seg)
  local kept = {}
  for _, w in ipairs(state.words) do
    if w.seg ~= seg then kept[#kept + 1] = w end
  end
  state.words = kept
end

local function spreadWords(flat, s, e)
  local ws = text.words(flat)
  local total = 0
  for _, w in ipairs(ws) do total = total + #w + 1 end
  local out, at = {}, s
  for _, w in ipairs(ws) do
    local len = (e - s) * (#w + 1) / total
    out[#out + 1] = { text = w, s = math.floor(at + 0.5), e = math.floor(at + len + 0.5) }
    at = at + len
  end
  return out
end

local function splitLines(editorText)
  local lines = {}
  for line in (editorText .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
  if lines[#lines] == "" and #lines > 1 then table.remove(lines) end
  return lines
end

-- Line number of each caption; lines without words aren't captions, the
-- same rule chunk.fromEditorText uses.
function M.captionLines(lines)
  local lineOf = {}
  for i, line in ipairs(lines) do
    if #text.words(line) > 0 then lineOf[#lineOf + 1] = i end
  end
  return lineOf
end

local function flatten(s)
  return table.concat(text.words(s or ""), " ")
end

-- Turn clips found by M.reconcile into captions: a line in the list where
-- their time falls, words spread over the clip, and a pin holding it where
-- it is. Returns the new editor text, how many were added and the ids of
-- clips without a Text+ (never captions, so not worth checking again).
function M.adopt(state, editorText, found)
  local noText = {}
  if #found == 0 then return editorText, 0, noText end
  local words, caps = chunk.fromEditorText(editorText, state.words)
  local lines = splitLines(editorText)
  local lineOf = M.captionLines(lines)
  local adds = {}
  for _, f in ipairs(found) do
    local _, _, raw = rapi.clipText(f.item)
    if not raw then noText[#noText + 1] = f.id end
    local flat = flatten(raw)
    if flat ~= "" then
      local before
      for ci, c in ipairs(caps) do
        if words[c.first].s > f.s then before = ci break end
      end
      local at = before and words[caps[before].first].s or math.huge
      local wordIndex = #state.words + 1
      for i, w in ipairs(state.words) do
        if w.s >= at then wordIndex = i break end
      end
      adds[#adds + 1] = { f = f, flat = flat, line = before and lineOf[before] or #lines + 1, wordIndex = wordIndex }
    end
  end
  -- insert from the back so earlier positions stay valid; for the same
  -- position, later clips go in first and end up after the earlier ones
  table.sort(adds, function(a, b)
    if a.line ~= b.line then return a.line > b.line end
    return a.f.s > b.f.s
  end)
  for _, a in ipairs(adds) do
    local f = a.f
    local seg = "m:" .. f.id
    local spread = spreadWords(a.flat, f.s, f.e)
    for j = #spread, 1, -1 do
      local w = spread[j]
      table.insert(state.words, a.wordIndex, { text = w.text, s = w.s, e = w.e, seg = seg })
    end
    table.insert(lines, a.line, a.flat)
    local rel = {}
    for _, w in ipairs(spread) do rel[#rel + 1] = { text = w.text, s = w.s - f.s, e = w.e - f.s } end
    rapi.adoptItem(f.item, a.flat, rel)
    sync.record(state, f.track, { { id = f.id, s = f.s, e = f.e, origS = f.s, key = sync.key(a.flat), seg = seg } })
    sync.pin(state, sync.records(state, f.track)[f.id], f.s, f.e)
  end
  if #adds == 0 then return editorText, 0, noText end
  return table.concat(lines, "\n"), #adds, noText
end

-- Clips the user made (adopted by M.adopt): { track, id, rec }.
local function handMade(state)
  local out = {}
  for trackKey, records in pairs(state.clips or {}) do
    for id, rec in pairs(records) do
      if rec.seg then out[#out + 1] = { track = tonumber(trackKey), id = id, rec = rec } end
    end
  end
  return out
end

function M.findRecord(state, id)
  for trackKey, records in pairs(state.clips or {}) do
    if records[id] then return records[id], tonumber(trackKey) end
  end
end

-- New words for a hand-made caption, spread over its clip as first placed
-- (its pin moves them to where the clip is now), and its pin and record
-- moved to the new text.
function M.setManualText(state, rec, flat)
  local spread = spreadWords(flat, rec.origS, rec.origS + math.max(1, rec.e - rec.s))
  local out, done = {}, false
  for _, w in ipairs(state.words) do
    if w.seg == rec.seg then
      if not done then
        for _, n in ipairs(spread) do out[#out + 1] = { text = n.text, s = n.s, e = n.e, seg = rec.seg } end
        done = true
      end
    else
      out[#out + 1] = w
    end
  end
  state.words = out
  local key = sync.key(flat)
  if key ~= rec.key then sync.rekey(state, rec.key, rec.origS, key) end
  return spread
end

-- Which caption (index into the list's captions) each hand-made clip's
-- words ended up in. A line rewritten so none of its words match is found
-- as the one line between the captions either side of it.
local function handMadeCaptions(state, editorText)
  local _, caps, map = chunk.fromEditorText(editorText, state.words)
  local capOfState = {}
  for k, c in ipairs(caps) do
    for i = c.first, c.last do
      if map and map[i] then capOfState[map[i]] = k end
    end
  end
  local ranges = {}
  for j, w in ipairs(state.words) do
    if type(w.seg) == "string" then
      local r = ranges[w.seg] or { first = j }
      r.last = j
      ranges[w.seg] = r
    end
  end
  local out = {}
  for seg, r in pairs(ranges) do
    local k
    for j = r.first, r.last do
      if capOfState[j] then k = capOfState[j] break end
    end
    if not k then
      local before, after = 0, #caps + 1
      for j = r.first - 1, 1, -1 do
        if capOfState[j] then before = capOfState[j] break end
      end
      for j = r.last + 1, #state.words do
        if capOfState[j] then after = capOfState[j] break end
      end
      if after - before == 2 then k = before + 1 end
    end
    out[seg] = k
  end
  return out
end

-- Captions (by index) that hold words of a clip the user made that is
-- still there; a deleted clip's line is never one of these. Also returns
-- the caption of every hand-made segment, live or deleted.
function M.liveHandMade(state, editorText)
  local taken, live = {}, {}
  if not state.words then return taken, {} end
  for _, m in ipairs(handMade(state)) do live[m.rec.seg] = true end
  local capOf = handMadeCaptions(state, editorText)
  for seg, k in pairs(capOf) do
    if live[seg] then taken[k] = true end
  end
  return taken, capOf
end

-- The caption a deleted clip's line is: through its words for a clip the
-- user made, else by text and time (M.matchDeleted). `avail` has taken
-- captions replaced by M.NO_CAPTION.
function M.findDeleted(avail, rec, capOf, fps)
  local k = rec.seg and capOf[rec.seg]
  if k and avail[k] and avail[k] ~= M.NO_CAPTION then return k end
  return M.matchDeleted(avail, rec, M.deleteTolerance(rec, fps))
end

-- Before Apply: hand-made clips stay as the user made them, so their text
-- is synced instead of restyled. A clip edited in the Inspector updates its
-- line; a line edited in the list updates the clip's text (nothing else on
-- it). A line deleted from the list comes back, since the clip is still
-- there. Returns the new editor text, the hand-made clip of each caption
-- index that has one (Apply restyles those instead of placing them) and how
-- many were synced. `only`: a set of clip ids to limit it to.
function M.syncManual(timeline, state, editorText, only)
  local function mine()
    local out = {}
    for _, m in ipairs(handMade(state)) do
      if not only or only[m.id] then out[#out + 1] = m end
    end
    return out
  end
  local manual = mine()
  if #manual == 0 then return editorText, {}, 0 end
  local byTrack = {}
  local function itemFor(m)
    byTrack[m.track] = byTrack[m.track] or rapi.itemIds(timeline, m.track)
    return byTrack[m.track][m.id]
  end
  local capOf = handMadeCaptions(state, editorText)
  local readd = {}
  for _, m in ipairs(manual) do
    local item = itemFor(m)
    if item and not capOf[m.rec.seg] then
      sync.records(state, m.track)[m.id] = nil
      sync.unpin(state, m.rec)
      M.dropWords(state, m.rec.seg)
      readd[#readd + 1] = { item = item, id = m.id, s = item:GetStart(), e = item:GetEnd(), track = m.track }
    end
  end
  if #readd > 0 then
    editorText = M.adopt(state, editorText, readd)
    manual = mine()
    capOf = handMadeCaptions(state, editorText)
  end
  local lines = splitLines(editorText)
  local lineOf = M.captionLines(lines)
  local skip, synced = {}, 0
  for _, m in ipairs(manual) do
    local k = capOf[m.rec.seg]
    local item = itemFor(m)
    if k and item and lineOf[k] then
      skip[k] = item
      local comp, tool, raw = rapi.clipText(item)
      local clipFlat, lineFlat = flatten(raw), flatten(lines[lineOf[k]])
      local data = comp and comp:GetData(style.DATA_KEY)
      if clipFlat ~= "" and sync.key(clipFlat) ~= m.rec.key then
        lines[lineOf[k]] = clipFlat
        M.setManualText(state, m.rec, clipFlat)
        synced = synced + 1
      elseif lineFlat ~= "" and sync.key(lineFlat) ~= m.rec.key and tool then
        style.setText(comp, tool, text.trim(lines[lineOf[k]]))
        M.setManualText(state, m.rec, lineFlat)
        synced = synced + 1
      end
      if type(data) == "table" and synced > 0 then
        data.text = flatten(lines[lineOf[k]])
        comp:SetData(style.DATA_KEY, data)
      end
    end
  end
  return table.concat(lines, "\n"), skip, synced
end

-- Stands in for a caption already matched, so indexes stay the same.
M.NO_CAPTION = { text = "", s = -1e9, e = -1e9 }

function M.clearTombstone(state, rec)
  for i, t in ipairs(state.tombstones or {}) do
    if t == rec then
      table.remove(state.tombstones, i)
      return
    end
  end
end

-- Index of the caption that best matches a deleted clip's record: same
-- words, nearest in time, within `tolerance` frames; failing that, the one
-- overlapping it most (at least half). nil if none.
function M.matchDeleted(captions, rec, tolerance)
  local best, bestD
  for i, c in ipairs(captions) do
    if sync.key(c.text) == rec.key then
      local d = math.min(math.abs((c.origS or c.s) - rec.origS), math.abs(c.s - rec.s))
      if d <= tolerance and (not bestD or d < bestD) then best, bestD = i, d end
    end
  end
  if best then return best end
  -- its line was edited: take the caption covering most of the clip's time
  local bestO = 0
  for i, c in ipairs(captions) do
    local o = math.min(c.e, rec.e) - math.max(c.s, rec.s)
    if o > bestO and o * 2 >= math.min(c.e - c.s, rec.e - rec.s) then best, bestO = i, o end
  end
  return best
end

-- Tolerance for matching a deleted clip to its line: its own length or
-- 5 seconds, whichever is longer (timing can shift after loading again).
function M.deleteTolerance(rec, fps)
  return math.max(rec.e - rec.s, math.floor(5 * fps))
end

-- Deleted clips whose line couldn't be found when they were deleted are
-- kept as tombstones; Apply drops a matching line instead of placing it
-- again. Returns the new editor text and how many lines were dropped.
function M.dropTombstones(state, editorText, captions, fps)
  local tombs = state.tombstones
  if not tombs or #tombs == 0 then return editorText, 0 end
  local lines = splitLines(editorText)
  local lineOf = M.captionLines(lines)
  local taken, capOf = M.liveHandMade(state, editorText)
  local drop, n, used = {}, 0, {}
  for _, rec in ipairs(tombs) do
    local avail = {}
    for i, c in ipairs(captions) do
      avail[#avail + 1] = (used[i] or taken[c.line or i]) and M.NO_CAPTION or c
    end
    local k = M.findDeleted(avail, rec, capOf, fps)
    if rec.seg then M.dropWords(state, rec.seg) end
    if k and lineOf[captions[k].line or k] then
      used[k] = true
      drop[lineOf[captions[k].line or k]] = true
      n = n + 1
    end
  end
  state.tombstones = nil
  if n == 0 then return editorText, 0 end
  local kept = {}
  for i, line in ipairs(lines) do
    if not drop[i] then kept[#kept + 1] = line end
  end
  return table.concat(kept, "\n"), n
end

-- A track Apply hasn't placed clips on (made before clips were recorded,
-- restored from a backup, or the session was lost): the timeline is the
-- truth. Every Text+ on it becomes a caption in the list, in time order,
-- with the timing it has, and is kept, restyled and synced like a clip the
-- user made. Nothing on the track is replaced or removed. Returns the new
-- editor text and the number of captions, or nil if the track has no Text+.
function M.claimTrack(timeline, state, track)
  return M.readTracks(timeline, state, { track })
end

-- Caption tracks for "Read from timeline": every video track holding a
-- Text+ this tool tagged, except the preview track.
function M.captionTrackList(timeline)
  local out = {}
  for t = 1, timeline:GetTrackCount("video") do
    if timeline:GetTrackName("video", t) ~= "Caption Preview" then
      for _, it in ipairs(timeline:GetItemListInTrack("video", t) or {}) do
        local data = it:GetFusionCompCount() > 0 and it:GetFusionCompByIndex(1):GetData(style.DATA_KEY)
        if type(data) == "table" then
          out[#out + 1] = t
          break
        end
      end
    end
  end
  return out
end

-- The list rebuilt from the Text+ on `tracks`, in time order across them;
-- see M.claimTrack. Returns the editor text and count, or nil.
function M.readTracks(timeline, state, tracks)
  local items = {}
  for _, t in ipairs(tracks) do
    for _, it in ipairs(timeline:GetItemListInTrack("video", t) or {}) do items[#items + 1] = { item = it, track = t } end
  end
  table.sort(items, function(a, b) return a.item:GetStart() < b.item:GetStart() end)
  local entries = {}
  for _, x in ipairs(items) do
    local item = x.item
    local comp, _, raw = rapi.clipText(item)
    local shown = flatten(raw)
    if shown ~= "" then
      local data = comp:GetData(style.DATA_KEY)
      data = type(data) == "table" and data or {}
      local same = data.text and sync.key(data.text) == sync.key(shown)
      local line = same and text.trim(data.text:gsub("%s+", " ")) or shown
      local s, e = item:GetStart(), item:GetEnd()
      local words
      if same and type(data.words) == "table" and #data.words == #text.words(shown) then
        words = {}
        for _, w in ipairs(data.words) do
          words[#words + 1] = { text = w.text, s = math.max(s, s + w.s), e = math.min(e, s + w.e) }
        end
      else
        words = spreadWords(shown, s, e)
      end
      entries[#entries + 1] = { item = item, id = item:GetUniqueId(), s = s, e = e, line = line, words = words, data = data, comp = comp, track = x.track }
    end
  end
  if #entries == 0 then return nil end
  state.words, state.pins, state.tombstones, state.clips = {}, {}, nil, {}
  local lines = {}
  for _, x in ipairs(entries) do
    local seg = "m:" .. x.id
    for _, w in ipairs(x.words) do state.words[#state.words + 1] = { text = w.text, s = w.s, e = w.e, seg = seg } end
    lines[#lines + 1] = x.line
    local rel = {}
    for _, w in ipairs(x.words) do rel[#rel + 1] = { text = w.text, s = w.s - x.s, e = w.e - x.s } end
    local d = x.data
    d.text, d.words, d.origS, d.handMade = x.line, rel, x.s, true
    d.start, d.dur = x.s, x.e - x.s
    x.comp:SetData(style.DATA_KEY, d)
    sync.record(state, x.track, { { id = x.id, s = x.s, e = x.e, origS = x.s, key = sync.key(x.line), seg = seg } })
    sync.pin(state, sync.records(state, x.track)[x.id], x.s, x.e)
  end
  M.sortWords(state.words)
  return table.concat(lines, "\n"), #entries
end

-- Words in time order; equal starts keep their order.
function M.sortWords(words)
  for i, w in ipairs(words) do w._i = i end
  table.sort(words, function(a, b)
    if a.s ~= b.s then return a.s < b.s end
    return a._i < b._i
  end)
  for _, w in ipairs(words) do w._i = nil end
end

-- Own captions (string segs) worth keeping when the list is rebuilt from
-- the subtitles: their clip still exists (`alive(seg)`), and they aren't a
-- subtitle caption read back from the timeline, i.e. most of their words
-- aren't subtitle words at the same time. Returns a set of segs to drop.
function M.staleOwn(fresh, own, alive, fps)
  local groups, order = {}, {}
  for _, w in ipairs(own) do
    if not groups[w.seg] then groups[w.seg] = {} order[#order + 1] = w.seg end
    table.insert(groups[w.seg], w)
  end
  local slack = fps or 30
  local drop = {}
  for _, seg in ipairs(order) do
    local ws = groups[seg]
    if not alive(seg) then
      drop[seg] = true
    else
      local s, e = ws[1].s - slack, ws[#ws].e + slack
      local near = {}
      for _, f in ipairs(fresh) do
        if f.e >= s and f.s <= e then
          local k = sync.key(f.text)
          near[k] = (near[k] or 0) + 1
        end
      end
      local hits = 0
      for _, w in ipairs(ws) do
        local k = sync.key(w.text)
        if (near[k] or 0) > 0 then hits, near[k] = hits + 1, near[k] - 1 end
      end
      if hits >= 0.6 * #ws then drop[seg] = true end
    end
  end
  return drop
end

-- Words for a fresh load: the saved words of every subtitle the session
-- still has (they carry its timing), the freshly read ones for any it
-- lost, and the words of captions the user made. Returns the words and how
-- many subtitles had to be filled in.
function M.mergeWords(fresh, saved)
  local savedBySeg, own = {}, {}
  for _, w in ipairs(saved or {}) do
    if type(w.seg) == "string" then
      own[#own + 1] = w
    elseif w.seg then
      savedBySeg[w.seg] = savedBySeg[w.seg] or {}
      table.insert(savedBySeg[w.seg], w)
    end
  end
  local out, filled, done = {}, 0, {}
  for _, w in ipairs(fresh) do
    local from = savedBySeg[w.seg]
    if from then
      if not done[w.seg] then
        for _, sw in ipairs(from) do out[#out + 1] = sw end
        done[w.seg] = true
      end
    else
      if not done[w.seg] then filled, done[w.seg] = filled + 1, true end
      out[#out + 1] = w
    end
  end
  for _, w in ipairs(own) do out[#out + 1] = w end
  M.sortWords(out)
  return out, filled
end

-- Which of `captions` each clip placed from the list shows now: same words
-- nearest its first start, else (its line was edited) the free caption
-- covering most of the clip. `taken`: caption indexes already on a clip.
-- Returns { [id] = caption index } for the ids in `wanted`.
local function listCaptions(timeline, state, captions, taken, wanted)
  local reach = math.floor(10 * rapi.fps(timeline))
  local out, edited = {}, {}
  for _, records in pairs(state.clips or {}) do
    for id, rec in pairs(records) do
      if not rec.seg then
        local best, bestD
        for i, c in ipairs(captions) do
          local d = math.abs((c.origS or c.s) - rec.origS)
          if not taken[i] and sync.key(c.text) == rec.key and d <= reach and (not bestD or d < bestD) then best, bestD = i, d end
        end
        if best then
          taken[best] = true
          if wanted[id] then out[id] = best end
        elseif wanted[id] then
          edited[#edited + 1] = { id = id, item = wanted[id] }
        end
      end
    end
  end
  for _, x in ipairs(edited) do
    local s, e = x.item:GetStart(), x.item:GetEnd()
    local best, bestO = nil, 0
    for i, c in ipairs(captions) do
      local o = math.min(c.e, e) - math.max(c.s, s)
      if not taken[i] and o > bestO and o * 2 >= math.min(c.e - c.s, e - s) then best, bestO = i, o end
    end
    if best then taken[best], out[x.id] = true, best end
  end
  return out
end

-- Put a list caption's text and words on a clip placed from the list.
local function retext(state, item, rec, c)
  local comp, tool = rapi.clipText(item)
  local data = comp and comp:GetData(style.DATA_KEY)
  if not tool or type(data) ~= "table" then return false end
  local rel = {}
  for _, w in ipairs(c.words) do rel[#rel + 1] = { text = w.text, s = w.s - c.s, e = w.e - c.s } end
  data.text, data.words, data.origS = c.text, rel, c.origS or c.s
  comp:SetData(style.DATA_KEY, data)
  style.setText(comp, tool, c.text)
  sync.retarget(state, rec, sync.key(c.text), c.origS or c.s)
  return true
end

-- Restyle only the given clips (the ones selected on the timeline) with
-- the preset, keeping their timing. With a list loaded, edits made to their
-- lines in it are applied too, like Apply to track does: a clip placed from
-- the list takes its line's text, a hand-made one is synced both ways. A
-- Text+ this tool didn't make is tagged first, its words spread over it.
-- Returns { done, skipped (not Text+), updated (text changed), editor }.
function M.applySelected(timeline, state, editorText, items, preset)
  local a = M.assets()
  local r = { done = 0, skipped = 0, updated = 0, editor = editorText }
  if state and state.words and editorText then
    local wanted = {}
    for _, item in ipairs(items) do wanted[item:GetUniqueId()] = item end
    local editor, _, synced = M.syncManual(timeline, state, editorText, wanted)
    r.editor, r.updated = editor, synced
    local captions = M.allCaptions(timeline, state, r.editor, preset)
    local taken = {}
    for k in pairs(M.liveHandMade(state, r.editor)) do
      for i, c in ipairs(captions) do
        if c.line == k then taken[i] = true end
      end
    end
    for id, i in pairs(listCaptions(timeline, state, captions, taken, wanted)) do
      local rec = M.findRecord(state, id)
      local c = captions[i]
      if sync.key(c.text) ~= rec.key and retext(state, wanted[id], rec, c) then r.updated = r.updated + 1 end
    end
  end
  for _, item in ipairs(items) do
    local comp, _, raw = rapi.clipText(item)
    local shown = flatten(raw)
    if not comp or shown == "" then
      r.skipped = r.skipped + 1
    else
      local data = comp:GetData(style.DATA_KEY)
      if type(data) ~= "table" or type(data.words) ~= "table" then
        local rel = {}
        for _, w in ipairs(spreadWords(shown, 0, item:GetDuration())) do rel[#rel + 1] = w end
        rapi.adoptItem(item, shown, rel)
      end
      if rapi.restyleItem(item, preset, a.base) then r.done = r.done + 1 else r.skipped = r.skipped + 1 end
    end
  end
  return r
end

-- Where the list's captions are on the timeline: { [caption number] =
-- { id, item, track, rec, exact } } for those that have a clip. Clips placed
-- from the list are found by their words, nearest their first start
-- (`exact`), or by overlap when their line was edited since; clips the user
-- made through their words. Also returns the captions.
function M.clipIndex(timeline, state, editorText, preset)
  local captions = M.allCaptions(timeline, state, editorText, preset)
  local live = {}
  for trackKey, records in pairs(state.clips or {}) do
    local track = tonumber(trackKey)
    if track and next(records) then
      local ids = rapi.itemIds(timeline, track)
      for id, rec in pairs(records) do
        if ids[id] then live[#live + 1] = { id = id, item = ids[id], track = track, rec = rec } end
      end
    end
  end
  table.sort(live, function(a, b) return a.rec.origS < b.rec.origS end)
  local out = {}
  local anyOwn = false
  for _, x in ipairs(live) do anyOwn = anyOwn or x.rec.seg ~= nil end
  -- matching hand-made clips reads the whole list again; most lists have none
  local capOf = anyOwn and select(2, M.liveHandMade(state, editorText)) or {}
  for _, x in ipairs(live) do
    local k = x.rec.seg and capOf[x.rec.seg]
    if k then
      x.exact = true
      out[k] = x
    end
  end
  local byKey = {}
  for i, c in ipairs(captions) do
    local key = sync.key(c.text)
    byKey[key] = byKey[key] or {}
    table.insert(byKey[key], i)
  end
  local reach = math.floor(10 * rapi.fps(timeline))
  local edited = {}
  for _, x in ipairs(live) do
    if not x.rec.seg then
      local best, bestD
      for _, i in ipairs(byKey[x.rec.key] or {}) do
        local c = captions[i]
        local d = math.abs((c.origS or c.s) - x.rec.origS)
        if not out[c.line] and d <= reach and (not bestD or d < bestD) then best, bestD = c, d end
      end
      if best then
        x.exact = true
        out[best.line] = x
      else
        edited[#edited + 1] = x
      end
    end
  end
  for _, x in ipairs(edited) do
    local s, e = x.item:GetStart(), x.item:GetEnd()
    local best, bestO = nil, 0
    for _, c in ipairs(captions) do
      local o = math.min(c.e, e) - math.max(c.s, s)
      if not out[c.line] and o > bestO and o * 2 >= math.min(c.e - c.s, e - s) then best, bestO = c, o end
    end
    if best then out[best.line] = x end
  end
  return out, captions
end

-- Move caption clips ({ id, item, track, rec } from M.clipIndex) to another
-- video track, one per speaker say; nil makes a new track. Their records
-- follow them. Returns how many moved, the track and why any couldn't be.
function M.moveClips(project, timeline, state, clips, toTrack)
  local template, err = rapi.ensureTemplate(project, M.assets().drb)
  if not template then return nil, err end
  if not toTrack then
    timeline:AddTrack("video")
    toTrack = timeline:GetTrackCount("video")
    timeline:SetTrackName("video", toTrack, rapi.TRACK_NAME .. " " .. toTrack)
  end
  local moved, problems = 0, {}
  for _, x in ipairs(clips) do
    if x.track ~= toTrack then
      local new, why = rapi.moveItem(project, timeline, template, x.item, toTrack)
      if new then
        sync.records(state, x.track)[x.id] = nil
        x.rec.s, x.rec.e = new:GetStart(), new:GetEnd()
        sync.records(state, toTrack)[new:GetUniqueId()] = x.rec
        moved = moved + 1
      else
        problems[#problems + 1] = why
      end
    end
  end
  for key, records in pairs(state.clips or {}) do
    if not next(records) then state.clips[key] = nil end
  end
  return moved, toTrack, problems
end

-- First differing line and the last differing line in each list (`same`
-- compares two lines), so old a..bo became new a..bn.
function M.changedRegion(oldLines, newLines, same)
  same = same or function(x, y) return x == y end
  local a = 1
  while a <= #oldLines and a <= #newLines and same(oldLines[a], newLines[a]) do a = a + 1 end
  local bo, bn = #oldLines, #newLines
  while bo >= a and bn >= a and same(oldLines[bo], newLines[bn]) do bo, bn = bo - 1, bn - 1 end
  return a, bo, bn
end

local function captionsIn(lineOf, a, b)
  local out = {}
  for k, line in ipairs(lineOf) do
    if line >= a and line <= b then out[#out + 1] = k end
  end
  return out
end

-- More captions than this changed at once (a paste, Select All + Delete)
-- are left for Apply to track rather than rebuilt while typing.
M.LIVE_LIMIT = 20

-- Put an edit made in the list straight onto the timeline. `oldText` is the
-- list the timeline matches, `newText` the list now. A line whose words
-- changed has its clip retexted where it is, with the preset it was styled
-- with. Lines split, merged, added or removed have their clips replaced on
-- the track the first of them was on. Clips the user made only take the
-- new text and are never removed. Returns { retexted, added, removed,
-- untouched (changed lines with no clip) }, plus `tooBig` (the number of
-- captions) when more than M.LIVE_LIMIT changed and nothing was done.
function M.liveEdit(project, timeline, state, oldText, newText, preset)
  local r = { retexted = 0, added = 0, removed = 0, untouched = 0, failed = 0 }
  if not state.clips or not next(state.clips) then return r end
  local oldLines, newLines = splitLines(oldText), splitLines(newText)
  local a, bo, bn = M.changedRegion(oldLines, newLines, function(x, y) return flatten(x) == flatten(y) end)
  local oldOf, newOf = M.captionLines(oldLines), M.captionLines(newLines)
  local oldKs, newKs = captionsIn(oldOf, a, bo), captionsIn(newOf, a, bn)
  if #oldKs == 0 and #newKs == 0 then return r end
  if math.max(#oldKs, #newKs) > M.LIVE_LIMIT then
    r.tooBig = math.max(#oldKs, #newKs)
    return r
  end
  local clips = M.clipIndex(timeline, state, oldText, preset)
  local captions = M.allCaptions(timeline, state, newText, preset)
  local byLine = {}
  for _, c in ipairs(captions) do byLine[c.line] = c end
  local base = M.assets().base

  if #oldKs == #newKs then
    for n, k in ipairs(oldKs) do
      local x, c = clips[k], byLine[newKs[n]]
      local line = newLines[newOf[newKs[n]]]
      if not x or not c then
        r.untouched = r.untouched + 1
      elseif flatten(oldLines[oldOf[k]]) ~= flatten(line) then
        if x.rec.seg then
          local comp, tool = rapi.clipText(x.item)
          if tool then
            local flat = flatten(line)
            style.setText(comp, tool, text.trim(line))
            M.setManualText(state, x.rec, flat)
            local data = comp:GetData(style.DATA_KEY)
            if type(data) == "table" then
              data.text = flat
              comp:SetData(style.DATA_KEY, data)
            end
            r.retexted = r.retexted + 1
          end
        elseif retext(state, x.item, x.rec, c) and rapi.restyleItem(x.item, rapi.clipPreset(x.item, preset), base) then
          r.retexted = r.retexted + 1
        else
          r.failed = r.failed + 1
        end
      end
    end
    return r
  end

  local old = {}
  for _, k in ipairs(oldKs) do
    local x = clips[k]
    if x and not x.rec.seg then old[#old + 1] = x end
  end
  -- only lines added between captions that are on the timeline as listed,
  -- so a list re-split since Generate doesn't get pieces placed in it
  local before = 0
  for _, line in ipairs(oldOf) do
    if line < a then before = before + 1 end
  end
  local prev, nxt = clips[before], clips[before + #oldKs + 1]
  local anchor = old[1] or (prev and prev.exact and prev) or (nxt and nxt.exact and nxt)
  if not anchor then
    r.untouched = #newKs
    return r
  end
  local track = anchor.track
  local ownNew = M.liveHandMade(state, newText)
  local fresh = {}
  for _, k in ipairs(newKs) do
    if byLine[k] and not ownNew[k] then fresh[#fresh + 1] = byLine[k] end
  end
  local owned, others = {}, {}
  for _, x in ipairs(old) do
    if x.track == track then owned[x.id] = x.rec else others[#others + 1] = x end
  end
  if #others > 0 then
    local items = {}
    for _, x in ipairs(others) do
      items[#items + 1] = x.item
      sync.records(state, x.track)[x.id] = nil
      sync.unpin(state, x.rec)
    end
    timeline:DeleteClips(items, false)
  end
  local range
  local function widen(s, e)
    range = range or { s = s, e = e }
    range.s, range.e = math.min(range.s, s), math.max(range.e, e)
  end
  for _, x in ipairs(old) do widen(x.item:GetStart(), x.item:GetEnd()) end
  for _, c in ipairs(fresh) do widen(c.s, c.e) end
  if not range then return r end
  local template, err = rapi.ensureTemplate(project, M.assets().drb)
  if not template then return nil, err end
  local look = rapi.clipPreset(anchor.item, preset)
  local u, uerr = rapi.update(project, timeline, track, template, fresh, look, base, range, nil, owned)
  if not u then return nil, uerr end
  local records = sync.records(state, track)
  for _, id in ipairs(u.removedIds) do
    if records[id] then sync.unpin(state, records[id]) end
    records[id] = nil
  end
  sync.record(state, track, u.kept)
  sync.record(state, track, u.placed)
  local colour = rapi.trackColour(timeline, track)
  if colour and #u.placed > 0 then
    local ids = rapi.itemIds(timeline, track)
    for _, p in ipairs(u.placed) do
      if ids[p.id] then ids[p.id]:SetClipColor(colour) end
    end
  end
  for key, recs in pairs(state.clips or {}) do
    if not next(recs) then state.clips[key] = nil end
  end
  r.added, r.removed, r.failed = u.added, #u.removedIds + #others, u.failed
  return r
end

return M
