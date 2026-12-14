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
  local a = { { text = "so" }, { text = "I" }, { text = "transcribed" }, { text = "this" }, { text = "video" } }
  local b = { { text = "So," }, { text = "um" }, { text = "I" }, { text = "transcribe" }, { text = "this" }, { text = "vid" } }
  local map = timing.align(a, b)
  check("align exact", map[1] == 1 and map[2] == 3 and map[4] == 5)
  check("align similar", map[3] == 4)
  check("align no false match", map[5] == nil)
end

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
-- fixture SRT reproduces that. Check the regrouping.
local srt = readFile("tests/fixtures/subs.srt")
if srt then
  local segments = parseSrt(srt)

  local words = timing.estimate(segments)
  local caps = chunk.segment(words, FPS, {})
  local placed = chunk.place(words, caps, FPS, {})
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


  local editor = chunk.toEditorText(words, caps)
  local edited = editor:gsub("\n", " ", 1):gsub("terabyte", "petabyte")
  local words2, caps2 = chunk.fromEditorText(edited, words)
  check("edit merges first two captions", #caps2 == #caps - 1, #caps2 .. " vs " .. #caps)
  local changed
  for _, w in ipairs(words2) do if w.text == "petabyte" then changed = w end end
  check("edited word gets a time", changed and changed.s and changed.e >= changed.s)
  check("unchanged word keeps time", words2[#words2].s == words[#words].s)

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
  local back = util.deserialize(util.serialize({ words = words, editor = "Hello there.\nGeneral" }))
  check("session round trip", back and back.words[1].e == 10.25 and back.words[2].text == "there." and back.editor:find("\n"))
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
  local session = require("captions.session")
  local util = require("captions.util")
  local old = { signature = "x", words = { {} }, editor = "kept" }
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
  check("old session drops its timing, keeps lines", back and back.words == nil and back.editor == "kept")
  util.dataDir = realDataDir
  os.execute("rm -rf '" .. dir .. "'")
end

do
  local sync = require("captions.sync")
  check("sync key", sync.key("Hello, World!") == "hello world", sync.key("Hello, World!"))
  local state = {}
  sync.record(state, 3, {
    { id = "a", s = 0, e = 50, origS = 0, key = "one" },
    { id = "b", s = 50, e = 100, origS = 50, key = "two" },
    { id = "c", s = 100, e = 150, origS = 100, key = "three" },
  })
  local rec = sync.records(state, 3)
  local missing, changed = sync.diff(rec, { { id = "a", s = 0, e = 50 }, { id = "c", s = 110, e = 150 } })
  check("diff missing", #missing == 1 and missing[1].id == "b")
  check("diff changed", #changed == 1 and changed[1].id == "c" and changed[1].s == 110)
  local m2 = sync.diff(rec, { { id = "a", s = 0, e = 50 } }, { s = 0, e = 60 })
  check("diff window limits missing", #m2 == 1 and m2[1].id == "b", #m2)

  -- moving keeps relative word times, trimming keeps absolute ones
  sync.pin(state, rec.c, 120, 170)
  check("move shift", state.pins[1].shift == 20 and state.pins[1].s == 120)
  sync.pin(state, rec.c, 120, 200)
  check("trim keeps shift", state.pins[1].shift == 20 and state.pins[1].e == 200 and rec.c.e == 200)

  local function caps()
    return {
      { text = "one", s = 0, e = 50, words = { { text = "one", s = 0, e = 40 } } },
      { text = "two", s = 50, e = 100, words = { { text = "two", s = 55, e = 90 } } },
      { text = "three", s = 100, e = 150, words = { { text = "three", s = 100, e = 140 } } },
    }
  end
  local out = sync.applyPins(caps(), state.pins, 0)
  check("pinned caption placed", out[3].s == 120 and out[3].e == 200 and out[3].pinned and out[3].line == 3)
  check("pinned words shifted", out[3].words[1].s == 120 and out[3].words[1].e == 160, out[3].words[1].s)

  local back = { { key = "three", origS = 100, s = 30, e = 140, shift = -70 } }
  out = sync.applyPins(caps(), back, 0)
  check("moved back reorders", out[2].text == "three" and out[2].line == 3 and out[3].text == "two")
  check("neighbours give way", out[1].e == 30 and out[3].s == 140 and out[3].e == 141, out[3].s .. "-" .. out[3].e)
  check("no overlaps", out[1].e <= out[2].s and out[2].e <= out[3].s)
  check("tolerance", sync.applyPins(caps(), { { key = "two", origS = 52, s = 60, e = 99 } }, 0)[2].s == 50
    and sync.applyPins(caps(), { { key = "two", origS = 52, s = 60, e = 99 } }, 5)[2].s == 60)

  sync.rekey(state, "three", 100, "three edited")
  check("rekey", state.pins[1].key == "three edited" and rec.c.key == "three edited")
  sync.unpin(state, rec.c)
  check("unpin", #state.pins == 0)

  local list = { 0, 100, 200, 300 }
  check("bisect", sync.bisect(list, 250, function(x) return x end) == 3 and sync.bisect(list, -5, function(x) return x end) == 1)
end

do
  local colour = require("captions.colour")
  check("parse hex", select(3, colour.parse("#00ff80")) == 128 and colour.parse("00FF80") == 0 and colour.parse("#12") == nil)
  check("hex format", colour.hex(255, 212, 0) == "#FFD400")
  check("hsv red", colour.hex(colour.hsvToRgb(0, 100, 100)) == "#FF0000")
  check("hsv blue", colour.hex(colour.hsvToRgb(240, 100, 100)) == "#0000FF")
  local h, s, v = colour.rgbToHsv(255, 212, 0)
  check("rgb to hsv", h == 50 and s == 100 and v == 100, h .. "," .. s .. "," .. v)
  check("grey keeps hue", (colour.rgbToHsv(128, 128, 128, 200)) == 200)
  local ok = true
  for r = 0, 255, 17 do for g = 0, 255, 51 do for b = 0, 255, 85 do
    local r2, g2, b2 = colour.hsvToRgb(colour.rgbToHsv(r, g, b))
    if math.abs(r - r2) > 3 or math.abs(g - g2) > 3 or math.abs(b - b2) > 3 then ok = false end
  end end end
  check("round trip", ok)
  check("palette size", #colour.PALETTE == 48, #colour.PALETTE)
  local bmp = colour.bmp(3, 2, function(x, y) return x * 100, y * 100, 7 end)
  check("bmp size", #bmp == 54 + 2 * 12 and bmp:sub(1, 2) == "BM", #bmp)
  -- bottom-up rows: first stored pixel is (0, 1)
  check("bmp pixel order", bmp:byte(55) == 7 and bmp:byte(56) == 100 and bmp:byte(57) == 0)
  local field = colour.svField(120, 64, 40, 50, 50)
  check("sv field size", #field == 54 + 40 * 64 * 3)
  local s1, v1 = colour.svAt(0, 0, 64, 40)
  local s2, v2 = colour.svAt(63, 39, 64, 40)
  check("sv corners", s1 == 0 and v1 == 100 and s2 == 100 and v2 == 0)
  check("sv clamps", select(1, colour.svAt(-10, 0, 64, 40)) == 0 and select(1, colour.svAt(500, 0, 64, 40)) == 100)
end

do
  -- reconcile against a fake timeline
  local pipeline = require("captions.pipeline")
  local sync = require("captions.sync")
  local function item(id, s, e)
    return { id = id, s = s, e = e,
      GetUniqueId = function(self) return self.id end,
      GetStart = function(self) return self.s end,
      GetEnd = function(self) return self.e end,
      GetDuration = function(self) return self.e - self.s end,
      GetFusionCompCount = function() return 0 end }
  end
  local tracks = {}
  local tl = {
    GetItemListInTrack = function(_, _, t) return tracks[t] end,
    GetTrackCount = function()
      local n = 0
      for t in pairs(tracks) do n = math.max(n, t) end
      return n
    end,
  }
  local function fresh()
    local state = {}
    local placed = {}
    tracks[2] = {}
    for i = 1, 30 do
      tracks[2][i] = item("c" .. i, i * 100, i * 100 + 80)
      placed[i] = { id = "c" .. i, s = i * 100, e = i * 100 + 80, origS = i * 100, key = "w" .. i }
    end
    sync.record(state, 2, placed)
    return state
  end

  local state = fresh()
  table.remove(tracks[2], 15)
  local res = pipeline.reconcile(tl, state, 1500, 3)
  check("reconcile deletion near playhead", #res.deleted == 1 and res.deleted[1].key == "w15" and not sync.records(state, 2)["c15"])
  res = pipeline.reconcile(tl, state, 1500, 3)
  check("reconcile settles", #res.deleted == 0 and #res.changed == 0)

  state = fresh()
  tracks[2][10].s, tracks[2][10].e = 950, 1100
  res = pipeline.reconcile(tl, state, 1000, 3)
  check("reconcile trim pins", #res.changed == 1 and state.pins[1].s == 950 and state.pins[1].e == 1100 and state.pins[1].shift == 0)

  state = fresh()
  -- moved far from the playhead: seen as missing in the window, then found
  local moved = table.remove(tracks[2], 5)
  moved.s, moved.e = 2950, 3030
  table.insert(tracks[2], 29, moved)
  res = pipeline.reconcile(tl, state, 500, 2)
  check("reconcile move out of window", #res.deleted == 0 and #res.changed == 1 and state.pins[1].shift == 2450, state.pins and state.pins[1] and state.pins[1].shift)

  state = fresh()
  tracks[2] = {}
  res = pipeline.reconcile(tl, state)
  check("reconcile cleared track", #res.cleared == 1 and #res.deleted == 0 and state.clips["2"] == nil)

  state = fresh()
  for _ = 1, 8 do table.remove(tracks[2], 3) end
  res = pipeline.reconcile(tl, state)
  check("reconcile many deletions", #res.deleted == 8, #res.deleted)

  local function textClip(id, s, e, shown)
    local it = item(id, s, e)
    local tool = { Name = "Template", GetInput = function(_, k) if k == "StyledText" then return shown end end }
    local comp = { data = nil,
      GetToolList = function(_, _, kind) return kind == "TextPlus" and { tool } or {} end,
      GetData = function(self) return self.data end,
      SetData = function(self, _, v) self.data = v end,
      GetAttrs = function() return { COMPN_GlobalStart = 0 } end }
    it.comp = comp
    it.GetFusionCompCount = function() return 1 end
    it.GetFusionCompByIndex = function() return comp end
    return it
  end
  -- one clip moved to another track: followed, not deleted
  state = fresh()
  local mv = table.remove(tracks[2], 12)
  tracks[3] = { mv }
  res = pipeline.reconcile(tl, state)
  check("clip moved to another track is followed", #res.deleted == 0 and res.moved == 1 and sync.records(state, 3)["c12"] and not sync.records(state, 2)["c12"],
    #res.deleted .. " " .. tostring(res.moved))
  tracks[3] = nil

  -- a track added below: the whole caption track is now V3
  state = fresh()
  tracks[3], tracks[2] = tracks[2], { item("pov1", 5000, 5100) }
  res = pipeline.reconcile(tl, state)
  local n3 = 0
  for _ in pairs(sync.records(state, 3)) do n3 = n3 + 1 end
  check("shifted track is followed", #res.deleted == 0 and #res.cleared == 0 and res.moved == 30 and n3 == 30 and state.clips["2"] == nil,
    #res.deleted .. " deleted, " .. res.moved .. " moved, " .. n3)
  tracks[2], tracks[3] = tracks[3], nil

  -- Resolve gave a clip a new id: found again through its tag
  state = fresh()
  local renamed = textClip("new7", 700, 780, "w7")
  renamed.comp.data = { origS = 700, text = "w7" }
  tracks[2][7] = renamed
  res = pipeline.reconcile(tl, state)
  check("clip with a new id is matched by its tag", #res.deleted == 0 and res.moved == 1 and sync.records(state, 2)["new7"] and not sync.records(state, 2)["c7"] and #res.found == 0,
    #res.deleted .. " " .. tostring(res.moved) .. " found " .. #res.found)

  -- a Text+ added by hand becomes a caption in the list
  local chunk = require("captions.chunk")
  local rapi = require("captions.resolve")
  local presets = require("captions.presets")
  state = fresh()
  state.words = {}
  local lines = {}
  for i = 1, 30 do
    state.words[i] = { text = "w" .. i, s = i * 100, e = i * 100 + 60, seg = i }
    lines[i] = "w" .. i
  end
  local editor = table.concat(lines, "\n")
  table.insert(tracks[2], 16, textClip("h1", 1590, 1680, "hello\nthere"))
  table.insert(tracks[2], 1, item("v1", 0, 50))
  res = pipeline.reconcile(tl, state)
  check("reconcile finds hand-made clips", #res.found == 2 and #res.deleted == 0, #res.found)
  local newText, n, noText = pipeline.adopt(state, editor, res.found)
  local out = {}
  for line in (newText .. "\n"):gmatch("([^\n]*)\n") do out[#out + 1] = line end
  check("adopt adds a line in time order", n == 1 and out[15] == "w15" and out[16] == "hello there" and out[17] == "w16", out[16])
  check("adopt skips clips without Text+", #noText == 1 and noText[1] == "v1")
  check("adopt records and pins", sync.records(state, 2)["h1"] and sync.records(state, 2)["h1"].seg == "m:h1"
    and state.pins and state.pins[#state.pins].s == 1590)
  check("adopt tags the clip", tracks[2][17].comp.data and tracks[2][17].comp.data.text == "hello there" and #tracks[2][17].comp.data.words == 2)
  local words, caps = chunk.fromEditorText(newText, state.words)
  local caps2 = rapi.buildCaptions(words, caps, 30, presets.defaults, state.pins)
  local hand
  for _, c in ipairs(caps2) do if c.text == "hello there" then hand = c end end
  check("adopted caption keeps its clip time", hand and hand.s == 1590 and hand.e == 1680, hand and (hand.s .. "-" .. hand.e))
  res = pipeline.reconcile(tl, state)
  check("adopted clip is known afterwards", #res.found == 1 and res.found[1].id == "v1")
  -- re-split never merges a hand-made caption with its neighbours
  local resplit = chunk.segment(state.words, 30, presets.defaults.layout)
  local alone = false
  for _, c in ipairs(resplit) do
    if state.words[c.first].text == "hello" then alone = state.words[c.last].text == "there" and c.first > 1 and state.words[c.first - 1].seg ~= "m:h1" end
  end
  check("re-split keeps hand-made caption whole", alone)
  -- text syncs both ways at Apply, and the clip is never handed to update
  local function syncOnce(editorText)
    local t, skip, synced = pipeline.syncManual(tl, state, editorText)
    local ls = {}
    for line in (t .. "\n"):gmatch("([^\n]*)\n") do ls[#ls + 1] = line end
    local k = 0
    for _ in pairs(skip) do k = k + 1 end
    return t, ls, skip, synced, k
  end
  local hand = tracks[2][17]
  local tool17 = hand.comp:GetToolList(false, "TextPlus")[1]
  tool17.SetInput = function(self, id, v) if id == "StyledText" then self.text = v end end
  tool17.GetInput = function(self, id) if id == "StyledText" then return self.text end end
  tool17.text = "hello there"
  local t1, ls1, skip1, n1, k1 = syncOnce(newText)
  check("manual: nothing to sync", n1 == 0 and k1 == 1 and skip1[16] and ls1[16] == "hello there")
  tool17.text = "hello there friend"
  local t2, ls2, _, n2 = syncOnce(t1)
  check("manual: inspector edit updates the line", n2 == 1 and ls2[16] == "hello there friend" and ls2[17] == "w16", ls2[16])
  ls2[16] = "hullo there friend"
  local t3, ls3, _, n3 = syncOnce(table.concat(ls2, "\n"))
  check("manual: list edit updates the clip", n3 == 1 and tool17.text == "hullo there friend" and ls3[16] == "hullo there friend", tool17.text)
  ls3[16] = "completely different words"
  local t4, _, skip4, n4 = syncOnce(table.concat(ls3, "\n"))
  check("manual: rewritten line still found", n4 == 1 and skip4[16] and tool17.text == "completely different words", tool17.text)
  local ls5 = {}
  for line in (t4 .. "\n"):gmatch("([^\n]*)\n") do if line ~= "completely different words" then ls5[#ls5 + 1] = line end end
  local _, ls6, skip6 = syncOnce(table.concat(ls5, "\n"))
  check("manual: deleted line comes back", ls6[16] == "completely different words" and skip6[16] and #ls6 == 31, ls6[16])
  hand = tracks[2][17]
  -- an unfollowed track is read as it is: every Text+ becomes a caption
  do
    local claimState = { words = { { text = "old", s = 1, e = 2, seg = 1 } } }
    tracks[7] = {
      textClip("t2", 500, 560, "second one"),
      textClip("t1", 100, 190, "yeah, first"),
      item("vid", 0, 50),
    }
    local t1clip = tracks[7][2]
    t1clip.comp.data = { text = "Yeah, first.", words = { { text = "Yeah,", s = 0, e = 40 }, { text = "first.", s = 40, e = 90 } } }
    local claimedText, cn = pipeline.claimTrack(tl, claimState, 7)
    check("claim reads the track in time order", cn == 2 and claimedText == "Yeah, first.\nsecond one", claimedText)
    local firstWord
    for _, w in ipairs(claimState.words) do if w.text == "first." then firstWord = w end end
    check("claim keeps word timing", firstWord and firstWord.s == 140 and firstWord.seg == "m:t1" and #claimState.words == 4)
    check("claim records and pins every clip", sync.records(claimState, 7)["t2"].seg == "m:t2" and #claimState.pins == 2
      and t1clip.comp.data.handMade and t1clip.comp.data.text == "Yeah, first.")
    local cw, cc = chunk.fromEditorText(claimedText, claimState.words)
    local built = rapi.buildCaptions(cw, cc, 30, presets.defaults, claimState.pins)
    check("claimed captions keep clip times", built[1].s == 100 and built[1].e == 190 and built[2].s == 500 and built[2].e == 560,
      built[1].s .. "-" .. built[1].e .. " " .. built[2].s .. "-" .. built[2].e)
    check("claim of a track without Text+ does nothing", pipeline.claimTrack(tl, claimState, 8) == nil)
    local nums, strs = 0, 0
    for _, w in ipairs(claimState.words) do
      if type(w.seg) == "string" then strs = strs + 1 else nums = nums + 1 end
    end
    check("reading the timeline keeps only the clips' words", nums == 0 and strs == 4, nums .. " " .. strs)
  end
  -- deleting it drops its words too
  -- (and its line, found through its words even when the text repeats)
  local deadId = tracks[2][17]:GetUniqueId()
  local deadSeg = "m:" .. deadId
  local withDup = t4:gsub("w20", "completely different words")
  table.remove(tracks[2], 17)
  res = pipeline.reconcile(tl, state)
  check("deleted hand-made clip leaves a tombstone", #res.deleted == 1 and state.tombstones and state.tombstones[1].seg == deadSeg)
  local dw, dc = chunk.fromEditorText(withDup, state.words)
  local dcaps = rapi.buildCaptions(dw, dc, 30, presets.defaults, state.pins)
  local afterDrop, dropped = pipeline.dropTombstones(state, withDup, dcaps, 30)
  local left, dupKept, ownGone = 0, false, true
  for _, w in ipairs(state.words) do if w.seg == deadSeg then left = left + 1 end end
  local ls = {}
  for line in (afterDrop .. "\n"):gmatch("([^\n]*)\n") do ls[#ls + 1] = line end
  check("tombstone drops the hand-made line and its words", dropped == 1 and left == 0 and ls[16] == "w16" and ls[20] == "completely different words",
    dropped .. " " .. left .. " " .. tostring(ls[16]) .. " " .. tostring(ls[20]))
end

do
  -- deleted clips: matching their line, and tombstones for ones not found
  local pipeline = require("captions.pipeline")
  local caps = {
    { text = "yeah", s = 100, e = 130, origS = 100, line = 1 },
    { text = "hello world", s = 200, e = 260, origS = 200, line = 2 },
    { text = "yeah", s = 900, e = 930, origS = 900, line = 3 },
  }
  check("deleted: nearest same text", pipeline.matchDeleted(caps, { key = "yeah", s = 880, e = 910, origS = 880 }, 150) == 3)
  check("deleted: shifted timing still found", pipeline.matchDeleted(caps, { key = "hello world", s = 260, e = 320, origS = 260 }, 150) == 2)
  check("deleted: too far is not matched", pipeline.matchDeleted(caps, { key = "yeah", s = 5000, e = 5030, origS = 5000 }, 150) == nil)
  check("deleted: edited line found by overlap", pipeline.matchDeleted(caps, { key = "hullo world", s = 205, e = 255, origS = 205 }, 150) == 2)
  local state = { tombstones = { { key = "yeah", s = 905, e = 935, origS = 905 } } }
  local out, n = pipeline.dropTombstones(state, "yeah\nhello world\n\nyeah", caps, 30)
  check("tombstone drops its line", n == 1 and out == "yeah\nhello world\n" and state.tombstones == nil, out)
end

do
  -- apply to selected takes list edits for the selected clips only
  local pipeline = require("captions.pipeline")
  local rapi = require("captions.resolve")
  local presets = require("captions.presets")
  local sync = require("captions.sync")
  local function clip(id, s, e, shown)
    local tool = { Name = "Template", text = shown,
      GetInput = function(self, k) if k == "StyledText" then return self.text end end,
      SetInput = function(self, k, v) if k == "StyledText" then self.text = v end end }
    local comp = { data = { text = shown, words = { { text = shown, s = 0, e = e - s } }, origS = s },
      GetToolList = function(_, _, kind) return kind == "TextPlus" and { tool } or {} end,
      GetData = function(self) return self.data end,
      SetData = function(self, _, v) self.data = v end }
    return { id = id, s = s, e = e, tool = tool, comp = comp,
      GetUniqueId = function(self) return self.id end,
      GetStart = function(self) return self.s end,
      GetEnd = function(self) return self.e end,
      GetDuration = function(self) return self.e - self.s end,
      GetFusionCompCount = function() return 1 end,
      GetFusionCompByIndex = function(self) return self.comp end }
  end
  local items, placed, words, lines = {}, {}, {}, {}
  for i = 1, 4 do
    local s = i * 100
    items[i] = clip("c" .. i, s, s + 60, "w" .. i)
    placed[i] = { id = "c" .. i, s = s, e = s + 60, origS = s, key = "w" .. i }
    words[i] = { text = "w" .. i, s = s, e = s + 60, seg = i }
    lines[i] = "w" .. i
  end
  local state = { words = words }
  sync.record(state, 2, placed)
  local tl = { GetSetting = function() return "30" end, GetItemListInTrack = function() return items end }
  local restyle, restyled = rapi.restyleItem, {}
  rapi.restyleItem = function(it) restyled[#restyled + 1] = it.id return true end
  lines[2], lines[3] = "wee2", "wee3"
  local r = pipeline.applySelected(tl, state, table.concat(lines, "\n"), { items[1], items[2] }, presets.defaults)
  rapi.restyleItem = restyle
  local rec2 = sync.records(state, 2)["c2"]
  check("selected: edited line put on its clip", r.done == 2 and r.updated == 1 and items[2].tool.text == "wee2"
    and items[2].comp.data.text == "wee2" and rec2.key == "wee2", r.updated .. " " .. tostring(items[2].tool.text))
  check("selected: unchanged line and unselected clips left alone", items[1].tool.text == "w1" and items[3].tool.text == "w3"
    and sync.records(state, 2)["c3"].key == "w3" and #restyled == 2)
end

do
  -- a session that lost its subtitle words is healed on load
  local pipeline = require("captions.pipeline")
  local fresh = {
    { text = "a", s = 0, e = 10, seg = 1 }, { text = "b", s = 10, e = 20, seg = 1 },
    { text = "c", s = 30, e = 40, seg = 2 }, { text = "d", s = 50, e = 60, seg = 3 },
  }
  local saved = {
    { text = "a", s = 2, e = 9, seg = 1, matched = true }, { text = "b", s = 11, e = 19, seg = 1, matched = true },
    { text = "mine", s = 42, e = 48, seg = "m:x" },
  }
  local words, filled = pipeline.mergeWords(fresh, saved)
  local order = {}
  for _, w in ipairs(words) do order[#order + 1] = w.text .. "@" .. w.s end
  check("merge keeps saved timing, fills lost subtitles, keeps own words", filled == 2 and table.concat(order, " ") == "a@2 b@11 c@30 mine@42 d@50",
    filled .. " " .. table.concat(order, " "))
  local own = {
    { text = "a", s = 1, e = 9, seg = "m:read" }, { text = "b", s = 10, e = 19, seg = "m:read" },
    { text = "totally", s = 30, e = 35, seg = "m:mine" }, { text = "new", s = 35, e = 40, seg = "m:mine" },
    { text = "gone", s = 70, e = 80, seg = "m:deleted" },
  }
  local drop = pipeline.staleOwn(fresh, own, function(seg) return seg ~= "m:deleted" end, 5)
  check("heal drops read-back subtitle captions and deleted clips, keeps real own ones",
    drop["m:read"] and drop["m:deleted"] and not drop["m:mine"])
end

do
  -- custom animation keys stretched onto a caption
  local style = require("captions.style")
  local custom = { inLen = 4, outLen = 2, inputs = {
    Size = { kind = "ratio", inKeys = { { 0, 0.5 }, { 2, 1.2 }, { 4, 1 } }, outKeys = { { -2, 1 }, { 0, 0 } } },
    AngleZ = { kind = "abs", inKeys = { { 0, 90 }, { 4, 0 } }, outKeys = {} },
    Center = { kind = "offset", inKeys = { { 0, { 0, -0.1 } }, { 4, { 0, 0 } } }, outKeys = {} },
  } }
  local tool = { GetInput = function(_, id) if id == "Size" then return 0.1 elseif id == "Center" then return { 0.5, 0.2 } end return 0 end }
  local plan = {}
  style.customKeys(plan, tool, custom, "in", 8, 99)
  style.customKeys(plan, tool, custom, "out", 2, 99)
  check("custom in stretched", plan.Size[0] == 0.05 and math.abs(plan.Size[4] - 0.12) < 1e-9 and plan.Size[8] == 0.1 and plan.AngleZ[8] == 0)
  check("custom out tied to end", plan.Size[97] == 0.1 and plan.Size[99] == 0)
  check("custom offset", plan.Center[0][1] == 0.5 and math.abs(plan.Center[0][2] - 0.1) < 1e-9)
end

do
  local style = require("captions.style")
  local presets = require("captions.presets")
  local o = style.shadowOffset(135, math.sqrt(2) * 0.01)
  check("shadow 135 falls down right", math.abs(o[1] - 0.01) < 1e-9 and math.abs(o[2] + 0.01) < 1e-9)
  o = style.shadowOffset(90, 0.02)
  check("shadow 90 falls straight down", math.abs(o[1]) < 1e-9 and math.abs(o[2] + 0.02) < 1e-9)
  local a, d = style.shadowAngle(0.01, -0.01)
  check("shadow angle round trip", a == 135 and math.abs(d - math.sqrt(2) * 0.01) < 1e-9, a)
  local old = presets.upgrade({ look = { shadow = { on = true, offset = 0.006 } } })
  check("old shadow offset upgraded", old.look.shadow.angle == 135 and math.abs(old.look.shadow.distance - 0.006 * math.sqrt(2)) < 1e-9
    and old.look.shadow.offset == nil)
  check("builtins have no offset", presets.find("Soft Shadow").look.shadow.offset == nil)
end

do
  local style = require("captions.style")
  local presets = require("captions.presets")
  local o = style.shadowOffset(135, math.sqrt(2) * 0.01)
  check("shadow 135 falls down right", math.abs(o[1] - 0.01) < 1e-9 and math.abs(o[2] + 0.01) < 1e-9)
  o = style.shadowOffset(90, 0.02)
  check("shadow 90 falls straight down", math.abs(o[1]) < 1e-9 and math.abs(o[2] + 0.02) < 1e-9)
  local a, d = style.shadowAngle(0.01, -0.01)
  check("shadow angle round trip", a == 135 and math.abs(d - math.sqrt(2) * 0.01) < 1e-9, a)
  local old = presets.upgrade({ look = { shadow = { on = true, offset = 0.006 } } })
  check("old shadow offset upgraded", old.look.shadow.angle == 135 and math.abs(old.look.shadow.distance - 0.006 * math.sqrt(2)) < 1e-9
    and old.look.shadow.offset == nil)
  check("builtins have no offset", presets.find("Soft Shadow").look.shadow.offset == nil)
end

print(string.format("%d/%d passed", count - failures, count))
os.exit(failures == 0 and 0 or 1)
