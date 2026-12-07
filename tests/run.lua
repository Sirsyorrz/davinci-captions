package.path = "src/?.lua;" .. package.path

local text = require("captions.text")
local timing = require("captions.timing")
local chunk = require("captions.chunk")

local failures, count = 0, 0
local function check(name, cond, detail)
  count = count + 1
  if not cond then
    failures = failures + 1
    print("FAIL " .. name .. (detail and (": " .. tostring(detail)) or ""))
  end
end

local FPS = 30

check("key strips punctuation", text.key("Don't!") == "dont")
check("syllables", text.syllables("beginning") == 3 and text.syllables("the") == 1, text.syllables("beginning"))
check("weak word", text.isWeak("the") and not text.isWeak("the.") and not text.isWeak("health"))
check("sentence end", text.endsSentence("well?") and text.endsSentence('"done."') and not text.endsSentence("..."))

do
  local w = timing.estimate({ { text = "Hello there, general Kenobi.", s = 0, e = 60 } })
  check("estimate count", #w == 4)
  check("estimate spans segment", w[1].s == 0 and math.abs(w[4].e - 60) < 1e-6)
  check("estimate monotonic", w[2].s >= w[1].e - 1e-6 and w[3].s >= w[2].e - 1e-6)
end

do
  local csv = 'start,end,text\n0,0,""\n0,2000," *laughs*"\n1000,1000," This"\n1000,1000," is"\n1000,2000," it"\n2500,3000," Okay, ""fine"""\n'
  local w = timing.parseWhisperCsv(csv, FPS, 100)
  check("csv drops tags and blanks", #w == 4, #w)
  check("csv offset", math.abs(w[1].s - 130) < 1e-6, w[1].s)
  check("zero-length repaired", w[1].e > w[1].s and w[2].e > w[2].s and math.abs(w[3].e - 160) < 1e-6)
  check("csv quotes", w[4].text == 'Okay, "fine"', w[4].text)
end

do
  local a = { { text = "so" }, { text = "I" }, { text = "transcribed" }, { text = "this" }, { text = "video" } }
  local b = { { text = "So," }, { text = "um" }, { text = "I" }, { text = "transcribe" }, { text = "this" }, { text = "vid" } }
  local map = timing.align(a, b)
  check("align exact", map[1] == 1 and map[2] == 3 and map[4] == 5)
  check("align similar", map[3] == 4)
  check("align no false match", map[5] == nil)
end

-- Resolve's own subtitles break on a character count, not on meaning. Rebuild
-- that situation from real whisper output and check the regrouping.
local function readFile(p)
  local f = io.open(p, "r")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

local function parseSrt(srt)
  local out = {}
  local function sec(h, m, s, ms) return ((tonumber(h) * 60 + tonumber(m)) * 60 + tonumber(s)) + tonumber(ms) / 1000 end
  for block in (srt:gsub("\r", "") .. "\n\n"):gmatch("(.-)\n\n+") do
    local a, b, c, d, e, f, g, h, rest = block:match("(%d+):(%d+):(%d+)[,.](%d+)%s*%-%->%s*(%d+):(%d+):(%d+)[,.](%d+)[^\n]*\n(.*)")
    if a then
      out[#out + 1] = { text = text.trim(rest:gsub("\n", " ")), s = sec(a, b, c, d) * FPS, e = sec(e, f, g, h) * FPS }
    end
  end
  return out
end

-- Resolve's own subtitles break on a character count, not on meaning; the
-- fixture SRT reproduces that with whisper -ml 42. words.csv is whisper's
-- per-word output for the same audio, which has no punctuation.
local csv, srt = readFile("tests/fixtures/words.csv"), readFile("tests/fixtures/subs.srt")
if csv and srt then
  local timed = timing.parseWhisperCsv(csv, FPS, 0)
  local segments = parseSrt(srt)

  local est = timing.estimate(segments)
  local retimed = timing.retime(est, timed, FPS, segments)
  local matched, drift = 0, 0
  for _, w in ipairs(retimed) do
    if w.matched then matched = matched + 1 end
  end
  for i, w in ipairs(retimed) do
    drift = math.max(drift, math.abs(w.s - est[i].s))
  end
  check("retime matches nearly all", matched >= #est * 0.9, matched .. "/" .. #est)

  local outside = 0
  for _, w in ipairs(retimed) do
    local seg = segments[w.seg]
    if w.matched and (w.s < seg.s - 0.25 * FPS - 1e-6 or w.e > seg.e + 0.25 * FPS + 1e-6) then outside = outside + 1 end
  end
  check("whisper words stay inside their subtitle", outside == 0, outside)
  check("retime keeps resolve text", retimed[1].text == est[1].text)
  check("retime stays near segment", drift < 5 * FPS, drift / FPS)
  for i = 2, #retimed do
    if retimed[i].s < retimed[i - 1].s then check("retime monotonic", false, i) break end
  end

  local caps = chunk.segment(retimed, FPS, {})
  local placed = chunk.place(retimed, caps, FPS, {})
  local weakEnds = 0
  for i, c in ipairs(placed) do
    local ws = text.words(c.text)
    if i < #placed and text.isWeak(ws[#ws]) then weakEnds = weakEnds + 1 end
    check("caption fits", #c.text <= 84, c.text)
    check("caption ordered", c.e > c.s and (i == 1 or c.s >= placed[i - 1].e), i)
  end
  check("no weak caption endings", weakEnds == 0, weakEnds)
  for i, c in ipairs(placed) do
    local lastWord = c.words[#c.words]
    local nextStart = placed[i + 1] and placed[i + 1].s or math.huge
    local allowed = math.max(lastWord.e + 0.3 * FPS, c.s + 0.6 * FPS)
    if c.e > allowed + 1 and not (nextStart - c.e < 1 and c.e - allowed <= 0.4 * FPS + 1) then
      check("caption ends near its last word", false, string.format("%d: ends %.2fs after last word", i, (c.e - lastWord.e) / FPS))
    end
  end


  local editor = chunk.toEditorText(retimed, caps)
  local edited = editor:gsub("\n", " ", 1):gsub("terabyte", "petabyte")
  local words2, caps2 = chunk.fromEditorText(edited, retimed)
  check("edit merges first two captions", #caps2 == #caps - 1, #caps2 .. " vs " .. #caps)
  local changed
  for _, w in ipairs(words2) do if w.text == "petabyte" then changed = w end end
  check("edited word gets a time", changed and changed.s and changed.e >= changed.s)
  check("unchanged word keeps time", words2[#words2].s == retimed[#retimed].s)

  if os.getenv("SHOW") then
    print(("-"):rep(60) .. " resolve-style")
    for _, s in ipairs(segments) do print(s.text) end
    print(("-"):rep(60) .. " regrouped")
    for _, c in ipairs(placed) do
      print(string.format("%6.2f-%6.2f  %s", c.s / FPS, c.e / FPS, chunk.lineBreak(c.text, 42, 2):gsub("\n", " / ")))
    end
  end
end

do
  local broken = chunk.lineBreak("this is a fairly long caption that needs two lines", 30, 2)
  local top, bottom = broken:match("^(.-)\n(.*)$")
  check("line break splits", top and #top <= 30 and #bottom <= 30 and math.abs(#top - #bottom) < 10, broken)
  check("line break avoids weak end", top and not text.isWeak(text.words(top)[#text.words(top)]), broken)
end


do
  local style = require("captions.style")
  local ranges, total = style.wordRanges("Snapdragon 8 Elite, it has a whole\nterabyte of storage", 9)
  check("ranges skip newline", total == 53, total)
  check("range line 2", ranges[8].first == 35 and ranges[8].last == 42, ranges[8].first .. "-" .. ranges[8].last)
  local r2 = style.wordRanges("caf\195\169 ol\195\169", 2)
  check("ranges count utf8 chars", r2[2].first == 6 and r2[2].last == 8, r2[2].first .. "-" .. r2[2].last)
end

do
  local session = require("captions.session")
  local util = require("captions.util")
  local segs = { { text = "Hello there.", s = 0, e = 30 }, { text = "General Kenobi.", s = 40, e = 80 } }
  local sig = session.signature(segs)
  segs[2].text = "General Kenobi!"
  check("signature changes with text", session.signature(segs) ~= sig)
  segs[2].text = "General Kenobi."
  check("signature stable", session.signature(segs) == sig)
  local words = { { text = "Hello", s = 0.5, e = 10.25, seg = 1, matched = true }, { text = "there.", s = 10.25, e = 30, seg = 1 } }
  local back = util.deserialize(util.serialize({ words = words, editor = "Hello there.\nGeneral", accurate = true }))
  check("session round trip", back and back.words[1].e == 10.25 and back.words[2].text == "there." and back.editor:find("\n") and back.accurate == true)
end

do
  local resolveApi = require("captions.resolve")
  local function placed(len, limit, ratio) return math.floor(resolveApi.sourceLength(len, limit, ratio) / ratio + 0.5) end
  check("60fps timeline halves source frames", resolveApi.sourceLength(87, 1000, 0.5) == 44)
  check("60fps never overlaps next caption", placed(87, 87, 0.5) <= 87, placed(87, 87, 0.5))
  check("30fps unchanged", resolveApi.sourceLength(87, 87, 1) == 87)
  local worst = 0
  for _, r in ipairs({ 30 / 24, 30 / 25, 30 / 50, 30 / 60, 30 / 120, 1 }) do
    for len = math.ceil(1 / r), 400 do
      local got = placed(len, len, r)
      if got > len then worst = math.huge end
      worst = math.max(worst, len - got)
    end
  end
  check("placed length within 4 frames, never longer", worst <= 4, worst)
  local pipeline = require("captions.pipeline")
  local st = { ranges = { { s = 0, e = 1000 } } }
  check("range covered", pipeline.covered(st, { s = 100, e = 900 }))
  check("range not covered", not pipeline.covered(st, { s = 900, e = 1100 }))
  check("timecode", pipeline.timecode(30 * 60 * 60, 60) == "30:00" and pipeline.timecode(60 * 3725, 60) == "1:02:05")
end

do
  -- whisper missed the first subtitle entirely; the next match is 50s later
  local fps = 60
  local segs = { { text = "I'm recording by the way.", s = 32, e = 101 }, { text = "Yeah what type", s = 3000, e = 3100 } }
  local est = timing.estimate(segs)
  local timed = { { text = "yeah", s = 3000, e = 3030 }, { text = "what", s = 3030, e = 3060 }, { text = "type", s = 3060, e = 3100 } }
  local out = timing.retime(est, timed, fps, segs)
  check("unmatched line keeps its subtitle time", out[1].s >= 31.99 and out[5].e <= 101.01, out[1].s .. "-" .. out[5].e)
  check("matched words keep whisper time", out[6].matched and out[6].s == 3000)
end

do
  local segs = { { text = "Oh, why? I should have made something for", s = 3157, e = 3343 }, { text = "the OBS plugin for", s = 3343, e = 3416 } }
  local ws = timing.estimate(segs)
  local caps = chunk.bySubtitle(ws)
  check("one caption per subtitle", #caps == 2 and caps[2].first == 9, #caps)
  check("subtitle lines text", chunk.toEditorText(ws, caps) == "Oh, why? I should have made something for\nthe OBS plugin for")
  local placed = chunk.place(ws, caps, 60, chunk.defaults)
  check("subtitle captions start with their subtitle", placed[1].s == 3157 and placed[2].s == 3343, placed[2].s)
end

do
  -- whisper with voice detection, "Minecraft ones. I definitely could have."
  local csv = 'start,end,text\n8480,8720," Minecraft"\n8720,9080," ones."\n11520,11620," I"\n11530,12080," definitely"\n12080,12530," could"\n12530,13170," have."\n'
  local fps = 60
  local timed = timing.parseWhisperCsv(csv, fps, 50 * fps)
  local segs = { { text = "Minecraft ones. I definitely could have.", s = 58.47 * fps, e = 63.22 * fps } }
  local words = timing.retime(timing.estimate(segs), timed, fps, segs)
  check("word after pause starts after it", math.abs(words[3].s / fps - 61.52) < 0.05, words[3].s / fps)
  local caps = chunk.segment(words, fps, chunk.defaults)
  check("pause inside a subtitle splits the caption", #caps == 2 and caps[2].first == 3, #caps)

  local session = require("captions.session")
  local util = require("captions.util")
  local old = { signature = "x", accurate = true, words = { {} }, editor = "kept" }
  local dir = os.tmpname()
  os.remove(dir)
  local fakeTl = { GetUniqueId = function() return "test-old-session" end }
  local realDataDir = util.dataDir
  util.dataDir = function() return dir end
  util.mkdir(util.join(dir, "sessions"))
  local segs2 = { { text = "a", s = 0, e = 1 } }
  old.signature = session.signature(segs2)
  util.write(util.join(dir, "sessions", "test-old-session-1.lua"), util.serialize(old))
  local back = session.load(fakeTl, 1, segs2)
  check("old session drops whisper timing, keeps lines", back and back.words == nil and not back.accurate and back.editor == "kept")
  util.dataDir = realDataDir
  os.execute("rm -rf '" .. dir .. "'")
end

do
  local preview = require("captions.preview")
  local presets = require("captions.presets")
  local util = require("captions.util")
  local p = util.merge(presets.defaults, { look = { size = 0.1, color = "#123456", style = "Extrabold", case = "upper" } })
  local html, sheet = preview.html(p, "a <b> & c", 480, 270)
  check("preview size scales", html:find("font%-size:24px") ~= nil, html)
  check("preview weight", html:find("font%-weight:800") ~= nil)
  check("preview colour and case", html:find("#123456") and html:find(">A<") ~= nil)
  check("preview escapes", html:find("&lt;B&gt;") and html:find("&amp;") and not html:find("<B>"), html)
  check("preview sheet", sheet:find("padding%-bottom") ~= nil)
  p.animation.mode = "highlight"
  p.animation.highlightColor = "#ABCDEF"
  local h2 = preview.html(p, "one two three four five", 480, 270)
  local _, n = h2:gsub("#ABCDEF", "")
  check("preview highlights one word", n == 1, n)
  p.layout.maxWords = 2
  local h3 = preview.html(p, "one two three four", 480, 270)
  check("preview respects max words", h3:find("TWO") and not h3:find("THREE"), h3)
  p.look.box = { on = true, color = "#000000", opacity = 1, padding = 0.5, perLine = false }
  check("preview whole box", preview.html(p, "x", 480, 270):find("<table") ~= nil)
end

print(string.format("%d/%d passed", count - failures, count))
os.exit(failures == 0 and 0 or 1)
