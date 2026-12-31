# SoundscapeKit

[SoundscapePlayer](Sources/SoundscapeKit/Audio/SoundscapePlayer.swift) runs the shared Mac and
iPhone player. An AVAudioSourceNode calls the [stereo kernel](Sources/SoundscapeKit/Audio/SoundscapeKernel.swift).
It generates the audio on the device without a network connection. The canvas reads band levels only while it moves on screen.

## Picking a mode, Flow and breathing

Tap the sound name. Choose a tile to switch or **Done** to keep listening. Long-press or
right-click a daytime sound to pin it to widgets. Night sounds open the Sleep planner.
Only **Start Night** arms the night.

Open **Timer** or **Sound** in the panel at the bottom. **Tune** is a tab of the same settings. On wide Mac windows,
[settings](Sources/SoundscapeUI/SoundscapeSettings.swift) open beside the player.
On iPhone and in narrow windows they open in a sheet. Changes take effect immediately.
**Done** closes settings.

- Timer sets the duration or starts Flow, which alternates focus and break blocks.
- Sound controls layers. Rain, Ocean, Forest and Fireplace each offer a separate
  [close-up texture](Sources/SoundscapeKit/Audio/NatureDetail.swift). Turn it on to hear
  taps on glass, breaking foam, leaves or embers. Existing mixes start without it.
- In Unwind, open **Breath & mix** for guided breathing and layers. Bowls mark phase
  changes. The interval bell plays only during timed Meditate sessions.
- Tune adjusts tone, saves mixes and shows suggestions. **Zen** hides controls.
  [Scene](#scenes) changes the picture.

On iPhone, Control Center can start a Focus session. The Live Activity shows the mode,
timer, Flow block and Headphone Alarm target. On Mac, the menu bar also controls Flow.

Binaural audio requires verified stereo headphones. The player bypasses spatial processing
to keep the two carriers separate. On speaker, mono or disconnect, only that layer fades out.
The iPhone speaker mix raises the pads an octave and lowers the noise beds.

### Own sounds

Choose **New sound** under **My sounds** in the sound library. The mixer opens in the **Sound** tab. It layers five
[parts](Sources/SoundscapeKit/Model/OwnSound.swift), each with a level: tone, pad, noise, nature and rhythm.

- **Pitch** moves the tone in semitones. The pad and the rhythm stay in tune with it.
- **Opens slowly** lets the upper partials of the pad in over the chosen minutes, at the same loudness.
  **Warmth** sets how far it opens. The tone starts alone and the pad follows after a few seconds.
- **Save sound…** asks for a name and stores the parts and the scene as a saved mix, which syncs like the others. Changed parts of a saved sound stay
  unsaved until you choose **Save changes**. A changed scene is saved at once. The options button of its tile renames, duplicates or deletes it.

An own sound keeps the colour and the breathing guide of the mode that played before it. Choosing a mode leaves the own sound.
**Undo** brings unsaved parts back. An older app version plays a synced own sound as its mode.

[OwnVoice](Sources/SoundscapeKit/Audio/OwnVoice.swift) renders the parts. Loud parts share the headroom,
so a full mix stays near the level of a single part.

### Scenes

Every sound can have every scene. The swap button on the artwork of the Sound tab and **Scene** in the player show them as pictures.
A sound starts with the scene that suits it ([`MotionScene`](Sources/SoundscapeKit/Model/MotionLook.swift)). **All sounds** in the panel gives
every mode one scene, or each its own again. Own sounds keep theirs. The choice of a mode stays on the device.
Four [motion scenes](Sources/SoundscapeUI/MotionArtwork.swift) (Flow, Arcs, Rings, Drift) have a density, a speed, a warmth and a reaction.
The [others](Sources/SoundscapeUI/SoundscapeVisualizer.swift) (Circles, Stars, Rain, Waves, Forest, Fire) only follow the sound.
The choice and its density, speed, warmth and reaction are saved for each sound.

- The scenes follow the band levels of the sound that plays, never the microphone. The sound changes only size and brightness.
- A motion scene is a function of its loop phase. Each movement fits into `MotionPace.loop` a whole number of times, so the loop has no seam.
- The drawing stops while the app is not active or playback is paused. Reduce Motion, Low Power Mode and the system's
  reduced resource use show a still picture. This also applies to Zen.
- They use Canvas, not a `.metal` file, because a shader needs the separate Metal toolchain on each Mac that builds Sjel.

### Stay here

During playback, choose **Tune → Stay here** to hold the chord. Details keep moving and
the timer keeps running. Choose **Release harmony** or switch modes to release it.
Adaptive and Sleep do not offer this control.

Name and save a mix while holding a chord. A pin marks the saved moment. Selecting it
restores the chord, tone and layers without starting playback, changing the deadline or
turning on disabled binaural or AM layers.

### Coastal room and Zen

In Focus or Study, turn on **Tune → Coastal room**. Focus introduces two felt-key notes.
Study leaves longer gaps between bowed glass notes. Both arrangements thin out during
work and return before the timer fades. The original modes remain the default.
Save a mix to recall the room after changing modes.

The window opens towards the middle of a timed session and closes near the end. Without a
timer it stays half open. Turn off **Let the timer move the window** to set it yourself.
Opening brings the surf closer and softens taps on the glass. **Weather** controls each source.

Choose **Zen** in the panel. Waves and streaks on the glass follow the audio clock.
The music continues when the screen sleeps. Tap anywhere to return.

### Compare for coding or reading

Pause Focus or Study and open **Tune → Compare for coding** or **Compare for reading**. Listen to both clips through to the end.
The order varies. One uses the saved tone for that mode. The other uses your adjustments
or a suggested variation. Both use the same seed and matched RMS.

Choosing A or B sets that mode’s tone on this device. **Undo choice** restores the previous
preference. **Cancel** changes nothing. **Learn** blends your current settings into the
profile and clears that mode’s comparison undo. Auditions do not count as sessions.

### Transit arrival

In **Transit → Sound**, turn on **Soften before arrival**. Enter the time or select a
booked arrival on iPhone. The music recedes near arrival and stays quiet. Edit the time or
choose **Delay 10 min** for a delay. There is no live tracking. Leaving Transit clears the
arrival. None of these actions changes an alarm or timer.

### Move playback to iPhone

1. While playing on Mac, choose **Tune → Move to iPhone**. Leave the player open.
2. Open Sjel from Apple Handoff on iPhone. Check the output route in the prompt.
3. Choose **Move playback**. The Mac pauses first. The timer keeps its deadline. The chord,
   sequencer position and weather continue. Expect a gap while the oscillator tails restart.
   If a move fails, check both players before pressing Play again.

The advertised activity contains no music settings. Only the [continuation streams](Sources/SoundscapeKit/Audio/PlaybackLink.swift)
carry the session. A move cannot raise the player volume or enable a disabled AM or
binaural layer. Finish any session or arrival watch on the iPhone first. Sleep, alarms, Flow,
dawn and Adaptive do not transfer. Ordinary Handoff does not start playback.

## Mac update handoff

The in-app updater saves a single-use checkpoint after staging. Resume requires the expected
build, output device and source, headphone status, mode, volume and a valid timer within
`PlaybackHandoff.lifetime`. A rejection consumes the checkpoint. Paused playback, bedside,
active sleep cycles, alarms, dawn ramps and Flow do not resume. Restarting the engine leaves
a brief gap but does not log another play.

## Sleep

Choose a night sound under **Sleep**. Tap the sleep times to open **Sleep plan**. On the iPhone, **Tonight** on the Sound tab opens it too.
Choose overnight or a nap. For overnight, drag the bed or the alarm on the [dial](Sources/SoundscapeUI/SleepDial.swift),
or drag the night between them. A dot is the end of a full cycle. The fields below the dial set the exact times.
A saved plan, such as Weekday, changes the alarm, and the night keeps its length.
**Remind me to wind down** rings each evening on that device, `windDownMinutes` before bed, and not during a night.
Choose **Done** to review the plan before you start. Warm Rain remains the initial sound.

| Original | Alternative | Difference |
| --- | --- | --- |
| Crystal Bowls | Resonant Bowls | The same strikes excite nearby pitches that linger. |
| Night Train | Wooden Train | A soft knock follows the existing rail rhythm. |
| Warm Rain | Rain on Glass | Short taps replace the pitched droplets over the same wash. |

### Wake and backup alarms

**For an important departure, use Critical Wake Tonight. On Mac, set a separate system alarm.**
Critical Wake starts at the opening of `criticalWakeWindowMinutes`, without waiting for a
cycle. It applies to one night and cannot run in headphones-only mode. On iPhone, check that
AlarmKit scheduled the opening and deadline alarms. Wait for calendar calculations to finish.
If a change fails, check which alarm times remain in force.

Smart wake schedules a backup after the deadline and reschedules it when the media alarm
starts. Critical Wake keeps its fixed alarms. The media alarm raises the night sound and chime
until the last-resort tone joins at `SoundscapeKernel.lastResortLevel`. It uses media volume
and may play through headphones. System alarms are separate.

On iPhone, **Alarm** shows the output route separately from the timer and arrival watch.
Connecting headphones does not arm a timer. The speaker stays silent without headphones.
Choose a duration or a booked trip to set a timer. Use an arrival watch only on the ground.
**Test wake now** triggers the wake action immediately, even during a night.
A headphones-only nap does not change the overnight setting. See
[HeadphoneAlarmView](../ios/Sjel/Sources/Sleep/HeadphoneAlarmView.swift) for trip lead times.

Start the night on iPhone, then open Sjel on Watch. watchOS schedules the session only while
the Watch app is open. Check for `Wrist alarm confirmed`. Either device can signal wake to
the other over WatchConnectivity.

### How the night changes

- **Wind-down:** volume settles to the night level gradually. Moving the slider
  ends that fade. On iPhone, background audio continues. The [sleep controller](Sources/SoundscapeKit/Sleep/SleepCycleEngine.swift) checks for wake independently of the artwork.
- **Dim:** the [rest screen](Sources/SoundscapeUI/NightView.swift) shows a minute clock.
  **Show Night Controls** clears Dim. Otherwise the next session starts dimmed. Wake and
  morning screens take over automatically. Auto-Lock remains the default. **Always On**
  keeps the screen awake even when dimmed. Neither setting changes system brightness.
- **Dawn light:** select a dimmable HomeKit light on iPhone. During overnight sessions the
  light follows the target, reaches full brightness at wake and stays on. Naps skip the ramp.
  Keep Sjel running on the phone. See [DawnRamp](Sources/SleepCore/DawnRamp.swift).
- **Calendar:** **Earlier for my first event** uses the first busy timed event you did not
  decline, minus your ready time. If the event is the drive, enter only preparation time.
  Smart wake protects `CalendarWake.minimumNight`. Critical Wake can start immediately.
- **Cycles:** [WakePlan](Sources/SleepCore/SleepCycleModel.swift) selects the latest predicted
  cycle end in the window or the deadline. The heart button reads Apple Health nights.
  Sjel counts phone and Watch copies once. It uses standard timing until enough cycles exist.
  During the night, quiet minutes adjust onset. Movement and wrist heart rate can advance wake,
  by `WakeRule.earlyTolerance` at most and only inside the window. The next section lists the inputs.
- **Morning:** rate the wake to inform [calibration](Sources/SoundscapeKit/Sleep/NightCalibration.swift).
  Repeated poor early wakes can disable early waking. History uses
  `Application Support/Sjel/Soundscape/nights.json` ([SoundscapeStorage](Sources/SoundscapeKit/Model/SoundscapeStorage.swift)
  moves files from a leftover `Smiverk/Soundscape` folder and never overwrites a current file). The optional `sleep-cycle-history.json` archive in the same folder
  stays separate. Its timestamps have no offsets and never affect calibration.

### What decides the wake

| Input | Source | Used for |
|---|---|---|
| Sleep stages of 30 nights | Apple Health | Cycle length, time to fall asleep |
| Movement, all night | iPhone on the mattress | Sleep onset, light sleep |
| Movement and heart rate, last 28 minutes | Watch | Light sleep: a wrist that moves, or a rise in heart rate ([HeartTrend](Sources/SleepCore/WristLink.swift)) |
| Your rating, the stage and the heart rate rise at the wake | Morning screen, Apple Health | Personal thresholds ([NightCalibration](Sources/SoundscapeKit/Sleep/NightCalibration.swift)) |

Both devices apply `WakeRule` with the same heart rate threshold. The Watch sends each reading with its time.
Heart rate variability and resting heart rate tune the sound, not the wake: they describe a whole night and do not show
a light moment. The Watch writes its sleep stages after the night, so no app can use them live
(sources in `WristAlarm.swift`).

## Sync between Mac and iPhone

[SjelSync](Sources/SoundscapeKit/Sync/SjelSync.swift) shares saved mixes, the listening profile,
pinned sounds, the sleep plan with the bedtime, the saved plans, the sleep cycle profile and the night history.
Volume, output, dawn light, Dim, the evening reminder and anything armed for tonight stay on each device
([domains](Sources/SoundscapeKit/Sync/SoundscapeSyncDomains.swift)).

Each device writes only its own file, `<device ID>.json`, in `.sjel-sync/` at the vault root,
as LearningKit does with `.smiverk-learning.json`. Apps sync at launch, every `SjelSync.interval`,
and when playback or a night starts or stops. In the background the iPhone keeps syncing while it plays,
except during a night: the marker of a night has an end, so it needs no rewrites.

- The later change to a setting wins. The first device to sync a setting seeds it; a device
  that joins later adopts it.
- Night history merges by night. A rated night beats the same night without a rating.
- A running night keeps its plan. Settings from the other device apply after it stops.
- The player shows one line when the other device plays or runs a night.

To test sync without a second device, run the iPhone UI tests on a simulator
(`bash ios/Sjel/deploy.sh --ui-test`). With `--ui-sync-peer`, the app adds
[SyncPeerFixture](Sources/SoundscapeKit/Sync/SyncPeerFixture.swift) as a Mac in the fixture
vault. That Mac plays Focus and logged a short night.

### Night guard

While a night or nap runs, Sjel writes `NightMarker.containerPath` in the App Group
([NightMarker](Sources/SoundscapeKit/Model/NightMarker.swift)) and removes it at stop.
If the app ended during the night, its next launch removes the marker.
`mac/Sjel/build.sh --install` reads the Mac copy. `ios/Sjel/deploy.sh` reads the iPhone copy with
`devicectl device copy from`, which only reads; it is also checked before `--watch-only`. Both check
before the build and again right before each install, because a night can start while Xcode builds. Both refuse to
install until `NightMarker.staleAfter` past the plan's latest wake. `--allow-during-night` overrides.

## Listening and tests

Run from the repo root. Only the muted output tests need a Mac audio output.

```sh
swift test -Xswiftc -O --package-path soundscape --scratch-path soundscape/.build/optimized
SJEL_TEST_AUDIO_OUTPUT=1 swift test --package-path soundscape --filter PlaybackHandoffTests
SJEL_FULL_SESSIONS=1 swift test -c release --package-path soundscape --filter testFullSessionsAndNightRenderCost
```

Tests use temporary stores and `testSuite(_:)` UserDefaults. In debug builds,
`SoundscapeStorage.checkNotTesting` stops `swift test` when code reaches a default store, the
App Group container, `UserDefaults.standard`, EventKit or notifications. `-Xswiftc -O` keeps this guard and makes
the sound tests fast. `-c release` drops it.

Not checked on a physical iPhone since the move to the version 27 APIs (2026-12-11): interruptions and playback
after them (`resumptionRecommendationNotification` in `SoundscapePlayer.swift`).

The long test renders all three work durations without writing files. Its Mac timings include
sample checks. They do not measure screen power or iPhone battery use.

### Trace playback

The player logs each play and pause with the source file and line that called it, and each mode
change. To find what started playback:

```sh
/usr/bin/log show --last 1h --predicate 'subsystem == "io.github.larsboes.sjel" AND category == "playback"'
```

Use the full path: zsh has a builtin `log` that hides `/usr/bin/log`. Test runs log too; add
`AND process == "Sjel"` for the installed app only. Tests play into a muted mixer.

### Compare instruments without changing playback

```sh
SJEL_LISTEN_DIR="$PWD/soundscape/.build/listening/rooms" \
    swift test -c release --package-path soundscape --filter InstrumentListeningTests
```

Each pair uses two shipping kernels. Compare `current` with `trial`. Speaker voicing only
simulates the mix. Check the actual speaker and the transition to the alarm separately.

### Look at the scenes and measure them

```sh
SJEL_SCENE_DIR=/tmp/sjel-scenes swift test -Xswiftc -O --package-path soundscape --filter MotionSceneTests/testWritePictures
SJEL_SCENE_COST=1 swift test -Xswiftc -O --package-path soundscape --filter MotionSceneTests/testSceneCost
SJEL_LISTEN_DIR="$PWD/soundscape/.build/listening/own" \
    swift test -Xswiftc -O --package-path soundscape --filter OwnSoundTests/testRenderLoudnessComparison
```

The cost test draws each scene in an almost transparent window and prints the processor and graphics time next to an empty window.
Compare two rounds before you call a difference real. The last command writes own sounds and modes for the loudness measurement below.

### Compare Focus and the coastal observatory

```sh
export SJEL_LISTEN_DIR="$PWD/soundscape/.build/listening/coastal"
swift test -c release --package-path soundscape --filter ObservatoryListeningTests
for track in "$SJEL_LISTEN_DIR"/*.wav; do
    ffmpeg -hide_banner -nostats -i "$track" -af ebur128=peak=true:framelog=verbose -f null -
done
```

Use the same measurement for instrument pairs. Lower the louder file by the integrated LUFS
difference with one constant gain. Do not normalize individual passages. The opening and
ending are quieter by design.
