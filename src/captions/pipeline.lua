-- The steps the panel runs, kept free of UI so they can be driven headless.
local util = require("captions.util")
local timing = require("captions.timing")
local chunk = require("captions.chunk")
local whisper = require("captions.whisper")
local rapi = require("captions.resolve")

local M = {}

function M.assets()
  local here = debug.getinfo(1, "S").source:gsub("^@", "")
  local dir = here:match("^(.*)[/\\][^/\\]+$") or "."
  return {
    drb = util.join(dir, "assets", "captions.drb"),
    base = util.join(dir, "assets", "base.comp"),
  }
end

function M.load(timeline, subtitleTrack)
  local segments = rapi.readSubtitles(timeline, subtitleTrack)
  return { segments = segments, words = timing.estimate(segments), accurate = false }
end

function M.accurate(resolve, project, timeline, state, tools, language, status)
  status = status or function() end
  local dir = rapi.renderDir(resolve)
  if not dir then return false, "No writable Media Storage location to render audio into" end
  status("Rendering timeline audio...")
  local media, err = rapi.renderAudio(resolve, project, dir)
  if not media then return false, err end
  status("Running whisper (this can take a minute)...")
  local csv
  csv, err = whisper.transcribe(tools, media, dir, language)
  os.remove(media)
  if not csv then return false, err end
  local timed = timing.parseWhisperCsv(csv, rapi.fps(timeline), timeline:GetStartFrame())
  state.words = timing.retime(state.words, timed, rapi.fps(timeline), state.segments)
  state.accurate = true
  local matched = 0
  for _, w in ipairs(state.words) do if w.matched then matched = matched + 1 end end
  return true, string.format("Matched %d of %d words to the audio", matched, #state.words)
end

function M.regroup(state, fps, preset)
  local caps = chunk.segment(state.words, fps, preset.layout)
  return chunk.toEditorText(state.words, caps)
end

function M.generate(resolve, project, timeline, state, editorText, preset, onProgress)
  local a = M.assets()
  local template, err = rapi.ensureTemplate(project, a.drb)
  if not template then return nil, err end
  local fps = rapi.fps(timeline)
  local words, caps = chunk.fromEditorText(editorText, state.words)
  if #caps == 0 then return nil, "There are no captions to place" end
  local captions = rapi.buildCaptions(words, caps, fps, preset)
  resolve:OpenPage("edit")
  local track, failed = rapi.place(project, timeline, template, captions, preset, a.base, onProgress)
  if not track then return nil, failed end
  return track, failed, #captions
end

return M
