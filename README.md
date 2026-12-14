# DaVinci Captions

Turns DaVinci Resolve's own subtitle track into styled, animated Text+ captions.

Resolve's transcription cuts lines on a character count, so captions often stop mid-phrase ("I'm gonna tell you the" / "specs of a brand new phone"). This script regroups the words into natural captions, lets you edit them, and places one Text+ per caption on a new video track with the preset you pick.

- Regroups on sentence ends, commas and pauses, and avoids ending a caption or line on words like "the", "of" or "my"
- Word timing estimated from syllables within each subtitle
- Built-in presets for long-form and short-form, plus your own
- Per-word modes: words appear as they are spoken, or the spoken word is highlighted
- Save a Text+ you styled and keyframed in the Inspector as a preset; its animation is stretched to fit every caption

## Requirements

- DaVinci Resolve Studio 21 (the free version does not run script windows)

## Install

**Windows:** download this repo (Code > Download ZIP), unzip it, and double-click `install.bat`.

**Linux / macOS:** run `./install.sh`.

Restart Resolve if it was open. The script is under **Workspace > Scripts > DaVinci Captions**.

## Use

1. Make subtitles: **Timeline > Create Subtitles from Audio**.
2. Open DaVinci Captions, pick the subtitle track and click **Load subtitles**.
3. Edit the captions in the **Captions** tab. One caption per line: move line breaks to merge or split captions, and fix words. Timing follows the words. **Use Resolve's lines** makes one caption per subtitle, split and timed exactly like Resolve's track. **Re-split captions** throws your edits away and splits the subtitles again using the Layout settings on the Style tab, which is what you want after changing those.

**In/Out points:** if the timeline has In and Out marks, Generate and Apply to track only place captions between them, so a long video can be done in parts.

Your edited lines are saved per timeline, so closing the window or Resolve doesn't lose them. If you change the subtitles in Resolve, the next load starts fresh.
4. Pick a preset (or tweak it in the **Style** tab) and click **Generate captions**. They go on a new video track named Captions.

How long each caption stays up is set on the Style tab: **Hold after** (seconds after the last word), **Min seconds**, and **Bridge gaps** (gaps shorter than this between captions are closed so text doesn't blink off). Set them to 0 for captions that follow the voice as tightly as possible.

**Edits go straight to the timeline:** once captions are placed, a second after you stop typing the change is made on the timeline too. A line whose words you fixed has its clip's text changed where the clip is, keeping the look it was styled with. Lines you split, merge, add or delete have their clips replaced, on the track the first of them was on. Changes to more than 20 captions at once (a big paste, or deleting most of the list) are left for Apply to track. Lines not on the timeline yet (not generated, or outside In/Out when you generated) are left for Generate or Apply too.

**Right-click a caption** in the list for the menu below. Select several lines first (drag over them) and right-click inside the selection to act on all of them.
- **Go to on the timeline:** moves the playhead to it.
- **Move to V3: Speaker A** (one entry per video track) or **Move to a new track:** moves its clip there, for one track per speaker. Name the tracks in Resolve and the menu shows the names. Resolve can't move clips between tracks from a script, so the clip is remade on the other track with the same look, keyframes and text, and the old one deleted. If that track already has a clip at that time, it isn't moved. If the caption's clip is one of several clips selected on the timeline, all of them move.

**Apply to track** is for style changes: it brings an existing caption track in line with the Captions list and the current preset. Captions whose text you didn't change stay exactly where they are on the timeline (including any you moved or trimmed) and are only restyled, so text edited in the Inspector stays too. Lines you split, merged or reworded are rebuilt and fitted around them. With In/Out set it only touches that range.

**Apply to selected** restyles only the Text+ clips you've selected on the timeline (click, Ctrl+click for more) with the current preset, keeping their timing. Words you fixed in their lines of the Captions list are put on them too, as Apply to track does, but no clips are added or removed. Handy for trying a look on a few captions, or giving some lines a different preset.

**Track colour:** each caption track gets its own clip colour when it's generated, and the box next to the Update track shows and changes it (every clip on that track, straight away). Resolve doesn't let scripts set the track header colour itself, so the clips carry it.

**Preview on the timeline at the playhead** (top of the Style tab) puts one caption on a Caption Preview track at the playhead and updates it as you change settings or switch presets. The track is removed when you close the window. Each colour has a swatch that opens a colour picker: drag in the square for saturation and brightness, pick the hue on the bar under it, or type hex or RGB. Basic colours and your recent picks sit below. The hex box next to the swatch works too.

**The list follows the timeline:**
- The caption under the playhead is highlighted in yellow in the Captions list and kept in the middle of the view (between captions, the previous one stays highlighted).
- Change a caption's words in the Inspector and that line in the list changes to match.
- Delete a caption clip and its line is removed from the list.
- Move or trim a caption clip and its animation is refitted to the new length straight away. The new timing is remembered, so Apply to track and the list keep it.
- Add a Text+ to a caption track yourself (from the Effects library, or by copying a caption clip) for something the subtitles missed, and it is added to the list as its own caption, at its place in time. Apply to track restyles it with the preset (font, look, animation) but never moves, trims or removes it, and keeps its text. Its text stays in sync both ways: edit it in the Inspector and the line changes, edit the line in the list and the clip's text changes. Re-split never merges it with other lines, and deleting its line from the list doesn't delete the clip (delete the clip on the timeline for that). Apply only ever replaces or removes clips this tool placed.
- Move a caption clip to another track (one track per speaker, say), or add or remove tracks so the caption track changes number, and the clip is followed there. Apply to track only places captions that have no clip on any track, so captions moved elsewhere aren't put back.
- **Read from timeline** (Captions tab) rebuilds the list from the caption Text+ on every caption track, with the timing they have. Use it if the list and the timeline ever drift apart; nothing on the timeline changes.
- Apply on a caption track the window isn't following yet (made with an older version, or restored from a Timeline Backup) reads that track into the Captions list as it is: every Text+ becomes a line with the timing it has, and nothing on the track is replaced or removed.

Moves and trims are only noticed near the playhead while the window is open, and the whole track is checked when you press Generate or Apply or open the window, so edits made while it was closed are picked up too.

Changing Chars per line, Lines, Max words or Max seconds re-splits the Captions list straight away, unless you've edited the list by hand; then it's left alone until you click Re-split captions.

## Presets

| Preset | Look |
|---|---|
| YouTube Clean | White, black outline, fade |
| YouTube Boxed | Dark box behind each line |
| Soft Shadow | Soft drop shadow, slow fade |
| Pop In | Heavy text that pops in |
| Word Reveal | Words appear as they are spoken |
| Karaoke Highlight | Spoken word turns yellow |
| Typewriter | Types on, boxed |
| Short-Form Punch | 1 to 3 big uppercase words, spoken word in green |

**Your own presets:** change anything in the Style tab, type a name and click **Save**.

**Pop:** with In set to pop, **Pop start** is the size it starts at, **Pop peak** how big it overshoots before settling on the real size (100% for no overshoot), and **Peak at** when the overshoot happens, as a share of the In frames. For a bigger pop try 40% / 125% / 60% with 8 In frames.

**Your own animation (flip, spin, slide, anything):** put a Text+ on the timeline and keyframe it in the Inspector's **Title** tab: Layout (Size, Position, Angle X/Y/Z for flips and spins), Transform, opacity of any element. Put the intro keys in the first half of the clip and the outro keys in the second half. Select the clip, type a preset name and click **From selected Text+** next to Custom in the Animation section. Only the keyframes are taken; the look still comes from the Style tab. In and Out are set to custom, and their Frames stretch the animation. Size is applied relative to each caption's size and Position as an offset from where the caption sits, so it works with any look. Everything animated on that Text+ is captured, so start from a fresh Text+ rather than a caption clip that already has the pop or fade on it.

**From a Text+ you styled:** put a Text+ on the timeline, style it and keyframe it in the Inspector's **Title** tab (keyframes in the Video tab, like Zoom or Position, live on the clip and can't be copied). Select it, type a preset name and click **Use selected Text+**. Keyframes in the first half of the clip stay tied to the start of each caption, the rest to the end, so an intro and outro animation fit captions of any length.

Presets are stored in `%APPDATA%\davinci-captions\presets` on Windows and `~/.local/share/davinci-captions/presets` on Linux; copy the files to share them.

## Notes

- The first run in a project imports a small bin, **DaVinci Captions**, holding the Text+ every caption is made from. Leave it in the Media Pool.
- Sound tags like "(music)" in the subtitles are skipped.

## Development

```
luajit tests/run.lua                      # regrouping, timing and alignment
```

`tests/live.lua`, `tests/gallery.lua`, `tests/smoke_live.lua` and the other `tests/smoke_*.lua` drive a running Resolve through `fuscript` (Preferences > System > General > External scripting using: Local).
