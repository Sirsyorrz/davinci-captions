-- Show the panel for a few seconds (for screenshots), on a given tab and
-- optionally with the colour picker open.
--   DAVINCI_CAPTIONS_SMOKE=1 fuscript -l lua tests/show_ui.lua <repo>/src <tab 0-2> <seconds> [picker]
io.stdout:setvbuf("no")
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
local ui = require("captions.ui")
local win, itm, disp = ui.run(resolve, resolve:Fusion())
local tab = tonumber(arg[2]) or 0
itm.Tabs.CurrentIndex = tab
itm.Pages.CurrentIndex = tab
win:Show()
win:Raise()
if arg[4] == "picker" then
  if arg[5] then itm.Color.Text = arg[5] end
  win.On.ColorSwatch.Clicked({})
end
local uim = resolve:Fusion().UIManager
local quit = uim:Timer({ ID = "ShowQuit", Interval = math.floor((tonumber(arg[3]) or 5) * 1000), SingleShot = true })
local previous = disp.On.Timeout
function disp.On.Timeout(ev)
  if ev and ev.who == "ShowQuit" then
    print("info:", itm.EditorInfo.Text)
    print("status:", itm.Status.Text)
    print("picker hex:", ui.colourItems.PickHex.Text)
    disp:ExitLoop()
  elseif previous then
    previous(ev)
  end
end
quit:Start()
disp:RunLoop()
ui.colourWin:Hide()
win:Hide()
