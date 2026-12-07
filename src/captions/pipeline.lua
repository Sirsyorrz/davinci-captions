-- The steps the panel runs, kept free of UI so they can be driven headless.
local util = require("captions.util")
local timing = require("captions.timing")
local chunk = require("captions.chunk")
local whisper = require("captions.whisper")
local rapi = require("captions.resolve")
local sync = require("captions.sync")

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
    if inRange(state.segments[w.seg], range) then indexes[#indexes + 1] = i end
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
  local captions, range = M.captions(timeline, state, editorText, preset)
  if not captions then return nil, range end
  resolve:OpenPage("edit")
  local r, uerr = rapi.update(project, timeline, track, template, captions, preset, a.base, range, onProgress)
  if not r then return nil, uerr end
  local records = sync.records(state, track)
  for _, id in ipairs(r.removedIds) do records[id] = nil end
  sync.record(state, track, r.kept)
  sync.record(state, track, r.placed)
  return r
end

-- Catch up with what the user did to recorded caption clips on the
-- timeline. With `frame`, only clips near it are checked (fast); without, the
-- whole track. Deleted clips are forgotten, moved or trimmed ones pinned and
-- their animation refitted. A track that lost all its recorded clips was
-- cleared or removed, so it is forgotten without touching the list.
function M.reconcile(timeline, state, frame, radius)
  local result = { deleted = {}, changed = {}, cleared = {} }
  for trackKey, records in pairs(state.clips or {}) do
    local track = tonumber(trackKey)
    if track and next(records) then
      local observed, window, count = rapi.observe(timeline, track, frame, radius or 8)
      local missing, changed = sync.diff(records, observed, window)
      local byId = {}
      for _, o in ipairs(observed) do byId[o.id] = o.item end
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
          gone, changed = {}, {}
        end
        for _, m in ipairs(gone) do
          records[m.id] = nil
          sync.unpin(state, m.rec)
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

return M
