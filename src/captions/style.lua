-- Builds what is inside each caption's Fusion comp: the look, the generated
-- in/out animation and the per-word modes. Frames here are comp-local, so
-- frame 0 is the first frame of the caption clip.
local util = require("captions.util")
local text = require("captions.text")

local M = {}

local SPLINE_TYPES = { BezierSpline = true, XYPath = true, PolyPath = true }

M.DATA_KEY = "DavinciCaptions"

function M.textTool(comp)
  local tools = comp:GetToolList(false, "TextPlus") or {}
  local first
  for _, t in pairs(tools) do
    if t.Name == "Template" then return t end
    if not first or t.Name < first.Name then first = t end
  end
  return first
end

local function followers(comp)
  local out = {}
  for _, t in pairs(comp:GetToolList(false, "StyledTextFollower") or {}) do out[#out + 1] = t end
  return out
end

-- Macros built on a Follower take their text from it, not the Text+.
function M.setText(comp, tool, s)
  local f = followers(comp)
  if #f > 0 then
    for _, x in ipairs(f) do x:SetInput("Text", s) end
  else
    tool:SetInput("StyledText", s)
  end
end

function M.getText(comp, tool)
  local f = followers(comp)
  if #f > 0 then return f[1]:GetInput("Text") or "" end
  return tool:GetInput("StyledText") or ""
end

local function setColor(tool, n, hex)
  local r, g, b = util.hexToRgb(hex)
  tool:SetInput("Red" .. n, r)
  tool:SetInput("Green" .. n, g)
  tool:SetInput("Blue" .. n, b)
end

-- Text+ offset of a shadow cast by light from `angle` degrees.
function M.shadowOffset(angle, distance)
  local a = math.rad(angle or 135)
  return { -math.cos(a) * distance, -math.sin(a) * distance }
end

function M.shadowAngle(x, y)
  local distance = math.sqrt(x * x + y * y)
  if distance == 0 then return 135, 0 end
  local angle = math.floor(math.deg(math.atan2(-y, -x)) + 0.5)
  return angle, distance
end

-- Must not run inside comp:Lock(): Text+ only creates an element's inputs once
-- it is enabled, and a locked comp defers that, so the settings would vanish.
function M.applyLook(tool, look)
  tool:SetInput("Enabled2", look.outline.on and 1 or 0)
  tool:SetInput("Enabled3", look.shadow.on and 1 or 0)
  tool:SetInput("Enabled4", look.box.on and 1 or 0)
  tool:SetInput("Font", look.font)
  tool:SetInput("Style", look.style)
  tool:SetInput("Size", look.size)
  tool:SetInput("CharacterSpacing", look.tracking)
  tool:SetInput("LineSpacing", look.lineSpacing)
  tool:SetInput("HorizontalJustificationNew", 3)
  tool:SetInput("VerticalJustificationNew", 3)
  -- anchor the bottom line, so a second line grows upward instead of
  -- pushing the first line around
  tool:SetInput("VerticalTopCenterBottom", 1)
  tool:SetInput("Center", { 0.5, look.y })
  setColor(tool, 1, look.color)
  tool:SetInput("Opacity1", 1)

  if look.outline.on then
    tool:SetInput("ElementShape2", 1)
    tool:SetInput("Thickness2", look.outline.thickness)
    tool:SetInput("Opacity2", 1)
    setColor(tool, 2, look.outline.color)
  end

  if look.shadow.on then
    tool:SetInput("ElementShape3", 0)
    tool:SetInput("Offset3", M.shadowOffset(look.shadow.angle, look.shadow.distance))
    tool:SetInput("SoftnessX3", look.shadow.softness)
    tool:SetInput("SoftnessY3", look.shadow.softness)
    tool:SetInput("Opacity3", look.shadow.opacity)
    setColor(tool, 3, look.shadow.color)
  end

  if look.box.on then
    tool:SetInput("ElementShape4", 2)
    -- Level: 0 whole text, 1 line, 2 word, 3 character
    tool:SetInput("Level4", look.box.perLine and 1 or 0)
    tool:SetInput("ExtendHorizontal4", look.box.padding)
    tool:SetInput("ExtendVertical4", look.box.padding * 0.35)
    tool:SetInput("Round4", look.box.round)
    tool:SetInput("Opacity4", look.box.opacity)
    setColor(tool, 4, look.box.color)
  end
end

-- Read a look back from a Text+ the user styled, so a captured preset shows
-- sensible values in the panel.
function M.readLook(tool, base)
  local look = util.copy(base)
  local function num(id, fallback)
    local v = tool:GetInput(id)
    return type(v) == "number" and v or fallback
  end
  look.font = tool:GetInput("Font") or look.font
  look.style = tool:GetInput("Style") or look.style
  look.size = num("Size", look.size)
  look.tracking = num("CharacterSpacing", look.tracking)
  look.lineSpacing = num("LineSpacing", look.lineSpacing)
  local c = tool:GetInput("Center")
  if type(c) == "table" and c[2] then look.y = c[2] end
  look.color = util.rgbToHex(num("Red1", 1), num("Green1", 1), num("Blue1", 1))
  look.outline.on = num("Enabled2", 0) == 1
  look.shadow.on = num("Enabled3", 0) == 1
  if look.shadow.on then
    local o = tool:GetInput("Offset3")
    if type(o) == "table" and type(o[1]) == "number" and type(o[2]) == "number" then
      look.shadow.angle, look.shadow.distance = M.shadowAngle(o[1], o[2])
    end
    look.shadow.softness = num("SoftnessX3", look.shadow.softness)
    look.shadow.opacity = num("Opacity3", look.shadow.opacity)
    look.shadow.color = util.rgbToHex(num("Red3", 0), num("Green3", 0), num("Blue3", 0))
  end
  look.box.on = num("Enabled4", 0) == 1
  return look
end

local function enabledElements(tool)
  local out = { 1 }
  for e = 2, 8 do
    if tool:GetInput("Enabled" .. e) == 1 then out[#out + 1] = e end
  end
  return out
end

-- Keyframes as { [inputId] = { [frame] = value } }, applied in one go so in
-- and out animation on the same input share a spline.
local function newPlan() return {} end

local function key(plan, id, frame, value)
  plan[id] = plan[id] or {}
  plan[id][frame] = value
end

-- `origin`: comp frame of the clip's first frame (non-zero once its head
-- has been trimmed on the timeline)
local function applyPlan(comp, tool, plan, origin)
  origin = origin or 0
  for id, keys in pairs(plan) do
    tool[id] = nil
    local _, sample = next(keys)
    if id == "Center" or type(sample) == "table" then
      tool[id] = comp:XYPath()
      -- an element's inputs can be missing on a captured Text+; skip those
      local input = tool[id]
      if input then
        for f, v in pairs(keys) do input[f + origin] = v end
      end
    else
      -- linear, because smooth keys overshoot around the hard steps the
      -- word modes make and the highlight drifts onto neighbouring letters
      local spline = comp:BezierSpline()
      tool[id] = spline
      local linear = {}
      for f, v in pairs(keys) do linear[f + origin] = { v, Flags = { Linear = true } } end
      spline:SetKeyFrames(linear, true)
    end
  end
end

-- Custom animation captured from a Text+ the user keyframed: every animated
-- input sampled each frame, split at the clip's middle into an in part
-- (frames from the start) and an out part (frames before the end). Size is
-- kept relative to the resting size and Center as an offset from the
-- resting position, so the animation fits any look; anything else is used
-- as is.
local RELATIVE = { Size = "ratio", Center = "offset" }
local SKIP_INPUTS = { StyledText = true }

function M.captureAnimation(tool, origin, dur)
  origin = origin or 0
  local half = math.floor((dur - 1) / 2)
  local custom = { inLen = 0, outLen = 0, inputs = {} }
  for _, inp in pairs(tool:GetInputList() or {}) do
    local id = inp:GetAttrs().INPS_ID
    local out = not SKIP_INPUTS[id] and inp:GetConnectedOutput()
    local src = out and out:GetTool()
    if src and SPLINE_TYPES[src:GetAttrs().TOOLS_RegID] then
      local inLast, outFirst
      for _, t in pairs(inp:GetKeyFrames() or {}) do
        local f = type(t) == "number" and t - origin
        -- the list also holds entries outside the clip (0, -1e9) that aren't keys
        if f and f >= 0 and f <= dur - 1 then
          if f <= half then inLast = math.max(inLast or 0, f) else outFirst = math.min(outFirst or f, f) end
        end
      end
      local rest = tool:GetInput(id, origin + half)
      local kind = RELATIVE[id] or "abs"
      if kind == "ratio" and (type(rest) ~= "number" or rest == 0) then kind = "abs" end
      local function value(f)
        local v = tool:GetInput(id, origin + f)
        if type(v) == "number" then
          return kind == "ratio" and v / rest or v
        elseif type(v) == "table" and type(v[1]) == "number" and type(v[2]) == "number" then
          if kind == "offset" and type(rest) == "table" then return { v[1] - rest[1], v[2] - rest[2] } end
          return { v[1], v[2] }
        end
      end
      local entry = { kind = kind, inKeys = {}, outKeys = {} }
      if inLast and inLast > 0 then
        for f = 0, inLast do entry.inKeys[#entry.inKeys + 1] = { f, value(f) } end
        custom.inLen = math.max(custom.inLen, inLast)
      end
      if outFirst and outFirst < dur - 1 then
        for f = outFirst, dur - 1 do entry.outKeys[#entry.outKeys + 1] = { f - (dur - 1), value(f) } end
        custom.outLen = math.max(custom.outLen, dur - 1 - outFirst)
      end
      if (#entry.inKeys > 0 and entry.inKeys[1][2] ~= nil) or (#entry.outKeys > 0 and entry.outKeys[1][2] ~= nil) then
        custom.inputs[id] = entry
      end
    end
  end
  if not next(custom.inputs) then return nil end
  return custom
end

-- Add the in or out part of a captured animation, stretched to `frames`.
function M.customKeys(plan, tool, custom, part, frames, last)
  local length = part == "in" and custom.inLen or custom.outLen
  if not length or length <= 0 then return end
  local scale = frames / length
  for id, entry in pairs(custom.inputs or {}) do
    local keys = part == "in" and entry.inKeys or entry.outKeys
    if keys and #keys > 0 then
      local rest = tool:GetInput(id)
      for _, k in ipairs(keys) do
        local f, v = k[1], k[2]
        if v ~= nil then
          local at = part == "in" and math.floor(f * scale + 0.5) or last + math.floor(f * scale + 0.5)
          if entry.kind == "ratio" and type(rest) == "number" then
            v = rest * v
          elseif entry.kind == "offset" and type(rest) == "table" and type(v) == "table" then
            v = { rest[1] + v[1], rest[2] + v[2] }
          end
          key(plan, id, math.max(0, math.min(last, at)), v)
        end
      end
    end
  end
end

local function inOut(tool, plan, anim, dur, look)
  local inF = math.max(0, math.min(anim.inFrames, math.floor(dur / 2)))
  local outF = math.max(0, math.min(anim.outFrames, math.floor(dur / 2)))
  local last = dur - 1
  local elements = enabledElements(tool)
  local fadeIn = anim.inStyle ~= "none" and anim.inStyle ~= "custom" and inF > 0
  local fadeOut = anim.outStyle ~= "none" and anim.outStyle ~= "custom" and outF > 0
  if fadeIn or fadeOut then
    for _, e in ipairs(elements) do
      local o = tool:GetInput("Opacity" .. e) or 1
      local id = "Opacity" .. e
      if fadeIn then
        key(plan, id, 0, 0)
        key(plan, id, inF, o)
      end
      if fadeOut then
        key(plan, id, last - outF, o)
        key(plan, id, last, 0)
      end
    end
  end

  local size = tool:GetInput("Size") or look.size
  if anim.inStyle == "pop" and inF > 0 then
    local peakAt = math.max(1, math.min(inF - 1, math.floor(inF * (anim.popPeakAt or 65) / 100 + 0.5)))
    key(plan, "Size", 0, size * (anim.popFrom or 55) / 100)
    if inF > 1 then key(plan, "Size", peakAt, size * (anim.popPeak or 108) / 100) end
    key(plan, "Size", inF, size)
  end
  if anim.outStyle == "pop" and outF > 0 then
    key(plan, "Size", last - outF, size)
    key(plan, "Size", last, size * 0.7)
  end

  local c = tool:GetInput("Center") or { 0.5, look.y }
  local x, y = c[1], c[2]
  local lift = 0.025
  if anim.inStyle == "rise" and inF > 0 then
    key(plan, "Center", 0, { x, y - lift })
    key(plan, "Center", inF, { x, y })
  end
  if anim.outStyle == "sink" and outF > 0 then
    key(plan, "Center", last - outF, { x, y })
    key(plan, "Center", last, { x, y - lift })
  end

  if anim.custom then
    if anim.inStyle == "custom" and inF > 0 then M.customKeys(plan, tool, anim.custom, "in", inF, last) end
    if anim.outStyle == "custom" and outF > 0 then M.customKeys(plan, tool, anim.custom, "out", outF, last) end
  end
end

-- Character ranges of each word in the displayed text, counted the way
-- Text+ write-on counts them: characters, with line breaks not counted.
function M.wordRanges(display, count)
  local flat = display:gsub("[\r\n]", "")
  local ranges, pos = {}, 0
  local i = 1
  local n = #display
  while i <= n and #ranges < count do
    local s, e = display:find("%S+", i)
    if not s then break end
    local before = util.utf8len((display:sub(i, s - 1):gsub("[\r\n]", "")))
    local len = util.utf8len(display:sub(s, e))
    ranges[#ranges + 1] = { first = pos + before + 1, last = pos + before + len }
    pos = pos + before + len
    i = e + 1
  end
  return ranges, util.utf8len(flat)
end

local function stepKeys(plan, id, times, values, dur)
  local last = -1
  for k, t in ipairs(times) do
    t = math.max(0, math.min(dur - 1, math.floor(t + 0.5)))
    if k > 1 and t - 1 > last then key(plan, id, t - 1, values[k - 1]) end
    if t <= last then t = last + 1 end
    if t > dur - 1 then break end
    key(plan, id, t, values[k])
    last = t
  end
end

local function revealPlan(plan, ranges, total, wordTimes, dur)
  local times, ends = {}, {}
  for k, r in ipairs(ranges) do
    times[k] = wordTimes[k] or 0
    ends[k] = r.last / total
  end
  times[1] = 0
  stepKeys(plan, "End", times, ends, dur)
end

local function highlightPlan(plan, ranges, total, wordTimes, dur)
  local times, starts, ends = {}, {}, {}
  for k, r in ipairs(ranges) do
    times[k] = wordTimes[k] or 0
    starts[k] = (r.first - 1) / total
    ends[k] = r.last / total
  end
  times[1] = 0
  stepKeys(plan, "Start", times, starts, dur)
  stepKeys(plan, "End", times, ends, dur)
end

local function typewriterPlan(plan, total, dur, anim)
  local frames = math.max(2, math.min(math.floor(dur * 0.6), math.floor(total * 1.2)))
  key(plan, "End", 0, 0)
  key(plan, "End", frames, 1)
end

-- The un-animated values of the inputs animate() keys, so the animation can
-- be rebuilt later for a different clip length.
function M.baseValues(tool)
  local base = { Size = tool:GetInput("Size"), Center = tool:GetInput("Center"), Opacity = {} }
  for e = 1, 8 do base.Opacity[e] = tool:GetInput("Opacity" .. e) end
  return base
end

function M.restoreBase(tool, base)
  for _, id in ipairs({ "Size", "Center", "Start", "End" }) do tool[id] = nil end
  if base.Size then tool:SetInput("Size", base.Size) end
  if base.Center then tool:SetInput("Center", base.Center) end
  tool:SetInput("Start", 0)
  tool:SetInput("End", 1)
  for e, v in pairs(base.Opacity or {}) do
    local e2 = tonumber(e)
    if e2 then
      tool["Opacity" .. e2] = nil
      tool:SetInput("Opacity" .. e2, v)
    end
  end
end

-- Remove what an earlier run added so restyling starts from the preset.
function M.reset(comp)
  for _, t in pairs(comp:GetToolList(false) or {}) do
    if t.Name:match("^Highlight") or t.Name:match("^CaptionMerge") then t:Delete() end
  end
  local tool = M.textTool(comp)
  local out = comp:FindTool("MediaOut1")
  if out and tool then out.Input = tool.Output end
end

local function addHighlight(comp, base, color)
  local settings = comp:CopySettings(base)
  local h = comp:AddTool("TextPlus")
  h:LoadSettings(settings)
  h:SetAttrs({ TOOLS_Name = "Highlight" })
  for _, id in ipairs({ "Start", "End", "Size", "Center", "Opacity1" }) do h[id] = nil end
  for e = 2, 8 do h:SetInput("Enabled" .. e, 0) end
  h:SetInput("Opacity1", 1)
  setColor(h, 1, color)
  local merge = comp:AddTool("Merge")
  merge:SetAttrs({ TOOLS_Name = "CaptionMerge" })
  merge.Background = base.Output
  merge.Foreground = h.Output
  local out = comp:FindTool("MediaOut1")
  if out then out.Input = merge.Output end
  return h
end

-- caption: { display = shown text, wordTimes = { comp-local frame per word } }
function M.animate(comp, tool, caption, anim, look, dur, origin)
  comp:Lock()
  local ok, err = pcall(function()
    local ranges, total = M.wordRanges(caption.display, #caption.wordTimes)
    local tools = { tool }
    if anim.mode == "highlight" and #ranges > 0 then
      tools[2] = addHighlight(comp, tool, anim.highlightColor)
    end
    for i, t in ipairs(tools) do
      local plan = newPlan()
      inOut(t, plan, anim, dur, look)
      if anim.mode == "reveal" and #ranges > 0 then
        revealPlan(plan, ranges, total, caption.wordTimes, dur)
      elseif anim.mode == "typewriter" then
        typewriterPlan(plan, total, dur, anim)
      elseif anim.mode == "highlight" and i == 2 then
        highlightPlan(plan, ranges, total, caption.wordTimes, dur)
      end
      applyPlan(comp, t, plan, origin)
    end
  end)
  comp:Unlock()
  if not ok then error(err) end
end

-- Stretch a captured preset's keyframes to a caption of a different length:
-- keys in the first half stay tied to the start, the rest to the end, and
-- everything is squeezed proportionally when the caption is shorter.
function M.retime(comp, refDur, dur, fromOrigin, toOrigin)
  fromOrigin, toOrigin = fromOrigin or 0, toOrigin or 0
  if not refDur or refDur <= 0 or (refDur == dur and fromOrigin == toOrigin) then return end
  local squeeze = math.min(1, dur / refDur)
  local half = refDur / 2
  for _, t in pairs(comp:GetToolList(false) or {}) do
    if SPLINE_TYPES[t:GetAttrs().TOOLS_RegID] then
      local keys = t:GetKeyFrames()
      if type(keys) == "table" then
        local moved = {}
        for time, k in pairs(keys) do
          time = time - fromOrigin
          local nt
          if time <= half then nt = time * squeeze else nt = (dur - 1) - ((refDur - 1) - time) * squeeze end
          nt = math.floor(nt + 0.5) + toOrigin
          if type(k) == "table" then
            for _, h in ipairs({ "LH", "RH" }) do
              if type(k[h]) == "table" and k[h][1] then k[h][1] = k[h][1] * squeeze end
            end
          end
          moved[nt] = k
        end
        t:SetKeyFrames(moved, true)
      end
    end
  end
end

function M.displayText(captionText, look, layout)
  local s = text.applyCase(captionText, look.case)
  if look.stripPunctuation then s = text.stripPunctuation(s) end
  return s
end

return M
