-- Accurate load, edit, close, reopen, load again; then measure how far the
-- generated captions run past the subtitles they came from.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/smoke_session.lua <repo>/src
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
dofile(arg[1] .. "/../tests/guard.lua")(resolve)
local fu = resolve:Fusion()
local ui = require("captions.ui")

local function open()
  for name in pairs(package.loaded) do
    if name == "captions.ui" then package.loaded[name] = nil end
  end
  ui = require("captions.ui")
  return ui.run(resolve, fu)
end

local function fire(win, id, event)
  win.On[id][event]({})
  for _ = 1, 3 do ui.runPending() end
end

local win, itm = open()
print("open 1:", itm.Status.Text)
itm.Timing.CurrentIndex = 0
fire(win, "Timing", "CurrentIndexChanged")
local t0 = os.time()
fire(win, "Load", "Clicked")
print("load 1:", os.time() - t0 .. "s", itm.Status.Text)
local edited = itm.Editor.PlainText:gsub("\n", " ", 1)
itm.Editor.PlainText = edited
fire(win, "DavinciCaptions", "Close")

win, itm = open()
print("open 2:", itm.Status.Text)
print("edits kept:", itm.Editor.PlainText == edited)
t0 = os.time()
fire(win, "Load", "Clicked")
print("load 2:", os.time() - t0 .. "s", itm.Status.Text)
print("edits kept after load:", itm.Editor.PlainText == edited)

fire(win, "Regroup", "Clicked")
local tl = resolve:GetProjectManager():GetCurrentProject():GetCurrentTimeline()
for i = tl:GetTrackCount("video"), 2, -1 do tl:DeleteTrack("video", i) end
fire(win, "Generate", "Clicked")
print("generate:", itm.Status.Text)

local fps = tonumber(tl:GetSetting("timelineFrameRate"))
local subs = tl:GetItemListInTrack("subtitle", 1)
local worst, total, n = 0, 0, 0
for _, it in ipairs(tl:GetItemListInTrack("video", 2)) do
  local s, e = it:GetStart(), it:GetEnd()
  local subEnd
  for _, sub in ipairs(subs) do
    if sub:GetStart() < e and sub:GetEnd() > s then subEnd = math.max(subEnd or 0, sub:GetEnd()) end
  end
  if subEnd then
    local over = (e - subEnd) / fps
    worst = math.max(worst, over)
    total, n = total + over, n + 1
  end
end
print(string.format("caption end vs last subtitle end: worst %+.2fs, average %+.2fs over %d captions", worst, total / math.max(n, 1), n))
