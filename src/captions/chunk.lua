local text = require("captions.text")
local timing = require("captions.timing")

local M = {}

M.defaults = {
  maxCharsPerLine = 42,
  maxLines = 2,
  maxWords = 0,
  maxSeconds = 6,
  minSeconds = 0.6,
  pauseSeconds = 0.5,
  lingerSeconds = 0.3,
  fillGapSeconds = 0.4,
}

local function rulesWith(rules)
  local r = {}
  for k, v in pairs(M.defaults) do r[k] = v end
  for k, v in pairs(rules or {}) do r[k] = v end
  return r
end

local function joinedLength(words, i, j)
  local n = 0
  for k = i, j do n = n + #words[k].text end
  return n + (j - i)
end

-- Cost of ending a caption after word j.
local function breakCost(words, j, fps, r)
  if j == #words then return 0 end
  local w = words[j].text
  local gap = (words[j + 1].s - words[j].e) / fps
  local cost
  if text.endsSentence(w) then cost = 0
  elseif gap >= r.pauseSeconds then cost = 0.4
  elseif text.endsClause(w) then cost = 1
  elseif text.opensClause(words[j + 1].text) then cost = 2
  else cost = 4 end
  if text.isWeak(w) then cost = cost + 6 elseif text.leans(w) then cost = cost + 1.5 end
  return cost
end

-- Words of a caption added by hand on the timeline (see pipeline.adopt).
local function handMade(w) return type(w.seg) == "string" end

-- Cost of a caption spanning words i..j, or nil when it breaks a hard limit.
-- A caption added by hand is never merged with others. Checking the first
-- pair is enough because M.segment grows captions one word to the left at
-- a time and stops at the first nil.
local function captionCost(words, i, j, fps, r)
  if i < j and (handMade(words[i]) or handMade(words[i + 1])) and words[i].seg ~= words[i + 1].seg then return nil end
  local count = j - i + 1
  local len = joinedLength(words, i, j)
  local capacity = r.maxCharsPerLine * r.maxLines
  if count > 1 then
    if len > capacity then return nil end
    if r.maxWords > 0 and count > r.maxWords then return nil end
    if (words[j].e - words[i].s) / fps > r.maxSeconds then return nil end
  end
  -- aim for well-filled captions without always maxing them out
  local target = math.min(capacity * 0.8, r.maxWords > 0 and r.maxWords * 6 or math.huge)
  local fill = (target - len) / target
  local cost = fill > 0 and fill * fill * 3 or 0
  for k = i, j - 1 do
    local gap = (words[k + 1].s - words[k].e) / fps
    if gap > 1.5 then cost = cost + 8 elseif gap >= r.pauseSeconds then cost = cost + 1.5 end
    -- a sentence ending mid-caption leaves a dangling start of the next one
    if text.endsSentence(words[k].text) then cost = cost + 1.2 end
  end
  return cost
end

-- Split a timed word list into captions. Dynamic programming over break points
-- so a slightly short caption now can buy a much better break later.
function M.segment(words, fps, rules)
  local r = rulesWith(rules)
  local n = #words
  local best, from = { [0] = 0 }, {}
  for j = 1, n do
    best[j] = math.huge
    for i = j, 1, -1 do
      local c = captionCost(words, i, j, fps, r)
      if not c then break end
      local total = best[i - 1] + c + breakCost(words, j, fps, r)
      if total < best[j] then best[j], from[j] = total, i end
    end
  end
  local captions, j = {}, n
  while j > 0 do
    local i = from[j]
    table.insert(captions, 1, { first = i, last = j })
    j = i - 1
  end
  return captions
end

-- Break a caption into at most maxLines balanced lines, never ending a line on
-- a word that leans on the next one if it can help it.
function M.lineBreak(captionText, maxCharsPerLine, maxLines)
  local ws = text.words(captionText)
  if maxLines < 2 or #captionText <= maxCharsPerLine or #ws < 2 then return captionText end
  local bestAt, bestCost = nil, math.huge
  local total = #captionText
  for k = 1, #ws - 1 do
    local top = table.concat(ws, " ", 1, k)
    local bottom = table.concat(ws, " ", k + 1)
    local cost = math.abs(#top - #bottom) / total * 10
    if #top > maxCharsPerLine or #bottom > maxCharsPerLine then cost = cost + 50 end
    if text.endsSentence(ws[k]) or text.endsClause(ws[k]) then cost = cost - 2 end
    if text.isWeak(ws[k]) then cost = cost + 4 elseif text.leans(ws[k]) then cost = cost + 2.5 end
    if cost < bestCost then bestCost, bestAt = cost, k end
  end
  return table.concat(ws, " ", 1, bestAt) .. "\n" .. table.concat(ws, " ", bestAt + 1)
end

-- One caption per line: what the user edits.
function M.toEditorText(words, captions)
  local lines = {}
  for _, c in ipairs(captions) do
    local parts = {}
    for k = c.first, c.last do parts[#parts + 1] = words[k].text end
    lines[#lines + 1] = table.concat(parts, " ")
  end
  return table.concat(lines, "\n")
end

-- One caption per subtitle, exactly as Resolve split them.
function M.bySubtitle(words)
  local captions = {}
  for i, w in ipairs(words) do
    local last = captions[#captions]
    if last and words[last.last].seg == w.seg then
      last.last = i
    else
      captions[#captions + 1] = { first = i, last = i }
    end
  end
  return captions
end

-- Read the edited text back. Words keep the timing of the word they match in
-- the previous version; new or changed words are fitted in between.
function M.fromEditorText(editor, words)
  local edited, captions = {}, {}
  for line in (editor .. "\n"):gmatch("([^\n]*)\n") do
    local ws = text.words(line)
    if #ws > 0 then
      local first = #edited + 1
      for _, w in ipairs(ws) do edited[#edited + 1] = { text = w } end
      captions[#captions + 1] = { first = first, last = #edited }
    end
  end
  local ratio = #words / math.max(1, #edited)
  local map = timing.align(edited, words, function(i)
    local c = math.floor(i * ratio)
    return c - 200, c + 200
  end)
  local fallback = {}
  for i = 1, #edited do
    local k = math.max(1, math.min(#words, math.floor(i * ratio + 0.5)))
    fallback[i] = words[k] or { s = 0, e = 0 }
  end
  for i, w in ipairs(edited) do
    local src = map[i] and words[map[i]]
    if src then w.s, w.e, w.seg = src.s, src.e, src.seg end
  end
  timing.fillGaps(edited, fallback)
  -- map: edited word index -> index in `words` it was matched to
  return edited, captions, map
end

-- Final frame ranges. Captions hold a little past their last word, and short
-- gaps are bridged so text doesn't flicker off between lines.
function M.place(words, captions, fps, rules)
  local r = rulesWith(rules)
  local out = {}
  for idx, c in ipairs(captions) do
    local parts = {}
    for k = c.first, c.last do parts[#parts + 1] = words[k].text end
    local nextStart = captions[idx + 1] and words[captions[idx + 1].first].s or math.huge
    local s = words[c.first].s
    local e = math.max(words[c.last].e + r.lingerSeconds * fps, s + r.minSeconds * fps)
    if nextStart - e <= r.fillGapSeconds * fps then e = nextStart end
    e = math.min(e, nextStart)
    local wordTimes = {}
    for k = c.first, c.last do wordTimes[#wordTimes + 1] = { text = words[k].text, s = words[k].s, e = words[k].e } end
    out[idx] = {
      text = table.concat(parts, " "),
      s = math.floor(s + 0.5),
      e = math.floor(e + 0.5),
      words = wordTimes,
    }
  end
  for idx = 1, #out do
    local nxt = out[idx + 1]
    if nxt and out[idx].e > nxt.s then out[idx].e = nxt.s end
    if out[idx].e <= out[idx].s then out[idx].e = out[idx].s + 1 end
  end
  return out
end

return M
