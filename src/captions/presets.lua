local util = require("captions.util")

local M = {}

M.MODES = { "caption", "reveal", "highlight", "typewriter" }
M.MODE_LABELS = {
  caption = "Whole caption",
  reveal = "Words appear as spoken",
  highlight = "Highlight spoken word",
  typewriter = "Typewriter",
}
M.IN_STYLES = { "none", "fade", "pop", "rise", "custom" }
M.OUT_STYLES = { "none", "fade", "pop", "sink", "custom" }
M.STYLE_LABELS = { custom = "custom (from a Text+)" }
M.CASES = { "none", "upper", "lower", "title" }

M.defaults = {
  name = "Untitled",
  look = {
    font = "Open Sans",
    style = "Bold",
    size = 0.055,
    color = "#FFFFFF",
    tracking = 1.0,
    lineSpacing = 1.0,
    y = 0.12,
    case = "none",
    stripPunctuation = false,
    outline = { on = true, color = "#000000", thickness = 0.04 },
    -- angle: where the light comes from, as in Photoshop (0 right, 90 top),
    -- so the shadow falls the opposite way; distance and softness as Text+
    -- takes them
    shadow = { on = false, color = "#000000", opacity = 0.6, angle = 135, distance = 0.017, softness = 6 },
    box = { on = false, color = "#000000", opacity = 0.7, padding = 0.25, round = 0.25, perLine = true },
  },
  layout = {
    maxCharsPerLine = 42,
    maxLines = 2,
    maxWords = 0,
    maxSeconds = 6,
    minSeconds = 0.6,
    lingerSeconds = 0.3,
    fillGapSeconds = 0.4,
    pauseSeconds = 0.5,
  },
  animation = {
    mode = "caption",
    inStyle = "fade",
    inFrames = 4,
    outStyle = "fade",
    outFrames = 4,
    highlightColor = "#FFD400",
    -- pop: start size, overshoot size (percent of the final size) and when
    -- the overshoot peaks (percent of the In frames)
    popFrom = 55,
    popPeak = 108,
    popPeakAt = 65,
    -- keyframes captured from a Text+ for the "custom" in/out style
    custom = false,
  },
  -- set when the look comes from a Text+ the user styled in Resolve
  captured = false,
}

-- Presets saved before angle and distance had one offset used for both x and
-- y, a shadow down and to the right.
function M.upgrade(t)
  local sh = type(t.look) == "table" and t.look.shadow
  if type(sh) == "table" and sh.offset and not sh.distance then
    sh.angle, sh.distance = 135, sh.offset * math.sqrt(2)
  end
  if type(sh) == "table" then sh.offset = nil end
  return t
end

local function preset(t)
  return util.merge(M.defaults, M.upgrade(t))
end

M.builtins = {
  preset({
    name = "YouTube Clean",
  }),
  preset({
    name = "YouTube Boxed",
    look = {
      style = "Semibold",
      outline = { on = false },
      box = { on = true, opacity = 0.75 },
    },
  }),
  preset({
    name = "Soft Shadow",
    look = {
      style = "Semibold",
      outline = { on = false },
      shadow = { on = true, opacity = 0.8, distance = 0.009, softness = 10 },
    },
    animation = { inFrames = 8, outFrames = 8 },
  }),
  preset({
    name = "Pop In",
    look = { size = 0.06, style = "Extrabold", outline = { thickness = 0.06 } },
    animation = { inStyle = "pop", inFrames = 6, outStyle = "fade", outFrames = 3 },
  }),
  preset({
    name = "Word Reveal",
    look = { style = "Bold" },
    animation = { mode = "reveal", inStyle = "rise", inFrames = 5 },
  }),
  preset({
    name = "Karaoke Highlight",
    look = { style = "Extrabold", size = 0.058, outline = { thickness = 0.06 } },
    animation = { mode = "highlight", highlightColor = "#FFD400" },
  }),
  preset({
    name = "Typewriter",
    look = { style = "Regular", outline = { on = false }, box = { on = true, opacity = 0.6 } },
    animation = { mode = "typewriter", inStyle = "none", outStyle = "fade" },
  }),
  preset({
    name = "Short-Form Punch",
    look = {
      size = 0.1,
      style = "Extrabold",
      y = 0.3,
      case = "upper",
      stripPunctuation = true,
      outline = { thickness = 0.09 },
      shadow = { on = true, opacity = 0.5, distance = 0.011, softness = 4 },
    },
    layout = { maxCharsPerLine = 18, maxLines = 1, maxWords = 3, maxSeconds = 2.5, minSeconds = 0.4, lingerSeconds = 0.2 },
    animation = { mode = "highlight", inStyle = "pop", inFrames = 5, outStyle = "none", highlightColor = "#3DF06A" },
  }),
}
for _, p in ipairs(M.builtins) do p.builtin = true end

function M.dir()
  return util.join(util.dataDir(), "presets")
end

function M.compPath(p)
  return util.join(M.dir(), util.slug(p.name) .. ".comp")
end

local function presetPath(name)
  return util.join(M.dir(), util.slug(name) .. ".lua")
end

local function listUserFiles()
  return util.listFiles(M.dir(), ".lua")
end

-- Built-ins first, then the user's own, which may replace a built-in by name.
function M.all()
  local list, byName = {}, {}
  for _, p in ipairs(M.builtins) do
    local c = util.copy(p)
    list[#list + 1] = c
    byName[c.name] = #list
  end
  for _, file in ipairs(listUserFiles()) do
    local t = util.deserialize(util.read(file))
    if type(t) == "table" and t.name then
      local p = preset(t)
      p.builtin = false
      if byName[p.name] then list[byName[p.name]] = p else
        list[#list + 1] = p
        byName[p.name] = #list
      end
    end
  end
  return list
end

function M.find(name)
  for _, p in ipairs(M.all()) do
    if p.name == name then return p end
  end
end

function M.save(p)
  util.mkdir(M.dir())
  local t = util.copy(p)
  t.builtin = nil
  return util.write(presetPath(p.name), util.serialize(t))
end

function M.delete(p)
  os.remove(presetPath(p.name))
  os.remove(M.compPath(p))
end

-- An exported comp carries the exporting machine's cache paths and frame size
-- in its Prefs block. Neither belongs in a preset.
function M.stripPrefs(compText)
  local s = compText:find("\n%s*Prefs%s*=%s*{")
  if not s then return compText end
  local open = compText:find("{", s, true)
  local depth, i, n = 0, open, #compText
  while i <= n do
    local c = compText:sub(i, i)
    if c == '"' then
      i = i + 1
      while i <= n and compText:sub(i, i) ~= '"' do
        if compText:sub(i, i) == "\\" then i = i + 1 end
        i = i + 1
      end
    elseif c == "{" then
      depth = depth + 1
    elseif c == "}" then
      depth = depth - 1
      if depth == 0 then
        local after = compText:sub(i + 1):gsub("^%s*,", "", 1)
        return compText:sub(1, s) .. after
      end
    end
    i = i + 1
  end
  return compText
end

return M
