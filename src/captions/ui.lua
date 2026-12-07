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

local PREVIEW_WIDTH = 480
local PREVIEW_HEIGHT = 270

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
  local function dbl(id, min, max, step, decimals)
    return ui:DoubleSpinBox({ ID = id, Minimum = min, Maximum = max, SingleStep = step, Decimals = decimals or 3 })
  end
  local function int(id, min, max) return ui:SpinBox({ ID = id, Minimum = min, Maximum = max }) end
  local function hex(id)
    return ui:HGroup({ Weight = 0 }, {
      ui:Button({ ID = id .. "Swatch", Text = "", MinimumSize = { 28, 22 }, MaximumSize = { 28, 22 }, ToolTip = "Pick a colour" }),
      ui:LineEdit({ ID = id, MaximumSize = { 80, 100 } }),
    })
  end
  local function row(...) return ui:HGroup({ Weight = 0 }, { ... }) end

  local captionsPage = ui:VGroup({
    ui:Label({ Text = "One caption per line. Move line breaks to merge or split captions, fix words freely; timing follows the words. Your edits are kept when you close this window.", WordWrap = true, Weight = 0 }),
    ui:TextEdit({ ID = "Editor", Font = ui:Font({ Family = "Monospace", PixelSize = 13 }), LineWrapMode = "NoWrap" }),
    row(ui:Button({ ID = "Regroup", Text = "Re-split captions",
      ToolTip = "Throw away the lines above and split the subtitles into captions again, using the Layout settings on the Style tab (characters per line, lines, max words, seconds). Use it after changing those settings." }),
      ui:Button({ ID = "ResolveLines", Text = "Use Resolve's lines",
        ToolTip = "One caption per subtitle, split and timed exactly like Resolve's subtitle track. Replaces the lines above." }),
      ui:Label({ ID = "EditorInfo", Text = "" })),
  })

  local styleFields = ui:VGroup({
    row(L("Font"), ui:ComboBox({ ID = "Font" }), L("Style", 40), ui:ComboBox({ ID = "FontStyle" })),
    row(L("Size"), dbl("Size", 0.01, 0.5, 0.005), L("Tracking", 60), dbl("Tracking", 0.5, 3, 0.05, 2), L("Height", 50), dbl("PosY", 0, 1, 0.01, 2)),
    row(L("Text colour"), hex("Color"), L("Case", 40), ui:ComboBox({ ID = "Case" }), ui:CheckBox({ ID = "StripPunct", Text = "Strip punctuation" })),
    row(ui:CheckBox({ ID = "OutlineOn", Text = "Outline", MinimumSize = { 90, 0 } }), hex("OutlineColor"), L("Thickness", 70), dbl("OutlineThickness", 0, 0.5, 0.01)),
    row(ui:CheckBox({ ID = "ShadowOn", Text = "Shadow", MinimumSize = { 90, 0 } }), hex("ShadowColor"), L("Opacity", 70), dbl("ShadowOpacity", 0, 1, 0.05, 2), L("Softness", 60), dbl("ShadowSoftness", 0, 50, 1, 1)),
    row(ui:CheckBox({ ID = "BoxOn", Text = "Box", MinimumSize = { 90, 0 } }), hex("BoxColor"), L("Opacity", 70), dbl("BoxOpacity", 0, 1, 0.05, 2), L("Padding", 60), dbl("BoxPadding", 0, 2, 0.05, 2), ui:CheckBox({ ID = "BoxPerLine", Text = "Per line" })),
    ui:Label({ Text = "<b>Layout</b>", Weight = 0 }),
    row(L("Chars per line"), int("MaxChars", 8, 120), L("Lines", 40), int("MaxLines", 1, 3), L("Max words", 70), int("MaxWords", 0, 30), ui:Label({ Text = "(0 = no limit)", Weight = 0 })),
    row(L("Max seconds"), dbl("MaxSeconds", 0.5, 20, 0.5, 1), L("Min seconds", 80), dbl("MinSeconds", 0.1, 5, 0.1, 1), L("Hold after", 70), dbl("Linger", 0, 3, 0.1, 1)),
    row(L("Bridge gaps"), dbl("FillGap", 0, 3, 0.1, 1), ui:Label({ Text = "seconds: shorter gaps between captions are closed so text doesn't blink off", Weight = 1 })),
    ui:Label({ Text = "<b>Animation</b>", Weight = 0 }),
    row(L("Words"), ui:ComboBox({ ID = "Mode" }), L("Highlight", 60), hex("HighlightColor")),
    row(L("In"), ui:ComboBox({ ID = "InStyle" }), L("frames", 50), int("InFrames", 0, 60), L("Out", 40), ui:ComboBox({ ID = "OutStyle" }), L("frames", 50), int("OutFrames", 0, 60)),
    ui:Label({ ID = "CapturedInfo", Text = "", WordWrap = true, Weight = 0 }),
    ui:VGap(0, 1),
  })

  local stylePage = ui:HGroup({
    styleFields,
    ui:VGroup({ Weight = 0 }, {
      ui:Label({ ID = "PreviewImage", Text = "", Alignment = { AlignHCenter = true, AlignBottom = true },
        MinimumSize = { PREVIEW_WIDTH, PREVIEW_HEIGHT }, MaximumSize = { PREVIEW_WIDTH, PREVIEW_HEIGHT } }),
      ui:Label({ Text = "Outline, shadow and animation aren't drawn here; tick the box below to see them over your footage.", WordWrap = true, Weight = 0,
        MaximumSize = { PREVIEW_WIDTH, 1000 }, StyleSheet = "color: #888;" }),
      ui:LineEdit({ ID = "PreviewText", Text = preview.SAMPLE, ToolTip = "Text shown in the preview" }),
      ui:CheckBox({ ID = "LivePreview", Text = "Also preview on the timeline at the playhead",
        ToolTip = "Puts one caption on a Caption Preview track at the playhead and keeps it updated, so you can see it over your footage. Removed when you close this window." }),
      ui:VGap(0, 1),
    }),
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
    Geometry = { 120, 100, 1320, 800 },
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

  local colourWin = disp:AddWindow({ ID = "CaptionsColour", WindowTitle = "Pick a colour", Geometry = { 400, 300, 420, 240 } }, ui:VGroup({
    ui:ColorPicker({ ID = "Picker", Color = { R = 1, G = 1, B = 1, A = 1 } }),
    ui:HGroup({ Weight = 0 }, { ui:HGap(0, 1), ui:Button({ ID = "PickOK", Text = "OK" }), ui:Button({ ID = "PickCancel", Text = "Cancel" }) }),
  }))
  local colourItems = colourWin:GetItems()
  local colourTarget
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
  -- list or layout changed.
  local previewCache = {}
  local function previewCaptions(tl)
    if not state then return nil end
    local key = itm.Editor.PlainText .. "\0" .. util.serialize(current.layout) .. "\0" .. util.serialize(current.look)
    if previewCache.key ~= key then
      local words, caps = chunk.fromEditorText(itm.Editor.PlainText, state.words)
      previewCache = { key = key, captions = #caps > 0 and rapi.buildCaptions(words, caps, rapi.fps(tl), current) or {} }
    end
    return previewCache.captions
  end

  local function drawPreview()
    local sample = text.trim(itm.PreviewText.Text or "")
    if sample == "" then sample = preview.SAMPLE end
    local ok, html, sheet = pcall(preview.html, current, sample, PREVIEW_WIDTH, PREVIEW_HEIGHT)
    if ok then
      itm.PreviewImage.StyleSheet = sheet
      itm.PreviewImage.Text = html
    end
  end

  function updatePreview()
    formToPreset(current)
    drawPreview()
    if not itm.LivePreview.Checked then return end
    local project, tl = rapi.context(resolve)
    if not tl then return end
    local ok, err2 = pcall(function()
      local template = assert(rapi.ensureTemplate(project, pipeline.assets().drb))
      local frame = preview.playhead(tl)
      local caption = preview.captionAt(previewCaptions(tl), frame, rapi.fps(tl), current)
      local restoreMarks = rapi.saveMarks(tl)
      local shown, why = preview.show(project, tl, template, caption, current, pipeline.assets().base)
      restoreMarks()
      if not shown then error(why or "could not style the preview") end
    end)
    if not ok then status("Preview failed: " .. tostring(err2)) end
  end

  local function schedulePreview()
    formToPreset(current)
    drawPreview()
    if itm.LivePreview.Checked then previewTimer:Start() end
  end

  -- colours: swatch buttons open a picker; the hex box stays editable
  local function hexToRgb(h)
    local r, g, b = (h or ""):match("^#?(%x%x)(%x%x)(%x%x)$")
    if not r then return nil end
    return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255
  end

  local function setSwatch(id)
    local h = itm[id].Text or ""
    if hexToRgb(h) then
      itm[id .. "Swatch"].StyleSheet = "background-color: " .. (h:sub(1, 1) == "#" and h or "#" .. h) .. "; border: 1px solid #777; border-radius: 3px;"
    end
  end

  local COLOUR_IDS = {}
  for _, f in ipairs(FIELDS) do
    if f[3] == "hex" then COLOUR_IDS[#COLOUR_IDS + 1] = f[2] end
  end

  for _, id in ipairs(COLOUR_IDS) do
    win.On[id .. "Swatch"].Clicked = function()
      local r, g, b = hexToRgb(itm[id].Text)
      colourTarget = id
      colourItems.Picker.Color = { R = r or 1, G = g or 1, B = b or 1, A = 1 }
      colourWin:Show()
      colourWin:Raise()
    end
  end

  function colourWin.On.PickOK.Clicked()
    local c = colourItems.Picker.Color or {}
    local function byte(v) return math.max(0, math.min(255, math.floor((v or 0) * 255 + 0.5))) end
    if colourTarget then
      itm[colourTarget].Text = string.format("#%02X%02X%02X", byte(c.R), byte(c.G), byte(c.B))
      setSwatch(colourTarget)
    end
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
    for k, c in ipairs(captions) do
      if c.s == start then
        local lines = editorLines()
        local i = lineOfCaption(lines, k)
        if not i or not sameWords(lines[i], data.text) then return end
        local flat = text.trim((now:gsub("%s+", " ")))
        lines[i] = flat
        setEditorText(table.concat(lines, "\n"))
        data.text = flat
        comp:SetData(style.DATA_KEY, data)
        if state then session.save(tl, state.track, state, itm.Editor.PlainText) end
        editorInfo()
        playheadCaption = nil
        status("Updated caption " .. k .. " in the list from the Inspector: " .. flat)
        return
      end
    end
  end

  function poll()
    if not state or settingText then return end
    local _, tl = rapi.context(resolve)
    if not tl then return end
    local captions = previewCaptions(tl)
    if not captions or #captions == 0 then return end
    local typing = os.time() - lastTyped < 2
    if not typing then pcall(syncFromInspector, tl, previewCaptions(tl)) end
    local frame = preview.playhead(tl)
    local lo, hi, k = 1, #captions, nil
    while lo <= hi do
      local mid = math.floor((lo + hi) / 2)
      if captions[mid].s <= frame then k, lo = mid, mid + 1 else hi = mid - 1 end
    end
    if k and frame >= captions[k].e then k = nil end
    if k == playheadCaption then return end
    playheadCaption = k
    editorInfo()
    if k and not typing then
      local lines = editorLines()
      local i = lineOfCaption(lines, k)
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
      local track, failed, n = pipeline.generate(resolve, project, tl, state, itm.Editor.PlainText, current)
      if not track then return status("Error: " .. tostring(failed)) end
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
      local r, err = pipeline.update(resolve, project, tl, track, state, itm.Editor.PlainText, current)
      if not r then return status("Error: " .. tostring(err)) end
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

  function win.On.PreviewText.TextChanged()
    schedulePreview()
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
    state.split = saved.split
    itm.Editor.PlainText = saved.editor or pipeline.regroup(state, rapi.fps(tl), current)
    editorInfo()
    status("Restored your captions from last time on this timeline.")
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
