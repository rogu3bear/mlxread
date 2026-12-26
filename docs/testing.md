# Testing

## Shortcut recovery acceptance — 2026-10-22

James requested implementation of SR-01–SR-17 for the shortcut-unavailable
portion of US-3. The local change starts from
`69f82bdd16788a3e0348a4625c17233c89efc70c`. **Acceptance remains open:**
service tests and a signed build do not establish all of the required native
menu, keyboard, VoiceOver, and audible-reading outcomes.

Implemented behavior:

- The menu reports shortcut health separately from reading status, offers
  Retry Shortcut after exhaustion, and leaves eligible menu reading available
  during recovery. App activation observes permission without restarting an
  exhausted retry. A real permission change still allows bounded recovery.
- A known unavailable shortcut has a static menu-bar attention symbol and
  explanatory help, including when another reading is active. Existing Stop
  controls remain available through the menu.
- Selection requests check current permission and locally validated assets,
  then recheck after capture and preparation suspend. Rejected requests provide
  direct Permissions or Models destinations. Missing selections explain how to
  select accessible text in the source app and explicitly try again.
- Reading failures remain visible across unrelated availability refreshes.
  Model-load and synthesis errors use fixed categories; raw dependency error
  descriptions cannot echo a passage into status or diagnostics.

**Completed checks.** The last complete signed `script/test.sh` run executed
120 tests: **105 passed, 15 optional tests skipped, 0 failures**. This included
11 new regressions for recovery, saved preferences, stale permission/assets,
Stop, and privacy. The privacy test completed, failed, and stopped readings
with unique public markers; it checked status, preferences, both decompressed
diagnostic files, and the constructed report payload. It sent no report.
These tests use controlled capture/engine doubles and do not prove real text
capture or spoken output.

Direct native inspection reproduced an Accessibility recursion crash in the
first Permissions rendering. Replacing the nested Label override with native
LabeledContent resolved that crash; the corrected Permissions screen was
read back and visually inspected. It reported **Not granted** on this Mac.
The development app's Developer ID designated requirement matches the
installed app's requirement, and deep strict signature verification passed.
Matching signatures did not itself establish an Accessibility grant.

**Direct native follow-up.** On the unchanged application source, Pocket/Alba
at the saved 1.1× pace loaded its real local model and reached Speaking while
selection access remained ungranted. Stop preview changed Speaking → Stopping
at `05:14:08.097` and returned to the permission gate at `05:14:08.142` CDT:
45 ms between logged coordinator states, not a measured acoustic latency.
The public preview marker was absent from the captured app-subsystem logs.
Further public previews completed naturally. The model, voice, language, and
pace remained Pocket/Alba/English (US)/1.1× in native readback; the default
preview passage was restored before quitting the task's development instance.

The macOS MenuBarAgent surface exposed MLXRead's actual status menu. Read
Selection was disabled with a selection-access explanation, and Open
Permissions reached the native Permissions tab in one activation. Stop was
enabled while the real preview was Speaking. Keyboard Stop remains unresolved:
one short preview ended before the attempt, and a longer repeat remained
Speaking after attempted Down/Return and Command-period input. The cause has
not been fully isolated. A follow-up using MLXRead itself as the keyboard target
visibly inserted a newline into the preview editor while Speaking; that attempt
did not exercise menu keyboard navigation. Activating the menu's Stop action
directly did work, with Speaking → Stopping at `05:32:54.178` and the permission
gate restored at `05:32:54.231` CDT (53 ms between logged states). The tool
reported `Screenshot unavailable for /System/Library/CoreServices/MenuBarAgent.app.`,
so visible menu focus was not inspected. These are partial native results;
they do not close the selected-text, shortcut-unavailable, or keyboard criteria.

**Current verification limits.** After the last complete unit run, one further
regression and its fix preserve exhausted retry state across app activation;
the privacy preference assertion was also narrowed to the actual no-marker
contract so unrelated updater preferences cannot cause a false failure.
Those changes compiled and signed. Their final unit execution was interrupted
while awaiting XCTest session establishment; no final-run tests executed.
The separate `script/test.sh --ui` attempt
failed before either UI test executed:

```text
Timed out while enabling automation mode.
```

A process sample showed `testmanagerd` waiting in
`XAMLocalAuthenticationProvider.authorizationWithError` →
`LAContext.evaluatePolicy`. The final unit host was waiting in
`XCTestDriver._prepareTestConfigurationAndIDESession`. This is test-service
authorization evidence, not a failing application assertion. Complete the
macOS authentication prompt before another native test attempt. Real selection
and shortcut checks also require approved Accessibility access for MLXRead.
Neither permission was changed during these checks. The waiting test invocation
was cancelled with its receipt retained; its app/test processes stopped and its
8 GB growth reservation was released. The shared test service and authorization
state were preserved.

| Criterion | Evidence obtained | Remaining acceptance proof |
| --- | --- | --- |
| SR-01: Read Selection with shortcut unavailable | Coordinator/service test passes with saved configuration | Real selected passage through the native menu and audible output |
| SR-02: Starting during pending retry | Service transition test passes | Native visible and accessible pending state |
| SR-03: Active after successful retry | Service transition test passes | Real event-tap recovery and native status |
| SR-04: New selection through recovered shortcut | Fresh capture and exact new engine input verified with doubles | Real Option–Escape from the source app |
| SR-05: Menu reading during pending recovery | Reading completes while service remains Starting | Native menu and real speech during recovery |
| SR-06: No automatic replay | Recovery starts no new capture or playback in tests | Real recovery without a fresh reading action |
| SR-07: Preserve model, voice, language, pace | Stored values and reload pass for both successful and failed retries | Native retry flow with the same saved values |
| SR-08: Failed retry offers another retry | Bounded failure state passes; menu action implemented | Native failed retry and keyboard activation; final app-activation regression run |
| SR-09: No-selection recovery | No-selection/error behavior passes; menu instructions implemented | Native menu explanation and no audible output |
| SR-10: Revoked permission rejects stale readiness | Fresh trust gate, stale request, and suspension races pass; native missing-access explanation and Open Permissions destination verified | Native revocation after a menu displayed Read Selection as available |
| SR-11: Missing assets reject stale readiness | Real temporary files removed after Ready; validation blocks without reacquisition; suspension races pass | Native stale-menu request and Open Models route |
| SR-12: Retain synthesis failure | Echoing engine failure survives unchanged availability refreshes | Native menu failure remains visible |
| SR-13: Closed-menu attention within two seconds | Observable static icon and explanatory help implemented | Timed native menu-bar observation after reported failure |
| SR-14: Stop without late audio or restart | Player/session tests pass; real Pocket preview, Stop preview, and native menu Stop verified with logged state transitions | Menu Stop during selected-text reading with shortcut unavailable; physical output observation |
| SR-15: Keyboard actions and visible focus | Native controls exist; Stop enabled during real playback; UI test compiles | Keyboard-only Read, Retry, and Stop with visible focus; resolve unconfirmed native key attempts |
| SR-16: Text and VoiceOver status | Shared status text implemented; Permissions inspected in ungranted state | Active, Starting, and Unavailable readback with VoiceOver |
| SR-17: No reading markers in status, persistence, diagnostics, payloads | Controlled complete/fail/stop regression passes, including actual ZIP inspection and pure payload construction | Real selected-marker runs and observation of app-originated writes/network data |

The Debug-only `ShortcutRecoveryFixture` requires `MLXREAD_UITEST=1` together
with `MLXREAD_UITEST_SHORTCUT=unavailable` or `recover`. It controls only
shortcut installation failures. Permission checks, selected-text capture,
local model loading, and playback remain production paths. It is absent from
Release. The native UI test uses the unavailable fixture and checks either the
permission route or the unavailable/retry controls, according to actual trust.

Local receipts are under
`.git/codex/recovery-evidence/2026-10-22/`: `native-tests-r4-privacy.log` is the
last completed unit run, `native-tests-r3-ui.log` retains the UI startup failure,
`native-tests-r5-final.log` records the final follow-up attempt, and
`native-preview-stop.log`, `native-menu-stop.log`, and
`native-manual-followup.json` retain the direct native follow-up. After three
goal turns with the same live permission/authentication conditions, work is
blocked at native acceptance pending those external actions. This work
does not replace the installed app, publish a binary, or establish the broader
PRD's participant-study or offline claims.

The original baseline below was produced on 2026-07-11 on this machine: Apple Silicon
(arm64), macOS 26.5.2, Xcode 26.6 (SDK macOS 26.5).

## Registered shortcut — 2026-12-24

`GlobalHotkeyTests` registers a real, unused shortcut and delivers the system's
hotkey event inside the test process. It covers one call per press, no call
after stop, a collision, and registration again after permission returns. On
macOS 27.3.1 (Xcode 27.3) these 5 tests and 7 of the 8 `SelectionAccessTests`
passed in a standalone XCTest bundle built from the shortcut sources; the
previous event-tap service failed 3 of the 5 tests. The full app test run and a
real ⌥⎋ press in an installed build with per-app access were not run.

## Menu bar loading ring — 2026-09-07

Native menu bar screenshots during a Pocket voice preview showed five distinct
arc positions while speech was being prepared, followed by the filled speaking
icon when audio started. The menu stayed closed throughout. A later **Stop
preview** during preparation returned to readiness in 27 ms without starting
playback. The selected Pocket/Alba reading voice was retained.

The ring uses timer-driven template images; `TimelineView` caused a repeating
menu bar image update on this host and was removed. The timer subscription only
exists in the animated loading branch. Reduce Motion selects a stationary ring;
the system preference was not changed during verification.

The signed native unit suite executed **103 tests: 89 passed, 14 opt-in tests
skipped, 0 failures**. The temporary screenshot-capture test was removed after
use. These checks used the development app and did not replace the installed
application or change Accessibility permission.

## Duplicate-launch guard — 2026-09-07

The signed native unit run (`script/test.sh`) executed **103 tests: 89 passed,
14 opt-in integration/benchmark tests skipped, 0 failures**. Lock tests exercised
exclusive ownership, reacquisition after release, a leftover file without a live
lock, and filesystem failure. The signed development build passed launch and
deep strict signature verification.

Normal reopen, `open -n`, opening a second copy of the updated app, and direct
executions of both copies all left the original process as the sole instance.
Six simultaneous direct launches across two copies produced one survivor and
five clean exits. Force-killing that survivor allowed a subsequent launch to
acquire the existing lock file without deleting it. The normal development app
was then reopened and its Settings controls verified. The temporary app copy
was unregistered and removed.

An explicit installed-copy check found the version boundary: the updated build
refuses to start when the older installed app is already running, but that older
binary can still start alongside the updated build. Updating the installed copy
is therefore required for the normal Applications-folder launch path. These
checks did not replace the installed app or change Accessibility permission.

## Voice library and English handling — 2026-09-07

On the same M4 Max host described below, the signed native suite executed
99 tests: **97 passed, 2 opt-in benchmarks skipped, 0 failures**. The run used
the `script/test.sh --integration` Xcode arguments and skipped only
`testDownloadDeleteAndRedownloadInIsolatedLibrary`, which had already passed
in the preceding run. That first run was interrupted by an orderly app Quit
during the voice sweep; its overall result was failed. The complete voice sweep
was rerun successfully after that interruption.

- Every downloaded voice produced finite, non-silent PCM: **73 voices** across
  Chatterbox Turbo (1), Kokoro (54), Qwen (9), Pocket (8), and Soprano (1).
  Kokoro used each voice's native-language sample. Qwen used English for seven
  voices and Chinese for its two dialect-bound voices, Dylan and Eric.
- Chatterbox's download included its required S3 codec. Its real local synthesis
  produced 24 kHz audio; fixture tests also exercised missing-codec validation
  and deletion of all required components.
- Coordinator tests verified that auditioning another voice uses its requested
  configuration while the following reading retains the saved voice. Settings
  tests covered explicit English, persisted delivery, and rejection of the two
  Qwen dialect voices for English reading.

In the signed Debug app, Aiden's Preview reached playback while Sohee remained
selected. **Use Aiden** changed the saved voice; previewing Ryan with **Narration**
then left Aiden selected. Search filtered by voice name and language, and Kokoro's
**All languages** view exposed all 54 preview buttons. Chatterbox's Preview
completed, its Stop button returned to readiness, and Models reported its full
3.48 GB download ready. Screens were inspected in dark appearance. A final native
build verified the shorter explanatory copy and the single-voice layout.

These checks establish working audio generation, not listening preference or
pronunciation accuracy. They do not cover every Qwen voice/language/delivery
combination. Networking was available for first-use pronunciation assets.
The work was verified in the development app; the installed application was not
replaced, and no Accessibility permission was changed.

## Model catalog follow-up — 2026-09-07

Verified on an Apple M4 Max with 48 GB RAM, macOS 26.6.2, and Xcode 26.6.
The combined unit and real-model suite (`script/test.sh --integration`) executed
94 tests: **92 passed, 2 opt-in benchmarks skipped, 0 failures**. This covers the
existing Kokoro/Soprano paths plus Qwen3-TTS 1.7B CustomVoice 8-bit and Pocket TTS.

- Real Qwen and Pocket downloads loaded from the app's model directory and
  produced finite, non-silent audio. Qwen emitted 16 audio chunks; Pocket emitted
  one buffer for the test passage. Their single-run synthesis times were 8.67 s
  and 1.02 s respectively; these are test observations, not comparative benchmarks.
- An isolated temporary library exercised Pocket download → delete → redownload.
  Deletion removed about 240 MB and made the model unavailable before redownload.
- Controlled transport tests exercised cancellation, deletion while a cancelled
  writer was still finishing, retry, and rejection of stale progress updates.
  Other tests cover required tokenizer/voice files, saved choices per model,
  Qwen's independent reading language, and eviction of deleted or replaced engines.

The signed Debug app was then exercised through its visible Settings controls:

- Reopening the running menu-bar app opened Settings. Models and Voice were
  inspected in dark appearance; the catalog, status, sizes, and controls were legible.
- Qwen and Pocket **Preview** each reached `Speaking` and returned to readiness.
- Pocket **Delete** changed its row to **Not downloaded**, reduced the total from
  4.51 GB to 4.27 GB, and removed both its model directory and legacy cache path.
  **Download** displayed percentage progress, then returned to **Ready to preview**
  at 240.4 MB. Preview reached playback again after this fresh download.
- Pocket's picker exposed all eight voices, Qwen exposed separate language and
  voice controls, and returning to Kokoro restored the saved Aoede voice at 1×.

The new models remained downloaded. This pass used the development build and
did not replace the installed application. It did not exercise every Qwen
voice/language combination or judge subjective voice quality. Networking was
available; physically disconnected operation remains a separate manual check.

## Automated suites

| Suite | Command | Result |
|---|---|---|
| Unit tests (61 tests: normalizer, chunker, coordinator state machine, cancellation, stale-generation rejection, pasteboard snapshot/restore, audio queue/converter, model store validation, settings persistence, engine single-flight) | `script/test.sh` | **PASS** — 61 executed, 0 failures (8 opt-in tests skipped by design) |
| Integration (real models: Soprano + Kokoro prepare/synthesize, valid non-silent PCM at 32 kHz/24 kHz, cancellation latency, repeated generation reuse, chunk ordering, download state machine) | `script/test.sh --integration` | **PASS** — 6 executed, 0 failures (first run downloads models) |
| UI launch smoke (menu-bar utility launches, stays running) | `script/test.sh --ui` | **PASS** — 1 executed, 0 failures |

Two real bugs were caught by the suites during development and fixed:
NLTokenizer splitting URLs at `?` (chunker merge pass added) and an
`@Observable` + `didSet` self-assignment recursion crash in settings
clamping.

## Measured benchmarks (`script/benchmark.sh`, Release, arm64)

488-character prose passage, warm model (one warm-up pass), each model in
its own process:

| Metric | Soprano 80M | Kokoro 82M |
|---|---|---|
| Cold model load (API call) | 0.221 s | 0.287 s |
| Warm time to first audio | 0.874 s | 1.676 s |
| Total synthesis | 1.462 s | 2.809 s |
| Audio produced | 26.9 s | 32.4 s |
| Real-time factor | 18.4× | 11.5× |
| Peak phys footprint (process) | 770 MB | 2406 MB |

Cold-load numbers measure `TTS.loadModel` (weights are mmap'd lazily); the
first end-to-end read in a fresh app process measured **2.46 s from
keypress to audible speech** (Kokoro, Debug build, 2464-char selection —
includes capture, load, G2P prep, first-chunk synthesis).

Stop latency, measured from the state log in live runs: **34–46 ms** from
second ⌥⎋ to Idle (playback ceases immediately; three runs: 34/42/46 ms).

## End-to-end interaction proofs (scripted, real keystrokes)

Method: MLXRead launched from a trusted shell (inherits Accessibility
attribution), target app opened and verified frontmost, real CGEvents
posted (⌘A, ⌥⎋, ⌥⎋), `log stream` captured. Selected text never appears in
logs — counts only (content shows as `<private>`).

| Application | Capture | Fallback needed | Playback | 2nd ⌥⎋ stops | Clipboard preserved |
|---|---|---|---|---|---|
| TextEdit (2464-char file) | AX, 2464 chars | No | Kokoro, real audio, 12 chunks | Yes (42 ms) | Yes (untouched) |
| Safari (local HTML) | AX, 122 chars | No | Kokoro, real audio | Yes (46 ms) | Yes (untouched) |
| Preview (PDF with text layer) | AX, 2484 chars | No | mock-engine session | Yes | Yes (sentinel verified before/after) |
| TextEdit, no-selection case | — | Fallback attempted, timed out cleanly | — | — | Yes |
| Notes | not automatable in this environment (no Apple Events authorization) — **pending manual pass** | | | | |
| Xcode | pending manual pass | | | | |
| Mail | pending manual pass | | | | |

The no-selection row was observed when a modal sheet blocked ⌘A: AX
returned no selection, the clipboard fallback synthesized ⌘C, nothing was
copied, the bounded wait expired, and the app surfaced "No selected text
was found" then auto-returned to Idle — the exact designed failure path.

Example state trace (TextEdit + Kokoro, from `log stream`):

```
18:52:41.158 State: Idle → Capturing selection…
18:52:41.229 Captured 2464 chars via accessibility
18:52:41.232 State: Capturing selection… → Preparing model…
18:52:41.405 State: Preparing model… → Generating…   (12 chunks)
18:52:43.619 State: Generating… → Speaking            (audio playing)
18:53:06.334 State: Speaking → Stopping…              (second ⌥⎋)
18:53:06.376 State: Stopping… → Idle                  (42 ms)
```

## Offline verification

- After download, model loads and synthesis run entirely from
  `~/Library/Application Support/MLXRead/Models` — verified by re-running
  the integration suite with everything cached: no re-download occurred
  (Kokoro prepare+synthesize completed in 1.7 s; the download path takes
  minutes) and `ModelUtils` logged "Using cached model".
- A true pull-the-cable run (disable networking, then read) is a manual
  step documented in docs/privacy.md; it was not automated because
  disabling the machine's networking from an unattended session is
  disruptive.

## System voice provider proofs

See docs/system-voice-provider.md for the full evidence list (pluginkit
discovery, AudioComponent registry, `speechVoices()`, `say` rendering
non-silent AIFF, repeated synthesis, cancellation).

## Not verified / honest gaps

- Manual matrix rows: Notes, Xcode, Mail, and a user-driven pass of the
  PDF row with the real engine.
- System Settings voice picker and native Speak Selection using the
  provider voice (requires manual user selection of the voice).
- Offline synthesis with networking physically disabled (manual procedure
  documented).
