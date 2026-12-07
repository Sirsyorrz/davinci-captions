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

-- In-window preview, drawn by the panel as rich text. Fusion can render a
-- caption to an image, but every render pops Resolve's "render complete" box,
-- which blocks scripting until it is closed. Outline and shadow can't be
-- drawn this way; the timeline preview shows those.
M.BACKGROUND = "#21242b"

-- Text+ Size 1 is the frame width; Qt font px per unit of that, measured
-- against real renders of Open Sans
local SIZE_TO_PX = 0.51

local WEIGHTS = {
  thin = 100, extralight = 200, light = 300, regular = 400, medium = 500,
  semibold = 600, bold = 700, extrabold = 800, black = 900, heavy = 900,
}

local function weight(styleName)
  local key = (styleName or ""):lower():gsub("[%s%-_]", ""):gsub("italic", ""):gsub("oblique", "")
  return WEIGHTS[key] or 400
end

local function rgb(h)
  local r, g, b = (h or ""):match("^#?(%x%x)(%x%x)(%x%x)$")
  if not r then return 255, 255, 255 end
  return tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
end

local function blend(fg, bg, alpha)
  local r1, g1, b1 = rgb(fg)
  local r2, g2, b2 = rgb(bg)
  local function mix(a, b) return math.floor(a * alpha + b * (1 - alpha) + 0.5) end
  return string.format("#%02X%02X%02X", mix(r1, r2), mix(g1, g2), mix(b1, b2))
end

local function escape(s)
  return (s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

-- Returns the label HTML and a style sheet that places it at the preset's
-- height in a width x height frame.
function M.html(preset, sample, width, height)
  local look, anim = preset.look, preset.animation
  local limit = preset.layout.maxWords or 0
  if limit > 0 then
    local kept = {}
    for w in sample:gmatch("%S+") do
      if #kept == limit then break end
      kept[#kept + 1] = w
    end
    sample = table.concat(kept, " ")
  end
  local display = chunk.lineBreak(style.displayText(sample, look), preset.layout.maxCharsPerLine, preset.layout.maxLines)
  local px = math.max(6, math.floor(look.size * width * SIZE_TO_PX + 0.5))
  local spacing = math.floor(((look.tracking or 1) - 1) * px * 0.5 + 0.5)
  local color = look.color or "#FFFFFF"

  local nWords = 0
  for _ in display:gmatch("%S+") do nWords = nWords + 1 end
  local mode = anim.mode
  local shown = mode == "reveal" or mode == "typewriter"
  local spoken = math.max(1, math.ceil(nWords * 0.4))
  local wordIndex = 0
  local function word(w)
    wordIndex = wordIndex + 1
    local c = color
    if mode == "highlight" and wordIndex == spoken then
      c = anim.highlightColor
    elseif shown and wordIndex > spoken then
      c = blend(color, M.BACKGROUND, 0.2)
    end
    return string.format('<span style="color:%s">%s</span>', c, escape(w))
  end

  local box = look.box or {}
  local boxColor = box.on and blend(box.color, M.BACKGROUND, box.opacity or 1)
  local lines = {}
  for line in (display .. "\n"):gmatch("([^\n]*)\n") do
    local body = line:gsub("%S+", word)
    if boxColor and box.perLine then
      body = string.format('<span style="background-color:%s">&nbsp;%s&nbsp;</span>', boxColor, body)
    end
    lines[#lines + 1] = body
  end
  local inner = table.concat(lines, "<br>")
  local font = string.format("font-family:'%s'; font-size:%dpx; font-weight:%d; letter-spacing:%dpx;",
    (look.font or "Open Sans"):gsub("'", ""), px, weight(look.style), spacing)
  local html
  if boxColor and not box.perLine then
    local pad = math.floor((box.padding or 0) * px + 0.5)
    html = string.format('<table align="center" cellspacing="0" cellpadding="%d" style="background-color:%s"><tr><td align="center" style="%s">%s</td></tr></table>',
      pad, boxColor, font, inner)
  else
    html = string.format('<div align="center" style="%s">%s</div>', font, inner)
  end
  local textHeight = #lines * px * 1.36
  local fromBottom = math.max(0, math.floor((look.y or 0.12) * height - textHeight / 2 + 0.5))
  local sheet = string.format("background-color:%s; border:1px solid #3a3d44; padding-bottom:%dpx;", M.BACKGROUND,
    math.min(fromBottom, math.max(0, height - math.floor(textHeight))))
  return html, sheet
end

return M
