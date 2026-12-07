-- A saved session that lost its subtitle words (an older version replaced
-- them with the timeline's clips): Load must rebuild the list from Resolve's
-- subtitles and keep the hand-made captions. Runs on a throwaway copy of the
-- current timeline.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/smoke_heal.lua <repo>/src
io.stdout:setvbuf("no")
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
local fu = resolve:Fusion()
local project = resolve:GetProjectManager():GetCurrentProject()
local mp = project:GetMediaPool()
local original = project:GetCurrentTimeline()
local session = require("captions.session")

local rapi = require("captions.resolve")
local tl = original:DuplicateTimeline("dc-heal-test")
project:SetCurrentTimeline(tl)
for _ = 1, 20 do bmd.wait(0.25) tl:SetMarkInOut(0, 9000) if rapi.markRange(tl) then break end end

local function lines(t)
  local out = {}
  for l in (t .. "\n"):gmatch("([^\n]*)\n") do if l:match("%w") then out[#out + 1] = l end end
  return out
end

local ok, err = pcall(function()
  local ui = require("captions.ui")
  local win, itm = ui.run(resolve, fu)
  local function fire(id, event)
    win.On[id][event]({})
    for _ = 1, 3 do ui.runPending() end
  end
  itm.Timing.CurrentIndex = 1
  fire("Timing", "CurrentIndexChanged")
  fire("Load", "Clicked")
  local full = #lines(itm.Editor.PlainText)
  print("load:", full, "lines")
  fire("Generate", "Clicked")
  local track = tonumber(itm.Status.Text:match("on V(%d+)"))
  local clips = #(tl:GetItemListInTrack("video", track) or {})
  print("generate:", itm.Status.Text)

  -- what the broken session looked like: two hand-made captions, no
  -- subtitle words
  local st = ui.state()
  st.words = {
    { text = "made", s = 100, e = 110, seg = "m:a" }, { text = "by", s = 110, e = 120, seg = "m:a" }, { text = "hand", s = 120, e = 130, seg = "m:a" },
    { text = "second", s = 400, e = 420, seg = "m:b" }, { text = "one", s = 420, e = 440, seg = "m:b" },
  }
  st.tombstones = { { key = "x", s = 1, e = 2, origS = 1 } }
  st.clips, st.pins = {}, {}
  session.save(tl, st.track, st, "made by hand\nsecond one")
  fire("DavinciCaptions", "Close")

  win, itm = ui.run(resolve, fu)
  for _ = 1, 3 do ui.runPending() end
  print("reopened:", #lines(itm.Editor.PlainText), "lines")
  itm.Timing.CurrentIndex = 1
  fire("Timing", "CurrentIndexChanged")
  fire("Load", "Clicked")
  local now = lines(itm.Editor.PlainText)
  local keptOwn = 0
  for _, l in ipairs(now) do if l == "made by hand" or l == "second one" then keptOwn = keptOwn + 1 end end
  print("load again:", itm.Status.Text)
  print("lines", #now, "(full list was " .. full .. ") | hand-made kept (their clips are gone, so want 0)", keptOwn, "| tombstones", ui.state().tombstones and #ui.state().tombstones or 0)
  for i = 0, itm.RestyleTrack:Count() - 1 do
    itm.RestyleTrack.CurrentIndex = i
    if itm.RestyleTrack.CurrentText:match("^V" .. track .. ":") then break end
  end
  fire("Restyle", "Clicked")
  print("apply:", itm.Status.Text)
  print("clips on V" .. track, clips, "->", #(tl:GetItemListInTrack("video", track) or {}))
  fire("DavinciCaptions", "Close")
end)
if not ok then print("ERROR", err) end
project:SetCurrentTimeline(original)
print("deleted copy", mp:DeleteTimelines({ tl }), "current", project:GetCurrentTimeline():GetName())
