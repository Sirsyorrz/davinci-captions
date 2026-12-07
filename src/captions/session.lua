-- Remembers the loaded words and the edited captions per timeline and
-- subtitle track, so closing the panel doesn't throw away a whisper run or
-- the user's edits. A session is only reused while the subtitles it was made
-- from are unchanged.
local util = require("captions.util")

local M = {}

local function dir()
  return util.join(util.dataDir(), "sessions")
end

local function path(timeline, track)
  local id = (timeline:GetUniqueId() or timeline:GetName() or "timeline"):gsub("[^%w%-]", "_")
  return util.join(dir(), id .. "-" .. track .. ".lua")
end

-- 32-bit djb2 over the subtitle times and text.
function M.signature(segments)
  local h = 5381
  local function feed(s)
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
  end
  for _, seg in ipairs(segments) do feed(seg.s .. "-" .. seg.e .. ":" .. seg.text .. "|") end
  return #segments .. ":" .. string.format("%08x", h)
end

function M.load(timeline, track, segments)
  local data = util.deserialize(util.read(path(timeline, track)))
  if type(data) ~= "table" or data.signature ~= M.signature(segments) then return nil end
  -- sessions from before In/Out support ran whisper on the whole timeline
  if data.accurate and not data.ranges then data.ranges = { { s = -1e12, e = 1e12 } } end
  return data
end

function M.save(timeline, track, state, editor)
  if not state then return end
  util.mkdir(dir())
  local words = {}
  for i, w in ipairs(state.words) do
    words[i] = { text = w.text, s = w.s, e = w.e, seg = w.seg, matched = w.matched or nil }
  end
  util.write(path(timeline, track), util.serialize({
    signature = M.signature(state.segments),
    accurate = state.accurate,
    ranges = state.ranges,
    words = words,
    editor = editor,
  }))
end

return M
