-- Colour picker, timeline <-> list sync, refit, Apply after timeline edits,
-- playhead highlight and Inspector sync, on a throwaway copy of the current
-- timeline.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/smoke_sync.lua <repo>/src
io.stdout:setvbuf("no")
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
local fu = resolve:Fusion()
local project = resolve:GetProjectManager():GetCurrentProject()
local mp = project:GetMediaPool()
local original = project:GetCurrentTimeline()
local rapi = require("captions.resolve")
local style = require("captions.style")

local tl = original:DuplicateTimeline("dc-sync-test")
project:SetCurrentTimeline(tl)
for _ = 1, 20 do bmd.wait(0.25) tl:SetMarkInOut(0, 9000) if rapi.markRange(tl) then break end end

local function lines(t)
  local out = {}
  for l in (t .. "\n"):gmatch("([^\n]*)\n") do if l:match("%S") then out[#out + 1] = l end end
  return out
end

local ok, err = pcall(function()
  local ui = require("captions.ui")
  local win, itm = ui.run(resolve, fu)
  local cw, ci = ui.colourWin, ui.colourItems
  local function fire(id, event)
    win.On[id][event]({})
    for _ = 1, 3 do ui.runPending() end
  end

  -- colour picker
  itm.BoxColor.Text = "#000000"
  win.On.BoxColorSwatch.Clicked({})
  cw.On.Basic17.Clicked({})
  print("basic 17 ->", ci.PickHex.Text, "H/S/V", ci.HSpin.Value, ci.SSpin.Value, ci.VSpin.Value)
  ci.RSpin.Value = 10
  cw.On.RSpin.ValueChanged({})
  print("red spin 10 ->", ci.PickHex.Text, "R slider", ci.R.Value)
  ci.H.Value = 200
  cw.On.H.ValueChanged({})
  print("hue 200 ->", ci.PickHex.Text)
  ci.PickHex.Text = "#FFD400"
  cw.On.PickHex.TextChanged({})
  print("hex #FFD400 -> HSV", ci.HSpin.Value, ci.SSpin.Value, ci.VSpin.Value, "RGB", ci.RSpin.Value, ci.GSpin.Value, ci.BSpin.Value)
  cw.On.PickOK.Clicked({})
  print("field now", itm.BoxColor.Text, "| swatch", itm.BoxColorSwatch.StyleSheet)

  -- generate on the copy
  itm.Timing.CurrentIndex = 1
  fire("Timing", "CurrentIndexChanged")
  fire("Load", "Clicked")
  fire("Generate", "Clicked")
  print("generate:", itm.Status.Text)
  local track = tonumber(itm.Status.Text:match("on V(%d+)"))
  local items = rapi.captionItems(tl, track)
  local before = lines(itm.Editor.PlainText)
  print("captions on track", #items, "lines", #before)

  -- delete caption 5 on the timeline
  local victim = items[5]
  print("deleting", victim.data.text)
  tl:DeleteClips({ victim.item }, false)
  local fps = rapi.fps(tl)
  local function tc(frames)
    local n = math.floor(fps + 0.5)
    local s = math.floor(frames / n)
    return string.format("%02d:%02d:%02d:%02d", math.floor(s / 3600), math.floor(s / 60) % 60, s % 60, frames % n)
  end
  tl:SetCurrentTimecode(tc(victim.s))
  bmd.wait(2.2)
  ui.poll()
  local after = lines(itm.Editor.PlainText)
  local gone = true
  for _, l in ipairs(after) do if l == victim.data.text then gone = false end end
  print("lines", #before, "->", #after, "victim line gone:", gone)
  print("status:", itm.Status.Text)

  -- refit: pretend caption 8 was 40 frames longer when styled
  local x = items[8]
  local comp = x.item:GetFusionCompByIndex(1)
  local data = comp:GetData(style.DATA_KEY)
  local dur = x.item:GetDuration()
  data.dur = dur + 40
  comp:SetData(style.DATA_KEY, data)
  local tool = style.textTool(comp)
  tool.Opacity1 = nil
  tool:SetInput("Opacity1", 1)
  print("refit", rapi.refitItem(x.item))
  local keys = {}
  local spline = tool.Opacity1:GetConnectedOutput()
  for f in pairs((spline and spline:GetTool():GetKeyFrames()) or {}) do keys[#keys + 1] = f end
  table.sort(keys)
  print("dur", dur, "opacity keys", table.concat(keys, ","), "data.dur now", comp:GetData(style.DATA_KEY).dur)

  -- apply to track must not bring caption 5 back
  itm.Size.Value = itm.Size.Value + 0.005
  fire("Size", "ValueChanged")
  fire("Restyle", "Clicked")
  print("apply:", itm.Status.Text)
  local now = rapi.captionItems(tl, track)
  local back = false
  for _, it in ipairs(now) do if it.data.text == victim.data.text then back = true end end
  print("items", #items, "->", #now, "deleted caption came back:", back)

  -- playhead highlight + inspector sync on caption 3
  local target = now[3]
  tl:SetCurrentTimecode(tc(target.s + 5))
  bmd.wait(2.2)
  ui.poll()
  print("info:", itm.EditorInfo.Text)
  local c3 = target.item:GetFusionCompByIndex(1)
  style.setText(c3, style.textTool(c3), "Changed in the Inspector")
  bmd.wait(2.2)
  ui.poll()
  print("line 3 now:", lines(itm.Editor.PlainText)[3])
  fire("DavinciCaptions", "Close")
end)
if not ok then print("ERROR", err) end
project:SetCurrentTimeline(original)
print("deleted copy", mp:DeleteTimelines({ tl }), "current", project:GetCurrentTimeline():GetName())
