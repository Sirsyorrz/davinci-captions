-- The panel in a throwaway project built from tests/fixtures/subs.srt: a
-- word typed into the list reaches the timeline by itself, then the window
-- stays open for `seconds` so the right-click menu can be tried by hand.
-- Line positions in the editor (window-global) are printed for that.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/smoke_menu.lua <repo>/src <repo>/tests/fixtures/subs.srt [seconds]
io.stdout:setvbuf("no")
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
local fu = resolve:Fusion()
local pm = resolve:GetProjectManager()
local NAME = "dc-menu-smoke"
pm:CloseProject(pm:GetCurrentProject())
pm:DeleteProject(NAME)
local project = assert(pm:CreateProject(NAME))
local mp = project:GetMediaPool()
local tl = mp:CreateEmptyTimeline("menu")
project:SetCurrentTimeline(tl)
tl:AddTrack("subtitle")
mp:AppendToTimeline({ mp:ImportMedia({ arg[2] })[1] })
resolve:OpenPage("edit")

local util = require("captions.util")
-- the panel saves its settings as it goes; the user's are put back after
local settingsFile = util.join(util.dataDir(), "settings.lua")
local savedSettings = util.read(settingsFile)
local ui = require("captions.ui")
local rapi = require("captions.resolve")
local pipeline = require("captions.pipeline")
local win, itm, disp = ui.run(resolve, fu)
local function fire(id, event)
  win.On[id][event]({})
  for _ = 1, 3 do ui.runPending() end
end
fire("Load", "Clicked")
fire("Generate", "Clicked")
print("generate:", itm.Status.Text)
local track = tonumber(itm.Status.Text:match("on V(%d+)"))

local fails = 0
local function check(cond, msg)
  print((cond and "ok   " or "FAIL ") .. msg)
  if not cond then fails = fails + 1 end
end

local function clipText(k)
  local x = pipeline.clipIndex(tl, ui.state(), itm.Editor.PlainText, ui.currentPreset())[k]
  return x and select(3, rapi.clipText(x.item)), x
end

win:Show()
local steps, tick = {}, 0
local orig = disp.On.Timeout
local t = fu.UIManager:Timer({ ID = "Drive", Interval = 1000 })
local lastStatus
function disp.On.Timeout(ev)
  if not (ev and ev.who == "Drive") then return orig(ev) end
  tick = tick + 1
  if steps[tick] then steps[tick]() end
  if itm.Status.Text ~= lastStatus then
    lastStatus = itm.Status.Text
    print(string.format("[%ds] status: %s", tick, lastStatus))
  end
  if tick >= tonumber(arg[3] or 12) then disp:ExitLoop() end
end

steps[1] = function()
  local lines = {}
  for l in (itm.Editor.PlainText .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = l end
  itm.Editor:Find(lines[3])
  itm.Editor:MoveCursor("StartOfLine", "MoveAnchor")
  itm.Editor:InsertPlainText("WOW ")
  print("typed WOW into line 3")
end
steps[4] = function()
  local shown = clipText(3)
  check(shown and shown:lower():match("^wow") ~= nil, "typed word is on the timeline: " .. tostring(shown))
end
steps[5] = function()
  local origin = itm.Editor:MapToGlobal({ 0, 0 })
  local last, rows = nil, {}
  for y = 0, 200 do
    local a = itm.Editor:AnchorAt({ 8, y })
    if a ~= last and a ~= "" then rows[#rows + 1] = a .. "@" .. y end
    last = a
  end
  print("READY editor origin", origin[1], origin[2], "lines", table.concat(rows, " "))
end

t:Start()
disp:RunLoop()
t:Stop()

local counts = {}
for v = 1, tl:GetTrackCount("video") do counts[#counts + 1] = string.format("V%d=%d", v, #(tl:GetItemListInTrack("video", v) or {})) end
print("tracks", table.concat(counts, " "))
local shown, x = clipText(2)
print("caption 2 is on V" .. tostring(x and x.track), shown)
win.On.DavinciCaptions.Close({})
win:Hide()
print(fails == 0 and "ALL OK" or (fails .. " FAILED"))
if savedSettings then util.write(settingsFile, savedSettings) end
if os.getenv("KEEP") == nil then
  os.remove(util.join(util.dataDir(), "sessions", tl:GetUniqueId():gsub("[^%w%-]", "_") .. "-1.lua"))
  pm:CloseProject(project)
  pm:DeleteProject(NAME)
end
