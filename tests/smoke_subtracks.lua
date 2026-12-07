-- New subtitles on a second subtitle track (Create Subtitles from Audio
-- after the first was emptied): the list must notice the track while open,
-- and Load on the empty one must load the one with subtitles. Runs on a
-- throwaway copy of the current timeline.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/smoke_subtracks.lua <repo>/src
io.stdout:setvbuf("no")
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
local fu = resolve:Fusion()
local project = resolve:GetProjectManager():GetCurrentProject()
local mp = project:GetMediaPool()
local original = project:GetCurrentTimeline()

local tl = original:DuplicateTimeline("dc-subtracks-test")
project:SetCurrentTimeline(tl)

local ok, err = pcall(function()
  local ui = require("captions.ui")
  local win, itm = ui.run(resolve, fu)
  local function fire(id, event)
    win.On[id][event]({})
    for _ = 1, 3 do ui.runPending() end
  end
  local function entries() return itm.SubTrack:Count() .. " subtitle tracks listed" end
  ui.poll()
  print("open:", entries(), "| picked", itm.SubTrack.CurrentText)
  print("add subtitle track", tl:AddTrack("subtitle"))
  bmd.wait(3.5)
  ui.poll()
  print("after poll:", entries())
  itm.SubTrack.CurrentIndex = itm.SubTrack:Count() - 1
  print("picked", itm.SubTrack.CurrentText, "(the new empty one)")
  itm.Timing.CurrentIndex = 1
  fire("Timing", "CurrentIndexChanged")
  fire("Load", "Clicked")
  local n = 0
  for l in itm.Editor.PlainText:gmatch("[^\n]+") do if l:match("%w") then n = n + 1 end end
  print("load:", itm.Status.Text)
  print("lines", n, "| now picked", itm.SubTrack.CurrentText)
  fire("DavinciCaptions", "Close")
end)
if not ok then print("ERROR", err) end
project:SetCurrentTimeline(original)
print("deleted copy", mp:DeleteTimelines({ tl }), "current", project:GetCurrentTimeline():GetName())
