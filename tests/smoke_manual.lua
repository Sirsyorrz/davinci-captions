-- Hand-made Text+ on a caption track and deleted caption clips through
-- several Applies, a preset change and a panel restart, then a custom
-- animation captured from a keyframed Text+. Runs on a throwaway copy of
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
local sync = require("captions.sync")

local tl = original:DuplicateTimeline("dc-manual-test")
project:SetCurrentTimeline(tl)
local function mark(to)
  for _ = 1, 20 do tl:SetMarkInOut(0, to) if rapi.markRange(tl) then return end bmd.wait(0.25) end
end
mark(9000)

local function lines(t)
  local out = {}
  for l in (t .. "\n"):gmatch("([^\n]*)\n") do if l:match("%S") then out[#out + 1] = l end end
  return out
end
local function has(list, s)
  for _, l in ipairs(list) do if sync.key(l) == sync.key(s) then return true end end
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
  local function look(item)
    local c = item:GetFusionCompByIndex(1)
    local t = style.textTool(c)
    return t:GetInput("Font"), string.format("%.4f", t:GetInput("Size")), (style.getText(c, t):gsub("\n", " / "))
  end

  itm.Timing.CurrentIndex = 1
  fire("Timing", "CurrentIndexChanged")
  fire("Load", "Clicked")
  fire("Generate", "Clicked")
  print("generate:", itm.Status.Text)
  local track = tonumber(itm.Status.Text:match("on V(%d+)"))
  local items = rapi.captionItems(tl, track)
  local presetFont = itm.Font.CurrentText

  -- own clips: a fresh Text+, a copy of a caption, a copy with new text
  local template = rapi.ensureTemplate(project, pipeline.assets().drb)
  local lastEnd = items[#items].e
  local function addClip(at, len)
    local placed = mp:AppendToTimeline({ { mediaPoolItem = template, startFrame = 0, endFrame = len, trackIndex = track, recordFrame = at } })
    return placed and placed[1]
  end
  local fresh = addClip(lastEnd + 30, 60)
  local fc = fresh:GetFusionCompByIndex(1)
  style.textTool(fc):SetInput("Font", "Open Sans")
  style.setText(fc, style.textTool(fc), "made by hand")
  local copy = addClip(lastEnd + 120, 60)
  local cc = copy:GetFusionCompByIndex(1)
  cc:SetData(style.DATA_KEY, items[2].data)
  style.setText(cc, style.textTool(cc), items[2].data.text)
  local edited = addClip(lastEnd + 210, 60)
  local ec = edited:GetFusionCompByIndex(1)
  ec:SetData(style.DATA_KEY, items[3].data)
  style.setText(ec, style.textTool(ec), "copied then edited")
  mark(lastEnd + 400)
  local function alive(item)
    for _, it in ipairs(tl:GetItemListInTrack("video", track) or {}) do
      if it:GetUniqueId() == item:GetUniqueId() then return true end
    end
    return false
  end

  fire("Restyle", "Clicked")
  print("1 apply:", itm.Status.Text)
  local list = lines(itm.Editor.PlainText)
  print("  in list:", has(list, "made by hand"), has(list, "copied then edited"), "| kept:", alive(fresh), alive(copy), alive(edited))
  local f1, s1, t1 = look(fresh)
  print("  fresh (want " .. presetFont .. ", made by hand):", f1, s1, t1, "| starts at", fresh:GetStart(), "want", lastEnd + 30)

  -- delete captions: one plain, one whose line was edited, and the edited copy
  local now = rapi.captionItems(tl, track)
  local plain, rewritten = now[5], now[7]
  local edits = {}
  for _, l in ipairs(lines(itm.Editor.PlainText)) do
    edits[#edits + 1] = sync.key(l) == sync.key(rewritten.data.text) and "a line edited in the list" or l
  end
  itm.Editor.PlainText = table.concat(edits, "\n")
  print("  deleting:", plain.data.text, "|", rewritten.data.text, "| copied then edited")
  tl:DeleteClips({ plain.item, rewritten.item, edited }, false)
  fire("Restyle", "Clicked")
  print("2 apply:", itm.Status.Text)
  list = lines(itm.Editor.PlainText)
  local back = has(list, plain.data.text) or has(list, "a line edited in the list") or has(list, "copied then edited")
  print("  deleted lines back in list:", back, "| clips", #(tl:GetItemListInTrack("video", track) or {}))
  local placedBack = false
  for _, x in ipairs(rapi.captionItems(tl, track)) do
    local k = sync.key(x.data.text)
    if k == sync.key(plain.data.text) or k == sync.key("a line edited in the list") or k == sync.key("copied then edited") then placedBack = true end
  end
  print("  deleted clips placed again:", placedBack)

  -- change the preset look: own clips follow it
  itm.Size.Value = itm.Size.Value + 0.01
  fire("Size", "ValueChanged")
  fire("Restyle", "Clicked")
  print("3 apply after size change:", itm.Status.Text)
  local f2, s2, t2 = look(fresh)
  print("  fresh:", f2, s2, t2, "| copy:", look(copy))

  -- panel closed, a clip deleted, panel reopened
  fire("DavinciCaptions", "Close")
  local victim = rapi.captionItems(tl, track)[2]
  print("  closed, deleting:", victim.data.text)
  tl:DeleteClips({ victim.item }, false)
  win, itm = ui.run(resolve, fu)
  for _ = 1, 3 do ui.runPending() end
  fire("Restyle", "Clicked")
  print("4 apply after reopen:", itm.Status.Text)
  list = lines(itm.Editor.PlainText)
  local count = 0
  for _, l in ipairs(list) do if sync.key(l) == sync.key(victim.data.text) then count = count + 1 end end
  print("  copies of that text in list (want 1, the copy clip):", count, "| own clips alive:", alive(fresh), alive(copy))

  -- track colour and Apply to selected
  local function midSize(item)
    local c = item:GetFusionCompByIndex(1)
    local t = style.textTool(c)
    local o = (c:GetAttrs() or {}).COMPN_GlobalStart or 0
    return string.format("%.4f", t:GetInput("Size", o + math.floor(item:GetDuration() / 2)))
  end
  print("colour: combo", itm.TrackColour.CurrentText, "| track", rapi.trackColour(tl, track), "| fresh clip", fresh:GetClipColor())
  itm.TrackColour.CurrentText = "Navy"
  fire("TrackColour", "CurrentIndexChanged")
  local allNavy = true
  for _, it in ipairs(tl:GetItemListInTrack("video", track)) do if it:GetClipColor() ~= "Navy" then allNavy = false end end
  print("  after picking Navy:", itm.Status.Text, "| every clip Navy", allNavy)
  fire("RestyleSelected", "Clicked")
  print("  apply to selected with nothing selected:", itm.Status.Text)
  local caps = rapi.captionItems(tl, track)
  local a3, a5 = caps[3].item, caps[5].item
  print("  sizes before: cap3", midSize(a3), "cap5", midSize(a5), "fresh", midSize(fresh))
  itm.Size.Value = itm.Size.Value + 0.02
  fire("Size", "ValueChanged")
  local done, skipped = pipeline.applySelected({ a3, fresh }, ui.currentPreset())
  print("  apply to selected {cap3, fresh}:", done, skipped)
  print("  sizes after: cap3", midSize(a3), "cap5 (unselected)", midSize(a5), "fresh", midSize(fresh), "| fresh text", (select(3, look(fresh))))

  -- custom animation from a keyframed Text+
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
  itm.PresetName.Text = "Smoke Custom"
  fire("CaptureAnim", "Clicked")
  print("capture:", itm.Status.Text)
  fire("Restyle", "Clicked")
  print("5 apply custom:", itm.Status.Text)
  local t4 = rapi.captionItems(tl, track)[4]
  local c4 = t4.item:GetFusionCompByIndex(1)
  local x4 = style.textTool(c4)
  local o4 = (c4:GetAttrs() or {}).COMPN_GlobalStart or 0
  local d4 = t4.item:GetDuration()
  print("  caption 4 AngleY", x4:GetInput("AngleY", o4), x4:GetInput("AngleY", o4 + math.floor(d4 / 2)), x4:GetInput("AngleY", o4 + d4 - 1))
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
