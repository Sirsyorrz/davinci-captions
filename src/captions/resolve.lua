local util = require("captions.util")
local text = require("captions.text")
local chunk = require("captions.chunk")
local style = require("captions.style")
local presets = require("captions.presets")
local sync = require("captions.sync")

local M = {}

M.BIN = "DaVinci Captions"
M.TEMPLATE_TYPE = "Fusion Title"
M.TRACK_NAME = "Captions"

function M.context(resolve)
  local project = resolve:GetProjectManager():GetCurrentProject()
  local timeline = project and project:GetCurrentTimeline()
  return project, timeline
end

function M.fps(timeline)
  return tonumber(timeline:GetSetting("timelineFrameRate")) or 30
end

function M.subtitleTracks(timeline)
  local out = {}
  for i = 1, timeline:GetTrackCount("subtitle") do
    out[#out + 1] = { index = i, name = timeline:GetTrackName("subtitle", i) or ("Subtitle " .. i),
      count = #(timeline:GetItemListInTrack("subtitle", i) or {}) }
  end
  return out
end

-- Resolve's transcription puts sound descriptions like "(electronic music)"
-- or "[laughs]" in as their own subtitles.
local function isSoundTag(s)
  return s:match("^%s*[%(%[].*[%)%]]%s*$") ~= nil
end

function M.readSubtitles(timeline, trackIndex)
  local segments = {}
  for _, item in ipairs(timeline:GetItemListInTrack("subtitle", trackIndex) or {}) do
    local s = text.trim((item:GetName() or ""):gsub("[\r\n]+", " "))
    s = s:gsub("%s*[%(%[][^%)%]]*[%)%]]%s*", " ")
    s = text.trim(s)
    if s ~= "" and not isSoundTag(s) then
      segments[#segments + 1] = { text = s, s = item:GetStart(), e = item:GetEnd() }
    end
  end
  table.sort(segments, function(a, b) return a.s < b.s end)
  return segments
end

local function findTemplate(folder)
  for _, clip in ipairs(folder:GetClipList() or {}) do
    if clip:GetClipProperty("Type") == M.TEMPLATE_TYPE then return clip end
  end
end

-- The Text+ every caption is cut from. Text+ clips can only be made in the
-- GUI, so a bin holding one ships with the script and is imported once per
-- project.
function M.ensureTemplate(project, drbPath)
  local pool = project:GetMediaPool()
  local root = pool:GetRootFolder()
  for _, folder in ipairs(root:GetSubFolderList() or {}) do
    if folder:GetName() == M.BIN then
      local t = findTemplate(folder)
      if t then return t end
    end
  end
  local current = pool:GetCurrentFolder()
  pool:SetCurrentFolder(root)
  local ok = pool:ImportFolderFromFile(drbPath)
  if current then pool:SetCurrentFolder(current) end
  if not ok then return nil, "Could not import the caption template bin from " .. drbPath end
  for _, folder in ipairs(root:GetSubFolderList() or {}) do
    if folder:GetName() == M.BIN then
      local t = findTemplate(folder)
      if t then return t end
    end
  end
  return nil, "The caption template bin imported but has no Text+ in it"
end

-- Resolve refuses to render anywhere outside its media storage locations.
function M.renderDir(resolve)
  local volumes = resolve:GetMediaStorage():GetMountedVolumeList() or {}
  for _, v in ipairs(volumes) do
    local dir = util.join(v, "davinci-captions-tmp")
    util.mkdir(dir)
    local probe = util.join(dir, ".probe")
    if util.write(probe, "") then
      os.remove(probe)
      return dir
    end
  end
end

local RESTORE_PRESET = "davinci-captions-restore"

-- Renders the timeline's audio and returns the file path. The user's render
-- settings are stashed in a temporary preset and put back afterwards.
-- The timeline's In/Out as absolute frames { s, e } (e exclusive), or nil.
-- GetMarkInOut counts from the timeline start; render settings don't.
function M.markRange(timeline)
  local marks = timeline:GetMarkInOut() or {}
  local m = marks.audio or marks.video
  if not m or not m["in"] or not m.out then return nil end
  local base = timeline:GetStartFrame()
  return { s = base + m["in"], e = base + m.out + 1 }
end

-- Rendering (In/Out is also the Deliver page's render range) and
-- AppendToTimeline both wipe the user's marks; this puts them back.
function M.saveMarks(timeline)
  local marks = timeline:GetMarkInOut() or {}
  return function()
    timeline:ClearMarkInOut("all")
    for _, kind in ipairs({ "video", "audio" }) do
      local m = marks[kind]
      if m and m["in"] and m.out then timeline:SetMarkInOut(m["in"], m.out, kind) end
    end
  end
end

function M.renderAudio(resolve, project, dir, range, onTick)
  local restoreMarks = M.saveMarks(project:GetCurrentTimeline())
  local page = resolve:GetCurrentPage()
  local name = "captions-audio"
  local path = util.join(dir, name .. ".mov")
  os.remove(path)
  project:DeleteRenderPreset(RESTORE_PRESET)
  local saved = project:SaveAsNewRenderPreset(RESTORE_PRESET)
  -- loading the preset back doesn't restore the format and codec
  local before = project:GetCurrentRenderFormatAndCodec() or {}
  local ok, result, failure = pcall(function()
    project:SetRenderSettings({
      SelectAllFrames = range == nil,
      MarkIn = range and range.s or nil,
      MarkOut = range and (range.e - 1) or nil,
      TargetDir = dir,
      CustomName = name,
      ExportVideo = false,
      ExportAudio = true,
      AudioCodec = "lpcm",
      AudioBitDepth = 16,
    })
    local status, tried = M.render(resolve, project, onTick)
    if not status then return nil, "Resolve would not queue the audio render (" .. tried .. ")" end
    if status.JobStatus ~= "Complete" or not util.exists(path) then
      return nil, "Audio render failed: " .. tostring(status.Error or status.JobStatus) .. " (tried " .. tried .. ")"
    end
    return path
  end)
  if saved then
    project:LoadRenderPreset(RESTORE_PRESET)
    project:DeleteRenderPreset(RESTORE_PRESET)
  end
  if before.format and before.codec then project:SetCurrentRenderFormatAndCodec(before.format, before.codec) end
  -- marks set while the Deliver page is open don't stick
  resolve:OpenPage(page ~= "deliver" and page or "edit")
  restoreMarks()
  if not ok then return nil, tostring(result) end
  return result, failure
end

-- Audio-only QuickTime; the video codec only has to be one this Resolve
-- can encode (ProRes isn't on every Windows install). Wave can't be picked
-- from scripts.
local AUDIO_CODECS = { "ProRes422LT", "DNxHRSQ", "MPEG4", "ProRes422LT" }

-- The first render after Resolve starts (and sometimes after a format
-- change) never leaves "Ready": StartRendering returns but nothing runs, and
-- starting the same job again doesn't help. A fresh job does, so each try
-- is a new job, with the next codec in case this one can't be encoded.
function M.render(resolve, project, onTick)
  local DONE = { Complete = true, Failed = true, Cancelled = true }
  resolve:OpenPage("deliver")
  local status
  local tried = {}
  for _, codec in ipairs(AUDIO_CODECS) do
    if project:SetCurrentRenderFormatAndCodec("mov", codec) then
      tried[#tried + 1] = codec
    else
      tried[#tried + 1] = codec .. " unavailable"
    end
    local job = project:AddRenderJob()
    if not job or job == "" then return nil, table.concat(tried, ", ") end
    project:StartRendering({ job }, false)
    local idle = 0
    while true do
      status = project:GetRenderJobStatus(job) or {}
      if DONE[status.JobStatus] then break end
      if onTick then onTick(status) end
      if status.JobStatus == "Ready" and not project:IsRenderingInProgress() then
        idle = idle + 1
        if idle >= 40 then break end
      else
        idle = 0
      end
      bmd.wait(0.25)
    end
    project:DeleteRenderJob(job)
    tried[#tried] = tried[#tried] .. ": " .. tostring(status.JobStatus)
    if status.JobStatus == "Complete" then return status, table.concat(tried, ", ") end
  end
  return status, table.concat(tried, ", ")
end

-- Everything a caption clip needs: frame range, displayed text, word times.
-- `pins`: captions the user moved or trimmed on the timeline (see sync).
function M.buildCaptions(words, captionsIdx, fps, preset, pins)
  local placed = chunk.place(words, captionsIdx, fps, preset.layout)
  sync.applyPins(placed, pins, math.floor(fps + 0.5))
  for _, c in ipairs(placed) do
    local display = style.displayText(c.text, preset.look)
    c.display = chunk.lineBreak(display, preset.layout.maxCharsPerLine, preset.layout.maxLines)
  end
  return placed
end

-- Word times are stored relative to the caption start so moving or trimming
-- the clip afterwards doesn't break a restyle.
local function captionData(c)
  local words = {}
  for _, w in ipairs(c.words) do words[#words + 1] = { text = w.text, s = w.s - c.s, e = w.e - c.s } end
  return { text = c.text, words = words, origS = c.origS or c.s }
end

local function compOrigin(comp)
  local a = comp:GetAttrs() or {}
  return a.COMPN_GlobalStart or 0
end

-- Fill one caption clip's comp from the preset. Used for new captions and for
-- restyling existing ones.
function M.styleItem(item, c, preset, baseCompPath)
  local dur = item:GetDuration()
  local compFile = preset.captured and presets.compPath(preset) or baseCompPath
  local comp = item:ImportFusionComp(compFile) or item:GetFusionCompByIndex(1)
  if not comp then return false, "no Fusion comp on caption" end
  style.reset(comp)
  local tool = style.textTool(comp)
  if not tool then return false, "no Text+ in caption comp" end
  local origin = compOrigin(comp)

  local data = captionData(c)
  if preset.captured then
    style.retime(comp, preset.refFrames, dur, 0, origin)
    data.captured = true
  else
    style.applyLook(tool, preset.look)
    data.base = style.baseValues(tool)
  end
  style.setText(comp, tool, c.display)

  local wordTimes = {}
  for k, w in ipairs(c.words) do wordTimes[k] = w.s - c.s end
  style.animate(comp, tool, { display = c.display, wordTimes = wordTimes }, preset.animation, preset.look, dur, origin)
  data.anim = util.copy(preset.animation)
  data.start, data.dur, data.origin = item:GetStart(), dur, origin
  comp:SetData(style.DATA_KEY, data)
  return true
end

-- Fit a caption's animation to its clip after it was trimmed or extended on
-- the timeline, keeping its look and text. Moving a clip keeps the words
-- with it; trimming leaves them where they are spoken.
function M.refitItem(item)
  local comp = item:GetFusionCompCount() > 0 and item:GetFusionCompByIndex(1)
  local data = comp and comp:GetData(style.DATA_KEY)
  if type(data) ~= "table" or not data.anim or not data.dur then return false end
  local tool = style.textTool(comp)
  if not tool then return false end
  local start, dur, origin = item:GetStart(), item:GetDuration(), compOrigin(comp)
  if start == data.start and dur == data.dur and origin == (data.origin or 0) then return true end
  local delta = dur == data.dur and 0 or (start - (data.start or start))
  local words, wordTimes = {}, {}
  for k = 1, #(data.words or {}) do
    local w = data.words[k]
    if w then
      local ws = math.max(0, math.min(dur - 1, w.s - delta))
      words[#words + 1] = { text = w.text, s = ws, e = math.max(ws, math.min(dur, w.e - delta)) }
      wordTimes[#wordTimes + 1] = ws
    end
  end
  if data.captured then
    style.retime(comp, data.dur, dur, data.origin or 0, origin)
  else
    style.reset(comp)
    if data.base then style.restoreBase(tool, data.base) end
    local display = style.getText(comp, tool) or data.text
    local center = data.base and data.base.Center
    local look = { size = data.base and data.base.Size or 0.05, y = type(center) == "table" and center[2] or 0.12 }
    style.animate(comp, tool, { display = display, wordTimes = wordTimes }, data.anim, look, dur, origin)
  end
  data.words, data.start, data.dur, data.origin = words, start, dur, origin
  comp:SetData(style.DATA_KEY, data)
  return true
end

function M.newCaptionTrack(timeline)
  timeline:AddTrack("video")
  local index = timeline:GetTrackCount("video")
  timeline:SetTrackName("video", index, M.TRACK_NAME)
  return index
end

-- The template's source frames run at its own rate (30 fps), not the
-- timeline's, so a length in timeline frames has to be converted. Rounding
-- can make a clip a frame longer at most rates, so it is capped by the start
-- of the next caption to keep clips from overlapping.
function M.sourceLength(length, limit, ratio)
  local src = math.max(1, math.floor(length * ratio + 0.5))
  while src > 1 and math.floor(src / ratio + 0.5) > limit do src = src - 1 end
  return src
end

-- `track`: an existing track to place onto, or nil for a new one.
-- `nextStarts`: frames each caption must end by (defaults to the next one).
function M.place(project, timeline, template, captions, preset, baseCompPath, onProgress, track, nextStarts)
  if #captions == 0 then return track, 0 end
  track = track or M.newCaptionTrack(timeline)
  local pool = project:GetMediaPool()
  local ratio = (tonumber(template:GetClipProperty("FPS")) or M.fps(timeline)) / M.fps(timeline)
  local infos = {}
  for i, c in ipairs(captions) do
    local nextStart = nextStarts and nextStarts[i] or (captions[i + 1] and captions[i + 1].s or math.huge)
    infos[#infos + 1] = {
      mediaPoolItem = template,
      startFrame = 0,
      endFrame = M.sourceLength(c.e - c.s, nextStart - c.s, ratio),
      trackIndex = track,
      recordFrame = c.s,
    }
  end
  local restoreMarks = M.saveMarks(timeline)
  -- AppendToTimeline also moves the playhead to the end of what it placed
  local playhead = timeline:GetCurrentTimecode()
  local items = pool:AppendToTimeline(infos) or {}
  restoreMarks()
  if playhead then timeline:SetCurrentTimecode(playhead) end
  if #items == 0 then return nil, "Resolve did not place any captions. Is the timeline locked?" end

  local byStart = {}
  for _, it in ipairs(items) do
    local s = it and it:GetStart()
    if s then byStart[s] = it end
  end
  local failed, placed = 0, {}
  for i, c in ipairs(captions) do
    local item = byStart[c.s]
    if item then
      local ok = M.styleItem(item, c, preset, baseCompPath)
      if not ok then failed = failed + 1 end
      placed[#placed + 1] = { id = item:GetUniqueId(), s = item:GetStart(), e = item:GetEnd(), origS = c.origS or c.s, key = sync.key(c.text) }
    else
      failed = failed + 1
    end
    if onProgress then onProgress(i, #captions) end
  end
  return track, failed, placed
end

function M.captionTracks(timeline)
  local out = {}
  for i = 1, timeline:GetTrackCount("video") do
    out[#out + 1] = { index = i, name = timeline:GetTrackName("video", i) or ("Video " .. i) }
  end
  return out
end

-- Re-apply a preset to one caption made earlier. Text edited in the
-- Inspector since then is kept, and its words are matched back to the
-- recorded timing.
function M.restyleItem(item, preset, baseCompPath)
  local timing = require("captions.timing")
  local comp = item:GetFusionCompByIndex(1)
  local data = comp and comp:GetData(style.DATA_KEY)
  if type(data) ~= "table" or type(data.words) ~= "table" then return false end
  local tool = style.textTool(comp)
  local current = tool and style.getText(comp, tool) or data.text
  local flat = text.trim(current:gsub("%s+", " "))
  local words = {}
  for k = 1, #data.words do
    local w = data.words[k]
    if w then words[#words + 1] = { text = w.text, s = w.s, e = w.e } end
  end
  local start, dur = item:GetStart(), item:GetDuration()
  local edited, fallback = {}, {}
  for _, w in ipairs(text.words(flat)) do
    edited[#edited + 1] = { text = w }
    fallback[#fallback + 1] = { s = start, e = start + dur }
  end
  local map = timing.align(edited, words)
  for k, w in ipairs(edited) do
    local src = map[k] and words[map[k]]
    if src then w.s, w.e = start + src.s, start + src.e end
  end
  timing.fillGaps(edited, fallback)
  local c = { text = data.text or flat, s = start, e = start + dur, words = edited, origS = data.origS }
  local display = style.displayText(flat, preset.look)
  c.display = chunk.lineBreak(display, preset.layout.maxCharsPerLine, preset.layout.maxLines)
  return M.styleItem(item, c, preset, baseCompPath)
end

function M.restyle(timeline, track, preset, baseCompPath, onProgress)
  local items = timeline:GetItemListInTrack("video", track) or {}
  local done = 0
  for i, item in ipairs(items) do
    if M.restyleItem(item, preset, baseCompPath) then done = done + 1 end
    if onProgress then onProgress(i, #items) end
  end
  return done
end

-- Caption clips (made by this tool) on a track, optionally only those
-- overlapping a frame range.
function M.captionItems(timeline, track, range)
  local out = {}
  for _, item in ipairs(timeline:GetItemListInTrack("video", track) or {}) do
    local s, e = item:GetStart(), item:GetEnd()
    if not range or (s < range.e and e > range.s) then
      local comp = item:GetFusionCompCount() > 0 and item:GetFusionCompByIndex(1)
      local data = comp and comp:GetData(style.DATA_KEY)
      if type(data) == "table" then out[#out + 1] = { item = item, data = data, s = s, e = e } end
    end
  end
  return out
end

-- { id, s, e } for clips on a track: all of them, or with `frame` only the
-- `radius` clips either side of it (cheap enough to run every half second).
function M.observe(timeline, track, frame, radius)
  local list = timeline:GetItemListInTrack("video", track) or {}
  local first, last = 1, #list
  if frame then
    local k = sync.bisect(list, frame, function(it) return it:GetStart() end)
    first, last = math.max(1, k - radius), math.min(#list, k + radius)
  end
  local out = {}
  for i = first, last do
    local it = list[i]
    out[#out + 1] = { id = it:GetUniqueId(), s = it:GetStart(), e = it:GetEnd(), item = it }
  end
  local window
  if frame and #out > 0 then
    window = { s = first == 1 and -math.huge or out[1].s, e = last == #list and math.huge or out[#out].e }
  end
  return out, window, #list
end

function M.itemIds(timeline, track)
  local ids = {}
  for _, it in ipairs(timeline:GetItemListInTrack("video", track) or {}) do ids[it:GetUniqueId()] = it end
  return ids
end

-- Make a caption track match `captions`. The timeline wins for captions
-- whose text is unchanged: their clips stay where the user left them (moved,
-- trimmed or not) and are only restyled, which also keeps Inspector edits.
-- Clips whose line was split, merged, reworded or removed are replaced, and
-- the new ones are fitted around the clips that stayed.
-- `owned`: ids of the clips this tool placed on the track. Only those are
-- ever replaced or removed; anything else (clips added or copied by hand) is
-- left alone and new captions are fitted around it. Without `owned` (a track
-- from before clips were recorded) every tagged clip counts as placed here.
function M.update(project, timeline, track, template, captions, preset, baseCompPath, range, onProgress, owned)
  local existing, obstacles = {}, {}
  if owned then
    for _, x in ipairs(M.captionItems(timeline, track, range)) do
      if owned[x.item:GetUniqueId()] then existing[#existing + 1] = x end
    end
  else
    existing = M.captionItems(timeline, track, range)
  end
  local mine = {}
  for _, x in ipairs(existing) do mine[x.item:GetUniqueId()] = true end
  for _, item in ipairs(timeline:GetItemListInTrack("video", track) or {}) do
    if not mine[item:GetUniqueId()] then obstacles[#obstacles + 1] = { item = item, s = item:GetStart(), e = item:GetEnd() } end
  end
  local fps = M.fps(timeline)
  local reach = math.floor(10 * fps)
  local byText = {}
  for _, x in ipairs(existing) do
    local list = byText[x.data.text]
    if not list then list = {} byText[x.data.text] = list end
    list[#list + 1] = x
  end
  local add, keep = {}, {}
  for _, c in ipairs(captions) do
    local best, bestD
    for _, x in ipairs(byText[c.text] or {}) do
      local d = math.abs(x.s - c.s)
      if not x.used and d <= reach and (not bestD or d < bestD) then best, bestD = x, d end
    end
    if best then
      best.used, best.caption = true, c
      keep[#keep + 1] = best
    else
      add[#add + 1] = c
    end
  end
  local remove, removedIds = {}, {}
  for _, x in ipairs(existing) do
    if not x.used then
      remove[#remove + 1] = x.item
      removedIds[#removedIds + 1] = x.item:GetUniqueId()
    end
  end
  if #remove > 0 then timeline:DeleteClips(remove, false) end

  -- new captions go in the gaps the kept clips and the user's own clips leave
  local blocked = {}
  for _, x in ipairs(keep) do blocked[#blocked + 1] = x end
  for _, x in ipairs(obstacles) do blocked[#blocked + 1] = x end
  table.sort(blocked, function(a, b) return a.s < b.s end)
  local fitted, nextStarts, skipped = {}, {}, 0
  local k = 1
  for i, c in ipairs(add) do
    while blocked[k] and blocked[k].e <= c.s do k = k + 1 end
    local s, e = c.s, c.e
    while blocked[k] and blocked[k].s <= s do
      s = math.max(s, blocked[k].e)
      k = k + 1
    end
    local limit = add[i + 1] and add[i + 1].s or math.huge
    for j = k, #blocked do
      if blocked[j].s >= s then
        limit = math.min(limit, blocked[j].s)
        break
      end
    end
    e = math.min(e, limit)
    if e > s then
      c.s, c.e = s, e
      fitted[#fitted + 1] = c
      nextStarts[#fitted] = limit
    else
      skipped = skipped + 1
    end
  end

  local restyled, failed = 0, 0
  local kept = {}
  for _, x in ipairs(keep) do
    if M.restyleItem(x.item, preset, baseCompPath) then restyled = restyled + 1 else failed = failed + 1 end
    kept[#kept + 1] = { id = x.item:GetUniqueId(), s = x.s, e = x.e, origS = x.caption.origS or x.caption.s, key = sync.key(x.caption.text) }
  end
  local _, placeFailed, placed = M.place(project, timeline, template, fitted, preset, baseCompPath, onProgress, track, nextStarts)
  if type(placeFailed) == "string" then return nil, placeFailed end
  return { restyled = restyled, added = #fitted, removed = #remove, failed = failed + (placeFailed or 0) + skipped,
    placed = placed or {}, kept = kept, removedIds = removedIds }
end

-- Resolve's clip colours, in the order caption tracks get them. Track
-- header colours can't be set by scripts, so a caption track's colour is
-- the clip colour of every clip on it.
M.CLIP_COLOURS = { "Orange", "Teal", "Pink", "Lime", "Blue", "Yellow", "Purple", "Green",
  "Apricot", "Navy", "Violet", "Olive", "Tan", "Beige", "Brown", "Chocolate" }

-- The colour of a caption track: that of its first coloured clip, or nil.
function M.trackColour(timeline, track)
  for _, it in ipairs(timeline:GetItemListInTrack("video", track) or {}) do
    local c = it:GetClipColor()
    if c and c ~= "" then return c end
  end
end

-- Colour every clip on a track (nil or "" clears it).
function M.colourTrack(timeline, track, colour)
  for _, it in ipairs(timeline:GetItemListInTrack("video", track) or {}) do
    if colour and colour ~= "" then it:SetClipColor(colour) else it:ClearClipColor() end
  end
end

-- A colour no other caption track on the timeline uses yet.
function M.freeColour(timeline, track)
  local used = {}
  for _, t in ipairs(M.captionTracks(timeline)) do
    if t.index ~= track then
      local c = M.trackColour(timeline, t.index)
      if c then used[c] = true end
    end
  end
  for _, c in ipairs(M.CLIP_COLOURS) do
    if not used[c] then return c end
  end
  return M.CLIP_COLOURS[((track - 1) % #M.CLIP_COLOURS) + 1]
end

-- The comp, Text+ and shown text of a clip, or nil if it has no Text+.
function M.clipText(item)
  if item:GetFusionCompCount() == 0 then return nil end
  local comp = item:GetFusionCompByIndex(1)
  local tool = comp and style.textTool(comp)
  if not tool then return nil end
  return comp, tool, style.getText(comp, tool) or ""
end

-- Tag a clip the user added by hand as a caption, with its words spread over
-- it (`words`: clip-relative { text, s, e }). A copy of a caption clip keeps
-- the animation settings it came with, so it can still be refitted.
function M.adoptItem(item, flat, words)
  local comp = item:GetFusionCompByIndex(1)
  local old = comp:GetData(style.DATA_KEY)
  old = type(old) == "table" and old or {}
  comp:SetData(style.DATA_KEY, {
    text = flat, words = words, origS = item:GetStart(), handMade = true,
    anim = old.anim, base = old.base, captured = old.captured,
    start = item:GetStart(), dur = item:GetDuration(), origin = compOrigin(comp),
  })
end

-- Save the selected caption's comp as the look and animation of a preset.
function M.capture(item, preset)
  util.mkdir(presets.dir())
  local tmp = presets.compPath(preset) .. ".tmp"
  if not item:ExportFusionComp(tmp, 1) then return false, "Could not export the clip's Fusion comp" end
  local raw = util.read(tmp)
  os.remove(tmp)
  if not raw or not raw:find("TextPlus") then return false, "That clip has no Text+ in it" end
  util.write(presets.compPath(preset), presets.stripPrefs(raw))
  local comp = item:GetFusionCompByIndex(1)
  local tool = comp and style.textTool(comp)
  if tool then preset.look = style.readLook(tool, preset.look) end
  preset.captured = true
  preset.refFrames = item:GetDuration()
  return true
end

return M
