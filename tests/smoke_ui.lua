-- Build the panel against the open Resolve without showing it, then drive the
-- handlers directly: load (estimated), generate, restyle, save/delete preset.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/smoke_ui.lua <repo>/src
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
dofile(arg[1] .. "/../tests/guard.lua")(resolve)
local fu = resolve:Fusion()
local ui = require("captions.ui")
local win, itm = ui.run(resolve, fu)
print("built", win ~= nil, "presets", itm.Preset:Count() or "?", "fonts", itm.Font:Count() or "?")
print("status", itm.Status.Text, "tools", itm.ToolsInfo.Text)

local function fire(id, event, ev)
  local fn = win.On[id] and win.On[id][event]
  if not fn then print("no handler", id, event) return end
  fn(ev or {})
  -- run whatever the handler queued for the timer
  for _ = 1, 3 do
    ui.runPending()
  end
end

itm.Timing.CurrentIndex = 1
fire("Load", "Clicked")
print("after load:", itm.Status.Text, "|", itm.EditorInfo.Text)
print((itm.Editor.PlainText or ""):sub(1, 200))

itm.Preset.CurrentIndex = 5
fire("Preset", "CurrentIndexChanged")
print("preset now", itm.PresetName.Text, itm.Mode.CurrentText)

local tl = resolve:GetProjectManager():GetCurrentProject():GetCurrentTimeline()
for i = tl:GetTrackCount("video"), 2, -1 do tl:DeleteTrack("video", i) end
fire("Generate", "Clicked")
print("generate:", itm.Status.Text)

itm.Preset.CurrentIndex = 1
fire("Preset", "CurrentIndexChanged")
fire("Restyle", "Clicked")
print("restyle:", itm.RestyleTrack.CurrentText, itm.Status.Text)

itm.PresetName.Text = "Smoke Test"
itm.Size.Value = 0.08
fire("Save", "Clicked")
print("save:", itm.Status.Text, itm.Preset.CurrentText)
fire("Delete", "Clicked")
print("delete:", itm.Status.Text, itm.Preset.CurrentText)
