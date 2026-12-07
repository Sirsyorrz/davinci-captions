local M = {}

M.windows = package.config:sub(1, 1) == "\\"
M.sep = M.windows and "\\" or "/"

function M.join(...)
  local parts = { ... }
  local out = table.remove(parts, 1)
  for _, p in ipairs(parts) do
    if out:sub(-1) == "/" or out:sub(-1) == "\\" then out = out .. p else out = out .. M.sep .. p end
  end
  return out
end

function M.exists(path)
  local f = io.open(path, "rb")
  if f then f:close() return true end
  return false
end

function M.read(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

function M.write(path, data)
  local f, err = io.open(path, "wb")
  if not f then return false, err end
  f:write(data)
  f:close()
  return true
end

function M.quote(path)
  return '"' .. path .. '"'
end

-- Inside Resolve, folders are made and listed with Fusion's own bmd
-- functions: on Windows every os.execute or io.popen opens a console window,
-- and these run on nearly every edit. The shell is only a fallback for plain
-- Lua (the unit tests).
local fusion = type(bmd) == "table" and bmd.createdir and bmd.direxists and bmd.readdir and bmd

function M.mkdir(path)
  if fusion then
    if not fusion.direxists(path) then fusion.createdir(path) end
    return
  end
  if M.windows then
    os.execute('if not exist "' .. path .. '" mkdir "' .. path .. '"')
  else
    os.execute("mkdir -p '" .. path:gsub("'", "'\\''") .. "'")
  end
end

-- Full paths of the files in `dir` whose names end in `ext`.
function M.listFiles(dir, ext)
  local files = {}
  local function add(name)
    name = name:gsub("\r$", "")
    if name:sub(-#ext) == ext then files[#files + 1] = M.join(dir, name) end
  end
  if fusion then
    for _, entry in ipairs(fusion.readdir(M.join(dir, "*" .. ext)) or {}) do
      if type(entry) == "table" and entry.Name and not entry.IsDir then add(entry.Name) end
    end
    return files
  end
  local cmd = M.windows and ('dir /b "' .. dir .. '\\*' .. ext .. '" 2>nul') or ("ls -1 '" .. dir .. "' 2>/dev/null")
  local h = io.popen(cmd)
  if h then
    for line in h:lines() do add(line) end
    h:close()
  end
  return files
end

-- cmd.exe strips the outer pair of quotes from the line it is given, so a
-- command whose first token is quoted needs one more pair around everything.
function M.run(cmdline)
  cmdline = cmdline .. (M.windows and " >nul 2>&1" or " >/dev/null 2>&1")
  if M.windows then
    cmdline = '"' .. cmdline .. '"'
  else
    -- Resolve runs scripts with its own libs first on LD_LIBRARY_PATH (and
    -- DYLD_* on macOS); system ffmpeg then loads Resolve's old glib and dies
    cmdline = "env -u LD_LIBRARY_PATH -u LD_PRELOAD -u DYLD_LIBRARY_PATH -u DYLD_FALLBACK_LIBRARY_PATH " .. cmdline
  end
  local a, b, c = os.execute(cmdline)
  if type(a) == "number" then return a == 0 end
  return a == true or (a and c == 0)
end

function M.env(name)
  local v = os.getenv(name)
  if v and v ~= "" then return v end
end

function M.home()
  return M.env("HOME") or M.env("USERPROFILE") or "."
end

-- Where presets and settings live, outside any one Resolve project.
function M.dataDir()
  local base
  if M.windows then
    base = M.join(M.env("APPDATA") or M.home(), "davinci-captions")
  elseif M.exists("/System/Library/CoreServices/SystemVersion.plist") then
    base = M.join(M.home(), "Library", "Application Support", "davinci-captions")
  else
    base = M.join(M.env("XDG_DATA_HOME") or M.join(M.home(), ".local", "share"), "davinci-captions")
  end
  return base
end

local function serializeValue(v, indent, out)
  local t = type(v)
  if t == "string" then
    out[#out + 1] = string.format("%q", v)
  elseif t == "number" then
    out[#out + 1] = (v == math.floor(v) and math.abs(v) < 1e15) and string.format("%d", v) or string.format("%.17g", v)
  elseif t == "boolean" then
    out[#out + 1] = tostring(v)
  elseif t == "table" then
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
      if type(a) == type(b) then return a < b end
      return type(a) == "number"
    end)
    out[#out + 1] = "{\n"
    local pad = indent .. "  "
    for _, k in ipairs(keys) do
      out[#out + 1] = pad
      if type(k) == "string" and k:match("^[%a_][%w_]*$") then
        out[#out + 1] = k .. " = "
      else
        out[#out + 1] = "["
        serializeValue(k, pad, out)
        out[#out + 1] = "] = "
      end
      serializeValue(v[k], pad, out)
      out[#out + 1] = ",\n"
    end
    out[#out + 1] = indent .. "}"
  else
    out[#out + 1] = "nil"
  end
end

function M.serialize(v)
  local out = { "return " }
  serializeValue(v, "", out)
  out[#out + 1] = "\n"
  return table.concat(out)
end

-- Loads a file written by serialize without giving it access to anything.
function M.deserialize(s)
  if not s then return nil end
  local chunk = loadstring and loadstring(s) or load(s, "data", "t", {})
  if not chunk then return nil end
  if setfenv then setfenv(chunk, {}) end
  local ok, v = pcall(chunk)
  if ok then return v end
end

function M.copy(t)
  if type(t) ~= "table" then return t end
  local out = {}
  for k, v in pairs(t) do out[k] = M.copy(v) end
  return out
end

-- Fill in anything `t` lacks from `defaults`, recursively.
function M.merge(defaults, t)
  local out = M.copy(defaults)
  for k, v in pairs(t or {}) do
    if type(v) == "table" and type(out[k]) == "table" then out[k] = M.merge(out[k], v) else out[k] = M.copy(v) end
  end
  return out
end

function M.hexToRgb(hex)
  hex = (hex or "#FFFFFF"):gsub("#", "")
  if #hex ~= 6 then return 1, 1, 1 end
  return tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255
end

function M.rgbToHex(r, g, b)
  local function c(x) return math.max(0, math.min(255, math.floor(x * 255 + 0.5))) end
  return string.format("#%02X%02X%02X", c(r), c(g), c(b))
end

-- Character count for Text+ write-on ranges, which count characters, not bytes.
function M.utf8len(s)
  local _, n = s:gsub("[^\128-\191]", "")
  return n
end

function M.slug(name)
  local s = name:gsub("[^%w%-_ ]", ""):gsub("%s+", " ")
  return s ~= "" and s or "preset"
end

return M
