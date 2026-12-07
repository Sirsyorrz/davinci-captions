-- On a throwaway copy of the current timeline: layout auto re-split, Apply to
-- track after splitting a line, and the live preview.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/smoke_update.lua <repo>/src
io.stdout:setvbuf("no")
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
local fu = resolve:Fusion()
local project = resolve:GetProjectManager():GetCurrentProject()
local mp = project:GetMediaPool()
local original = project:GetCurrentTimeline()
local rapi = require("captions.resolve")
local preview = require("captions.preview")
local style = require("captions.style")

local tl = original:DuplicateTimeline("dc-update-probe")
project:SetCurrentTimeline(tl)
for _ = 1, 20 do bmd.wait(0.25) tl:SetMarkInOut(0, 9000) if rapi.markRange(tl) then break end end

local ok, err = pcall(function()
  local ui = require("captions.ui")
  local win, itm = ui.run(resolve, fu)
  local function fire(id, event)
    win.On[id][event]({})
    for _ = 1, 3 do ui.runPending() end
  end
  local function lines() local n = 0 for l in (itm.Editor.PlainText .. "\n"):gmatch("([^\n]*)\n") do if l:match("%S") then n = n + 1 end end return n end

  itm.Timing.CurrentIndex = 1
  fire("Timing", "CurrentIndexChanged")
  fire("Load", "Clicked")
  print("load:", itm.Status.Text, lines(), "lines")

  local before = lines()
  itm.MaxWords.Value = 4
  fire("MaxWords", "ValueChanged")
  print("max words 4:", itm.Status.Text, before, "->", lines(), "lines")
  local longest = 0
  for l in itm.Editor.PlainText:gmatch("[^\n]+") do local n = select(2, l:gsub("%S+", "")) longest = math.max(longest, n) end
  print("  longest line", longest, "words")

  itm.MaxWords.Value = 0
  fire("MaxWords", "ValueChanged")
  fire("Generate", "Clicked")
  print("generate:", itm.Status.Text)
  local track = tonumber(itm.Status.Text:match("on V(%d+)"))

  -- hand-edit: split the first two-sentence line, then a layout change must not clobber it
  local edited, done = {}, false
  for l in itm.Editor.PlainText:gmatch("[^\n]+") do
    local a, b = l:match("^(.-[%.%?!])%s+(.+)$")
    if not done and a then edited[#edited + 1] = a edited[#edited + 1] = b done = true print("  split:", a, "|", b) else edited[#edited + 1] = l end
  end
  itm.Editor.PlainText = table.concat(edited, "\n")
  local mine = itm.Editor.PlainText
  itm.MaxChars.Value = 30
  fire("MaxChars", "ValueChanged")
  print("layout after edit:", itm.Editor.PlainText == mine and "list kept" or "LIST REPLACED", "|", itm.Status.Text)
  itm.MaxChars.Value = 42
  fire("MaxChars", "ValueChanged")

  -- inspector edit on an unchanged caption must survive Apply
  local items = rapi.captionItems(tl, track)
  print("  track", track, type(track), "items", #items, "raw", #(tl:GetItemListInTrack("video", track) or {}))
  for v = 1, tl:GetTrackCount("video") do
    local list = tl:GetItemListInTrack("video", v) or {}
    local first = list[1]
    local comp = first and first:GetFusionCompCount() > 0 and first:GetFusionCompByIndex(1)
    print("  V" .. v, tl:GetTrackName("video", v), #list, comp and type(comp:GetData("DavinciCaptions")))
  end
  local victim = items[#items].item
  local comp = victim:GetFusionCompByIndex(1)
  style.setText(comp, style.textTool(comp), "EDITED IN INSPECTOR")
  local victimStart = victim:GetStart()

  print("  update target", itm.RestyleTrack.CurrentText)
  fire("Restyle", "Clicked")
  print("apply:", itm.Status.Text)
  local after = rapi.captionItems(tl, track)
  local kept
  for _, x in ipairs(after) do
    if x.s == victimStart then
      local c = x.item:GetFusionCompByIndex(1)
      kept = style.getText(c, style.textTool(c))
    end
  end
  print("  inspector edit kept:", kept == "EDITED IN INSPECTOR", kept)
  print("  clips now", #after, "was", #items)
  fire("Restyle", "Clicked")
  print("apply again:", itm.Status.Text)

  -- live preview
  tl:SetCurrentTimecode(tl:GetStartTimecode():gsub("%d%d:%d%d$", "05:00"))
  itm.LivePreview.Checked = true
  fire("LivePreview", "Clicked")
  local ptrack = preview.track(tl)
  local pitem = ptrack and tl:GetItemListInTrack("video", ptrack)[1]
  print("preview:", ptrack and ("V" .. ptrack) or "none", pitem and pitem:GetStart(), "playhead", preview.playhead(tl), itm.Status.Text)
  local function size()
    local it = tl:GetItemListInTrack("video", preview.track(tl))[1]
    local c = it:GetFusionCompByIndex(1)
    return style.textTool(c):GetInput("Size"), style.getText(c, style.textTool(c))
  end
  print("  size/text", size())
  itm.Size.Value = 0.09
  fire("Size", "ValueChanged")
  ui.updatePreview()
  print("  after size 0.09:", size(), "playhead", preview.playhead(tl))
  itm.Preset.CurrentIndex = 1
  fire("Preset", "CurrentIndexChanged")
  ui.updatePreview()
  print("  after preset", itm.Preset.CurrentText, size())
  fire("DavinciCaptions", "Close")
  print("after close, preview track:", preview.track(tl) or "gone", "marks", rapi.markRange(tl) and "kept" or "LOST")
end)
if not ok then print("ERROR", err) end
project:SetCurrentTimeline(original)
print("deleted copy", mp:DeleteTimelines({ tl }), "current", project:GetCurrentTimeline():GetName())
