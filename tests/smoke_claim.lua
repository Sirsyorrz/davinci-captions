-- Apply on a caption track the panel doesn't follow yet (e.g. a timeline
-- restored from a backup): the track is read into the list as it is and
-- nothing on it is replaced or removed. Runs on a throwaway copy of the
-- current timeline, which needs a track of Text+ captions.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/smoke_claim.lua <repo>/src [track]
io.stdout:setvbuf("no")
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
local fu = resolve:Fusion()
local project = resolve:GetProjectManager():GetCurrentProject()
local mp = project:GetMediaPool()
local original = project:GetCurrentTimeline()
local rapi = require("captions.resolve")
local style = require("captions.style")
local sync = require("captions.sync")
local track = tonumber(arg[2] or "2")

local tl = original:DuplicateTimeline("dc-claim-test")
project:SetCurrentTimeline(tl)
for _ = 1, 20 do bmd.wait(0.25) tl:ClearMarkInOut() if not rapi.markRange(tl) then break end end

local function snapshot()
  local out = {}
  for _, it in ipairs(tl:GetItemListInTrack("video", track) or {}) do
    local _, _, shown = rapi.clipText(it)
    out[#out + 1] = { s = it:GetStart(), e = it:GetEnd(), key = sync.key(shown or "") }
  end
  table.sort(out, function(a, b) return a.s < b.s end)
  return out
end
local function same(a, b)
  if #a ~= #b then return false, #a .. " vs " .. #b .. " clips" end
  for i = 1, #a do
    if a[i].s ~= b[i].s or a[i].e ~= b[i].e or a[i].key ~= b[i].key then return false, "clip " .. i .. ": " .. a[i].key .. " -> " .. b[i].key end
  end
  return true
end

local ok, err = pcall(function()
  local ui = require("captions.ui")
  local win, itm = ui.run(resolve, fu)
  local function fire(id, event)
    win.On[id][event]({})
    for _ = 1, 3 do ui.runPending() end
  end
  -- a second speaker's caption on its own track
  local pipeline = require("captions.pipeline")
  tl:AddTrack("video")
  local pov = tl:GetTrackCount("video")
  local template = rapi.ensureTemplate(project, pipeline.assets().drb)
  local povClip = mp:AppendToTimeline({ { mediaPoolItem = template, startFrame = 0, endFrame = 60, trackIndex = pov, recordFrame = tl:GetStartFrame() + 200 } })[1]
  local pc = povClip:GetFusionCompByIndex(1)
  style.setText(pc, style.textTool(pc), "second speaker line")
  pc:SetData(style.DATA_KEY, { text = "second speaker line", words = {}, origS = povClip:GetStart() })
  for _ = 1, 20 do bmd.wait(0.25) tl:ClearMarkInOut() if not rapi.markRange(tl) then break end end
  local before = snapshot()
  print("track", track, "clips", #before, "| pov track V" .. pov)
  itm.Timing.CurrentIndex = 1
  fire("Timing", "CurrentIndexChanged")
  fire("Load", "Clicked")
  for i = 0, itm.RestyleTrack:Count() - 1 do
    itm.RestyleTrack.CurrentIndex = i
    if itm.RestyleTrack.CurrentText:match("^V" .. track .. ":") then break end
  end
  print("update target", itm.RestyleTrack.CurrentText)
  fire("Restyle", "Clicked")
  print("0 apply with the list from Load (should refuse):", itm.Status.Text)
  print("  untouched:", same(before, snapshot()))
  fire("ReadTimeline", "Clicked")
  print("read from timeline:", itm.Status.Text)
  fire("Restyle", "Clicked")
  print("1 apply:", itm.Status.Text)
  local after = snapshot()
  print("  track unchanged (timing and text):", same(before, after))
  local listCount = 0
  for l in itm.Editor.PlainText:gmatch("[^\n]+") do if l:match("%w") then listCount = listCount + 1 end end
  print("  list lines", listCount, "(want " .. (#before + 1) .. ": both tracks)", "| pov clip still there:", #(tl:GetItemListInTrack("video", pov) or {}) == 1,
    "| pov text", (select(3, rapi.clipText(povClip))))

  fire("Restyle", "Clicked")
  print("2 apply:", itm.Status.Text)
  print("  still unchanged:", same(before, snapshot()))

  local items = tl:GetItemListInTrack("video", track)
  table.sort(items, function(a, b) return a:GetStart() < b:GetStart() end)
  local victim = items[10]
  local _, _, vt = rapi.clipText(victim)
  print("  deleting", (vt:gsub("\n", " ")))
  local function countLines(k)
    local n = 0
    for l in itm.Editor.PlainText:gmatch("[^\n]+") do if sync.key(l) == k then n = n + 1 end end
    return n
  end
  print("  lines with that text before delete", countLines(sync.key(vt)))
  local victimS = victim:GetStart()
  tl:DeleteClips({ victim }, false)
  fire("Restyle", "Clicked")
  print("  lines with that text after apply", countLines(sync.key(vt)))
  local known = {}
  for _, x in ipairs(after) do known[x.s .. ":" .. x.key] = true end
  for _, x in ipairs(snapshot()) do
    if not known[x.s .. ":" .. x.key] then print("  NEW clip", x.s, x.e, x.key, "| victim was at", victimS) end
  end
  print("3 apply:", itm.Status.Text)
  local now = snapshot()
  local back = false
  for _, x in ipairs(now) do if x.key == sync.key(vt) and x.s == victim:GetStart() then back = true end end
  print("  clips", #now, "| deleted one back:", back)
  fire("DavinciCaptions", "Close")
end)
if not ok then print("ERROR", err) end
project:SetCurrentTimeline(original)
print("deleted copy", mp:DeleteTimelines({ tl }), "current", project:GetCurrentTimeline():GetName())
