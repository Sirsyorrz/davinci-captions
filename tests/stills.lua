-- Render single frames of the current timeline for eyeballing captions:
--   fuscript -l lua tests/stills.lua <outdir> <frame> [<frame> ...]
-- Each frame is rendered into Resolve's media storage and copied to outdir.
local out = arg[1]
local resolve = bmd.scriptapp("Resolve")
local project = resolve:GetProjectManager():GetCurrentProject()
local tl = project:GetCurrentTimeline()
local volume = resolve:GetMediaStorage():GetMountedVolumeList()[1]
local dir = volume .. "/davinci-captions-tmp"

project:DeleteRenderPreset("stills-restore")
project:SaveAsNewRenderPreset("stills-restore")
for i = 2, #arg do
  local frame = tonumber(arg[i]) + tl:GetStartFrame()
  project:SetCurrentRenderFormatAndCodec("png", "RGB8")
  project:SetRenderSettings({ SelectAllFrames = false, MarkIn = frame, MarkOut = frame, TargetDir = dir, CustomName = "still", ExportVideo = true, ExportAudio = false })
  local job = project:AddRenderJob()
  project:StartRendering({ job }, false)
  while project:IsRenderingInProgress() do bmd.wait(0.1) end
  project:DeleteRenderJob(job)
  local src = string.format("%s/still%08d.png", dir, frame)
  os.execute(string.format("mv '%s' '%s/frame_%s.png'", src, out, arg[i]))
end
project:LoadRenderPreset("stills-restore")
project:DeleteRenderPreset("stills-restore")
