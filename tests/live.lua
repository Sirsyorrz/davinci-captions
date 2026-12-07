-- Headless run against the open Resolve timeline:
--   fuscript -l lua tests/live.lua <repo>/src [preset name] [accurate]
local src = arg and arg[1] or "src"
package.path = src .. "/?.lua;" .. package.path

local pipeline = require("captions.pipeline")
local presets = require("captions.presets")
local whisper = require("captions.whisper")
local rapi = require("captions.resolve")

local resolve = bmd.scriptapp("Resolve")
local project, timeline = rapi.context(resolve)
local preset = presets.find(arg[2] or "YouTube Clean")
print("preset", preset.name)

local state = pipeline.load(timeline, 1)
print("segments", #state.segments, "words", #state.words)
if arg[3] == "accurate" then
  local tools = whisper.locate()
  print("tools", tools.whisper, tools.ffmpeg, tools.model)
  print(pipeline.accurate(resolve, project, timeline, state, tools, "en", nil, print))
end

local editor = pipeline.regroup(state, rapi.fps(timeline), preset)
print(editor:sub(1, 400))
local t0 = os.time()
local track, failed, n = pipeline.generate(resolve, project, timeline, state, editor, preset)
print("track", track, "failed", failed, "captions", n, "seconds", os.time() - t0)
