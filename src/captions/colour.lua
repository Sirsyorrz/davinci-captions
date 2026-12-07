local M = {}

local function round(x) return math.floor(x + 0.5) end

function M.parse(hex)
  local r, g, b = (hex or ""):match("^%s*#?(%x%x)(%x%x)(%x%x)%s*$")
  if not r then return nil end
  return tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
end

function M.hex(r, g, b)
  return string.format("#%02X%02X%02X", r, g, b)
end

-- h 0-359, s and v 0-100, channels 0-255
function M.hsvToRgb(h, s, v)
  s, v = s / 100, v / 100
  local c = v * s
  local x = c * (1 - math.abs((h / 60) % 2 - 1))
  local m = v - c
  local r, g, b
  if h < 60 then r, g, b = c, x, 0
  elseif h < 120 then r, g, b = x, c, 0
  elseif h < 180 then r, g, b = 0, c, x
  elseif h < 240 then r, g, b = 0, x, c
  elseif h < 300 then r, g, b = x, 0, c
  else r, g, b = c, 0, x end
  return round((r + m) * 255), round((g + m) * 255), round((b + m) * 255)
end

-- `keepH`/`keepS`: hue and saturation to keep when the colour has none
-- (greys, black), so dragging through them doesn't reset the other sliders
function M.rgbToHsv(r, g, b, keepH, keepS)
  local rf, gf, bf = r / 255, g / 255, b / 255
  local max, min = math.max(rf, gf, bf), math.min(rf, gf, bf)
  local d = max - min
  local h
  if d == 0 then h = keepH or 0
  elseif max == rf then h = 60 * (((gf - bf) / d) % 6)
  elseif max == gf then h = 60 * ((bf - rf) / d + 2)
  else h = 60 * ((rf - gf) / d + 4) end
  local s = max == 0 and (keepS or 0) or d / max * 100
  return round(h) % 360, round(s), round(max * 100)
end

-- Basic colours: a grey ramp, then eight hues at four strengths, then
-- colours that work well for captions.
M.PALETTE = { "#FFFFFF", "#E0E0E0", "#BDBDBD", "#9E9E9E", "#757575", "#4A4A4A", "#262626", "#000000" }
do
  local hues = { 0, 28, 52, 95, 145, 190, 220, 285 }
  for _, sv in ipairs({ { 35, 100 }, { 100, 100 }, { 85, 78 }, { 90, 50 } }) do
    for _, h in ipairs(hues) do M.PALETTE[#M.PALETTE + 1] = M.hex(M.hsvToRgb(h, sv[1], sv[2])) end
  end
  for _, c in ipairs({ "#FFD400", "#FFE94D", "#00E5FF", "#39FF14", "#FF2D55", "#FF9500", "#AF52DE", "#0A84FF" }) do
    M.PALETTE[#M.PALETTE + 1] = c
  end
end

local function le32(n)
  return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256)
end

-- 24-bit BMP from `pixel(x, y) -> r, g, b` (x, y from 0, y down).
function M.bmp(w, h, pixel)
  local pad = (4 - (w * 3) % 4) % 4
  local padding = string.rep("\0", pad)
  local rows = {}
  local char = string.char
  for y = h - 1, 0, -1 do
    local row = {}
    for x = 0, w - 1 do
      local r, g, b = pixel(x, y)
      row[x + 1] = char(b, g, r)
    end
    rows[#rows + 1] = table.concat(row) .. padding
  end
  local data = table.concat(rows)
  local header = "BM" .. le32(54 + #data) .. le32(0) .. le32(54)
    .. le32(40) .. le32(w) .. le32(h) .. string.char(1, 0, 24, 0) .. le32(0) .. le32(#data)
    .. le32(2835) .. le32(2835) .. le32(0) .. le32(0)
  return header .. data
end

-- Saturation (left to right) by brightness (top to bottom) for hue `h`,
-- with a ring at saturation `s`, brightness `v` (0-100).
function M.svField(h, w, ht, s, v)
  local hr, hg, hb = M.hsvToRgb(h, 100, 100)
  local mx, my = (s / 100) * (w - 1), (1 - v / 100) * (ht - 1)
  local ringOut, ringIn = 9.5 ^ 2, 5.5 ^ 2
  local dark = v > 60 and s < 50
  return M.bmp(w, ht, function(x, y)
    local dx, dy = x - mx, y - my
    local d = dx * dx + dy * dy
    if d <= ringOut and d >= ringIn then
      if d >= 8.3 ^ 2 or d <= 6.7 ^ 2 then return 30, 30, 30 end
      if dark then return 30, 30, 30 end
      return 255, 255, 255
    end
    local sat = x / (w - 1)
    local val = 1 - y / (ht - 1)
    local r = (255 + (hr - 255) * sat) * val
    local g = (255 + (hg - 255) * sat) * val
    local b = (255 + (hb - 255) * sat) * val
    return math.floor(r + 0.5), math.floor(g + 0.5), math.floor(b + 0.5)
  end)
end

-- Saturation and brightness (0-100) for a point in a w x h field.
function M.svAt(x, y, w, h)
  local s = math.max(0, math.min(1, x / math.max(1, w - 1)))
  local v = math.max(0, math.min(1, 1 - y / math.max(1, h - 1)))
  return math.floor(s * 100 + 0.5), math.floor(v * 100 + 0.5)
end

return M
