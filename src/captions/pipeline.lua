-- The steps the panel runs, kept free of UI so they can be driven headless.
local util = require("captions.util")
local timing = require("captions.timing")
local chunk = require("captions.chunk")
local whisper = require("captions.whisper")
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
  return { segments = segments, words = timing.estimate(segments), accurate = false }
end

-- Whole timeline, or just In to Out when marks are set.
function M.range(timeline)
  return rapi.markRange(timeline) or { s = timeline:GetStartFrame(), e = timeline:GetEndFrame() + 1, whole = true }
end

-- Whether whisper already ran over all of `range` for this state.
function M.covered(state, range)
  for _, r in ipairs(state.ranges or {}) do
    if r.s <= range.s and r.e >= range.e then return true end
  end
  return false
end

local function inRange(seg, range)
  return seg.s < range.e and seg.e > range.s
end

-- Runs whisper over the range and retimes the words of the subtitles inside
-- it. Words outside keep the timing they had, so ranges can be done one at a
-- time and add up.
function M.accurate(resolve, project, timeline, state, tools, language, range, status)
  status = status or function() end
  range = range or M.range(timeline)
  local fps = rapi.fps(timeline)
  local indexes = {}
  for i, w in ipairs(state.words) do
    local seg = state.segments[w.seg]
    if seg and inRange(seg, range) then indexes[#indexes + 1] = i end
  end
  if #indexes == 0 then return false, "There are no subtitles between In and Out" end
  local dir = rapi.renderDir(resolve)
  if not dir then return false, "No writable Media Storage location to render audio into" end
  status("Rendering timeline audio...")
  local media, err = rapi.renderAudio(resolve, project, dir, not range.whole and range or nil)
  if not media then return false, err end
  status("Running whisper (this can take a minute)...")
  local csv
  csv, err = whisper.transcribe(tools, media, dir, language)
  os.remove(media)
  if not csv then return false, err end
  local timed = timing.parseWhisperCsv(csv, fps, range.s)
  local subset = {}
  for k, i in ipairs(indexes) do subset[k] = state.words[i] end
  local retimed = timing.retime(subset, timed, fps, state.segments)
  local matched = 0
  for k, i in ipairs(indexes) do
    state.words[i] = retimed[k]
    if retimed[k].matched then matched = matched + 1 end
  end
  state.accurate = true
  state.ranges = state.ranges or {}
  table.insert(state.ranges, { s = range.s, e = range.e })
  return true, string.format("Matched %d of %d words to the audio%s", matched, #indexes,
    range.whole and "" or (" between In and Out (" .. M.timecode(range.s - timeline:GetStartFrame(), fps) ..
      " to " .. M.timecode(range.e - timeline:GetStartFrame(), fps) .. ")"))
end

function M.timecode(frames, fps)
  local total = math.floor(frames / fps + 0.5)
  local h, m, s = math.floor(total / 3600), math.floor(total / 60) % 60, total % 60
  if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
  return string.format("%d:%02d", m, s)
end

function M.regroup(state, fps, preset)
  local caps = chunk.segment(state.words, fps, preset.layout)
  return chunk.toEditorText(state.words, caps)
end

-- The captions the editor text describes, limited to In/Out when set.
function M.captions(timeline, state, editorText, preset)
  local words, caps = chunk.fromEditorText(editorText, state.words)
  if #caps == 0 then return nil, "There are no captions to place" end
  local captions = rapi.buildCaptions(words, caps, rapi.fps(timeline), preset, state.pins)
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
  sync.record(state, track, placed)
  return track, failed, #captions
end

-- Bring an existing caption track in line with the editor text and preset.
function M.update(resolve, project, timeline, track, state, editorText, preset, onProgress)
  local a = M.assets()
  local template, err = rapi.ensureTemplate(project, a.drb)
  if not template then return nil, err end
  local skip, synced
  editorText, skip, synced = M.syncManual(timeline, state, editorText)
  local all, range = M.captions(timeline, state, editorText, preset)
  if not all then return nil, range end
  local captions = {}
  for _, c in ipairs(all) do
    if not skip[c.line] then captions[#captions + 1] = c end
  end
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
  r.editor, r.synced, r.handMade = editorText, synced, 0
  for _ in pairs(skip) do r.handMade = r.handMade + 1 end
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
  local result = { deleted = {}, changed = {}, cleared = {}, found = {} }
  for trackKey, records in pairs(state.clips or {}) do
    local track = tonumber(trackKey)
    if track and next(records) then
      local observed, window, count = rapi.observe(timeline, track, frame, radius or 8)
      local missing, changed = sync.diff(records, observed, window)
      local byId = {}
      for _, o in ipairs(observed) do
        byId[o.id] = o.item
        if not records[o.id] then result.found[#result.found + 1] = { item = o.item, id = o.id, s = o.s, e = o.e, track = track } end
      end
      if #missing > 0 then
        local present = count > 0 and rapi.itemIds(timeline, track) or {}
        local gone = {}
        for _, m in ipairs(missing) do
          local it = present[m.id]
          if it then
            -- moved out of the window: a change, not a deletion
            local s, e = it:GetStart(), it:GetEnd()
            if s ~= m.rec.s or e ~= m.rec.e then
              byId[m.id] = it
              changed[#changed + 1] = { id = m.id, rec = m.rec, s = s, e = e }
            end
          else
            gone[#gone + 1] = m
          end
        end
        local total = 0
        for _ in pairs(records) do total = total + 1 end
        if #gone > 0 and #gone == total then
          state.clips[trackKey] = nil
          result.cleared[#result.cleared + 1] = track
          gone, changed, result.found = {}, {}, {}
        end
        for _, m in ipairs(gone) do
          records[m.id] = nil
          sync.unpin(state, m.rec)
          if m.rec.seg then M.dropWords(state, m.rec.seg) end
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

-- Before Apply: hand-made clips stay as the user made them, so their text
-- is synced instead of restyled. A clip edited in the Inspector updates its
-- line; a line edited in the list updates the clip's text (nothing else on
-- it). A line deleted from the list comes back, since the clip is still
-- there. Returns the new editor text, the set of caption indexes that are
-- hand-made (Apply leaves those alone) and how many were synced.
function M.syncManual(timeline, state, editorText)
  local manual = handMade(state)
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
    manual = handMade(state)
    capOf = handMadeCaptions(state, editorText)
  end
  local lines = splitLines(editorText)
  local lineOf = M.captionLines(lines)
  local skip, synced = {}, 0
  for _, m in ipairs(manual) do
    local k = capOf[m.rec.seg]
    local item = itemFor(m)
    if k and item and lineOf[k] then
      skip[k] = true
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

return M
