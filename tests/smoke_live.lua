-- Edits in the list going straight to the timeline, and moving caption
-- clips between tracks. Runs in a throwaway project built from
-- tests/fixtures/subs.srt, deleted afterwards.
--   fuscript -l lua tests/smoke_live.lua <repo>/src <repo>/tests/fixtures/subs.srt
io.stdout:setvbuf("no")
package.path = arg[1] .. "/?.lua;" .. package.path
local resolve = bmd.scriptapp("Resolve")
local pm = resolve:GetProjectManager()
local before = pm:GetCurrentProject()
local beforeName = before and before:GetName()
local NAME = "dc-live-smoke"
pm:CloseProject(pm:GetCurrentProject())
pm:DeleteProject(NAME)
local project = assert(pm:CreateProject(NAME))
local mp = project:GetMediaPool()
local tl = mp:CreateEmptyTimeline("live")
project:SetCurrentTimeline(tl)
tl:AddTrack("subtitle")
local srt = mp:ImportMedia({ arg[2] })[1]
mp:AppendToTimeline({ srt })

local pipeline = require("captions.pipeline")
local presets = require("captions.presets")
local rapi = require("captions.resolve")
local style = require("captions.style")
local text = require("captions.text")
local sync = require("captions.sync")

local fails = 0
local function check(cond, msg)
  print((cond and "ok   " or "FAIL ") .. msg)
  if not cond then fails = fails + 1 end
end

local function lines(t)
  local out = {}
  for l in (t .. "\n"):gmatch("([^\n]*)\n") do out[#out + 1] = l end
  if out[#out] == "" then out[#out] = nil end
  return out
end

local function flat(s) return table.concat(text.words(s or ""), " ") end

local preset = presets.find("YouTube Clean")
local state = pipeline.load(tl, 1)
local editor = pipeline.regroup(state, rapi.fps(tl), preset)
local track = pipeline.generate(resolve, project, tl, state, editor, preset)
local function count(t) return #(tl:GetItemListInTrack("video", t) or {}) end
print("generated", count(track), "clips on V" .. track)

-- every caption in the list has a clip showing its words
local function consistent(label, ed)
  local idx = pipeline.clipIndex(tl, state, ed, preset)
  local n, bad = 0, {}
  for k, line in ipairs(pipeline.captionLines(lines(ed))) do
    n = n + 1
    local x = idx[k]
    local shown
    if x then shown = select(3, rapi.clipText(x.item)) end
    if not x or sync.key(shown) ~= sync.key(lines(ed)[line]) then
      if #bad == 0 then print("     first off", k, x and x.track, string.format("%q", tostring(shown)), string.format("%q", lines(ed)[line])) end
      bad[#bad + 1] = k
    end
  end
  check(#bad == 0, string.format("%s: %d captions all on the timeline with their words%s", label, n,
    #bad > 0 and (" (off: " .. table.concat(bad, ",", 1, math.min(#bad, 10)) .. ")") or ""))
end
consistent("after generate", editor)

local function edit(label, fn)
  local l = lines(editor)
  fn(l)
  local new = table.concat(l, "\n")
  local t0 = os.clock()
  local r, err = pipeline.liveEdit(project, tl, state, editor, new, preset)
  local ms = (os.clock() - t0) * 1000
  check(r ~= nil, label .. " ran" .. (err and (": " .. err) or ""))
  if r then
    print(string.format("     retexted %d added %d removed %d untouched %d failed %d%s  (%.0f ms cpu)", r.retexted, r.added, r.removed,
      r.untouched, r.failed, r.tooBig and (" tooBig " .. r.tooBig) or "", ms))
  end
  editor = new
  return r
end

local function clipOf(k)
  return pipeline.clipIndex(tl, state, editor, preset)[k]
end

local total = count(track)
local r = edit("word edit", function(l) l[5] = l[5]:gsub("^(%S+)", "CHANGED") end)
check(r.retexted == 1 and count(track) == total, "word edit retexts one clip in place")
local _, _, shown = rapi.clipText(clipOf(5).item)
check(flat(shown):match("^CHANGED") ~= nil, "clip 5 shows the new word: " .. flat(shown))
consistent("after word edit", editor)

local data = clipOf(5).item:GetFusionCompByIndex(1):GetData(style.DATA_KEY)
check(type(data.preset) == "table" and data.preset.name == "YouTube Clean", "clip remembers its preset")

r = edit("split", function(l)
  local ws = text.words(l[8])
  local half = math.floor(#ws / 2)
  l[8] = table.concat(ws, " ", 1, half) .. "\n" .. table.concat(ws, " ", half + 1)
end)
check(count(track) == total + 1, "split adds a clip (" .. count(track) .. ")")
consistent("after split", editor)

r = edit("merge", function(l) l[10] = l[10] .. " " .. l[11]; table.remove(l, 11) end)
check(count(track) == total, "merge removes a clip (" .. count(track) .. ")")
consistent("after merge", editor)

r = edit("delete line", function(l) table.remove(l, 3) end)
check(count(track) == total - 1, "deleting a line deletes its clip")
consistent("after delete", editor)

r = edit("blank line", function(l) table.insert(l, 6, "") end)
check(r.added == 0 and r.removed == 0 and count(track) == total - 1, "a blank line changes nothing")

local moveK = 6
local x = clipOf(moveK)
local t0 = os.clock()
local moved, newTrack, problems = pipeline.moveClips(project, tl, state, { x }, nil)
print(string.format("     move took %.0f ms cpu", (os.clock() - t0) * 1000))
check(moved == 1 and count(newTrack) == 1 and count(track) == total - 2, "moved caption " .. moveK .. " to new V" .. tostring(newTrack))
check(clipOf(moveK) and clipOf(moveK).track == newTrack, "the list follows it there")
consistent("after move", editor)

local res = pipeline.reconcile(tl, state)
check(#res.deleted == 0 and #res.found == 0, "reconcile sees no deletions or strays after the move")

local lineOf = pipeline.captionLines(lines(editor))
r = edit("word edit on moved clip", function(l) l[lineOf[moveK]] = "moved and edited " .. l[lineOf[moveK]] end)
check(r.retexted == 1 and count(newTrack) == 1, "edit reaches the moved clip")
consistent("after edit on moved", editor)

moved = pipeline.moveClips(project, tl, state, { clipOf(moveK + 1) }, newTrack)
check(moved == 1 and count(newTrack) == 2, "second caption moved onto the same track")
local blocked, _, why = pipeline.moveClips(project, tl, state, { clipOf(moveK + 2) }, track)
check(blocked == 0, "moving onto its own track does nothing")

r = edit("insert line", function(l) table.insert(l, lineOf[12] + 1, "a brand new caption typed here") end)
check(r.added == 1, "typed line is placed")
consistent("after insert", editor)

local trackBefore = count(track)
r = edit("mass delete", function(l) for _ = 1, 25 do table.remove(l, 20) end end)
check(r.tooBig and count(track) == trackBefore, "big change is left for Apply")

print(fails == 0 and "ALL OK" or (fails .. " FAILED"))
pm:CloseProject(project)
pm:DeleteProject(NAME)
if beforeName then pm:LoadProject(beforeName) end
