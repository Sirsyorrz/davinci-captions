-- DaVinci Captions: turns Resolve's subtitle track into styled, animated
-- Text+ captions. Run from Workspace > Scripts > Edit.
--
-- The modules live in Fusion/Modules/Lua/captions, next to Fusion/Scripts.

local function fusionRoot()
  local here = debug.getinfo(1, "S").source:gsub("^@", "")
  local root = here:match("^(.*)[/\\]Scripts[/\\][^/\\]+[/\\][^/\\]+$")
  if root then return root end
  local sep = package.config:sub(1, 1)
  if sep == "\\" then
    return (os.getenv("APPDATA") or "") .. "\\Blackmagic Design\\DaVinci Resolve\\Support\\Fusion"
  end
  local home = os.getenv("HOME") or ""
  local mac = home .. "/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion"
  local f = io.open(mac .. "/Modules/Lua/captions/ui.lua", "r")
  if f then
    f:close()
    return mac
  end
  return home .. "/.local/share/DaVinciResolve/Fusion"
end

local root = fusionRoot()
package.path = root .. "/Modules/Lua/?.lua;" .. root .. "\\Modules\\Lua\\?.lua;" .. package.path
for name in pairs(package.loaded) do
  if name:match("^captions%.") then package.loaded[name] = nil end
end

local ok, ui = pcall(require, "captions.ui")
if not ok then
  print("DaVinci Captions could not load its modules from " .. root .. "/Modules/Lua/captions:\n" .. tostring(ui))
  return
end

local app = resolve or Resolve()
local fusion = fu or app:Fusion()
local ran, err = pcall(ui.run, app, fusion)
if not ran then print("DaVinci Captions: " .. tostring(err)) end
