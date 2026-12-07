-- Generate captions with every built-in preset and render a few frames of
-- each into <outdir>/<preset>_<frame>.png:
--   fuscript -l lua tests/gallery.lua <repo>/src <outdir> <frame> [<frame> ...]
package.path = arg[1] .. "/?.lua;" .. package.path
local outDir = arg[2]
local frames = {}
for i = 3, #arg do frames[#frames + 1] = tonumber(arg[i]) end

local pipeline = require("captions.pipeline")
local presets = require("captions.presets")
local whisper = require("captions.whisper")
local rapi = require("captions.resolve")
local util = require("captions.util")

local resolve = bmd.scriptapp("Resolve")
dofile(arg[1] .. "/../tests/guard.lua")(resolve)
local project, timeline = rapi.context(resolve)
local state = pipeline.load(timeline, 1)
print(pipeline.accurate(resolve, project, timeline, state, whisper.locate(), "en", nil))
local dir = rapi.renderDir(resolve)

local only = os.getenv("ONLY")
for _, preset in ipairs(presets.builtins) do
  if not only or preset.name == only then
    for i = timeline:GetTrackCount("video"), 2, -1 do timeline:DeleteTrack("video", i) end
    local editor = pipeline.regroup(state, rapi.fps(timeline), preset)
    local track, failed, n = pipeline.generate(resolve, project, timeline, state, editor, preset)
    print(preset.name, "track", track, "failed", failed, "captions", n)
    project:DeleteRenderPreset("gallery-restore")
    project:SaveAsNewRenderPreset("gallery-restore")
    for _, f in ipairs(frames) do
      local frame = f + timeline:GetStartFrame()
      project:SetCurrentRenderFormatAndCodec("png", "RGB8")
      project:SetRenderSettings({ SelectAllFrames = false, MarkIn = frame, MarkOut = frame, TargetDir = dir, CustomName = "g", ExportVideo = true, ExportAudio = false })
      local job = project:AddRenderJob()
      project:StartRendering({ job }, false)
      while project:IsRenderingInProgress() do bmd.wait(0.1) end
      project:DeleteRenderJob(job)
      os.rename(string.format("%s/g%08d.png", dir, frame), string.format("%s/%s_%d.png", outDir, util.slug(preset.name):gsub(" ", "-"), f))
    end
    project:LoadRenderPreset("gallery-restore")
    project:DeleteRenderPreset("gallery-restore")
  end
end
