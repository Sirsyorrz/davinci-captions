-- The caption track changes number while the window is closed (a track
-- added or removed below it): reopening must follow it, not drop the list.
-- Then Apply and Read from timeline. Runs on a throwaway copy of the
-- current timeline, which needs a video track below the generated one.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/smoke_tracks.lua <repo>/src
io.stdout:setvbuf("no")
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
local fu = resolve:Fusion()
local project = resolve:GetProjectManager():GetCurrentProject()
local mp = project:GetMediaPool()
local original = project:GetCurrentTimeline()
local rapi = require("captions.resolve")

local tl = original:DuplicateTimeline("dc-tracks-test")
project:SetCurrentTimeline(tl)
for _ = 1, 20 do bmd.wait(0.25) tl:SetMarkInOut(0, 9000) if rapi.markRange(tl) then break end end

local function lines(t)
  local n = 0
  for l in (t .. "\n"):gmatch("([^\n]*)\n") do if l:match("%w") then n = n + 1 end end
  return n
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
  fire("Generate", "Clicked")
  print("generate:", itm.Status.Text)
  local track = tonumber(itm.Status.Text:match("on V(%d+)"))
  local clips = #(tl:GetItemListInTrack("video", track) or {})
  local before = lines(itm.Editor.PlainText)
  print("track", track, "clips", clips, "list lines", before)
  fire("DavinciCaptions", "Close")

  -- remove the track below: the captions move down one
  print("deleting V" .. (track - 1), tl:GetTrackName("video", track - 1), tl:DeleteTrack("video", track - 1))
  local now = track - 1
  print("captions now on V" .. now, #(tl:GetItemListInTrack("video", now) or {}), "clips")

  win, itm = ui.run(resolve, fu)
  for _ = 1, 3 do ui.runPending() end
  print("reopened:", itm.Status.Text)
  print("list lines", before, "->", lines(itm.Editor.PlainText))

  for i = 0, itm.RestyleTrack:Count() - 1 do
    itm.RestyleTrack.CurrentIndex = i
    if itm.RestyleTrack.CurrentText:match("^V" .. now .. ":") then break end
  end
  fire("Restyle", "Clicked")
  print("apply on V" .. now .. ":", itm.Status.Text)
  print("clips", clips, "->", #(tl:GetItemListInTrack("video", now) or {}), "| list lines", lines(itm.Editor.PlainText))

  fire("ReadTimeline", "Clicked")
  print("read from timeline:", itm.Status.Text, "| list lines", lines(itm.Editor.PlainText))
  fire("DavinciCaptions", "Close")
end)
if not ok then print("ERROR", err) end
project:SetCurrentTimeline(original)
print("deleted copy", mp:DeleteTimelines({ tl }), "current", project:GetCurrentTimeline():GetName())
