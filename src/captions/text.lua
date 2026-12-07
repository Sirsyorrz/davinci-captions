local M = {}

function M.trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.words(s)
  local out = {}
  for w in s:gmatch("%S+") do out[#out + 1] = w end
  return out
end

-- Matching key: case, punctuation and apostrophe style don't matter when
-- lining up whisper output with what Resolve transcribed.
function M.key(word)
  local k = word:lower():gsub("\226\128\153", "'"):gsub("[^%w']", ""):gsub("'", "")
  return k
end

function M.syllables(word)
  local w = word:lower():gsub("[^a-z]", "")
  if w == "" then
    local digits = #word:gsub("%D", "")
    return math.max(1, digits)
  end
  local count, prevVowel = 0, false
  for c in w:gmatch(".") do
    local vowel = c:find("[aeiouy]") ~= nil
    if vowel and not prevVowel then count = count + 1 end
    prevVowel = vowel
  end
  if w:find("e$") and not w:find("le$") and count > 1 then count = count - 1 end
  return math.max(1, count)
end

function M.endsSentence(word)
  return word:find("[%.%?!]+[\"')%]]*$") ~= nil and not word:find("^%.%.%.$")
end

function M.endsClause(word)
  return word:find("[,;:%-]+[\"')%]]*$") ~= nil
end

-- Words a caption or line should not end on: they lean on the next word.
local WEAK = {}
for w in ([[a an the and or but nor so of to in on at by for with from into onto
  about as than which who whom whose if because when while my your his her
  its our their these those i'm you're we're they're it's i we they he she
  not no very really some any every gonna wanna gotta]]):gmatch("%S+") do
  WEAK[w] = true
end

-- Often lean on the next word, but end a clause often enough ("worth it",
-- "a video I did") that they only cost a little.
local LEANING = {}
for w in ("is are was were be been am has have had do does did can could would should will you it this that just like"):gmatch("%S+") do
  LEANING[w] = true
end

local function bare(word)
  return (word:lower():gsub("[^%w']", ""))
end

function M.isWeak(word)
  return WEAK[bare(word)] == true and not M.endsSentence(word) and not M.endsClause(word)
end

function M.leans(word)
  return LEANING[bare(word)] == true and not M.endsSentence(word) and not M.endsClause(word)
end

local OPENERS = {}
for w in ("and but so because which who when while if then although though since unless or"):gmatch("%S+") do
  OPENERS[w] = true
end

function M.opensClause(word)
  return OPENERS[bare(word)] == true
end

function M.applyCase(s, mode)
  if mode == "upper" then return s:upper() end
  if mode == "lower" then return s:lower() end
  if mode == "title" then
    return (s:gsub("(%S)(%S*)", function(a, b) return a:upper() .. b:lower() end))
  end
  return s
end

function M.stripPunctuation(s)
  return (s:gsub("[%.,;:!%?]+(%s)", "%1"):gsub("[%.,;:!%?]+$", ""))
end

return M
