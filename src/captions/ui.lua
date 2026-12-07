local util = require("captions.util")
local text = require("captions.text")
local presets = require("captions.presets")
local pipeline = require("captions.pipeline")
local whisper = require("captions.whisper")
local rapi = require("captions.resolve")
local session = require("captions.session")
local chunk = require("captions.chunk")
local preview = require("captions.preview")
local style = require("captions.style")
local sync = require("captions.sync")
local colour = require("captions.colour")

local M = {}

local SETTINGS_FILE = util.join(util.dataDir(), "settings.lua")
local LANGUAGES = { "auto", "en", "es", "fr", "de", "it", "pt", "nl", "pl", "ru", "ja", "ko", "zh", "ar", "hi", "tr", "sv", "da", "no", "fi" }
local TIMINGS = { "accurate", "estimated" }
local TIMING_LABELS = { accurate = "Accurate (whisper from chaptr)", estimated = "Estimated (instant)" }

local function loadSettings()
  local s = util.deserialize(util.read(SETTINGS_FILE)) or {}
  return util.merge({ tools = {}, language = "auto", preset = "YouTube Clean", timing = "accurate" }, s)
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
}

local SPLIT_FIELDS = { MaxChars = true, MaxLines = true, MaxWords = true, MaxSeconds = true }

local function indexOf(list, value)
  for i, v in ipairs(list) do if v == value then return i end end
  return 1
end

function M.run(resolve, fu)
  local ui = fu.UIManager
  local disp = bmd.UIDispatcher(ui)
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

  -- Style tab columns: fixed widths so the rows line up
  local C1, C2, C3, C4 = 110, 190, 84, 104
  local function sized(props, w)
    props.MinimumSize, props.MaximumSize, props.Weight = { w, 0 }, { w, 16777215 }, 0
    return props
  end
  local function SL(text, w, tip) return ui:Label(sized({ Text = text, ToolTip = tip }, w or C1)) end
  local function dbl(id, min, max, step, decimals, w, tip)
    return ui:DoubleSpinBox(sized({ ID = id, Minimum = min, Maximum = max, SingleStep = step, Decimals = decimals or 3, ToolTip = tip }, w or C4))
  end
  local function int(id, min, max, w, tip) return ui:SpinBox(sized({ ID = id, Minimum = min, Maximum = max, ToolTip = tip }, w or C4)) end
  local function combo(id, w) return ui:ComboBox(sized({ ID = id }, w or C2)) end
  local function check(id, label, w, tip) return ui:CheckBox(sized({ ID = id, Text = label, ToolTip = tip }, w or C1)) end
  local function hex(id)
    return ui:HGroup({ Weight = 0 }, {
      ui:Button(sized({ ID = id .. "Swatch", Text = "", ToolTip = "Pick a colour", MinimumSize = { 34, 22 }, MaximumSize = { 34, 22 } }, 34)),
      ui:LineEdit(sized({ ID = id, ToolTip = "Colour as hex, e.g. #FFD400" }, C2 - 40)),
    })
  end
  local function srow(...)
    local children = { ... }
    children[#children + 1] = ui:HGap(0, 1)
    return ui:HGroup({ Weight = 0 }, children)
  end
  local function heading(t) return ui:Label({ Text = "<b>" .. t .. "</b>", Weight = 0, MinimumSize = { 0, 26 } }) end

  local captionsPage = ui:VGroup({
    ui:Label({ Text = "One caption per line. Move line breaks to merge or split captions, fix words freely; timing follows the words. Captions you delete, move or trim on the timeline are updated here too.", WordWrap = true, Weight = 0 }),
    ui:TextEdit({ ID = "Editor", Font = ui:Font({ Family = "Monospace", PixelSize = 13 }), LineWrapMode = "NoWrap" }),
    row(ui:Button({ ID = "Regroup", Text = "Re-split captions",
      ToolTip = "Throw away the lines above and split the subtitles into captions again, using the Layout settings on the Style tab (characters per line, lines, max words, seconds). Use it after changing those settings." }),
      ui:Button({ ID = "ResolveLines", Text = "Use Resolve's lines",
        ToolTip = "One caption per subtitle, split and timed exactly like Resolve's subtitle track. Replaces the lines above." }),
      ui:Label({ ID = "EditorInfo", Text = "" })),
  })

  local stylePage = ui:VGroup({
    srow(check("LivePreview", "Preview on the timeline at the playhead", 400,
      "Puts one caption on a Caption Preview track at the playhead and keeps it updated as you change anything here. Removed when you close this window.")),
    heading("Text"),
    srow(SL("Font"), combo("Font"), SL("Style", C3), combo("FontStyle", C4 + C3 + C4)),
    srow(SL("Size"), dbl("Size", 0.01, 0.5, 0.005, 3, C2), SL("Tracking", C3), dbl("Tracking", 0.5, 3, 0.05, 2),
      SL("Height", C3), dbl("PosY", 0, 1, 0.01, 2, C4, "Where the caption sits: 0 is the bottom of the frame, 1 the top")),
    srow(SL("Colour"), hex("Color"), SL("Case", C3), combo("Case", C4), ui:HGap(10), check("StripPunct", "No punctuation", 150)),
    srow(check("OutlineOn", "Outline"), hex("OutlineColor"), SL("Thickness", C3), dbl("OutlineThickness", 0, 0.5, 0.01)),
    srow(check("ShadowOn", "Shadow"), hex("ShadowColor"), SL("Opacity", C3), dbl("ShadowOpacity", 0, 1, 0.05, 2),
      SL("Softness", C3), dbl("ShadowSoftness", 0, 50, 1, 1)),
    srow(check("BoxOn", "Box"), hex("BoxColor"), SL("Opacity", C3), dbl("BoxOpacity", 0, 1, 0.05, 2),
      SL("Padding", C3), dbl("BoxPadding", 0, 2, 0.05, 2), ui:HGap(10), check("BoxPerLine", "Per line", 90, "One box behind each line instead of one around the whole caption")),
    heading("Layout"),
    srow(SL("Chars per line"), int("MaxChars", 8, 120, C2), SL("Lines", C3), int("MaxLines", 1, 3),
      SL("Max words", C3), int("MaxWords", 0, 30, C4, "0 = no limit")),
    srow(SL("Max seconds"), dbl("MaxSeconds", 0.5, 20, 0.5, 1, C2), SL("Min seconds", C3), dbl("MinSeconds", 0.1, 5, 0.1, 1),
      SL("Hold after", C3, "Seconds a caption stays up after its last word"), dbl("Linger", 0, 3, 0.1, 1, C4, "Seconds a caption stays up after its last word")),
    srow(SL("Bridge gaps", C1, "Gaps between captions shorter than this (seconds) are closed so text doesn't blink off"),
      dbl("FillGap", 0, 3, 0.1, 1, C2, "Gaps between captions shorter than this (seconds) are closed so text doesn't blink off")),
    heading("Animation"),
    srow(SL("Words"), combo("Mode"), SL("Highlight", C3), hex("HighlightColor")),
    srow(SL("In"), combo("InStyle"), SL("Frames", C3), int("InFrames", 0, 60)),
    srow(SL("Out"), combo("OutStyle"), SL("Frames", C3), int("OutFrames", 0, 60)),
    ui:Label({ ID = "CapturedInfo", Text = "", WordWrap = true, Weight = 0 }),
    ui:VGap(0, 1),
  })

  local setupPage = ui:VGroup({
    ui:Label({ Text = "Accurate timing uses whisper, ffmpeg and the speech model that chaptr installs. They are found automatically; set a path here only if that fails.", WordWrap = true, Weight = 0 }),
    row(L("whisper-cli"), ui:LineEdit({ ID = "WhisperPath" })),
    row(L("ffmpeg"), ui:LineEdit({ ID = "FfmpegPath" })),
    row(L("Model"), ui:LineEdit({ ID = "ModelPath" })),
    row(L("Language"), ui:ComboBox({ ID = "Language" }), ui:Button({ ID = "Detect", Text = "Detect again" })),
    ui:Label({ ID = "ToolsInfo", Text = "", WordWrap = true, Weight = 0 }),
    ui:Label({ Text = "Presets folder: " .. presets.dir(), WordWrap = true, Weight = 0 }),
    ui:VGap(0, 1),
  })

  local win = disp:AddWindow({
    ID = "DavinciCaptions",
    WindowTitle = "DaVinci Captions",
    Geometry = { 160, 100, 880, 780 },
  }, ui:VGroup({
    row(L("Subtitles"), ui:ComboBox({ ID = "SubTrack" }), L("Timing", 50), ui:ComboBox({ ID = "Timing" }), ui:Button({ ID = "Load", Text = "Load subtitles" })),
    row(L("Preset"), ui:ComboBox({ ID = "Preset" }), ui:LineEdit({ ID = "PresetName", PlaceholderText = "Preset name" }),
      ui:Button({ ID = "Save", Text = "Save" }), ui:Button({ ID = "Capture", Text = "Use selected Text+" }), ui:Button({ ID = "Delete", Text = "Delete" })),
    ui:TabBar({ ID = "Tabs", Weight = 0 }),
    ui:Stack({ ID = "Pages" }, { captionsPage, stylePage, setupPage }),
    row(ui:Button({ ID = "Generate", Text = "Generate captions", MinimumSize = { 160, 28 } }), ui:HGap(20),
      L("Update", 50), ui:ComboBox({ ID = "RestyleTrack" }), ui:Button({ ID = "Restyle", Text = "Apply to track",
        ToolTip = "Make the captions on this track match the Captions list and the current preset. Lines you split, merged or reworded are rebuilt; unchanged captions are only restyled, keeping text you edited in the Inspector. Limited to In/Out when set." })),
    ui:Label({ ID = "Status", Text = "", WordWrap = true, Weight = 0 }),
  }))
  local timer = ui:Timer({ ID = "Work", Interval = 50, SingleShot = true })
  local previewTimer = ui:Timer({ ID = "Preview", Interval = 150, SingleShot = true })
  local pollTimer = ui:Timer({ ID = "Poll", Interval = 400 })
  local poll

  local updatePreview

  local itm = win:GetItems()
  for _, name in ipairs({ "Captions", "Style", "Setup" }) do itm.Tabs:AddTab(name) end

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

  fillCombo(itm.Timing, TIMINGS, TIMING_LABELS)
  itm.Timing.CurrentIndex = indexOf(TIMINGS, settings.timing) - 1
  fillCombo(itm.Language, LANGUAGES)
  itm.Language.CurrentIndex = indexOf(LANGUAGES, settings.language) - 1
  for _, f in ipairs(FIELDS) do
    if f[3] == "choice" then fillCombo(itm[f[2]], f[4], f[2] == "Mode" and presets.MODE_LABELS or nil) end
  end
  fillCombo(itm.Font, families)

  local function timeline()
    local _, tl = rapi.context(resolve)
    return tl
  end

  local function refreshTracks()
    local tl = timeline()
    itm.SubTrack:Clear()
    itm.RestyleTrack:Clear()
    if not tl then return end
    for _, t in ipairs(rapi.subtitleTracks(tl)) do itm.SubTrack:AddItem(t.index .. ": " .. t.name) end
    local tracks = rapi.captionTracks(tl)
    local pick = 0
    local n = 0
    for _, t in ipairs(tracks) do
      if t.name ~= preview.TRACK_NAME then
        itm.RestyleTrack:AddItem("V" .. t.index .. ": " .. t.name)
        if t.name == rapi.TRACK_NAME then pick = n end
        n = n + 1
      end
    end
    itm.RestyleTrack.CurrentIndex = pick
  end

  local function fillStyles(family, wanted)
    itm.FontStyle:Clear()
    local styles = fonts[family] or { wanted or "Regular" }
    for _, st in ipairs(styles) do itm.FontStyle:AddItem(st) end
    itm.FontStyle.CurrentIndex = indexOf(styles, wanted) - 1
  end

  local loading = false
  local setSwatchLater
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

  local function toolsFromForm()
    return { whisper = itm.WhisperPath.Text, ffmpeg = itm.FfmpegPath.Text, model = itm.ModelPath.Text }
  end

  local function detectTools(overrides)
    local tools = whisper.locate(overrides)
    itm.WhisperPath.Text = tools.whisper or ""
    itm.FfmpegPath.Text = tools.ffmpeg or ""
    itm.ModelPath.Text = tools.model or ""
    itm.ToolsInfo.Text = whisper.ready(tools) and (tools.vad and "Ready: accurate timing is available." or "Ready, but chaptr's voice detection model (ggml-silero-v5.1.2.bin) is missing, so words after pauses can be timed early. Download it in chaptr.")
      or "Not found: install chaptr and download a speech model in it, or fill in the paths. Estimated timing still works."
    return tools
  end

  local function persist()
    settings.tools = toolsFromForm()
    settings.language = LANGUAGES[itm.Language.CurrentIndex + 1]
    settings.timing = TIMINGS[itm.Timing.CurrentIndex + 1]
    settings.preset = current and current.name or settings.preset
    saveSettings(settings)
  end

  local playheadCaption
  local function editorInfo()
    if not state then
      itm.EditorInfo.Text = ""
      return
    end
    local lines = 0
    for line in (itm.Editor.PlainText .. "\n"):gmatch("([^\n]*)\n") do
      if line:match("%S") then lines = lines + 1 end
    end
    itm.EditorInfo.Text = string.format("%d captions, %d words, %s timing%s", lines, #state.words, state.accurate and "whisper" or "estimated",
      playheadCaption and string.format("  |  playhead on caption %d", playheadCaption) or "")
  end

  local function regroup()
    if not state then return end
    local tl = timeline()
    formToPreset(current)
    itm.Editor.PlainText = pipeline.regroup(state, rapi.fps(tl), current)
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
      local caption = preview.captionAt(previewCaptions(tl), frame, rapi.fps(tl), current)
      local restoreMarks = rapi.saveMarks(tl)
      local shown, why = preview.show(project, tl, template, caption, current, pipeline.assets().base)
      restoreMarks()
      if not shown then error(why or "could not style the preview") end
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

  local CHANNELS = {
    { "H", "Hue", 359 }, { "S", "Saturation", 100 }, { "V", "Brightness", 100 },
    { "R", "Red", 255 }, { "G", "Green", 255 }, { "B", "Blue", 255 },
  }
  local RECENT = 8
  local function swatchButton(id)
    return ui:Button({ ID = id, Text = "", MinimumSize = { 30, 24 }, MaximumSize = { 30, 24 }, Weight = 0 })
  end
  local paletteRows = {}
  for r = 0, #colour.PALETTE / 8 - 1 do
    local buttons = {}
    for c = 1, 8 do buttons[c] = swatchButton("Basic" .. (r * 8 + c)) end
    paletteRows[#paletteRows + 1] = ui:HGroup({ Weight = 0 }, buttons)
  end
  local recentButtons = {}
  for i = 1, RECENT do recentButtons[i] = swatchButton("Recent" .. i) end
  local channelRows = {}
  for _, ch in ipairs(CHANNELS) do
    channelRows[#channelRows + 1] = ui:HGroup({ Weight = 0 }, {
      ui:Label({ Text = ch[2], Weight = 0, MinimumSize = { 76, 0 }, MaximumSize = { 76, 100 } }),
      ui:Slider({ ID = ch[1], Minimum = 0, Maximum = ch[3], Orientation = "Horizontal", MinimumSize = { 200, 22 } }),
      ui:SpinBox({ ID = ch[1] .. "Spin", Minimum = 0, Maximum = ch[3], Weight = 0, MinimumSize = { 64, 0 }, MaximumSize = { 64, 100 } }),
    })
  end
  local pickerLeft = { ui:Label({ Text = "Basic colours", Weight = 0 }) }
  for _, r in ipairs(paletteRows) do pickerLeft[#pickerLeft + 1] = r end
  pickerLeft[#pickerLeft + 1] = ui:Label({ Text = "Recent", Weight = 0, MinimumSize = { 0, 26 } })
  pickerLeft[#pickerLeft + 1] = ui:HGroup({ Weight = 0 }, recentButtons)
  pickerLeft[#pickerLeft + 1] = ui:VGap(0, 1)
  local pickerRight = {
    ui:HGroup({ Weight = 0 }, {
      ui:Label({ ID = "OldSwatch", Text = "", ToolTip = "Current colour", MinimumSize = { 80, 64 }, MaximumSize = { 80, 64 } }),
      ui:Label({ ID = "NewSwatch", Text = "", ToolTip = "New colour", MinimumSize = { 0, 64 }, MaximumSize = { 16777215, 64 } }),
    }),
  }
  for _, r in ipairs(channelRows) do pickerRight[#pickerRight + 1] = r end
  pickerRight[#pickerRight + 1] = ui:HGroup({ Weight = 0 }, {
    ui:Label({ Text = "Hex", Weight = 0, MinimumSize = { 76, 0 }, MaximumSize = { 76, 100 } }),
    ui:LineEdit({ ID = "PickHex", Weight = 0, MinimumSize = { 100, 0 }, MaximumSize = { 100, 100 } }),
    ui:HGap(0, 1),
  })
  pickerRight[#pickerRight + 1] = ui:VGap(0, 1)

  local colourWin = disp:AddWindow({ ID = "CaptionsColour", WindowTitle = "Select colour", Geometry = { 360, 260, 720, 360 } }, ui:VGroup({
    ui:HGroup({
      ui:VGroup({ Weight = 0 }, pickerLeft),
      ui:HGap(16),
      ui:VGroup(pickerRight),
    }),
    ui:HGroup({ Weight = 0 }, { ui:HGap(0, 1), ui:Button({ ID = "PickCancel", Text = "Cancel", MinimumSize = { 100, 0 } }),
      ui:Button({ ID = "PickOK", Text = "OK", MinimumSize = { 100, 0 } }) }),
  }))
  local colourItems = colourWin:GetItems()
  local colourTarget
  local pick = { R = 255, G = 255, B = 255, H = 0, S = 0, V = 100 }

  for i, hx in ipairs(colour.PALETTE) do
    colourItems["Basic" .. i].StyleSheet = "background-color: " .. hx .. "; border: 1px solid #555;"
    colourItems["Basic" .. i].ToolTip = hx
  end

  local function sliderCss(stops)
    return "QSlider::groove:horizontal { height: 14px; border: 1px solid #555; border-radius: 3px; background: qlineargradient(x1:0, y1:0, x2:1, y2:0, "
      .. stops .. "); } QSlider::handle:horizontal { background: #f2f2f2; border: 1px solid #222; width: 8px; margin: -3px 0; border-radius: 2px; }"
  end
  local function hsvHex(h, s, v) return colour.hex(colour.hsvToRgb(h, s, v)) end

  local function showRecent()
    local recent = settings.recentColours or {}
    for i = 1, RECENT do
      local hx = recent[i]
      colourItems["Recent" .. i].StyleSheet = hx and ("background-color: " .. hx .. "; border: 1px solid #555;") or "border: 1px dashed #555;"
      colourItems["Recent" .. i].ToolTip = hx or ""
    end
  end

  -- Widget events arrive after the value is set, so each handler only acts
  -- on values that differ from `pick`; values set here come back as no-ops.
  local function refreshPicker()
    for _, ch in ipairs(CHANNELS) do
      local id = ch[1]
      if colourItems[id].Value ~= pick[id] then colourItems[id].Value = pick[id] end
      if colourItems[id .. "Spin"].Value ~= pick[id] then colourItems[id .. "Spin"].Value = pick[id] end
    end
    local hx = colour.hex(pick.R, pick.G, pick.B)
    if (colourItems.PickHex.Text or ""):upper():gsub("^#?", "#") ~= hx then colourItems.PickHex.Text = hx end
    colourItems.NewSwatch.StyleSheet = "background-color: " .. hx .. "; border: 1px solid #888;"
    local h, s, v, r, g, b = pick.H, pick.S, pick.V, pick.R, pick.G, pick.B
    colourItems.H.StyleSheet = sliderCss("stop:0 #FF0000, stop:0.167 #FFFF00, stop:0.333 #00FF00, stop:0.5 #00FFFF, stop:0.667 #0000FF, stop:0.833 #FF00FF, stop:1 #FF0000")
    colourItems.S.StyleSheet = sliderCss("stop:0 " .. hsvHex(h, 0, v) .. ", stop:1 " .. hsvHex(h, 100, v))
    colourItems.V.StyleSheet = sliderCss("stop:0 #000000, stop:1 " .. hsvHex(h, s, 100))
    colourItems.R.StyleSheet = sliderCss("stop:0 " .. colour.hex(0, g, b) .. ", stop:1 " .. colour.hex(255, g, b))
    colourItems.G.StyleSheet = sliderCss("stop:0 " .. colour.hex(r, 0, b) .. ", stop:1 " .. colour.hex(r, 255, b))
    colourItems.B.StyleSheet = sliderCss("stop:0 " .. colour.hex(r, g, 0) .. ", stop:1 " .. colour.hex(r, g, 255))
  end

  local function pickRgb(r, g, b)
    pick.R, pick.G, pick.B = r, g, b
    pick.H, pick.S, pick.V = colour.rgbToHsv(r, g, b, pick.H, pick.S)
    refreshPicker()
  end

  local function channelChanged(id, value)
    value = math.floor((value or 0) + 0.5)
    if pick[id] == value then return end
    pick[id] = value
    if id == "R" or id == "G" or id == "B" then
      pick.H, pick.S, pick.V = colour.rgbToHsv(pick.R, pick.G, pick.B, pick.H, pick.S)
    else
      pick.R, pick.G, pick.B = colour.hsvToRgb(pick.H, pick.S, pick.V)
    end
    refreshPicker()
  end

  for _, ch in ipairs(CHANNELS) do
    local id = ch[1]
    colourWin.On[id].ValueChanged = function() channelChanged(id, colourItems[id].Value) end
    colourWin.On[id .. "Spin"].ValueChanged = function() channelChanged(id, colourItems[id .. "Spin"].Value) end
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
    colourItems.OldSwatch.StyleSheet = "background-color: " .. colour.hex(r, g, b) .. "; border: 1px solid #888;"
    showRecent()
    pickRgb(r, g, b)
    colourWin:Show()
    colourWin:Raise()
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

  local function setEditorText(newText)
    settingText = true
    itm.Editor.PlainText = newText
    settingText = false
    previewCache = {}
  end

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

  -- Select a whole line using Find, the only cursor control the TextEdit
  -- exposes: back up to the first line, then step forward over earlier
  -- copies of the target text.
  local function selectLine(lines, target)
    local first
    for i, line in ipairs(lines) do if line:match("%S") then first = i break end end
    if not first or not lines[target] then return end
    local editor = itm.Editor
    for _ = 1, 50 do
      if not editor:Find(lines[first], { FindBackward = true }) then break end
    end
    if target == first then
      editor:Find(lines[first])
      return
    end
    editor:Find(lines[first])
    local between = table.concat(lines, "\n", first + 1, target - 1)
    for _ = 1, countPlain(between, lines[target]) + 1 do
      if not editor:Find(lines[target]) then break end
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
        sync.rekey(state, sync.key(data.text), c.origS, sync.key(flat))
        setEditorText(table.concat(lines, "\n"))
        data.text = flat
        comp:SetData(style.DATA_KEY, data)
        saveSession(tl)
        editorInfo()
        playheadCaption = nil
        status("Updated caption " .. c.line .. " in the list from the Inspector: " .. flat)
        return
      end
    end
  end

  -- Apply what pipeline.reconcile found: drop lines whose clips were deleted
  -- and report moves and trims (already pinned and refitted).
  local function timelineChanged(tl, res)
    if #res.deleted == 0 and #res.changed == 0 and #res.cleared == 0 then return false end
    previewCache = {}
    local msgs = {}
    if #res.deleted > 0 then
      local captions = previewCaptions(tl) or {}
      local lines = editorLines()
      local drop, n = {}, 0
      for _, rec in ipairs(res.deleted) do
        for _, c in ipairs(captions) do
          if math.abs(c.origS - rec.origS) <= 1 and sync.key(c.text) == rec.key then
            local i = lineOfCaption(lines, c.line)
            if i and not drop[i] then drop[i], n = true, n + 1 end
            break
          end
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
    if #res.changed > 0 then
      msgs[#msgs + 1] = string.format("Kept the timing of %d caption%s you moved or trimmed and fitted the animation to it.",
        #res.changed, #res.changed == 1 and "" or "s")
    end
    for _, t in ipairs(res.cleared) do
      msgs[#msgs + 1] = string.format("The captions placed on V%d are all gone, so that track is no longer followed.", t)
    end
    saveSession(tl)
    editorInfo()
    playheadCaption = nil
    if #msgs > 0 then status(table.concat(msgs, " ")) end
    return true
  end

  local function catchUp(tl)
    if not state or not state.clips or not next(state.clips) then return end
    local ok, res = pcall(pipeline.reconcile, tl, state)
    if ok then timelineChanged(tl, res) end
  end

  function poll()
    if not state or settingText or pending then return end
    local _, tl = rapi.context(resolve)
    if not tl then return end
    local typing = os.time() - lastTyped < 2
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
    if line == playheadCaption then return end
    playheadCaption = line
    editorInfo()
    if line and not typing then
      local lines = editorLines()
      local i = lineOfCaption(lines, line)
      if i then pcall(selectLine, lines, i) end
    end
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
    local project, tl = rapi.context(resolve)
    if not tl then return status("Open a timeline first.") end
    local sub = itm.SubTrack.CurrentIndex + 1
    if sub < 1 or tl:GetTrackCount("subtitle") < sub then
      return status("This timeline has no subtitle track. Use Timeline > Create Subtitles from Audio first.")
    end
    persist()
    later("Reading subtitles...", function()
      state = pipeline.load(tl, sub)
      state.track = sub
      if #state.words == 0 then
        state = nil
        return status("That subtitle track is empty.")
      end
      local saved = session.load(tl, sub, state.segments)
      local function finish(msg)
        -- a re-run of whisper on a session the user already edited only
        -- changes timing; the lines stay as they were
        if saved and saved.editor then
          itm.Editor.PlainText = saved.editor
          state.split = saved.split
          editorInfo()
        else
          regroup()
        end
        session.save(tl, sub, state, itm.Editor.PlainText)
        itm.Tabs.CurrentIndex = 0
        status(msg)
      end
      local range = pipeline.range(tl)
      if saved then
        state.words = saved.words or state.words
        state.accurate, state.ranges = saved.accurate, saved.ranges
        state.pins, state.clips = saved.pins, saved.clips
      end
      -- same subtitles as last time, and whisper (if wanted) already covers
      -- this In/Out: reuse the words and the edited lines
      if saved and (settings.timing ~= "accurate" or pipeline.covered(state, range)) then
        if saved.editor then
          itm.Editor.PlainText = saved.editor
          state.split = saved.split
        else
          regroup()
        end
        editorInfo()
        itm.Tabs.CurrentIndex = 0
        return status("Subtitles unchanged since last time, so your captions and " ..
          (saved.accurate and "whisper timing" or "timing") .. " were restored. Use Re-split captions to start over.")
      end
      if settings.timing == "accurate" then
        local tools = whisper.locate(toolsFromForm())
        if not whisper.ready(tools) then
          return finish("Loaded with estimated timing: whisper was not found (see the Setup tab).")
        end
        local fps = rapi.fps(tl)
        local what = range.whole and "the whole timeline" or string.format("In to Out (%s to %s)",
          pipeline.timecode(range.s - tl:GetStartFrame(), fps), pipeline.timecode(range.e - tl:GetStartFrame(), fps))
        later("Rendering audio and running whisper on " .. what .. ". Resolve will be busy for a bit...", function()
          local ok, msg = pipeline.accurate(resolve, project, tl, state, tools, settings.language, range)
          resolve:OpenPage("edit")
          finish(ok and msg or ("Whisper failed, using estimated timing: " .. tostring(msg)))
        end)
      else
        finish(string.format("Loaded %d subtitles with estimated timing.", #state.segments))
      end
    end)
  end

  function win.On.Regroup.Clicked()
    if not state then return status("Load subtitles first.") end
    regroup()
    local _, tl = rapi.context(resolve)
    if tl then session.save(tl, state.track, state, itm.Editor.PlainText) end
    status("Re-split the subtitles with the current Layout settings. Earlier edits to the lines were replaced.")
  end

  function win.On.ResolveLines.Clicked()
    if not state then return status("Load subtitles first.") end
    itm.Editor.PlainText = chunk.toEditorText(state.words, chunk.bySubtitle(state.words))
    state.split = nil
    editorInfo()
    local _, tl = rapi.context(resolve)
    if tl then session.save(tl, state.track, state, itm.Editor.PlainText) end
    status("One caption per subtitle line, as Resolve split them. Generate to place them.")
  end

  function win.On.Editor.TextChanged()
    if settingText then return end
    lastTyped = os.time()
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
      saveSession(tl)
      refreshTracks()
      status(string.format("Placed %d captions on V%d.%s", n, track, failed > 0 and string.format(" %d could not be styled.", failed) or ""))
      schedulePreview()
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
      saveSession(tl)
      local parts = { string.format("Updated V%d: %d restyled", track, r.restyled) }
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

  function win.On.Delete.Clicked()
    if not current or current.builtin then return end
    local name = current.name
    presets.delete(current)
    selectPreset(settings.preset ~= name and settings.preset or "YouTube Clean")
    persist()
    status("Deleted preset \"" .. name .. "\".")
  end

  function win.On.Detect.Clicked()
    detectTools({})
    persist()
  end

  function win.On.Timing.CurrentIndexChanged()
    if not loading then persist() end
  end

  function win.On.DavinciCaptions.Close()
    pollTimer:Stop()
    colourWin:Hide()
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
    state.accurate, state.ranges = saved.accurate, saved.ranges
    state.pins, state.clips = saved.pins, saved.clips
    state.split = saved.split
    itm.Editor.PlainText = saved.editor or pipeline.regroup(state, rapi.fps(tl), current)
    editorInfo()
    status("Restored your captions from last time on this timeline.")
    catchUp(tl)
  end

  refreshTracks()
  detectTools(settings.tools)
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
  if os.getenv("DAVINCI_CAPTIONS_SMOKE") then return win, itm, disp end
  win:Show()
  disp:RunLoop()
  win:Hide()
end

return M
