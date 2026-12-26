# Architecture

MLXRead is a menu-bar utility with one interaction: **Option–Escape** reads
the current selection aloud with a local MLX model; pressing it again cancels
everything immediately.

## Application startup

[`LSMultipleInstancesProhibited`](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/LaunchServicesKeys.html)
asks Launch Services to refuse extra instances.
Before constructing `AppState`, `AppDelegate` also acquires a nonblocking
exclusive file lock in the user's MLXRead application-support directory. This
covers direct executable launches and simultaneous starts from different app
copies before any model store, update service, or shortcut registration starts.
An already-running older copy is respected through `NSRunningApplication`.
Duplicate launches exit and reopen the existing app when it is ready. An older
binary that lacks both protections can still launch alongside this build; the
installed copy must be updated for the regular Applications-folder launch path.

The kernel releases the lock when the process exits, including a crash. The
empty file remains in place; it is not a PID file and must not be deleted as
startup cleanup. An unexpected lock error fails startup with a local error log.
XCTest hosting skips this process-global gate, as it already skips production
shortcut registration and window setup.

```
             System hotkey (Carbon)                  ┌─────────────────────┐
  ⌥⎋ ──────► GlobalHotkeyService ──── main queue ──► │  SpeechCoordinator  │ ◄── observed by
             (suppresses only ⌥⎋)                    │  (@MainActor, the   │     MenuBarContent,
                                                     │  ONLY state owner)  │     Settings, HUD
                                                     └──────────┬──────────┘
                 ┌───────────────────────────────┬──────────────┤
                 ▼                               ▼              ▼
      SelectedTextService              SpeechEngine       StreamingAudioPlayer
      1. AXSelectedTextReader          (protocol)         (actor)
         kAXFocusedUIElement           ├ NativeMLX…       AVAudioEngine
         kAXSelectedText[Range]        │  (actor, mlx-    └ AVAudioPlayerNode
      2. ClipboardSelectionReader      │   audio-swift)     └ AVAudioUnitTimePitch
         snapshot → ⌘C → bounded       └ MockSpeechEngine    bounded AudioQueue(4)
         wait → restore-if-safe
                 │                               │
                 ▼                               ▼
      PasteboardSnapshot            TextNormalizer → TextChunker → per-chunk
      (changeCount-guarded)         generateStream → SpeechAudioChunk stream
```

## The state machine

`SpeechCoordinator.state` (`SpeechState`) is the single source of truth:

```
permissionRequired / modelRequired / voiceRequired  (resting gates)
idle ─⌥⎋─► capturing ─► preparing ─► generating ─► playing ─► idle
  ▲                                     │             │
  └──────── stopping ◄──── ⌥⎋ ──────────┴─────────────┘
failed(error)  (retained until the next read, voice/model choice, or readiness change)
```

Availability refreshes compare the current permission/model gate with the
previous one. Download progress and other unchanged updates retain a reading
error; retrying or choosing another voice or model can clear it explicitly.
Catalog refreshes never change the saved voice. Model readiness also checks
the selected voice file, because an interrupted catalog can contain usable
weights and some voices while the saved voice is missing. Settings shows the
saved choice as unavailable and requires an explicit choice; reading and
selected-voice previews stay gated until that voice arrives or another available voice is chosen.
Individual previews validate their requested voice separately; a missing saved
voice does not prevent auditioning another available voice.

Every read gets a **generation UUID**. The UUID is checked:
1. in the coordinator loop before each chunk is forwarded,
2. in the player before each chunk is scheduled (session identity),
3. via the `AudioQueue` epoch for late buffer-completion callbacks.

A cancelled generation can therefore never leak audio into a newer session.

## Streaming model

Kokoro, Soprano, Chatterbox, and the pinned Pocket Swift implementation produce one audio
buffer per call (no incremental audio),
so MLXRead creates streaming at the app level: `TextChunker` splits the
normalized selection into deterministic sentence chunks (~300 chars target),
the engine synthesizes them sequentially, and each chunk is scheduled on the
player node the moment it exists. Playback begins after the first chunk;
synthesis of chunk N+1 overlaps playback of chunk N. `AudioQueue` caps
in-flight buffers at 4, so a long selection never piles up unbounded PCM.
Qwen's Swift implementation additionally emits audio within each sentence
chunk; MLXRead requests a 0.5-second streaming interval through the shared
generation protocol. Actual first-audio latency still includes model loading
and generation.

Both engines delay a line pause (250 ms) or paragraph pause (600 ms) until
the next piece produces audio. They reuse silence buffers per generation.
Kokoro scales pauses by native speed. Other voices use player speed.
Lowercase continuations join soft wraps. A hard wrap before a capitalized
word may sound like a new line. No pause precedes or follows the read.

## Cancellation path (`stop()` / second ⌥⎋)

1. The coordinator enters `.stopping`, invalidates the generation UUID and
   cancels the reading task.
2. `player.stopImmediately()` stops playback and resets the queue epoch.
3. `engine.cancel()` waits for active synthesis and preparation to drain.
4. The coordinator joins the reading task, returns to idle and refreshes availability.

Quit disables the shortcut and prevents new reads. AppKit defers termination
until this same stop task finishes so MLX cannot tear down Metal while the next
chunk is still encoding.

## Layers and ownership

| Layer | Type | Isolation |
|---|---|---|
| `AppState` | composition root | `@MainActor` |
| `SpeechCoordinator` | state machine | `@MainActor @Observable` |
| `AppSettings`, `ModelStore`, `SelectionAccessService` | services | `@MainActor @Observable` |
| `NativeMLXSpeechEngine` | model load + generate | actor |
| `StreamingAudioPlayer` + `AudioQueue` | playback | actors |
| `GlobalHotkeyService` | `RegisterEventHotKey` | main thread |
| `AXSelectedTextReader` / `ClipboardSelectionReader` | capture | background tasks, value results |

The UI (menu bar, settings tabs, HUD, onboarding) only ever observes
`SpeechCoordinator`, `AppSettings`, `ModelStore`, and `SelectionAccessService`.
Mocks (`MockSpeechEngine`, fakes in tests) implement the same protocols
(`SpeechEngine`, `SelectionCapturing`, `AudioPlaying`), which is how the
entire pipeline is exercised without a model.

`SelectionAccessService` owns permission observation and shortcut recovery.
Launch starts one monitor; onboarding and settings never register
shortcuts. Each one-second check reads Accessibility trust and whether the
shortcut is registered. An unregistered shortcut gets at most three
attempts before an explicit retry is offered. Regaining permission or choosing
Retry Shortcut starts a fresh attempt. Returning to the app checks permission
without restarting exhausted retries. Revocation unregisters the shortcut before notifying
the speech coordinator. Shortcut recovery alone does not clear reading errors
or stop previews. The shortcut is a registered system hotkey, not an event tap:
with per-app access on macOS 27.3.1, an installed tap was reported to miss the
shortcut (issue #17).

Each reading snapshots its engine and configuration before asynchronous work.
Stop cancels that engine even if settings change. Kokoro applies the requested
rate to phoneme durations during synthesis (`handlesSpeechSpeed`); its player
rate stays at 1×. Soprano, Pocket, Chatterbox, and Qwen use `AVAudioUnitTimePitch` for playback rate. The HUD
shows the active snapshot's rate, and setting changes affect the next reading.

Preview bypasses selection capture and its Accessibility gate, while retaining
a separate model-availability gate. Missing models require an explicit download.
Preview text lives only in the Voice view's memory and never comes from captured
selections. Model-store state changes refresh the coordinator's resting state.

`ModelManifest` owns the supported model catalog, required tokenizer files,
and voice sources. Kokoro discovers `voices/`, Pocket discovers `embeddings/`,
and Qwen uses named presets. A boolean voice flag must not imply a Kokoro
directory layout. Qwen's reading language is independent of its preset voice,
except for the pinned runtime's Dylan/Eric dialect override. Their manifest
entries restrict reading to Chinese; both the availability gate and engine
reject an incompatible language. Their preview rows explicitly use Chinese.

Individual previews pass an immutable configuration override into the existing
coordinator. They neither mutate saved preferences nor create a second playback
owner. Qwen's delivery setting becomes the native adapter's `speaker, instruction`
conditioning string; the passage itself remains unchanged.

Chatterbox Turbo uses the native Chatterbox implementation and bundled default
voice conditioning. Its loader also requires S3TokenizerV2. Both repositories
belong to its manifest download, readiness check, disk usage, and deletion. The
engine checks the complete app-owned download before invoking that loader.

`ModelStore` owns each download operation until its writer finishes. Progress
is bound to that operation; an old callback cannot update a subsequent retry.
Cancellation stays visible until completion. Deletion first marks the model
unavailable, cancels and joins any download, then removes the model directory
and its legacy Hub cache. Incomplete tokenizer/voice assets gate reading.
Downloads use the Hub snapshot API directly with one destination; inference
loads that local directory and never implicitly restores deleted weights.
The engine cache keeps only the most recently used model and drops it when
its download becomes unavailable. Voice choices survive model deletion.

`NativeMLXSpeechEngine` implements `SpeechEngine` for all five supported models,
including Kokoro. `AppState` supplies it through `EngineCache`; interaction
proofs can select `MockSpeechEngine` with `MLXREAD_ENGINE=mock`. Selection,
hotkey, playback, and UI layers consume the shared interface.
