local text = require("captions.text")

local M = {}

-- Weight per word when spreading a span of time across it. Punctuation adds a
-- little, since speakers pause there.
local function weight(word)
  local w = text.syllables(word)
  if text.endsSentence(word) then w = w + 1.5 elseif text.endsClause(word) then w = w + 0.7 end
  return w
end

local function spread(words, first, last, from, to)
  local total = 0
  for i = first, last do total = total + weight(words[i].text) end
  local t, span = from, math.max(0, to - from)
  for i = first, last do
    local d = total > 0 and span * weight(words[i].text) / total or 0
    words[i].s, words[i].e = t, t + d
    t = t + d
  end
end

-- segments: { {text=, s=, e=}, ... } in frames. Every word gets a share of its
-- segment's time.
function M.estimate(segments)
  local words = {}
  for segIndex, seg in ipairs(segments) do
    local first = #words + 1
    for _, w in ipairs(text.words(seg.text)) do
      words[#words + 1] = { text = w, seg = segIndex }
    end
    if #words >= first then spread(words, first, #words, seg.s, seg.e) end
  end
  return words
end

local function similar(a, b)
  if a == b then return a ~= "" end
  if #a < 4 or #b < 4 then return false end
  -- cheap prefix test: "transcribed" vs "transcribe", "okay" vs "ok" style drift
  local n = math.min(#a, #b)
  local same = 0
  for k = 1, n do
    if a:sub(k, k) ~= b:sub(k, k) then break end
    same = same + 1
  end
  return same >= 4 and same >= 0.7 * math.max(#a, #b)
end

-- Monotonic alignment of two word lists (Needleman-Wunsch on match/skip).
-- window(i) returns the range of b indices word i of a may pair with, which
-- keeps long timelines from needing an n*m table. Returns map[aIndex] = bIndex.
function M.align(a, b, window)
  local n, m = #a, #b
  local ka, kb = {}, {}
  for i = 1, n do ka[i] = text.key(a[i].text or a[i]) end
  for j = 1, m do kb[j] = text.key(b[j].text or b[j]) end

  local lo, hi = {}, {}
  for i = 1, n do
    local l, h = 0, m
    if window then l, h = window(i) end
    lo[i], hi[i] = math.max(0, l), math.min(m, h)
    -- every row must overlap the one above or the path breaks
    if i > 1 then
      lo[i] = math.min(math.max(lo[i], lo[i - 1]), hi[i - 1])
      hi[i] = math.max(hi[i], hi[i - 1], lo[i])
    end
  end

  local NEG = -1e9
  local score, move = { [0] = {} }, { [0] = {} }
  local function get(i, j)
    local row = score[i]
    return row and row[j] or NEG
  end
  for j = 0, m do score[0][j] = 0 end

  for i = 1, n do
    score[i], move[i] = {}, {}
    local row, mv = score[i], move[i]
    for j = lo[i], hi[i] do
      local best, how = get(i - 1, j), "a"
      if j > 0 then
        local left = row[j - 1]
        if left and left > best then best, how = left, "b" end
        local diag = get(i - 1, j - 1)
        if diag > NEG then
          local gain = (ka[i] == kb[j] and ka[i] ~= "") and 2 or (similar(ka[i], kb[j]) and 1 or nil)
          if gain and diag + gain > best then best, how = diag + gain, "m" end
        end
      end
      row[j], mv[j] = best, how
    end
  end

  local j, bestScore = 0, NEG
  for jj = lo[n] or 0, hi[n] or 0 do
    if (score[n][jj] or NEG) > bestScore then bestScore, j = score[n][jj], jj end
  end
  local map, i = {}, n
  while i > 0 do
    local how = move[i][j]
    if how == "m" then
      map[i] = j
      i, j = i - 1, j - 1
    elseif how == "b" then
      j = j - 1
    else
      i = i - 1
    end
  end
  return map
end

-- Unmatched words keep their estimated position relative to the matched words
-- around them, squeezed into the gap those leave.
function M.fillGaps(out, fallback)
  local n = #out
  local i = 1
  while i <= n do
    if out[i].s then
      i = i + 1
    else
      local j = i
      while j < n and not out[j + 1].s do j = j + 1 end
      -- Keep the run where its subtitles put it, squeezed between the
      -- matched neighbours only if it overlaps them. Spreading it across the
      -- whole gap would stretch a line over minutes of silence.
      local from = i > 1 and out[i - 1].e or -math.huge
      local to = j < n and out[j + 1].s or math.huge
      local fs, fe = fallback[i].s, fallback[j].e
      local lo, hi = math.max(from, fs), math.min(to, fe)
      if hi <= lo then
        lo = from > -math.huge and from or fs
        hi = math.min(to, lo + (fe - fs))
        if hi < lo then hi = lo end
      end
      local scale = fe > fs and (hi - lo) / (fe - fs) or 0
      for k = i, j do
        out[k].s = lo + (fallback[k].s - fs) * scale
        out[k].e = lo + (fallback[k].e - fs) * scale
      end
      i = j + 1
    end
  end
  for k = 2, n do
    if out[k].s < out[k - 1].s then out[k].s = out[k - 1].s end
    if out[k].e < out[k].s then out[k].e = out[k].s end
  end
end

return M
