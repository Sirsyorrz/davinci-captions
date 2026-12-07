-- In-window preview, colour picker, playhead highlight and Inspector sync,
-- on a throwaway copy of the current timeline.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/smoke_preview.lua <repo>/src <outdir>
io.stdout:setvbuf("no")
package.path = arg[1] .. "/?.lua;" .. package.path
local out = arg[2]
local resolve = bmd.scriptapp("Resolve")
local fu = resolve:Fusion()
local project = resolve:GetProjectManager():GetCurrentProject()
local mp = project:GetMediaPool()
local original = project:GetCurrentTimeline()
local rapi = require("captions.resolve")
local style = require("captions.style")

local tl = original:DuplicateTimeline("dc-preview-test")
project:SetCurrentTimeline(tl)
for _ = 1, 20 do bmd.wait(0.25) tl:SetMarkInOut(0, 9000) if rapi.markRange(tl) then break end end

local ok, err = pcall(function()
  local ui = require("captions.ui")
  local win, itm = ui.run(resolve, fu)
  local function fire(id, event)
    win.On[id][event]({})
    for _ = 1, 3 do ui.runPending() end
  end
  local function cur(label) print("  [current: " .. project:GetCurrentTimeline():GetName() .. "] " .. label) end
  cur("after ui.run")
  ui.updatePreview()
  print("preview html:", #itm.PreviewImage.Text, itm.PreviewImage.Text:sub(1, 90))
  itm.PreviewText.Text = "Big red test text"
  itm.Size.Value = 0.12
  fire("Size", "ValueChanged")
  print("size in html:", itm.PreviewImage.Text:match("font%-size:(%d+)px"), "text:", itm.PreviewImage.Text:find("Big", 1, true) ~= nil)
  print("swatch style:", itm.ColorSwatch.StyleSheet)
  win.On.ColorSwatch.Clicked({})
  ui.colourItems.Picker.Color = { R = 1, G = 0, B = 0, A = 1 }
  ui.colourWin.On.PickOK.Clicked({})
  fire("Color", "TextChanged")
  print("picked colour ->", itm.Color.Text, "| in preview:", itm.PreviewImage.Text:find("#FF0000", 1, true) ~= nil)
  cur("after preview")

  itm.Timing.CurrentIndex = 1
  fire("Timing", "CurrentIndexChanged")
  fire("Load", "Clicked")
  cur("after load")
  fire("Generate", "Clicked")
  cur("after generate")
  print("generate:", itm.Status.Text)

  -- move the playhead into the 5th caption
  local fps = rapi.fps(tl)
  local lines = {}
  for l in itm.Editor.PlainText:gmatch("[^\n]+") do lines[#lines + 1] = l end
  local track = tonumber(itm.Status.Text:match("on V(%d+)"))
  local items = rapi.captionItems(tl, track)
  local target = items[5]
  local f = target.s + 10
  local function tc(frames)
    local n = math.floor(fps + 0.5)
    local s = math.floor(frames / n)
    return string.format("%02d:%02d:%02d:%02d", math.floor(s / 3600), math.floor(s / 60) % 60, s % 60, frames % n)
  end
  print("seek", tl:SetCurrentTimecode(tc(f)), tc(f))
  bmd.wait(2.2)
  ui.poll()
  print("info:", itm.EditorInfo.Text)
  local before = itm.Editor.PlainText
  itm.Editor:Cut()
  local removed
  local a, b = {}, {}
  for l in (before .. "\n"):gmatch("([^\n]*)\n") do a[#a + 1] = l end
  for l in (itm.Editor.PlainText .. "\n"):gmatch("([^\n]*)\n") do b[#b + 1] = l end
  for i = 1, #a do if a[i] ~= b[i] then removed = i .. ": " .. a[i] break end end
  print("selected line:", removed, "| expected caption 5:", lines[5])
  itm.Editor.PlainText = before

  -- edit the caption under the playhead in the Inspector
  local current = tl:GetCurrentVideoItem()
  print("current video item start", current and current:GetStart(), "caption 5 start", target.s)
  local comp = target.item:GetFusionCompByIndex(1)
  style.setText(comp, style.textTool(comp), "Edited in the Inspector right here")
  bmd.wait(2.2)
  ui.poll()
  local after = {}
  for l in itm.Editor.PlainText:gmatch("[^\n]+") do after[#after + 1] = l end
  print("line 5 now:", after[5])
  print("status:", itm.Status.Text)
  fire("DavinciCaptions", "Close")
end)
if not ok then print("ERROR", err) end
project:SetCurrentTimeline(original)
print("deleted copy", mp:DeleteTimelines({ tl }), "current", project:GetCurrentTimeline():GetName())
