# Package `audio`

SDL-free mixing library. The output device is in [`platform`](platform.md#audio-device).

## Mixer

`mixer_create(Mixer_Desc)` sets the sample rate, output channels (1 or 2), capacities and the speed
of sound. `mixer_render(m,out)` replaces `out` with interleaved f32 frames, under full scale through
the [limiter](#buses) of the master.

### Threads

`mixer_render` can run on an audio thread; everything else belongs to a single other thread (the
game thread), with no shared locks. With `decoder_thread`, a third thread decodes [feeds](#feeds).

- The game thread's requests enter a lock-free queue; when full, the function returns false or a
  handle 0 and adds to `commands_dropped`.
- The audio thread drains the queue at the start of each chunk (`CHUNK_FRAMES` or less) and ramps
  over it every change of volume, pan, position, pause and bus.
- What it reports comes back through atomics. Call `mixer_update` once per frame on the game thread:
  it frees what finished and, without a decoder thread, decodes ahead.
- `mixer_render` and the decoder thread count subnormal floats as zero, so no filter or delay line
  carries a guard of its own.
- While parameters do not change, one call or chunks of any size give the same samples.
- `mixer_destroy` requires that the audio thread is no longer rendering.

## Sounds

Mono or stereo, at their own sample rate. `sound_create` copies f32 samples made in memory.
`sound_load` takes a WAV, an Ogg Vorbis or a lossless file, told apart by their first bytes, and
keeps the file as it came: every voice decodes it a little ahead of what plays. A short sound and
music take the same path: no decode at load, no copy of decoded samples and no stream API.

- **Loading checks, decodes nothing.** It refuses files that cannot start (no frames, a rate out of
  range, a broken block table or Vorbis setup). A damaged block or page inside plays as silence.
- **Vorbis setups.** The expanded setup of a Vorbis file (150-190 KB) is the same for every file of
  one encoder mode, so the mixer keeps one `Vorbis_Setup` per distinct header
  (`third_party/stb_vorbis/shared.c`).
- **Lossless** (`lossless.odin`): 16 bit samples coded as FLAC codes them, in blocks that decode on
  their own, so a voice starts at any frame. It decodes to the same f32 as the 16-bit WAV.
- **Loop start.** `sound_set_loop_start` names the frame a loop goes back to, so an intro plays
  once; the import reads it from a WAV's sampler chunk or a Vorbis `LOOPSTART` comment.
- `sound_destroy` invalidates the handle at once and ends its voices; memory goes in a later
  `mixer_update`.
- `decode`, `wav_decode` and `vorbis_decode` decode a whole file without a mixer. A truncated WAV
  gives its complete frames; more than two channels give `Unsupported_Format`.

### Feeds

A voice of a loaded sound plays from a feed: a ring of decoded 16 bit frames that a decoder fills
ahead and the audio thread reads without waits. They come from one pool allocated with the mixer
(`feed_capacity`, `feed_frames`); each voice has its own, also when many play the same sound.

- **A start sounds when it was scheduled**, whatever the decoder thread does, so the same input
  mixes the same samples on every run and machine. Every loaded sound keeps its first frames
  decoded, and a start from its beginning copies them (0.4 µs). Any other start (an offset, a high
  pitch) decodes on the calling thread: 10-30 µs for an Ogg, 80 µs for a lossless block in a dev
  build.
- **Without a decoder thread**, whoever renders calls `mixer_update` or `mixer_decode` before each
  render; a recording calls `mixer_decode`.
- **A late decode** goes silent (`underruns`) and resumes with the frame it stopped at.
- A loop is sample exact, also for interpolating. `voice_set_loop(false)` ends at the next end of
  the sound; turning a loop on applies at an end not decoded yet.
- The pitch of a voice that plays from a feed is capped.
- No free feed: `voice_play` returns 0 and counts `feeds_busy`. A fading voice keeps its feed until
  it ends.

## Voices

`voice_play(m,sound,desc)`: start from `VOICE_DEFAULT`, because a zeroed desc is silent. The handle
is valid until a `mixer_update` sees the voice finish or until it is stolen.

- **Resampling.** At its own pitch and the mixer's rate a voice copies its samples; otherwise it
  takes Godot's cubic Hermite, which keeps the highs that linear interpolation dulls.
- **Pan.** Mono: constant power. Stereo: balance, lowers the side it moves away from.
- **Fades** are linear and exact to the sample. A voice fading out to stop accepts no other fade.
  Stopping without a fade and pausing ramp within one chunk.
- **Aligned start.** With `start_frame` (mixer clock) the first sample comes out on that frame, even
  in the middle of a render; `delay` counts from there. Requests between `mixer_batch_begin` and
  `mixer_batch_end` take effect in one chunk: the layers of a sound stay in step to the sample.
- A low-pass, a position or a reverb send mixes the voice apart; any other goes straight to its bus
  at no extra cost. A binaural voice is sent to the reverb as one source, before its HRTF.
- **Stealing.** Without free voices, `voice_play` takes the one with the lowest priority and, among
  equals, the oldest, if its priority does not exceed the new one's; if not, it returns 0. It is the
  last resort: `engine/audio` hands the voices to the sources heard most.

## Buses

Every voice sounds on a bus and every bus on the master (`BUS_MASTER`) or on one created before it.
Buses are a fixed set, never a graph, and are not destroyed. A game's named buses belong to
[`engine/audio`](../../mirai-gameplay/references/libraries.md#audio).

- A bus runs its [reverb](#reverb), its filters in order, its effects and its volume.
- **Limiter.** The master goes through a limiter with no lookahead (Godot's hard limiter without its
  delay, so the mix adds no latency). A mix that never reaches full scale comes out as it is.
- **Filters** (`bus_set_filter`): the Audio EQ Cookbook's biquads; `q` 0 is Butterworth. A change
  crossfades over a chunk, so a sweep has no steps.
- **Effects** (`bus_set_effect`): what a plugin adds, a `"contextless"` procedure on the stereo
  frames in place. The mixer owns its state and frees a replaced one once the audio thread let go;
  until then the slot refuses another. The echo is the `echo` plugin
  ([plugins](../../mirai-plugins/references/plugins.md#first-party-plugins)). Reverb, filters and
  ducking stay stages of every bus because snapshots blend their values.
- **Mute and solo.** While any bus is soloed (never the master), only the soloed ones, those that
  play into them and those they play through are heard; Godot's solo silences what plays into it.
- **Meters.** `bus_meter` gives the peak of each channel after the volume, from any thread.
- **Ducking.** `bus_set_duck` lowers a bus while the peak of `source`, after its volume and filters,
  exceeds `threshold`. A source created before the bus is heard one chunk late. The master is not
  ducked.

## Reverb

`reverb.odin` follows Freeverb. There are two kinds:

- **The room's**, one per mixer, to which voices send their signal after their gains and filter: a
  distant or covered voice sends less. `reverb_set` chooses the bus where it returns, before that
  bus's volume, filter and ducking. `wet` 0 turns it off and clears it.
- **One per bus** (`bus_set_reverb`): adds its tail to what the bus plays dry.

## Positional audio

Right-handed, Y up, meters: a listener without rotation looks toward -Z with +X to its right. The
direct, binaural and panning effects translate Steam Audio's.

- Closer than `min_distance` the gain is 1; every model fades to 0 before `max_distance`, so a far
  source is not heard rather than heard faintly everywhere.
- **Direct effect.** One gain and a three-band EQ per voice: air absorption, and `occlusion`
  blending each band toward `transmission`. The EQ never raises a band and is left out near and in
  sight.
- **Output.** One `Output_Kind` per mixer. Headphones convolve each voice with the HRTF of its
  direction and come out `BINAURAL_OVERLAP` samples late; speakers pan on the horizontal plane; mono
  plays centered.
- The HRTF is Steam Audio's CIPIC (`audio/hrtf/cipic_124.hrtf`) at `MIXER_RATE`, the only rate the
  mixer renders at. It loads the first time the output is headphones; speakers never pay for it.
- **Near the listener.** Within `near_radius` a voice loses its direction gradually, so a source
  through the listener crosses between ears without a jump.
- Values that are not a number are refused by the voice and listener setters.
- `delay` of a spatial voice starts it later by its distance over the speed of sound; it is not a
  delay line, so a source that moves afterwards only shifts its pitch by Doppler.
- **Listeners.** Up to `LISTENERS_MAX` (split screen), each with the bands its medium lets through
  (`lowpass_bands` under water). A voice is heard from one slot; choosing it belongs to
  `engine/audio`. With more than one, Doppler ignores listener velocity, so switching never jumps in
  pitch.
- A stereo sound with a position keeps its width by its `spread`, meters across it: wide up close
  and a point far away. The default is Unreal's, the width of a pair of speakers; 0 is a point
  source, its channels averaged.

## What it does not do

More than one room reverb, reflections, pathing, baked or convolution reverb from geometry (a later
plugin), ambisonics, other HRTFs, sounds or output of more than two channels, and seeking or
querying the position of a playing voice.
