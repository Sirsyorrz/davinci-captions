-- A single caption on its own top track at the playhead, restyled as the
-- user changes settings so the result shows in Resolve's own viewer.
local rapi = require("captions.resolve")
local timing = require("captions.timing")
local chunk = require("captions.chunk")
local style = require("captions.style")

local M = {}

M.TRACK_NAME = "Caption Preview"
M.SAMPLE = "This is how your captions will look on screen"

local function tcFrames(tc, fps)
  local h, m, s, f = (tc or ""):match("(%d+)[:;](%d+)[:;](%d+)[:;.](%d+)")
  if not h then return nil end
  local nominal = math.floor(fps + 0.5)
  return ((tonumber(h) * 60 + tonumber(m)) * 60 + tonumber(s)) * nominal + tonumber(f)
end

function M.playhead(timeline)
  local fps = rapi.fps(timeline)
  local now = tcFrames(timeline:GetCurrentTimecode(), fps)
  local start = tcFrames(timeline:GetStartTimecode(), fps)
  if not now or not start then return timeline:GetStartFrame() end
  return timeline:GetStartFrame() + now - start
end

function M.track(timeline)
  for i = timeline:GetTrackCount("video"), 1, -1 do
    if timeline:GetTrackName("video", i) == M.TRACK_NAME then return i end
  end
end

-- The caption under the playhead from the captions list, else a sample line.
function M.captionAt(captions, frame, fps, preset)
  for _, c in ipairs(captions or {}) do
    if c.s <= frame and frame < c.e then return c end
  end
  local len = math.floor(3.5 * fps)
  local words = timing.estimate({ { text = M.SAMPLE, s = frame, e = frame + len - math.floor(0.3 * fps) } })
  local c = { text = M.SAMPLE, s = frame, e = frame + len, words = words }
  local display = style.displayText(c.text, preset.look)
  c.display = chunk.lineBreak(display, preset.layout.maxCharsPerLine, preset.layout.maxLines)
  return c
end

function M.remove(timeline)
  local track = M.track(timeline)
  if not track then return end
  local items = timeline:GetItemListInTrack("video", track) or {}
  if #items > 0 then timeline:DeleteClips(items, false) end
  timeline:DeleteTrack("video", track)
end

-- Show `caption` styled with `preset`. Reuses the preview clip when it already
-- spans the same frames, which keeps updates quick while settings change.
function M.show(project, timeline, template, caption, preset, baseCompPath)
  local track = M.track(timeline)
  local item = track and (timeline:GetItemListInTrack("video", track) or {})[1]
  if item and (item:GetStart() ~= caption.s or math.abs(item:GetEnd() - caption.e) > 2) then
    M.remove(timeline)
    track, item = nil, nil
  end
  if not item then
    track = rapi.newCaptionTrack(timeline)
    timeline:SetTrackName("video", track, M.TRACK_NAME)
    local _, failed = rapi.place(project, timeline, template, { caption }, preset, baseCompPath, nil, track)
    if type(failed) == "string" then return false, failed end
    return true
  end
  return rapi.styleItem(item, caption, preset, baseCompPath)
end

return M
