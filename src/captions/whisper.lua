-- Finds the whisper.cpp, ffmpeg and speech model that chaptr installs, and
-- runs them. Nothing is downloaded here: without chaptr the panel falls back
-- to estimated word timing, or the user can point at the files by hand.
local util = require("captions.util")

local M = {}

local function exe(name)
  return util.windows and (name .. ".exe") or name
end

local function installDirs()
  local dirs = {}
  local function add(d) if d then dirs[#dirs + 1] = d end end
  if util.windows then
    add(util.env("LOCALAPPDATA") and util.join(util.env("LOCALAPPDATA"), "chaptr"))
    add(util.env("ProgramFiles") and util.join(util.env("ProgramFiles"), "chaptr"))
    add(util.env("ProgramW6432") and util.join(util.env("ProgramW6432"), "chaptr"))
  else
    add("/usr/lib/chaptr")
    add("/opt/chaptr")
    add("/Applications/chaptr.app/Contents/Resources")
    add(util.join(util.home(), ".local", "lib", "chaptr"))
  end
  return dirs
end

local function dataRoot()
  if util.windows then return util.join(util.env("APPDATA") or util.home(), "chaptr") end
  if util.exists("/System/Library/CoreServices/SystemVersion.plist") then
    return util.join(util.home(), "Library", "Application Support", "chaptr")
  end
  return util.join(util.env("XDG_DATA_HOME") or util.join(util.home(), ".local", "share"), "chaptr")
end

-- Scanned by hand: a `where` or `command -v` would flash a console
-- window on Windows.
local function onPath(name)
  local path = util.env("PATH")
  if not path then return nil end
  for dir in path:gmatch(util.windows and "[^;]+" or "[^:]+") do
    dir = dir:gsub('^"(.*)"$', "%1")
    local candidate = util.join(dir, name)
    if util.exists(candidate) then return candidate end
  end
end

local function findTool(stem)
  local name = exe(stem)
  for _, dir in ipairs(installDirs()) do
    for _, candidate in ipairs({
      util.join(dir, "bin", stem == "whisper-cli" and "whisper" or stem, name),
      util.join(dir, "bin", name),
      util.join(dir, name),
    }) do
      if util.exists(candidate) then return candidate end
    end
  end
  return onPath(name)
end

local function chaptrModelName()
  local prefs = util.read(util.join(dataRoot(), "prefs.json"))
  return prefs and prefs:match('"whisper_model"%s*:%s*"([^"]+)"')
end

local function modelDirs()
  local dirs = { util.join(dataRoot(), "models") }
  for _, d in ipairs(installDirs()) do dirs[#dirs + 1] = util.join(d, "models") end
  return dirs
end

-- Silero voice detection, which chaptr downloads as a required model.
-- Without it whisper glues pauses onto the next word, so a word said after
-- two seconds of silence is timed as starting when the silence starts.
local function findVad(model)
  local dirs = modelDirs()
  if model then table.insert(dirs, 1, (model:match("^(.*)[/\\][^/\\]+$"))) end
  for _, dir in ipairs(dirs) do
    local p = util.join(dir, "ggml-silero-v5.1.2.bin")
    if util.exists(p) then return p end
  end
end

local function findModel()
  local name = chaptrModelName()
  local dirs = modelDirs()
  local fallbacks = { "ggml-large-v3-turbo-q5_0.bin", "ggml-large-v3-turbo.bin", "ggml-medium.en.bin", "ggml-small.en.bin", "ggml-base.en.bin" }
  for _, dir in ipairs(dirs) do
    if name and util.exists(util.join(dir, name)) then return util.join(dir, name) end
    for _, f in ipairs(fallbacks) do
      if util.exists(util.join(dir, f)) then return util.join(dir, f) end
    end
  end
end

-- overrides: { whisper=, ffmpeg=, model= } paths the user picked by hand.
function M.locate(overrides)
  overrides = overrides or {}
  local function pick(key, finder)
    local p = overrides[key]
    if p and p ~= "" and util.exists(p) then return p end
    return finder()
  end
  local tools = {
    whisper = pick("whisper", function() return findTool("whisper-cli") end),
    ffmpeg = pick("ffmpeg", function() return findTool("ffmpeg") end),
    model = pick("model", findModel),
  }
  tools.vad = findVad(tools.model)
  return tools
end

function M.ready(tools)
  return tools.whisper and tools.ffmpeg and tools.model and true or false
end

-- media: any file ffmpeg can read (Resolve renders audio as a .mov).
-- Returns the CSV text of per-word timestamps, or nil and an error.
function M.transcribe(tools, media, workDir, language)
  local wav = util.join(workDir, "captions-audio.wav")
  local base = util.join(workDir, "captions-words")
  os.remove(wav)
  os.remove(base .. ".csv")
  local q = util.quote
  if not util.run(table.concat({ q(tools.ffmpeg), "-hide_banner -loglevel error -y -i", q(media), "-vn -ac 1 -ar 16000 -c:a pcm_s16le", q(wav) }, " ")) or not util.exists(wav) then
    return nil, "ffmpeg could not convert the timeline audio"
  end
  local args = { q(tools.whisper), "-m", q(tools.model), "-f", q(wav), "-ml 1 -sow -ocsv -np", "-of", q(base) }
  if language and language ~= "" and language ~= "auto" then
    args[#args + 1] = "-l " .. language
  end
  if tools.vad then
    args[#args + 1] = "--vad -vm " .. q(tools.vad)
  end
  util.run(table.concat(args, " "))
  os.remove(wav)
  local csv = util.read(base .. ".csv")
  os.remove(base .. ".csv")
  if not csv or not csv:find("\n%d") then return nil, "whisper produced no words" end
  return csv
end

return M
