-- Text+ clips added or copied by hand on a caption track: they join the
-- Captions list and survive Apply. Then a custom animation captured from a
-- keyframed Text+ is applied to the captions. Runs on a throwaway copy of
-- the current timeline.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/smoke_manual.lua <repo>/src
io.stdout:setvbuf("no")
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
local fu = resolve:Fusion()
local project = resolve:GetProjectManager():GetCurrentProject()
local mp = project:GetMediaPool()
local original = project:GetCurrentTimeline()
local rapi = require("captions.resolve")
local style = require("captions.style")
local pipeline = require("captions.pipeline")

local tl = original:DuplicateTimeline("dc-manual-test")
project:SetCurrentTimeline(tl)
for _ = 1, 20 do bmd.wait(0.25) tl:SetMarkInOut(0, 9000) if rapi.markRange(tl) then break end end

local function lines(t)
  local out = {}
  for l in (t .. "\n"):gmatch("([^\n]*)\n") do if l:match("%S") then out[#out + 1] = l end end
  return out
end

local function has(list, s)
  for _, l in ipairs(list) do if l == s then return true end end
  return false
end

local ok, err = pcall(function()
  local ui = require("captions.ui")
  local win, itm = ui.run(resolve, fu)
  local function fire(id, event)
    win.On[id][event]({})
    for _ = 1, 3 do ui.runPending() end
  end
  local fps = rapi.fps(tl)
  local function tc(frames)
    local n = math.floor(fps + 0.5)
    local s = math.floor(frames / n)
    return string.format("%02d:%02d:%02d:%02d", math.floor(s / 3600), math.floor(s / 60) % 60, s % 60, frames % n)
  end

  itm.Timing.CurrentIndex = 1
  fire("Timing", "CurrentIndexChanged")
  fire("Load", "Clicked")
  fire("Generate", "Clicked")
  print("generate:", itm.Status.Text)
  local track = tonumber(itm.Status.Text:match("on V(%d+)"))
  local items = rapi.captionItems(tl, track)
  local count = #(tl:GetItemListInTrack("video", track) or {})

  -- place Text+ clips the way a user would: one fresh, one copy of a
  -- caption (same tag and text), one copy with its text changed
  local template = rapi.ensureTemplate(project, pipeline.assets().drb)
  local lastEnd = items[#items].e
  local function addClip(at, len)
    local placed = mp:AppendToTimeline({ { mediaPoolItem = template, startFrame = 0, endFrame = len, trackIndex = track, recordFrame = at } })
    return placed and placed[1]
  end
  local fresh = addClip(lastEnd + 30, 60)
  local fc = fresh:GetFusionCompByIndex(1)
  style.setText(fc, style.textTool(fc), "made by hand")
  style.textTool(fc):SetInput("Font", "Open Sans")
  style.textTool(fc):SetInput("Size", 0.09)
  local copy = addClip(lastEnd + 120, 60)
  local cc = copy:GetFusionCompByIndex(1)
  cc:SetData(style.DATA_KEY, items[2].data)
  style.setText(cc, style.textTool(cc), items[2].data.text)
  local edited = addClip(lastEnd + 210, 60)
  local ec = edited:GetFusionCompByIndex(1)
  ec:SetData(style.DATA_KEY, items[3].data)
  style.setText(ec, style.textTool(ec), "copied then edited")
  print("clips on track", count, "->", #(tl:GetItemListInTrack("video", track) or {}))
  -- AppendToTimeline cleared the marks; cover the new clips too
  for _ = 1, 20 do tl:SetMarkInOut(0, lastEnd + 400) if rapi.markRange(tl) then break end bmd.wait(0.25) end

  -- Apply: picks them up first, then must keep all of them
  fire("Restyle", "Clicked")
  print("apply:", itm.Status.Text)
  local list = lines(itm.Editor.PlainText)
  print("in list: made by hand", has(list, "made by hand"), "| copied then edited", has(list, "copied then edited"))
  local after = tl:GetItemListInTrack("video", track) or {}
  local ids = {}
  for _, it in ipairs(after) do ids[it:GetUniqueId()] = it end
  print("clips now", #after, "| fresh kept", ids[fresh:GetUniqueId()] ~= nil, "copy kept", ids[copy:GetUniqueId()] ~= nil,
    "edited kept", ids[edited:GetUniqueId()] ~= nil)
  local function look(item)
    local c = item:GetFusionCompByIndex(1)
    local t = style.textTool(c)
    return t:GetInput("Font"), t:GetInput("Size"), (style.getText(c, t):gsub("\n", " / "))
  end
  print("fresh after apply (want Open Sans 0.09):", look(fresh), "| at", fresh:GetStart(), "-", fresh:GetEnd())

  -- edit the hand-made line in the list, and the copy in the Inspector
  local edits = {}
  for l in (itm.Editor.PlainText .. "\n"):gmatch("([^\n]*)\n") do
    edits[#edits + 1] = l == "made by hand" and "made by hand then fixed in the list" or l
  end
  itm.Editor.PlainText = table.concat(edits, "\n")
  style.setText(ec, style.textTool(ec), "copied then edited again")
  fire("Restyle", "Clicked")
  print("apply again:", itm.Status.Text, "| clips", #(tl:GetItemListInTrack("video", track) or {}))
  print("fresh now:", look(fresh))
  list = lines(itm.Editor.PlainText)
  print("list has inspector edit", has(list, "copied then edited again"), "| list keeps list edit", has(list, "made by hand then fixed in the list"))

  -- custom animation: keyframe the hand-made clip, capture it, apply
  local comp = fresh:GetFusionCompByIndex(1)
  local tool = style.textTool(comp)
  local origin = (comp:GetAttrs() or {}).COMPN_GlobalStart or 0
  local d = fresh:GetDuration()
  for _, id in ipairs({ "Size", "Opacity1", "Opacity2" }) do tool[id] = nil end
  tool.AngleY = comp:BezierSpline()
  tool.AngleY[origin + 0] = 90
  tool.AngleY[origin + 10] = 0
  tool.AngleY[origin + d - 9] = 0
  tool.AngleY[origin + d - 1] = -90
  tl:SetCurrentTimecode(tc(fresh:GetStart() + 20))
  bmd.wait(0.5)
  print("item at playhead", tl:GetCurrentVideoItem() and tl:GetCurrentVideoItem():GetUniqueId() == fresh:GetUniqueId())
  itm.PresetName.Text = "Smoke Custom"
  fire("CaptureAnim", "Clicked")
  print("capture:", itm.Status.Text)
  print("anim info:", itm.AnimInfo.Text, "| in", itm.InStyle.CurrentText, itm.InFrames.Value, "| out", itm.OutStyle.CurrentText, itm.OutFrames.Value)
  fire("Restyle", "Clicked")
  print("apply custom:", itm.Status.Text)
  local target = rapi.captionItems(tl, track)[4]
  local tc4 = target.item:GetFusionCompByIndex(1)
  local t4 = style.textTool(tc4)
  local o4 = (tc4:GetAttrs() or {}).COMPN_GlobalStart or 0
  local d4 = target.item:GetDuration()
  print("caption 4 AngleY at start", t4:GetInput("AngleY", o4), "middle", t4:GetInput("AngleY", o4 + math.floor(d4 / 2)), "end", t4:GetInput("AngleY", o4 + d4 - 1))
  if itm.PresetName.Text == "Smoke Custom" then
    fire("Delete", "Clicked")
    print("delete:", itm.Status.Text)
  else
    print("NOT deleting preset", itm.PresetName.Text)
  end
  fire("DavinciCaptions", "Close")
end)
if not ok then print("ERROR", err) end
project:SetCurrentTimeline(original)
print("deleted copy", mp:DeleteTimelines({ tl }), "current", project:GetCurrentTimeline():GetName())
