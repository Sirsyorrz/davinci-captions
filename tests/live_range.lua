-- On a throwaway copy of the current timeline: set In/Out, run accurate
io.stdout:setvbuf("no")
-- timing on that range, generate with both timings, and compare the caption
-- clips with the subtitles. The copy is deleted afterwards.
--   fuscript -l lua tests/live_range.lua <repo>/src <inFrame> <outFrame>
package.path = arg[1] .. "/?.lua;" .. package.path
local pipeline = require("captions.pipeline")
local presets = require("captions.presets")
local whisper = require("captions.whisper")
local rapi = require("captions.resolve")
local chunk = require("captions.chunk")
local resolve = bmd.scriptapp("Resolve")
local project = resolve:GetProjectManager():GetCurrentProject()
local mp = project:GetMediaPool()
local original = project:GetCurrentTimeline()
local markIn, markOut = tonumber(arg[2]), tonumber(arg[3])

local tl = original:DuplicateTimeline("dc-range-probe")
project:SetCurrentTimeline(tl)
local ok, err = pcall(function()
  for _ = 1, 20 do
    bmd.wait(0.25)
    tl:SetMarkInOut(markIn, markOut)
    if rapi.markRange(tl) then break end
  end
  assert(rapi.markRange(tl), "could not set In/Out on the copy")
  local fps = rapi.fps(tl)
  local range = pipeline.range(tl)
  print("fps", fps, "range", range.s, range.e, "whole", range.whole)
  local preset = presets.find("YouTube Clean")

  local subs = tl:GetItemListInTrack("subtitle", 1)
  local function measure(label, track)
    local worstOver, overSum, n, lenErr, outside = 0, 0, 0, 0, 0
    for _, it in ipairs(tl:GetItemListInTrack("video", track)) do
      local s, e = it:GetStart(), it:GetEnd()
      if e <= range.s or s >= range.e then outside = outside + 1 end
      local subEnd
      for _, sub in ipairs(subs) do
        if sub:GetStart() < e and sub:GetEnd() > s then subEnd = math.max(subEnd or 0, sub:GetEnd()) end
      end
      if subEnd then
        local over = (e - subEnd) / fps
        worstOver = math.max(worstOver, over)
        overSum, n = overSum + over, n + 1
      end
    end
    print(string.format("%s: %d captions, end vs subtitle end worst %+.2fs avg %+.2fs, outside In/Out %d",
      label, n, worstOver, overSum / math.max(n, 1), outside))
  end

  local function run(label, accurate)
    local state = pipeline.load(tl, 1)
    if accurate then
      local t0 = os.time()
      print(pipeline.accurate(resolve, project, tl, state, whisper.locate(), "en", range))
      print("  took", os.time() - t0, "s")
      local after = rapi.markRange(tl)
      print("  marks kept", after ~= nil and after.s == range.s and after.e == range.e)
      assert(after, "render cleared In/Out")
    end
    local text = pipeline.regroup(state, rapi.fps(tl), preset)
    local track, failed, n = pipeline.generate(resolve, project, tl, state, text, preset)
    print(label, "placed", n, "failed", failed, "track", track)
    -- planned vs actual clip lengths
    local words, caps = chunk.fromEditorText(text, state.words)
    local planned = rapi.buildCaptions(words, caps, fps, preset)
    local byStart = {}
    for _, c in ipairs(planned) do byStart[c.s] = c end
    local worst = 0
    for _, it in ipairs(tl:GetItemListInTrack("video", track)) do
      local c = byStart[it:GetStart()]
      if c then worst = math.max(worst, math.abs((it:GetEnd() - it:GetStart()) - (c.e - c.s))) end
    end
    print("  worst clip length error", worst, "frames")
    measure(label, track)
  end

  run("estimated", false)
  run("accurate", true)
end)
if not ok then print("ERROR", err) end
project:SetCurrentTimeline(original)
print("deleted copy", mp:DeleteTimelines({ tl }), "current", project:GetCurrentTimeline():GetName())
