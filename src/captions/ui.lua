local util = require("captions.util")
local text = require("captions.text")
local presets = require("captions.presets")
local pipeline = require("captions.pipeline")
local rapi = require("captions.resolve")
local session = require("captions.session")
local chunk = require("captions.chunk")
local preview = require("captions.preview")
local style = require("captions.style")
local sync = require("captions.sync")
local colour = require("captions.colour")

local M = {}

local SETTINGS_FILE = util.join(util.dataDir(), "settings.lua")

local function loadSettings()
  local s = util.deserialize(util.read(SETTINGS_FILE)) or {}
  local merged = util.merge({ preset = "YouTube Clean" }, s)
  -- left over from accurate timing, which was removed
  merged.tools, merged.language, merged.timing = nil, nil, nil
  return merged
end

local function saveSettings(s)
  util.mkdir(util.dataDir())
  util.write(SETTINGS_FILE, util.serialize(s))
end

local function getPath(t, path)
  for part in path:gmatch("[^%.]+") do
    if type(t) ~= "table" then return nil end
    t = t[part]
  end
  return t
end

local function setPath(t, path, value)
  local parts = {}
  for part in path:gmatch("[^%.]+") do parts[#parts + 1] = part end
  for i = 1, #parts - 1 do
    t[parts[i]] = t[parts[i]] or {}
    t = t[parts[i]]
  end
  t[parts[#parts]] = value
end

-- Form fields bound to preset values: { path, widget id, kind, extra }
local FIELDS = {
  { "look.size", "Size", "double" },
  { "look.color", "Color", "hex" },
  { "look.tracking", "Tracking", "double" },
  { "look.y", "PosY", "double" },
  { "look.case", "Case", "choice", presets.CASES },
  { "look.stripPunctuation", "StripPunct", "check" },
  { "look.outline.on", "OutlineOn", "check" },
  { "look.outline.color", "OutlineColor", "hex" },
  { "look.outline.thickness", "OutlineThickness", "double" },
  { "look.shadow.on", "ShadowOn", "check" },
  { "look.shadow.color", "ShadowColor", "hex" },
  { "look.shadow.opacity", "ShadowOpacity", "double" },
  { "look.shadow.softness", "ShadowSoftness", "double" },
  { "look.shadow.angle", "ShadowAngle", "int" },
  { "look.shadow.distance", "ShadowDistance", "double" },
  { "look.box.on", "BoxOn", "check" },
  { "look.box.color", "BoxColor", "hex" },
  { "look.box.opacity", "BoxOpacity", "double" },
  { "look.box.padding", "BoxPadding", "double" },
  { "look.box.perLine", "BoxPerLine", "check" },
  { "layout.maxCharsPerLine", "MaxChars", "int" },
  { "layout.maxLines", "MaxLines", "int" },
  { "layout.maxWords", "MaxWords", "int" },
  { "layout.maxSeconds", "MaxSeconds", "double" },
  { "layout.minSeconds", "MinSeconds", "double" },
  { "layout.lingerSeconds", "Linger", "double" },
  { "layout.fillGapSeconds", "FillGap", "double" },
  { "animation.mode", "Mode", "choice", presets.MODES },
  { "animation.inStyle", "InStyle", "choice", presets.IN_STYLES },
  { "animation.inFrames", "InFrames", "int" },
  { "animation.outStyle", "OutStyle", "choice", presets.OUT_STYLES },
  { "animation.outFrames", "OutFrames", "int" },
  { "animation.highlightColor", "HighlightColor", "hex" },
  { "animation.popFrom", "PopFrom", "int" },
  { "animation.popPeak", "PopPeak", "int" },
  { "animation.popPeakAt", "PopPeakAt", "int" },
}

local SPLIT_FIELDS = { MaxChars = true, MaxLines = true, MaxWords = true, MaxSeconds = true }

local EDITOR_TEXT = "#D6D6D6"
local MENU_SLOTS = 16

local function escapeHtml(s)
  return (s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

-- The editor's text with every line wrapped in a link naming its line, so a
-- right-click can be traced to a line: the TextEdit has no way to tell a
-- script where its cursor or scroll position is, but it can name the link
-- under a point. Lines are joined with <br> in a pre body so the plain text
-- reads back exactly as it went in.
local function anchoredHtml(lines)
  local out = {}
  for i, line in ipairs(lines) do
    out[i] = line:match("%S") and string.format('<a href="L%d" style="color:%s;text-decoration:none">%s</a>', i, EDITOR_TEXT, escapeHtml(line))
      or escapeHtml(line)
  end
  return '<body style="white-space:pre">' .. table.concat(out, "<br>") .. "</body>"
end

local function splitAll(s)
  local lines = {}
  for line in (s .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
  return lines
end

local function indexOf(list, value)
  for i, v in ipairs(list) do if v == value then return i end end
  return 1
end

function M.run(resolve, fu)
  local ui = fu.UIManager
  local disp = bmd.UIDispatcher(ui)
  -- Events from windows owned by other scripts reach every dispatcher, and
  -- Resolve's Dispatch errors on unknown windows, which ends RunLoop.
  local dispatch = type(disp) == "table" and disp.Dispatch
  if type(dispatch) == "function" then
    rawset(disp, "Dispatch", function(self, ev)
      if ev and ev.window and type(self._data) == "table" and rawget(self._data, ev.window) == nil then return end
      return dispatch(self, ev)
    end)
  end
  local settings = loadSettings()
  local fonts = {}
  for family, styles in pairs(fu.FontManager:GetFontList() or {}) do
    local list = {}
    for st in pairs(styles) do list[#list + 1] = st end
    table.sort(list)
    fonts[family] = list
  end
  local families = {}
  for family in pairs(fonts) do families[#families + 1] = family end
  table.sort(families)

  local presetList = presets.all()
  local current
  local state

  local function L(text, w) return ui:Label({ Text = text, Weight = 0, MinimumSize = { w or 90, 0 } }) end
  local function row(...) return ui:HGroup({ Weight = 0 }, { ... }) end

  local captionsPage = ui:VGroup({
    ui:Label({ Text = "One caption per line: edit words, or move line breaks to merge and split. Timeline edits sync back here.",
      Weight = 0, ToolTip = "Timing follows the words. Captions you delete, move or trim on the timeline are updated here too. The caption under the playhead is highlighted." }),
    ui:TextEdit({ ID = "Editor", Font = ui:Font({ Family = "Monospace", PixelSize = 13 }), LineWrapMode = "NoWrap",
      ContextMenuPolicy = "CustomContextMenu", AcceptRichText = false,
      ToolTip = "Right-click a caption to move its clip to another track or jump to it.",
      StyleSheet = "QTextEdit { color: " .. EDITOR_TEXT .. "; selection-background-color: #FFD400; selection-color: #111111; }" }),
    row(ui:Button({ ID = "Regroup", Text = "Re-split captions",
      ToolTip = "Throw away the lines above and split the subtitles into captions again, using the Layout settings on the Style tab (characters per line, lines, max words, seconds). Use it after changing those settings." }),
      ui:Button({ ID = "ResolveLines", Text = "Use Resolve's lines",
        ToolTip = "One caption per subtitle, split and timed exactly like Resolve's subtitle track. Replaces the lines above." }),
      ui:Button({ ID = "ReadTimeline", Text = "Read from timeline",
        ToolTip = "Rebuild the lines above from the caption Text+ on the timeline, on every caption track, with the timing they have there. Use it when the list and the timeline have drifted apart. Replaces the lines above; nothing on the timeline changes." }),
      ui:Label({ ID = "EditorInfo", Text = "" })),
  })

  -- Style tab: every row has the same columns with the same weights, so they
  -- line up. Fixed pixel sizes are avoided; Resolve's layout doesn't reserve
  -- room for them and neighbours end up drawn on top of each other.
  local WL, WF = 2, 3
  -- Resolve's layout splits a row's width by Weight and ignores minimum
  -- sizes, drawing neighbours over anything that wants more. Combos ask for
  -- the width of their longest item (every installed font), so they are told
  -- to size to a few characters instead.
  local function blank(w) return ui:Label({ Text = "", Weight = w }) end
  local function SL(text, tip) return ui:Label({ Text = text, Weight = WL, ToolTip = tip }) end
  local function dbl(id, min, max, step, decimals, tip)
    return ui:DoubleSpinBox({ ID = id, Minimum = min, Maximum = max, SingleStep = step, Decimals = decimals or 3, Weight = WF, ToolTip = tip })
  end
  local function int(id, min, max, tip) return ui:SpinBox({ ID = id, Minimum = min, Maximum = max, Weight = WF, ToolTip = tip }) end
  local function combo(id)
    return ui:ComboBox({ ID = id, Weight = WF, SizeAdjustPolicy = "AdjustToMinimumContentsLengthWithIcon", MinimumContentsLength = 6 })
  end
  local function check(id, label, tip, w)
    return ui:CheckBox({ ID = id, Text = label, ToolTip = tip, Weight = w or WL })
  end
  local function hex(id)
    return ui:HGroup({ Weight = WF }, {
      ui:Button({ ID = id .. "Swatch", Text = "", ToolTip = "Pick a colour", Weight = 0, MinimumSize = { 34, 22 }, MaximumSize = { 34, 22 } }),
      ui:LineEdit({ ID = id, ToolTip = "Colour as hex, e.g. #FFD400", Weight = 1 }),
    })
  end
  -- label, field, label, field, label, field, extra
  local function srow(cells)
    local weights = { WL, WF, WL, WF, WL, WF, WL }
    local children = {}
    for i = 1, 7 do children[i] = cells[i] or blank(weights[i]) end
    return ui:HGroup({ Weight = 0 }, children)
  end
  local function heading(t) return ui:Label({ Text = "<b>" .. t .. "</b>", Weight = 0 }) end
  local function pct(id, min, max, tip)
    return ui:SpinBox({ ID = id, Minimum = min, Maximum = max, Suffix = "%", Weight = WF, ToolTip = tip })
  end
  local POP_FROM_TIP = "Pop: size the caption starts at, as a percent of its final size"
  local POP_PEAK_TIP = "Pop: how big it overshoots before settling (100% = no overshoot)"
  local POP_AT_TIP = "Pop: when the overshoot peaks, as a percent of the In frames"
  local CUSTOM_TIP = "Keyframe a Text+ on the timeline (Title tab in the Inspector: size, position, rotation, opacity, anything), select it and press this. "
    .. "Keys in the first half of the clip become the In animation, keys in the second half the Out animation. Set In or Out to custom to use them; Frames stretches them."
  local SHADOW_ANGLE_TIP = "Where the light comes from, as in Photoshop: 0 is the right, 90 the top. 135 casts the shadow down and to the right"
  local SHADOW_DISTANCE_TIP = "How far the shadow falls from the text"
  local SHADOW_SIZE_TIP = "How soft the shadow is (0 is a hard edge)"
  local GAP_TIP = "Gaps between captions shorter than this (seconds) are closed so text doesn't blink off"
  local HOLD_TIP = "Seconds a caption stays up after its last word"

  local stylePage = ui:VGroup({
    ui:HGroup({ Weight = 0 }, { check("LivePreview", "Preview on the timeline at the playhead",
      "Puts one caption on a Caption Preview track at the playhead and keeps it updated as you change anything here. Removed when you close this window.", 1) }),
    ui:VGap(6),
    heading("Text"),
    srow({ SL("Font"), combo("Font"), SL("Style"), combo("FontStyle") }),
    srow({ SL("Size"), dbl("Size", 0.01, 0.5, 0.005, 3), SL("Tracking"), dbl("Tracking", 0.5, 3, 0.05, 2),
      SL("Height", "Where the caption sits: 0 is the bottom of the frame, 1 the top"), dbl("PosY", 0, 1, 0.01, 2, "Where the caption sits: 0 is the bottom of the frame, 1 the top") }),
    srow({ SL("Colour"), hex("Color"), SL("Case"), combo("Case"), nil, nil, nil }),
    srow({ nil, check("StripPunct", "Remove punctuation", nil, WF) }),
    ui:VGap(6),
    heading("Effects"),
    srow({ check("OutlineOn", "Outline"), hex("OutlineColor"), SL("Thickness"), dbl("OutlineThickness", 0, 0.5, 0.01) }),
    srow({ check("ShadowOn", "Shadow"), hex("ShadowColor"), SL("Opacity"), dbl("ShadowOpacity", 0, 1, 0.05, 2),
      SL("Size", SHADOW_SIZE_TIP), dbl("ShadowSoftness", 0, 50, 1, 1, SHADOW_SIZE_TIP) }),
    srow({ nil, nil, SL("Angle", SHADOW_ANGLE_TIP), ui:SpinBox({ ID = "ShadowAngle", Minimum = -180, Maximum = 180, Suffix = "\194\176", Wrapping = true, Weight = WF, ToolTip = SHADOW_ANGLE_TIP }),
      SL("Distance", SHADOW_DISTANCE_TIP), dbl("ShadowDistance", 0, 0.5, 0.001, 3, SHADOW_DISTANCE_TIP) }),
    srow({ check("BoxOn", "Box"), hex("BoxColor"), SL("Opacity"), dbl("BoxOpacity", 0, 1, 0.05, 2),
      SL("Padding"), dbl("BoxPadding", 0, 2, 0.05, 2), check("BoxPerLine", "Per line", "One box behind each line instead of one around the whole caption") }),
    ui:VGap(6),
    heading("Layout"),
    srow({ SL("Chars per line"), int("MaxChars", 8, 120), SL("Lines"), int("MaxLines", 1, 3),
      SL("Max words", "0 = no limit"), int("MaxWords", 0, 30, "0 = no limit") }),
    srow({ SL("Max seconds"), dbl("MaxSeconds", 0.5, 20, 0.5, 1), SL("Min seconds"), dbl("MinSeconds", 0.1, 5, 0.1, 1),
      SL("Hold after", HOLD_TIP), dbl("Linger", 0, 3, 0.1, 1, HOLD_TIP) }),
    srow({ SL("Bridge gaps", GAP_TIP), dbl("FillGap", 0, 3, 0.1, 1, GAP_TIP) }),
    ui:VGap(6),
    heading("Animation"),
    srow({ SL("Words"), combo("Mode"), SL("Highlight"), hex("HighlightColor") }),
    srow({ SL("In"), combo("InStyle"), SL("Frames"), int("InFrames", 0, 60) }),
    srow({ SL("Out"), combo("OutStyle"), SL("Frames"), int("OutFrames", 0, 60) }),
    srow({ SL("Pop start", POP_FROM_TIP), pct("PopFrom", 5, 100, POP_FROM_TIP), SL("Pop peak", POP_PEAK_TIP), pct("PopPeak", 100, 250, POP_PEAK_TIP),
      SL("Peak at", POP_AT_TIP), pct("PopPeakAt", 5, 95, POP_AT_TIP) }),
    ui:HGroup({ Weight = 0 }, {
      SL("Custom", CUSTOM_TIP),
      ui:Button({ ID = "CaptureAnim", Text = "From selected Text+", Weight = WF, ToolTip = CUSTOM_TIP }),
      ui:Label({ ID = "AnimInfo", Text = "", Weight = WL * 3 + WF * 2, ToolTip = CUSTOM_TIP }),
    }),
    ui:Label({ ID = "CapturedInfo", Text = "", WordWrap = true, Weight = 0 }),
    ui:VGap(0, 1),
  })

  local win = disp:AddWindow({
    ID = "DavinciCaptions",
    WindowTitle = "DaVinci Captions",
    Geometry = { 160, 100, 920, 780 },
    -- the editor passes right-clicks up to the window
    Events = { MousePress = true, Close = true },
  }, ui:VGroup({
    row(L("Subtitles"), ui:ComboBox({ ID = "SubTrack" }), ui:Button({ ID = "Load", Text = "Load subtitles" })),
    row(L("Preset"), ui:ComboBox({ ID = "Preset" }), ui:LineEdit({ ID = "PresetName", PlaceholderText = "Preset name" }),
      ui:Button({ ID = "Save", Text = "Save", ToolTip = "Save the Style tab as a preset with this name, in " .. presets.dir() }), ui:Button({ ID = "Capture", Text = "Use selected Text+" }), ui:Button({ ID = "Delete", Text = "Delete" })),
    ui:TabBar({ ID = "Tabs", Weight = 0 }),
    ui:Stack({ ID = "Pages" }, { captionsPage, stylePage }),
    row(ui:Button({ ID = "Generate", Text = "Generate captions", MinimumSize = { 160, 28 } }), ui:HGap(20),
      L("Update", 50), ui:ComboBox({ ID = "RestyleTrack" }),
      ui:ComboBox({ ID = "TrackColour", ToolTip = "Colour of the clips on this caption track (Resolve doesn't let scripts set the track header colour, so every clip on the track gets it). Changes straight away." }),
      ui:Button({ ID = "Restyle", Text = "Apply to track",
        ToolTip = "Restyle every caption on this track with the current preset and place any lines of the Captions list that aren't on the timeline. Edits to the list already reach the timeline as you type; this is for style changes and big edits. Limited to In/Out when set." }),
      ui:Button({ ID = "RestyleSelected", Text = "Apply to selected",
        ToolTip = "Restyle only the Text+ clips selected on the timeline with the current preset, keeping their timing. Words fixed in their lines of the Captions list are applied too; no clips are added or removed." })),
    ui:Label({ ID = "Status", Text = "", WordWrap = true, Weight = 0 }),
  }))
  local timer = ui:Timer({ ID = "Work", Interval = 50, SingleShot = true })
  local previewTimer = ui:Timer({ ID = "Preview", Interval = 150, SingleShot = true })
  -- list edits go to the timeline once typing pauses
  local liveTimer = ui:Timer({ ID = "Live", Interval = 1000, SingleShot = true })
  local runLive
  local pollTimer = ui:Timer({ ID = "Poll", Interval = 400 })
  local poll

  local updatePreview

  local itm = win:GetItems()
  for _, name in ipairs({ "Captions", "Style" }) do itm.Tabs:AddTab(name) end

  local function status(msg)
    itm.Status.Text = msg or ""
  end

  -- Long jobs run from a timer so the status line repaints first.
  local pending
  local function later(msg, fn)
    status(msg)
    pending = fn
    timer:Start()
  end
  local function runPending()
    local fn = pending
    pending = nil
    if fn then
      local ok, err = pcall(fn)
      if not ok then status("Error: " .. tostring(err)) end
    end
  end
  -- timers report through the dispatcher, not the window
  function disp.On.Timeout(ev)
    if ev and ev.who == "Preview" then
      if updatePreview then updatePreview() end
    elseif ev and ev.who == "Live" then
      if runLive then runLive() end
    elseif ev and ev.who == "Poll" then
      if poll then poll() end
    elseif not ev or not ev.who or ev.who == "Work" then
      runPending()
    end
  end
  M.runPending = runPending

  local function fillCombo(combo, items, labels)
    combo:Clear()
    for _, v in ipairs(items) do combo:AddItem(labels and labels[v] or v) end
  end

  for _, f in ipairs(FIELDS) do
    if f[3] == "choice" then
      local labels = f[2] == "Mode" and presets.MODE_LABELS or (f[2] == "InStyle" or f[2] == "OutStyle") and presets.STYLE_LABELS or nil
      fillCombo(itm[f[2]], f[4], labels)
    end
  end
  fillCombo(itm.Font, families)

  local function timeline()
    local _, tl = rapi.context(resolve)
    return tl
  end

  local showingColour = false
  local function selectedTrack()
    return tonumber((itm.RestyleTrack.CurrentText or ""):match("^V(%d+)"))
  end

  local function showTrackColour()
    local tl = timeline()
    local track = selectedTrack()
    local colour = tl and track and rapi.trackColour(tl, track) or "None"
    showingColour = true
    if itm.TrackColour:Count() == 0 then
      itm.TrackColour:AddItem("None")
      for _, c in ipairs(rapi.CLIP_COLOURS) do itm.TrackColour:AddItem(c) end
    end
    itm.TrackColour.CurrentText = colour
    showingColour = false
  end

  -- Refilled when tracks change: Create Subtitles from Audio puts new
  -- subtitles on a new subtitle track, which the list has to show (and pick,
  -- when the one selected is empty).
  local trackShape
  local function refreshTracks(selectV)
    local tl = timeline()
    local oldSub = itm.SubTrack:Count() > 0 and itm.SubTrack.CurrentIndex + 1 or nil
    local oldV = selectV or selectedTrack()
    itm.SubTrack:Clear()
    itm.RestyleTrack:Clear()
    trackShape = nil
    if not tl then return end
    local subs = rapi.subtitleTracks(tl)
    local subPick, firstFull
    for i, t in ipairs(subs) do
      itm.SubTrack:AddItem(string.format("%d: %s (%s)", t.index, t.name, t.count == 0 and "empty" or t.count))
      if t.index == oldSub and t.count > 0 then subPick = i end
      if not firstFull and t.count > 0 then firstFull = i end
    end
    subPick = subPick or firstFull or (oldSub and oldSub <= #subs and oldSub) or 1
    if #subs > 0 then itm.SubTrack.CurrentIndex = subPick - 1 end
    local pick, n = 0, 0
    for _, t in ipairs(rapi.captionTracks(tl)) do
      if t.name ~= preview.TRACK_NAME then
        itm.RestyleTrack:AddItem("V" .. t.index .. ": " .. t.name)
        if t.index == oldV then pick = n elseif not oldV and t.name == rapi.TRACK_NAME then pick = n end
        n = n + 1
      end
    end
    itm.RestyleTrack.CurrentIndex = pick
    showTrackColour()
  end

  -- Track counts, names and subtitle counts, to notice when they change.
  local function shapeOf(tl)
    local parts = { tl:GetUniqueId(), tl:GetTrackCount("video") }
    for i = 1, tl:GetTrackCount("video") do parts[#parts + 1] = tl:GetTrackName("video", i) end
    for _, t in ipairs(rapi.subtitleTracks(tl)) do parts[#parts + 1] = t.name .. "=" .. t.count end
    return table.concat(parts, "|")
  end

  local function fillStyles(family, wanted)
    itm.FontStyle:Clear()
    local styles = fonts[family] or { wanted or "Regular" }
    for _, st in ipairs(styles) do itm.FontStyle:AddItem(st) end
    itm.FontStyle.CurrentIndex = indexOf(styles, wanted) - 1
  end

  local loading = false
  local setSwatchLater
  local putText

  local function showCustom(p)
    local c = p.animation.custom
    if not c then
      itm.AnimInfo.Text = "none captured yet"
      return
    end
    local ids = {}
    for id in pairs(c.inputs or {}) do ids[#ids + 1] = id end
    table.sort(ids)
    itm.AnimInfo.Text = string.format("in %d frames, out %d frames: %s", c.inLen or 0, c.outLen or 0, table.concat(ids, ", "))
  end
  local function presetToForm(p)
    loading = true
    itm.PresetName.Text = p.name
    if not fonts[p.look.font] then
      itm.Font:AddItem(p.look.font)
      families[#families + 1] = p.look.font
    end
    itm.Font.CurrentIndex = indexOf(families, p.look.font) - 1
    fillStyles(p.look.font, p.look.style)
    for _, f in ipairs(FIELDS) do
      local w, v = itm[f[2]], getPath(p, f[1])
      if f[3] == "double" or f[3] == "int" then w.Value = v or 0
      elseif f[3] == "hex" then
        w.Text = v or "#FFFFFF"
        if setSwatchLater then setSwatchLater(f[2]) end
      elseif f[3] == "check" then w.Checked = v and true or false
      elseif f[3] == "choice" then w.CurrentIndex = indexOf(f[4], v) - 1 end
    end
    itm.CapturedInfo.Text = p.captured
      and "This preset uses a Text+ you styled in Resolve: its font, colours, effects and keyframes come from that clip, so the look fields above are ignored. Layout and the word modes still apply."
      or ""
    itm.Delete.Enabled = not p.builtin
    showCustom(p)
    loading = false
  end

  local function formToPreset(p)
    p.look.font = itm.Font.CurrentText
    p.look.style = itm.FontStyle.CurrentText
    for _, f in ipairs(FIELDS) do
      local w = itm[f[2]]
      local v
      if f[3] == "double" or f[3] == "int" then v = w.Value
      elseif f[3] == "hex" then
        v = w.Text:upper()
        if not v:match("^#%x%x%x%x%x%x$") then v = getPath(p, f[1]) end
      elseif f[3] == "check" then v = w.Checked
      elseif f[3] == "choice" then v = f[4][w.CurrentIndex + 1] end
      setPath(p, f[1], v)
    end
    return p
  end

  local function selectPreset(name)
    presetList = presets.all()
    itm.Preset:Clear()
    local pick = 1
    for i, p in ipairs(presetList) do
      itm.Preset:AddItem(p.builtin and p.name or (p.name .. "  (yours)"))
      if p.name == name then pick = i end
    end
    current = util.copy(presetList[pick])
    itm.Preset.CurrentIndex = pick - 1
    presetToForm(current)
  end

  local function persist()
    settings.preset = current and current.name or settings.preset
    saveSettings(settings)
  end

  local playheadCaption, selectedLine
  local function editorInfo()
    if not state then
      itm.EditorInfo.Text = ""
      return
    end
    local lines = 0
    for line in (itm.Editor.PlainText .. "\n"):gmatch("([^\n]*)\n") do
      if line:match("%S") then lines = lines + 1 end
    end
    itm.EditorInfo.Text = string.format("%d captions%s", lines,
      playheadCaption and string.format(", at %d", playheadCaption) or "")
    itm.EditorInfo.ToolTip = string.format("%d words. The highlighted line is the caption under the playhead.", #state.words)
  end

  local function regroup()
    if not state then return end
    local tl = timeline()
    formToPreset(current)
    putText(pipeline.regroup(state, rapi.fps(tl), current))
    -- remembered so a later layout change can tell whether the list was
    -- hand-edited since
    state.split = itm.Editor.PlainText
    editorInfo()
  end

  -- Captions under the playhead come from the list, rebuilt only when the
  -- list, layout or timeline pins changed.
  local previewCache = {}
  local function previewCaptions(tl)
    if not state then return nil end
    local key = itm.Editor.PlainText .. "\0" .. util.serialize(current.layout) .. "\0" .. util.serialize(current.look)
      .. "\0" .. util.serialize(state.pins or {})
    if previewCache.key ~= key then
      local words, caps = chunk.fromEditorText(itm.Editor.PlainText, state.words)
      previewCache = { key = key, captions = #caps > 0 and rapi.buildCaptions(words, caps, rapi.fps(tl), current, state.pins) or {} }
    end
    return previewCache.captions
  end

  function updatePreview()
    if not itm.LivePreview.Checked then return end
    formToPreset(current)
    local project, tl = rapi.context(resolve)
    if not tl then return end
    local ok, err = pcall(function()
      local template = assert(rapi.ensureTemplate(project, pipeline.assets().drb))
      local frame = preview.playhead(tl)
      local ps, pe = preview.span(tl)
      local caption = preview.captionAt(previewCaptions(tl), frame, rapi.fps(tl), current, ps and { s = ps, e = pe })
      local restoreMarks = rapi.saveMarks(tl)
      local shown, why = preview.show(project, tl, template, caption, current, pipeline.assets().base)
      restoreMarks()
      if not shown then error(why or "could not style the preview") end
      preview.centre(tl, caption, current)
    end)
    if not ok then status("Preview failed: " .. tostring(err)) end
  end

  local function schedulePreview()
    if itm.LivePreview.Checked then previewTimer:Start() end
  end

  -- Colours: each swatch opens a picker with basic colours, recent picks,
  -- hue/saturation/brightness and RGB sliders and a hex box.
  local function setSwatch(id)
    local r, g, b = colour.parse(itm[id].Text)
    if r then
      itm[id .. "Swatch"].StyleSheet = "background-color: " .. colour.hex(r, g, b) .. "; border: 1px solid #888; border-radius: 3px;"
    end
  end

  local COLOUR_IDS = {}
  for _, f in ipairs(FIELDS) do
    if f[3] == "hex" then COLOUR_IDS[#COLOUR_IDS + 1] = f[2] end
  end

  -- Colour picker: a saturation/brightness field with a hue bar under it
  -- (drag in the field), hex and RGB boxes, basic colours and recent picks.
  local RECENT, PALETTE_COLS = 12, 12
  local function chip(id)
    return ui:Button({ ID = id, Text = "", Weight = 0, MinimumSize = { 28, 22 }, MaximumSize = { 28, 22 } })
  end
  local paletteRows = {}
  for r = 0, #colour.PALETTE / PALETTE_COLS - 1 do
    local row = {}
    for c = 1, PALETTE_COLS do row[c] = chip("Basic" .. (r * PALETTE_COLS + c)) end
    row[#row + 1] = ui:HGap(0, 1)
    paletteRows[#paletteRows + 1] = ui:HGroup({ Weight = 0 }, row)
  end
  local recentRow = {}
  for i = 1, RECENT do recentRow[i] = chip("Recent" .. i) end
  recentRow[#recentRow + 1] = ui:HGap(0, 1)
  local function channel(id) return ui:SpinBox({ ID = id, Minimum = 0, Maximum = 255, Weight = 1 }) end

  local pickerLayout = {
    ui:HGroup({ Weight = 1 }, {
      ui:VGroup({ Weight = 1 }, {
        ui:Label({ ID = "NewSwatch", Text = "", Weight = 3, ToolTip = "New colour" }),
        ui:Label({ ID = "OldSwatch", Text = "", Weight = 1, ToolTip = "The colour before you opened this" }),
      }),
      ui:Label({ ID = "SVField", Text = "", Weight = 5, ToolTip = "Click or drag to pick saturation and brightness" }),
    }),
    ui:Slider({ ID = "Hue", Minimum = 0, Maximum = 359, Orientation = "Horizontal", Weight = 0, ToolTip = "Hue" }),
    ui:HGroup({ Weight = 0 }, {
      ui:Label({ Text = "Hex", Weight = 0 }), ui:LineEdit({ ID = "PickHex", Weight = 2 }), ui:HGap(16),
      ui:Label({ Text = "R", Weight = 0 }), channel("R"),
      ui:Label({ Text = "G", Weight = 0 }), channel("G"),
      ui:Label({ Text = "B", Weight = 0 }), channel("B"),
    }),
    ui:Label({ Text = "Basic colours", Weight = 0 }),
  }
  for _, r in ipairs(paletteRows) do pickerLayout[#pickerLayout + 1] = r end
  pickerLayout[#pickerLayout + 1] = ui:Label({ Text = "Recent", Weight = 0 })
  pickerLayout[#pickerLayout + 1] = ui:HGroup({ Weight = 0 }, recentRow)
  pickerLayout[#pickerLayout + 1] = ui:HGroup({ Weight = 0 }, { ui:HGap(0, 1),
    ui:Button({ ID = "PickCancel", Text = "Cancel" }), ui:Button({ ID = "PickOK", Text = "OK" }) })

  local colourWin = disp:AddWindow({ ID = "CaptionsColour", WindowTitle = "Select colour", Geometry = { 360, 200, 560, 600 },
    Events = { MousePress = true, MouseMove = true, MouseRelease = true, Resize = true, Close = true } }, ui:VGroup(pickerLayout))
  local colourItems = colourWin:GetItems()
  local colourTarget
  local pick = { R = 255, G = 255, B = 255, H = 0, S = 0, V = 100 }

  for i, hx in ipairs(colour.PALETTE) do
    colourItems["Basic" .. i].StyleSheet = "background-color: " .. hx .. "; border: 1px solid #555; border-radius: 2px;"
    colourItems["Basic" .. i].ToolTip = hx
  end
  colourItems.Hue.StyleSheet = "QSlider::groove:horizontal { height: 16px; border-radius: 8px; background: qlineargradient(x1:0, y1:0, x2:1, y2:0, "
    .. "stop:0 #FF0000, stop:0.167 #FFFF00, stop:0.333 #00FF00, stop:0.5 #00FFFF, stop:0.667 #0000FF, stop:0.833 #FF00FF, stop:1 #FF0000); }"
    .. " QSlider::handle:horizontal { background: transparent; border: 3px solid #f4f4f4; width: 14px; height: 14px; margin: -2px 0; border-radius: 10px; }"

  local function showRecent()
    local recent = settings.recentColours or {}
    for i = 1, RECENT do
      local hx = recent[i]
      colourItems["Recent" .. i].StyleSheet = hx and ("background-color: " .. hx .. "; border: 1px solid #555; border-radius: 2px;")
        or "border: 1px dashed #555; border-radius: 2px;"
      colourItems["Recent" .. i].ToolTip = hx or ""
    end
  end

  -- The field is an image regenerated for each change; Qt caches images by
  -- path, so every render gets a new file name.
  local fieldDir = util.join(util.dataDir(), "picker")
  local fieldRenders, fieldKey = 0, nil
  local fieldPrefix = "field" .. os.time() .. "-"
  local function removeFields()
    for i = math.max(1, fieldRenders - 3), fieldRenders do os.remove(util.join(fieldDir, fieldPrefix .. i .. ".bmp")) end
  end
  local function drawField()
    local size = colourItems.SVField:Size() or {}
    local w, h = math.max(40, size[1] or 0), math.max(40, size[2] or 0)
    local key = table.concat({ pick.H, pick.S, pick.V, w, h }, ",")
    if key == fieldKey then return end
    fieldKey = key
    util.mkdir(fieldDir)
    fieldRenders = fieldRenders + 1
    local file = util.join(fieldDir, fieldPrefix .. fieldRenders .. ".bmp")
    util.write(file, colour.svField(pick.H, w, h, pick.S, pick.V))
    colourItems.SVField.StyleSheet = "border-image: url('" .. file:gsub("\\", "/") .. "') 0 0 0 0 stretch stretch;"
    if fieldRenders > 3 then os.remove(util.join(fieldDir, fieldPrefix .. (fieldRenders - 3) .. ".bmp")) end
  end

  -- Widget events arrive after the value is set, so each handler only acts
  -- on values that differ from `pick`; values set here come back as no-ops.
  local function refreshPicker()
    for _, id in ipairs({ "R", "G", "B" }) do
      if colourItems[id].Value ~= pick[id] then colourItems[id].Value = pick[id] end
    end
    if colourItems.Hue.Value ~= pick.H then colourItems.Hue.Value = pick.H end
    local hx = colour.hex(pick.R, pick.G, pick.B)
    local typed = colour.parse(colourItems.PickHex.Text) and colour.hex(colour.parse(colourItems.PickHex.Text))
    if typed ~= hx then colourItems.PickHex.Text = hx end
    colourItems.NewSwatch.StyleSheet = "background-color: " .. hx .. "; border: 1px solid #555;"
    drawField()
  end

  local function fromHsv()
    pick.R, pick.G, pick.B = colour.hsvToRgb(pick.H, pick.S, pick.V)
    refreshPicker()
  end

  local function pickRgb(r, g, b)
    pick.R, pick.G, pick.B = r, g, b
    pick.H, pick.S, pick.V = colour.rgbToHsv(r, g, b, pick.H, pick.S)
    refreshPicker()
  end

  -- Mouse positions come relative to the window. The field's Pos() is
  -- relative to the window's content area, which is inset by the layout
  -- margin; the full-width hue bar gives that margin.
  local dragging = false
  local function fieldPoint(ev)
    local win2, hue = colourWin:Size(), colourItems.Hue:Size()
    local margin = (win2[1] - hue[1]) / 2
    local p, size = colourItems.SVField:Pos(), colourItems.SVField:Size()
    return ev.Pos[1] - margin - p[1], ev.Pos[2] - margin - p[2], size[1], size[2]
  end
  local function pickAt(ev)
    local x, y, w, h = fieldPoint(ev)
    local s, v = colour.svAt(x, y, w, h)
    if s ~= pick.S or v ~= pick.V then
      pick.S, pick.V = s, v
      fromHsv()
    end
  end

  function colourWin.On.CaptionsColour.MousePress(ev)
    local x, y, w, h = fieldPoint(ev)
    if x >= 0 and y >= 0 and x < w and y < h then
      dragging = true
      pickAt(ev)
    end
  end

  function colourWin.On.CaptionsColour.MouseMove(ev)
    if dragging then pickAt(ev) end
  end

  function colourWin.On.CaptionsColour.MouseRelease()
    dragging = false
  end

  function colourWin.On.CaptionsColour.Resize()
    drawField()
  end

  function colourWin.On.Hue.ValueChanged()
    local h = math.floor(colourItems.Hue.Value + 0.5)
    if h ~= pick.H then
      pick.H = h
      fromHsv()
    end
  end

  for _, id in ipairs({ "R", "G", "B" }) do
    colourWin.On[id].ValueChanged = function()
      local v = math.floor(colourItems[id].Value + 0.5)
      if v ~= pick[id] then
        local rgb = { R = pick.R, G = pick.G, B = pick.B }
        rgb[id] = v
        pickRgb(rgb.R, rgb.G, rgb.B)
      end
    end
  end

  function colourWin.On.PickHex.TextChanged()
    local r, g, b = colour.parse(colourItems.PickHex.Text)
    if r and (r ~= pick.R or g ~= pick.G or b ~= pick.B) then pickRgb(r, g, b) end
  end

  for i, hx in ipairs(colour.PALETTE) do
    colourWin.On["Basic" .. i].Clicked = function() pickRgb(colour.parse(hx)) end
  end
  for i = 1, RECENT do
    colourWin.On["Recent" .. i].Clicked = function()
      local hx = (settings.recentColours or {})[i]
      if hx then pickRgb(colour.parse(hx)) end
    end
  end

  local function openPicker(id)
    colourTarget = id
    local r, g, b = colour.parse(itm[id].Text)
    r, g, b = r or 255, g or 255, b or 255
    colourItems.OldSwatch.StyleSheet = "background-color: " .. colour.hex(r, g, b) .. "; border: 1px solid #555;"
    showRecent()
    colourWin:Show()
    colourWin:Raise()
    fieldKey = nil
    pickRgb(r, g, b)
  end

  for _, id in ipairs(COLOUR_IDS) do
    win.On[id .. "Swatch"].Clicked = function() openPicker(id) end
  end

  function colourWin.On.PickOK.Clicked()
    local hx = colour.hex(pick.R, pick.G, pick.B)
    if colourTarget then
      itm[colourTarget].Text = hx
      setSwatch(colourTarget)
    end
    local recent = { hx }
    for _, old in ipairs(settings.recentColours or {}) do
      if old ~= hx and #recent < RECENT then recent[#recent + 1] = old end
    end
    settings.recentColours = recent
    saveSettings(settings)
    colourWin:Hide()
  end

  function colourWin.On.PickCancel.Clicked()
    colourWin:Hide()
  end

  function colourWin.On.CaptionsColour.Close()
    colourWin:Hide()
  end

  M.setSwatch = setSwatch

  -- Playhead tracking. The editor's TextChanged also fires for changes made
  -- here, so those are flagged and don't count as the user typing.
  local lastTyped, settingText = 0, false

  local function editorLines()
    local lines = {}
    for line in (itm.Editor.PlainText .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
    return lines
  end

  -- The lines as last set here (what the editor's links number) and the
  -- list the timeline matches (what the next live edit is worked out from).
  local anchored, lastPushed = {}, ""

  function putText(newText)
    settingText = true
    anchored = splitAll(newText)
    itm.Editor.HTML = anchoredHtml(anchored)
    settingText = false
    lastPushed = newText
    previewCache = {}
    selectedLine = nil
  end
  local setEditorText = putText

  -- line number of the k-th caption (blank lines don't make captions)
  local function lineOfCaption(lines, k)
    local n = 0
    for i, line in ipairs(lines) do
      if line:match("%S") then
        n = n + 1
        if n == k then return i end
      end
    end
  end

  local function countPlain(hay, needle)
    local n, pos = 0, 1
    hay, needle = hay:lower(), needle:lower()
    while true do
      local a, b = hay:find(needle, pos, true)
      if not a then return n end
      n, pos = n + 1, b + 1
    end
  end

  -- Select a caption line and keep it mid-view, using Find, the only cursor
  -- control the TextEdit exposes. Back up to the top, step forward to the
  -- line half a screen below (the view scrolls it to the bottom), then step
  -- back to the target, which is now in the middle. Each step counts the
  -- copies of the searched text in between, since Find matches anywhere.
  local EDITOR_LINE_PX = 17
  local function selectLine(lines, target)
    local editor = itm.Editor
    local first
    for i, line in ipairs(lines) do if line:match("%S") then first = i break end end
    if not first or not lines[target] or not lines[target]:match("%S") then return end
    for _ = 1, 200 do
      if not editor:Find(lines[first], { FindBackward = true }) then break end
    end
    local size = editor:Size()
    local half = math.max(1, math.floor(((size and size[2] or 400) / EDITOR_LINE_PX) / 2) - 1)
    local below = target
    for i = math.min(#lines, target + half), target, -1 do
      if lines[i]:match("%S") then below = i break end
    end
    if below > first then
      local between = table.concat(lines, "\n", first + 1, below - 1)
      for _ = 1, countPlain(between, lines[below]) + 1 do
        if not editor:Find(lines[below]) then return end
      end
    else
      editor:Find(lines[first])
    end
    if below > target then
      local span = table.concat(lines, "\n", target, below - 1)
      for _ = 1, countPlain(span, lines[target]) do
        if not editor:Find(lines[target], { FindBackward = true }) then return end
      end
    end
  end

  local function sameWords(a, b)
    local wa, wb = text.words(a or ""), text.words(b or "")
    if #wa ~= #wb then return false end
    for i = 1, #wa do
      if text.key(wa[i]) ~= text.key(wb[i]) then return false end
    end
    return true
  end

  local function saveSession(tl)
    if tl and state then session.save(tl, state.track, state, itm.Editor.PlainText) end
  end

  -- Words changed on the caption clip under the playhead (in the Inspector)
  -- are copied into the matching line of the list.
  local function syncFromInspector(tl, captions)
    local item = tl:GetCurrentVideoItem()
    if not item or item:GetFusionCompCount() == 0 then return end
    local where = item:GetTrackTypeAndIndex()
    local trackIndex = type(where) == "table" and where[2]
    if trackIndex and tl:GetTrackName("video", trackIndex) == preview.TRACK_NAME then return end
    local comp = item:GetFusionCompByIndex(1)
    local data = comp and comp:GetData(style.DATA_KEY)
    if type(data) ~= "table" or not data.text then return end
    local tool = style.textTool(comp)
    local now = tool and style.getText(comp, tool)
    if not now or sameWords(now, data.text) then return end
    local start = item:GetStart()
    for _, c in ipairs(captions) do
      if c.s == start then
        local lines = editorLines()
        local i = lineOfCaption(lines, c.line)
        if not i or not sameWords(lines[i], data.text) then return end
        local flat = text.trim((now:gsub("%s+", " ")))
        lines[i] = flat
        local rec = pipeline.findRecord(state, item:GetUniqueId())
        if rec and rec.seg then
          pipeline.setManualText(state, rec, flat)
        else
          sync.rekey(state, sync.key(data.text), c.origS, sync.key(flat))
        end
        setEditorText(table.concat(lines, "\n"))
        data.text = flat
        comp:SetData(style.DATA_KEY, data)
        saveSession(tl)
        editorInfo()
        playheadCaption, selectedLine = nil, nil
        status("Updated caption " .. c.line .. " in the list from the Inspector: " .. flat)
        return
      end
    end
  end

  -- Apply what pipeline.reconcile found: drop lines whose clips were deleted,
  -- add captions for clips made by hand, and report moves and trims (already
  -- pinned and refitted).
  local notText = {}
  local function timelineChanged(tl, res)
    local found = {}
    for _, f in ipairs(res.found or {}) do
      if not notText[f.id] then found[#found + 1] = f end
    end
    if #res.deleted == 0 and #res.changed == 0 and #res.cleared == 0 and #found == 0 then return false end
    previewCache = {}
    local msgs = {}
    if #res.deleted > 0 then
      local captions = previewCaptions(tl) or {}
      local lines = editorLines()
      local drop, n = {}, 0
      local fps = rapi.fps(tl)
      local taken, capOf = pipeline.liveHandMade(state, itm.Editor.PlainText)
      for _, rec in ipairs(res.deleted) do
        local avail = {}
        for _, c in ipairs(captions) do
          local i = lineOfCaption(lines, c.line)
          avail[#avail + 1] = (i and not drop[i] and not taken[c.line]) and c or pipeline.NO_CAPTION
        end
        local k = pipeline.findDeleted(avail, rec, capOf, fps)
        local i = k and lineOfCaption(lines, captions[k].line)
        if rec.seg then pipeline.dropWords(state, rec.seg) end
        -- a line not found now (timing not loaded) stays a tombstone for Apply
        if i then
          drop[i], n = true, n + 1
          pipeline.clearTombstone(state, rec)
        end
      end
      if n > 0 then
        local kept = {}
        for i, line in ipairs(lines) do
          if not drop[i] then kept[#kept + 1] = line end
        end
        setEditorText(table.concat(kept, "\n"))
        msgs[#msgs + 1] = string.format("Removed %d caption%s you deleted on the timeline from the list.", n, n == 1 and "" or "s")
      end
    end
    if #found > 0 then
      local newText, n, noText = pipeline.adopt(state, itm.Editor.PlainText, found)
      for _, id in ipairs(noText) do notText[id] = true end
      if n > 0 then
        setEditorText(newText)
        msgs[#msgs + 1] = string.format("Added %d caption%s you made on the timeline to the list.", n, n == 1 and "" or "s")
      elseif #res.deleted == 0 and #res.changed == 0 and #res.cleared == 0 then
        return false
      end
    end
    if #res.changed > 0 then
      msgs[#msgs + 1] = string.format("Kept the timing of %d caption%s you moved or trimmed and fitted the animation to it.",
        #res.changed, #res.changed == 1 and "" or "s")
    end
    for _, t in ipairs(res.cleared) do
      msgs[#msgs + 1] = string.format("The captions placed on V%d are all gone, so that track is no longer followed.", t)
    end
    saveSession(tl)
    editorInfo()
    playheadCaption, selectedLine = nil, nil
    if #msgs > 0 then status(table.concat(msgs, " ")) end
    return true
  end

  local function catchUp(tl)
    if not state or not state.clips or not next(state.clips) then return end
    local ok, res = pcall(pipeline.reconcile, tl, state)
    if ok then timelineChanged(tl, res) end
  end

  local function plural(n, word) return string.format("%d %s%s", n, word, n == 1 and "" or "s") end

  local tooBigText
  function runLive()
    if not state or settingText then return end
    local now = itm.Editor.PlainText
    if now == lastPushed or now == tooBigText then return end
    if pending then return liveTimer:Start() end
    local project, tl = rapi.context(resolve)
    if not tl then return end
    formToPreset(current)
    local ok, r, err = pcall(pipeline.liveEdit, project, tl, state, lastPushed, now, current)
    if not ok or not r then return status("Could not update the timeline: " .. tostring(ok and err or r)) end
    if r.tooBig then
      tooBigText = now
      return status(string.format("%d captions changed at once, so the timeline was left as it was. Click Apply to track to update it.", r.tooBig))
    end
    lastPushed = now
    previewCache = {}
    saveSession(tl)
    local parts = {}
    if r.retexted > 0 then parts[#parts + 1] = plural(r.retexted, "caption") .. " updated" end
    if r.added > 0 or r.removed > 0 then
      parts[#parts + 1] = string.format("%s replaced by %d", plural(r.removed, "clip"), r.added)
    end
    if r.failed > 0 then parts[#parts + 1] = plural(r.failed, "caption") .. " could not be styled" end
    if #parts > 0 then
      status("On the timeline: " .. table.concat(parts, ", ") .. ".")
    elseif r.untouched > 0 then
      status("That line has no clip on the timeline yet; Generate or Apply to track places it.")
    end
  end

  -- Right-click menu: a popup window of buttons. Hidden buttons still take
  -- room in a Resolve window, so there is one window per number of entries.
  local menus, menuActions = {}, {}
  local function menuWith(n)
    if menus[n] then return menus[n] end
    local rows = { ui:Label({ ID = "MenuTitle", Text = "", Weight = 0,
      StyleSheet = "QLabel { color: #9A9A9A; padding: 4px 10px 6px 10px; }" }) }
    for i = 1, n do
      rows[#rows + 1] = ui:Button({ ID = "MenuItem" .. i, Text = "", Flat = true, Weight = 0,
        StyleSheet = "QPushButton { text-align: left; padding: 5px 10px; border: none; color: #E0E0E0; }"
          .. " QPushButton:hover { background-color: #3A5A8C; }" })
    end
    local id = "CaptionsMenu" .. n
    local w = disp:AddWindow({ ID = id, WindowFlags = { Popup = true }, Geometry = { 0, 0, 280, 40 + n * 30 },
      Events = { MousePress = true, KeyPress = true },
      StyleSheet = "QWidget { background-color: #262626; }" }, ui:VGroup({ Spacing = 0, Weight = 0 }, rows))
    -- While it's open the popup gets every click, also those outside it, but
    -- doesn't close on them by itself. A right-click on another line opens
    -- the menu there.
    w.On[id].MousePress = function(ev)
      local size = w:Size()
      local x, y = ev.Pos[1], ev.Pos[2]
      if x >= 0 and y >= 0 and x < size[1] and y < size[2] then return end
      w:Hide()
      if ev.Button == "RightButton" then win.On.DavinciCaptions.MousePress(ev) end
    end
    w.On[id].KeyPress = function(ev)
      if ev.Key == 16777216 then w:Hide() end
    end
    for i = 1, n do
      w.On["MenuItem" .. i].Clicked = function()
        w:Hide()
        local fn = menuActions[i]
        if fn then fn() end
      end
    end
    menus[n] = { win = w, items = w:GetItems() }
    return menus[n]
  end
  -- made up front: a window made while an event is handled shows up empty
  for n = 1, MENU_SLOTS do menuWith(n) end

  -- The line a link names, in the list as it is now: lines typed since the
  -- links were made shift the ones below them.
  local function currentLine(lines, old)
    local a, bo, bn = pipeline.changedRegion(anchored, lines)
    if old < a then return old end
    if old > bo then return old + (bn - bo) end
    if bn >= a then return math.min(old, bn) end
  end

  -- The TextEdit can't report its selection, so it is copied and read off
  -- the clipboard, and the user's clipboard put back.
  local function selectedText()
    local saved = bmd.getclipboard()
    bmd.setclipboard("")
    itm.Editor:Copy()
    local sel = bmd.getclipboard() or ""
    bmd.setclipboard(saved or "")
    sel = sel:gsub("\226\128\168", "\n"):gsub("\226\128\169", "\n"):gsub("\194\160", " ")
    return sel ~= "" and sel or nil
  end

  -- Lines covered by the copy of `sel` that includes line `around`, if any.
  local function selectedLines(lines, sel, around)
    local all = table.concat(lines, "\n")
    local span = select(2, sel:gsub("\n", ""))
    local pos, first, last = 1, 1, 1
    while true do
      local a = all:find(sel, pos, true)
      if not a then return nil end
      first = first + select(2, all:sub(last, a - 1):gsub("\n", ""))
      last = a
      -- a selection running onto the start of the next line doesn't take it
      local a2 = first + #sel:match("^\n*")
      local b2 = first + span - #sel:match("\n*$")
      if b2 >= a2 and around >= a2 and around <= b2 then return a2, b2 end
      pos = a + 1
    end
  end

  local function shorten(s, n)
    s = text.trim(s)
    return #s > n and (s:sub(1, n - 3) .. "...") or s
  end

  -- The clips of captions `ks`; a single caption whose clip is one of
  -- several selected on the timeline brings the others along.
  local function clipsOf(tl, ks)
    runLive()
    formToPreset(current)
    local index = pipeline.clipIndex(tl, state, itm.Editor.PlainText, current)
    local out = {}
    for _, k in ipairs(ks) do
      if index[k] then out[#out + 1] = index[k] end
    end
    if #ks == 1 and out[1] then
      local selected = {}
      for _, it in ipairs(tl:GetSelectedClips() or {}) do selected[it:GetUniqueId()] = true end
      if selected[out[1].id] then
        local more = {}
        for _, y in pairs(index) do
          if selected[y.id] then more[#more + 1] = y end
        end
        if #more > 1 then out = more end
      end
    end
    return out
  end

  local function moveTo(ks, toTrack)
    later("Moving " .. plural(#ks, "caption") .. "...", function()
      local project, tl = rapi.context(resolve)
      local clips = clipsOf(tl, ks)
      if #clips == 0 then
        return status(#ks == 1 and "That caption has no clip on the timeline yet; Generate or Apply to track places it."
          or "None of those captions have a clip on the timeline yet.")
      end
      local moving = {}
      for _, x in ipairs(clips) do
        if x.track ~= toTrack then moving[#moving + 1] = x end
      end
      if #moving == 0 then return status(string.format("Already on V%d.", toTrack)) end
      local moved, track, problems = pipeline.moveClips(project, tl, state, moving, toTrack)
      if not moved then return status("Error: " .. tostring(track)) end
      saveSession(tl)
      refreshTracks()
      local msg = string.format("Moved %s to V%d: %s.", plural(moved, "caption"), track, tl:GetTrackName("video", track) or "")
      if #problems > 0 then msg = msg .. string.format(" %d not moved: %s.", #problems, problems[1]) end
      if #clips < #ks then msg = msg .. string.format(" %d had no clip on the timeline.", #ks - #clips) end
      status(msg)
    end)
  end

  local function goTo(k)
    local _, tl = rapi.context(resolve)
    formToPreset(current)
    for _, c in ipairs(previewCaptions(tl) or {}) do
      if c.line == k then return preview.seek(tl, c.s) end
    end
  end

  -- Nothing here asks the timeline about clips: that waits until an entry
  -- is picked, so the menu opens straight away on long timelines.
  local function openMenu(old, at)
    local lines = editorLines()
    local i = currentLine(lines, old)
    if not i or #text.words(lines[i] or "") == 0 then return end
    local first, last = i, i
    local sel = selectedText()
    if sel then
      local a, b = selectedLines(lines, sel, i)
      if a then first, last = a, b end
    end
    local ks, lineOf = {}, pipeline.captionLines(lines)
    for k, line in ipairs(lineOf) do
      if line >= first and line <= last then ks[#ks + 1] = k end
    end
    if #ks == 0 then return end
    local _, tl = rapi.context(resolve)
    if not tl then return end
    local entries = {}
    if #ks == 1 then
      entries[#entries + 1] = { "Go to on the timeline", function() goTo(ks[1]) end }
    end
    for t = 1, tl:GetTrackCount("video") do
      local name = tl:GetTrackName("video", t) or ""
      if name ~= preview.TRACK_NAME and #entries < MENU_SLOTS - 1 then
        entries[#entries + 1] = { string.format("Move to V%d: %s", t, name), function() moveTo(ks, t) end }
      end
    end
    entries[#entries + 1] = { "Move to a new track", function() moveTo(ks, nil) end }
    local menu = menuWith(#entries)
    menu.items.MenuTitle.Text = escapeHtml(#ks > 1 and string.format("Captions %d to %d (%d)", ks[1], ks[#ks], #ks)
      or string.format("%d: %s", ks[1], shorten(lines[lineOf[ks[1]]], 40)))
    menuActions = {}
    for n, e in ipairs(entries) do
      menu.items["MenuItem" .. n].Text = e[1]
      menuActions[n] = e[2]
    end
    menu.win:Move({ at[1], at[2] })
    menu.win:Show()
    menu.win:Raise()
  end

  function win.On.DavinciCaptions.MousePress(ev)
    if ev.Button ~= "RightButton" or itm.Tabs.CurrentIndex ~= 0 or not state then return end
    local origin, size = itm.Editor:MapToGlobal({ 0, 0 }), itm.Editor:Size()
    local x, y = ev.GlobalPos[1] - origin[1], ev.GlobalPos[2] - origin[2]
    if x < 0 or y < 0 or x >= size[1] or y >= size[2] then return end
    -- start of the line, so a click past its end still finds it
    local old = tonumber((itm.Editor:AnchorAt({ 8, y }) or ""):match("^L(%d+)$"))
    if not old then return end
    local ok, err = pcall(openMenu, old, ev.GlobalPos)
    if not ok then status("Error: " .. tostring(err)) end
  end

  local lastShapeCheck = 0
  function poll()
    if settingText or pending then return end
    local _, tl = rapi.context(resolve)
    if not tl then return end
    if os.time() - lastShapeCheck >= 3 then
      lastShapeCheck = os.time()
      local shape = shapeOf(tl)
      if trackShape and shape ~= trackShape then refreshTracks() end
      trackShape = shape
    end
    if not state then return end
    local typing = os.time() - lastTyped < 2
    -- edits not yet on the timeline go first, so the list isn't rewritten
    -- from the timeline under them
    if not typing and itm.Editor.PlainText ~= lastPushed then runLive() end
    local frame = preview.playhead(tl)
    if not typing and state.clips and next(state.clips) then
      local ok, res = pcall(pipeline.reconcile, tl, state, frame, 8)
      if ok then timelineChanged(tl, res) end
    end
    local captions = previewCaptions(tl)
    if not captions or #captions == 0 then return end
    if not typing then pcall(syncFromInspector, tl, captions) end
    captions = previewCaptions(tl)
    local k = sync.bisect(captions, frame, function(c) return c.s end)
    local c = captions[k]
    local line = c and frame >= c.s and frame < c.e and c.line or nil
    if line ~= playheadCaption then
      playheadCaption = line
      editorInfo()
    end
    -- In a gap the last caption before the playhead stays highlighted.
    local shown = c and c.line
    if shown == selectedLine or typing then return end
    selectedLine = shown
    local lines = editorLines()
    local i = shown and lineOfCaption(lines, shown)
    if i then pcall(selectLine, lines, i) end
  end

  local function removePreview()
    local _, tl = rapi.context(resolve)
    if tl then pcall(preview.remove, tl) end
  end

  local function layoutChanged(id)
    if not SPLIT_FIELDS[id] or not state then return end
    if itm.Editor.PlainText == state.split then
      regroup()
      local _, tl = rapi.context(resolve)
      if tl then session.save(tl, state.track, state, itm.Editor.PlainText) end
      status("Captions re-split with the new layout.")
    else
      status("Layout changed. You've edited the captions list, so it was left alone: click Re-split captions on the Captions tab to apply the layout (this replaces your edits).")
    end
  end

  for _, f in ipairs(FIELDS) do
    local id = f[2]
    local event = (f[3] == "double" or f[3] == "int") and "ValueChanged"
      or f[3] == "hex" and "TextChanged"
      or f[3] == "check" and "Clicked"
      or "CurrentIndexChanged"
    win.On[id][event] = function()
      if f[3] == "hex" then setSwatch(id) end
      if loading then return end
      formToPreset(current)
      layoutChanged(id)
      schedulePreview()
    end
  end

  function win.On.FontStyle.CurrentIndexChanged()
    if loading then return end
    schedulePreview()
  end

  function win.On.LivePreview.Clicked()
    if itm.LivePreview.Checked then
      updatePreview()
      status("Live preview is on. Move the playhead and change any setting to update it.")
    else
      removePreview()
      status("")
    end
  end

  function win.On.Tabs.CurrentChanged(ev)
    itm.Pages.CurrentIndex = ev.Index
  end

  function win.On.Font.CurrentIndexChanged()
    if loading then return end
    fillStyles(itm.Font.CurrentText, itm.FontStyle.CurrentText)
    schedulePreview()
  end

  function win.On.Preset.CurrentIndexChanged()
    if loading then return end
    local p = presetList[itm.Preset.CurrentIndex + 1]
    if p then
      current = util.copy(p)
      presetToForm(current)
      persist()
      schedulePreview()
    end
  end

  function win.On.Load.Clicked()
    local _, tl = rapi.context(resolve)
    if not tl then return status("Open a timeline first.") end
    local wanted = itm.SubTrack.CurrentIndex + 1
    refreshTracks()
    local sub = itm.SubTrack.CurrentIndex + 1
    if sub < 1 or tl:GetTrackCount("subtitle") < sub then
      return status("This timeline has no subtitle track. Use Timeline > Create Subtitles from Audio first.")
    end
    if #(tl:GetItemListInTrack("subtitle", sub) or {}) == 0 then
      return status(string.format("Subtitle track %d is empty and no other subtitle track has subtitles. Use Timeline > Create Subtitles from Audio first.", sub))
    end
    local switched = sub ~= wanted and string.format("Subtitle track %d is empty, so subtitle track %d was loaded instead. ", wanted, sub) or ""
    persist()
    local status = function(msg) return status(switched .. msg) end
    later("Reading subtitles...", function()
      state = pipeline.load(tl, sub)
      state.track = sub
      if #state.words == 0 then
        state = nil
        return status("That subtitle track is empty.")
      end
      local saved = session.load(tl, sub, state.segments)
      if saved then
        local subtitles = #state.segments
        local fresh = state.words
        local filled
        state.words, filled = pipeline.mergeWords(state.words, saved.words)
        state.pins, state.clips, state.tombstones = saved.pins, saved.clips, saved.tombstones
        -- the saved session had lost most of the subtitles (an older version
        -- replaced them with the timeline's clips): start the list over from
        -- the subtitles, keeping captions made by hand
        if filled > 0 and filled * 5 > subtitles then
          local live = {}
          for t = 1, tl:GetTrackCount("video") do
            for _, it in ipairs(tl:GetItemListInTrack("video", t) or {}) do live[it:GetUniqueId()] = true end
          end
          local segClip = {}
          for _, recs in pairs(state.clips or {}) do
            for id, rec in pairs(recs) do
              if rec.seg then segClip[rec.seg] = id end
            end
          end
          local own = {}
          for _, w in ipairs(state.words) do if type(w.seg) == "string" then own[#own + 1] = w end end
          local drop = pipeline.staleOwn(fresh, own, function(seg) return segClip[seg] and live[segClip[seg]] end, rapi.fps(tl))
          local keep = {}
          for _, w in ipairs(state.words) do if not drop[w.seg] then keep[#keep + 1] = w end end
          state.words = keep
          -- dropped captions' clips are no longer followed; Apply takes them
          -- back if they match the new list
          for _, recs in pairs(state.clips or {}) do
            for id, rec in pairs(recs) do
              if rec.seg and drop[rec.seg] then recs[id] = nil end
            end
          end
          for key, recs in pairs(state.clips or {}) do if not next(recs) then state.clips[key] = nil end end
          state.tombstones = nil
          state.split = nil
          regroup()
          session.save(tl, sub, state, itm.Editor.PlainText)
          editorInfo()
          itm.Tabs.CurrentIndex = 0
          return status(string.format("The saved captions were missing %d of the %d subtitles, so the list was rebuilt from Resolve's subtitles (your own captions are kept). Apply to track places what's missing.", filled, subtitles))
        end
      end
      -- same subtitles as last time: reuse the words and the edited lines
      if saved and saved.editor then
        putText(saved.editor)
        state.split = saved.split
      else
        regroup()
      end
      session.save(tl, sub, state, itm.Editor.PlainText)
      editorInfo()
      itm.Tabs.CurrentIndex = 0
      status(saved and "Subtitles unchanged since last time, so your captions were restored. Use Re-split captions to start over."
        or string.format("Loaded %d subtitles.", #state.segments))
    end)
  end

  function win.On.Regroup.Clicked()
    if not state then return status("Load subtitles first.") end
    state.tombstones = nil
    regroup()
    local _, tl = rapi.context(resolve)
    if tl then session.save(tl, state.track, state, itm.Editor.PlainText) end
    status("Re-split the subtitles with the current Layout settings. Earlier edits to the lines were replaced.")
  end

  function win.On.ReadTimeline.Clicked()
    if not state then return status("Load subtitles first.") end
    local _, tl = rapi.context(resolve)
    if not tl then return status("Open a timeline first.") end
    local tracks = pipeline.captionTrackList(tl)
    if #tracks == 0 then return status("No caption Text+ on this timeline to read.") end
    local newText, n = pipeline.readTracks(tl, state, tracks)
    if not newText then return status("No caption Text+ on this timeline to read.") end
    setEditorText(newText)
    previewCache = {}
    saveSession(tl)
    editorInfo()
    local names = {}
    for _, t in ipairs(tracks) do names[#names + 1] = "V" .. t end
    status(string.format("Read %d captions from %s into the list, with their timing on the timeline.", n, table.concat(names, ", ")))
  end

  function win.On.ResolveLines.Clicked()
    if not state then return status("Load subtitles first.") end
    putText(chunk.toEditorText(state.words, chunk.bySubtitle(state.words)))
    state.split = nil
    state.tombstones = nil
    editorInfo()
    local _, tl = rapi.context(resolve)
    if tl then session.save(tl, state.track, state, itm.Editor.PlainText) end
    status("One caption per subtitle line, as Resolve split them. Generate to place them.")
  end

  function win.On.Editor.TextChanged()
    if settingText then return end
    lastTyped = os.time()
    if state then liveTimer:Start() end
    editorInfo()
    if itm.LivePreview.Checked then schedulePreview() end
  end

  function win.On.Generate.Clicked()
    if not state then return status("Load subtitles first.") end
    local project, tl = rapi.context(resolve)
    if not tl then return status("Open a timeline first.") end
    formToPreset(current)
    persist()
    session.save(tl, state.track, state, itm.Editor.PlainText)
    later("Placing captions...", function()
      removePreview()
      catchUp(tl)
      local track, failed, n = pipeline.generate(resolve, project, tl, state, itm.Editor.PlainText, current)
      if not track then return status("Error: " .. tostring(failed)) end
      lastPushed = itm.Editor.PlainText
      saveSession(tl)
      refreshTracks(track)
      status(string.format("Placed %d captions on V%d.%s", n, track, failed > 0 and string.format(" %d could not be styled.", failed) or ""))
      schedulePreview()
    end)
  end

  function win.On.RestyleTrack.CurrentIndexChanged()
    showTrackColour()
  end

  function win.On.TrackColour.CurrentIndexChanged()
    if showingColour then return end
    local _, tl = rapi.context(resolve)
    local track = selectedTrack()
    if not tl or not track then return end
    local colour = itm.TrackColour.CurrentText
    -- the change event for a colour shown by showTrackColour arrives late
    if colour == (rapi.trackColour(tl, track) or "None") then return end
    rapi.colourTrack(tl, track, colour ~= "None" and colour or nil)
    status(colour ~= "None" and string.format("Clips on V%d are now %s.", track, colour) or string.format("Cleared the clip colour on V%d.", track))
  end

  function win.On.RestyleSelected.Clicked()
    local _, tl = rapi.context(resolve)
    if not tl then return status("Open a timeline first.") end
    local items = tl:GetSelectedClips() or {}
    if #items == 0 then return status("Select the Text+ captions to restyle on the timeline first (click, or Ctrl+click for several).") end
    formToPreset(current)
    persist()
    later("Restyling the selected captions...", function()
      catchUp(tl)
      local r = pipeline.applySelected(tl, state, state and itm.Editor.PlainText, items, current)
      local done, skipped = r.done, r.skipped
      if r.editor and r.editor ~= itm.Editor.PlainText then setEditorText(r.editor) end
      status(string.format("Restyled %d selected caption%s with \"%s\", timing kept.%s%s", done, done == 1 and "" or "s", current.name,
        r.updated > 0 and string.format(" %d took their edited text from the list.", r.updated) or "",
        skipped > 0 and string.format(" %d selected clip%s had no Text+ and %s skipped.", skipped, skipped == 1 and "" or "s", skipped == 1 and "was" or "were") or ""))
      if state then
        previewCache = {}
        local ok, res = pcall(pipeline.reconcile, tl, state)
        if ok then timelineChanged(tl, res) end
        saveSession(tl)
        editorInfo()
      end
    end)
  end

  function win.On.Restyle.Clicked()
    local _, tl = rapi.context(resolve)
    if not tl then return status("Open a timeline first.") end
    local track = tonumber((itm.RestyleTrack.CurrentText or ""):match("^V(%d+)"))
    if not track then return status("Pick a track to update.") end
    formToPreset(current)
    persist()
    if not state then
      return later("Restyling...", function()
        local done = rapi.restyle(tl, track, current, pipeline.assets().base)
        status(done > 0 and string.format("Restyled %d captions on V%d. Load subtitles first to also apply changes from the Captions list.", done, track)
          or "No captions made by this tool on that track.")
      end)
    end
    session.save(tl, state.track, state, itm.Editor.PlainText)
    later("Updating captions on V" .. track .. "...", function()
      local project = resolve:GetProjectManager():GetCurrentProject()
      catchUp(tl)
      local r, err = pipeline.update(resolve, project, tl, track, state, itm.Editor.PlainText, current)
      if not r then return status("Error: " .. tostring(err)) end
      if r.editor and r.editor ~= itm.Editor.PlainText then setEditorText(r.editor) end
      lastPushed = itm.Editor.PlainText
      saveSession(tl)
      editorInfo()
      local parts = { string.format("Updated V%d: %d restyled", track, r.restyled) }
      if r.claimed > 0 then
        parts[#parts + 1] = string.format("%d Text+ on this track that weren't in the list were added to it as your own", r.claimed)
      end
      if r.handMade > 0 then
        parts[#parts + 1] = string.format("%d of your own Text+ restyled, text and timing kept%s", r.handMade,
          r.synced > 0 and string.format(" (%d with text synced)", r.synced) or "")
      end
      if r.dropped > 0 then
        parts[#parts + 1] = string.format("%d line%s of clips you deleted removed from the list", r.dropped, r.dropped == 1 and "" or "s")
      end
      if r.removed > 0 or r.added > 0 then
        parts[#parts + 1] = string.format("%d changed captions replaced by %d new ones", r.removed, r.added)
      end
      if r.failed > 0 then parts[#parts + 1] = string.format("%d could not be styled", r.failed) end
      status(table.concat(parts, ", ") .. ".")
    end)
  end

  local function nameForSave()
    local name = text.trim(itm.PresetName.Text or "")
    if name == "" then return nil, "Type a name for the preset first." end
    for _, p in ipairs(presetList) do
      if p.builtin and p.name == name then return nil, "Built-in presets can't be overwritten. Type a new name to save your own copy." end
    end
    return name
  end

  local function copyCapturedComp(from, to)
    if from.captured and from.name ~= to.name then
      local data = util.read(presets.compPath(from))
      if data then util.write(presets.compPath(to), data) end
    end
  end

  function win.On.Save.Clicked()
    local name, err = nameForSave()
    if not name then return status(err) end
    local before = util.copy(current)
    formToPreset(current)
    current.name = name
    current.builtin = nil
    copyCapturedComp(before, current)
    presets.save(current)
    selectPreset(name)
    persist()
    status("Saved preset \"" .. name .. "\".")
  end

  function win.On.Capture.Clicked()
    local _, tl = rapi.context(resolve)
    if not tl then return status("Open a timeline first.") end
    local name, err = nameForSave()
    if not name then return status(err) end
    local item
    for _, it in ipairs(tl:GetSelectedClips() or {}) do
      if it:GetFusionCompCount() > 0 then item = it break end
    end
    item = item or tl:GetCurrentVideoItem()
    if not item or item:GetFusionCompCount() == 0 then
      return status("Select a Text+ clip on the timeline (style it and keyframe it in the Inspector first).")
    end
    formToPreset(current)
    current.name = name
    local ok, msg = rapi.capture(item, current)
    if not ok then return status(msg) end
    presets.save(current)
    selectPreset(name)
    persist()
    status("Saved \"" .. name .. "\" from the selected Text+, including its keyframes.")
  end

  -- Take only the keyframes of a Text+ as the custom in/out animation; the
  -- look stays as set in this panel.
  function win.On.CaptureAnim.Clicked()
    local _, tl = rapi.context(resolve)
    if not tl then return status("Open a timeline first.") end
    local name, err = nameForSave()
    if not name then return status(err .. " The animation is saved into that preset.") end
    local item
    for _, it in ipairs(tl:GetSelectedClips() or {}) do
      if it:GetFusionCompCount() > 0 then item = it break end
    end
    item = item or tl:GetCurrentVideoItem()
    local comp, tool
    if item then comp, tool = rapi.clipText(item) end
    if not tool then return status("Select a Text+ clip on the timeline that you keyframed in the Inspector.") end
    local origin = (comp:GetAttrs() or {}).COMPN_GlobalStart or 0
    local custom = style.captureAnimation(tool, origin, item:GetDuration())
    if not custom then
      return status("That Text+ has no keyframes. Animate it in the Inspector's Title tab (keyframes on the Video tab can't be read by scripts), then try again.")
    end
    local before = util.copy(current)
    formToPreset(current)
    current.name = name
    current.builtin = nil
    current.animation.custom = custom
    if custom.inLen > 0 then
      current.animation.inStyle, current.animation.inFrames = "custom", custom.inLen
    end
    if custom.outLen > 0 then
      current.animation.outStyle, current.animation.outFrames = "custom", custom.outLen
    end
    copyCapturedComp(before, current)
    presets.save(current)
    selectPreset(name)
    persist()
    if updatePreview then updatePreview() end
    status(string.format("Saved \"%s\" with the animation from the selected Text+ (in %d frames, out %d frames). Apply to track to use it on your captions.",
      name, custom.inLen, custom.outLen))
  end

  function win.On.Delete.Clicked()
    if not current or current.builtin then return end
    local name = current.name
    presets.delete(current)
    selectPreset(settings.preset ~= name and settings.preset or "YouTube Clean")
    persist()
    status("Deleted preset \"" .. name .. "\".")
  end

  function win.On.DavinciCaptions.Close()
    pollTimer:Stop()
    liveTimer:Stop()
    runLive()
    for _, m in pairs(menus) do m.win:Hide() end
    colourWin:Hide()
    removeFields()
    persist()
    removePreview()
    local _, tl = rapi.context(resolve)
    if tl and state then session.save(tl, state.track, state, itm.Editor.PlainText) end
    disp:ExitLoop()
  end

  -- pick up where the last session on this timeline left off
  local function restore()
    local _, tl = rapi.context(resolve)
    if not tl or tl:GetTrackCount("subtitle") < 1 then return end
    local sub = itm.SubTrack.CurrentIndex + 1
    local fresh = pipeline.load(tl, sub)
    local saved = #fresh.words > 0 and session.load(tl, sub, fresh.segments)
    if not saved then return end
    state = fresh
    state.track = sub
    state.words = saved.words or state.words
    state.pins, state.clips, state.tombstones = saved.pins, saved.clips, saved.tombstones
    state.split = saved.split
    putText(saved.editor or pipeline.regroup(state, rapi.fps(tl), current))
    editorInfo()
    status("Restored your captions from last time on this timeline.")
    catchUp(tl)
  end

  refreshTracks()
  selectPreset(settings.preset)
  itm.Pages.CurrentIndex = 0
  local restored, err = pcall(restore)
  if not restored then status("Could not restore the last session: " .. tostring(err)) end

  setSwatchLater = setSwatch
  for _, id in ipairs(COLOUR_IDS) do setSwatch(id) end
  schedulePreview()
  pollTimer:Start()

  M.win, M.itm, M.disp, M.updatePreview, M.poll = win, itm, disp, updatePreview, function() return poll() end
  M.colourWin, M.colourItems = colourWin, colourItems
  M.state = function() return state end
  M.currentPreset = function()
    formToPreset(current)
    return current
  end
  if os.getenv("DAVINCI_CAPTIONS_SMOKE") then return win, itm, disp end
  win:Show()
  disp:RunLoop()
  win:Hide()
end

return M
