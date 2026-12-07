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
-- segment's time; good enough when whisper isn't available.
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

local function parseCsvLine(line)
  local s, e, quoted = line:match('^(%-?%d+),(%-?%d+),"(.*)"%s*$')
  if s then return tonumber(s), tonumber(e), (quoted:gsub('""', '"')) end
  s, e, quoted = line:match("^(%-?%d+),(%-?%d+),(.*)$")
  if s then return tonumber(s), tonumber(e), quoted end
end

-- whisper-cli -ml 1 -sow -ocsv output: start,end,"text" in milliseconds, one
-- word per row. Returns words in frames relative to offsetFrames.
function M.parseWhisperCsv(csv, fps, offsetFrames)
  local words = {}
  for line in csv:gmatch("[^\r\n]+") do
    local s, e, w = parseCsvLine(line)
    if s then
      w = text.trim(w)
      -- [Music], *laughs*, (inaudible): sound tags, not speech
      if w ~= "" and not w:find("^[%[%(%*].*[%]%)%*]$") then
        words[#words + 1] = { text = w, s = offsetFrames + s / 1000 * fps, e = offsetFrames + e / 1000 * fps }
      end
    end
  end
  M.repairZeroLength(words)
  M.clampLongWords(words, fps)
  return words
end

-- whisper glues the silence before a word onto that word, so a word after a
-- pause can claim several seconds. Pull its start in to a plausible length,
-- which turns the silence back into a gap the chunker can see.
function M.clampLongWords(words, fps)
  for _, w in ipairs(words) do
    local longest = (0.3 * text.syllables(w.text) + 0.35) * fps
    if w.e - w.s > longest then w.s = w.e - longest end
  end
  return words
end

-- whisper often stamps a run of words with the same instant and gives the
-- whole span to the last one. Share that span out again.
function M.repairZeroLength(words)
  local i = 1
  while i <= #words do
    local j = i
    while j < #words and words[j].e - words[j].s < 0.01 and math.abs(words[j + 1].s - words[i].s) < 0.01 do
      j = j + 1
    end
    if j > i then spread(words, i, j, words[i].s, math.max(words[j].e, words[i].s)) end
    i = j + 1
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

-- Give every word in `words` times from `timed` (whisper), keeping the text of
-- `words`. Unmatched words are spread across the gap between matched ones.
-- With `segments`, whisper times are kept inside the subtitle each word came
-- from: whisper stretches the last word before a pause across the silence,
-- and a word matched far from its subtitle is a mismatch, not a correction.
function M.retime(words, timed, fps, segments)
  if #timed == 0 then return words end
  local slack = 20 * fps
  local j0 = 1
  local window = function(i)
    local t = words[i].s
    while j0 < #timed and timed[j0].e < t - slack do j0 = j0 + 1 end
    local j1 = j0
    while j1 < #timed and timed[j1 + 1].s <= t + slack do j1 = j1 + 1 end
    return j0 - 1, j1
  end
  local map = M.align(words, timed, window)

  local slack = 0.25 * fps
  local out = {}
  for i, w in ipairs(words) do
    local t = map[i] and timed[map[i]]
    local s, e = t and t.s, t and t.e
    local seg = segments and w.seg and segments[w.seg]
    if s and seg then
      local lo, hi = seg.s - slack, seg.e + slack
      if e < lo or s > hi then
        s, e = nil, nil
      else
        s, e = math.max(s, lo), math.min(e, hi)
      end
    end
    out[i] = { text = w.text, seg = w.seg, s = s, e = e, matched = s ~= nil }
  end
  M.fillGaps(out, words)
  return out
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
