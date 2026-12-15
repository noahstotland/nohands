# NH-220: Only act on the enrolled voice; drop the app's own speech by sound

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-220](https://github.com/noahstotland/nohands/issues/220)
**Shipped:** in PR #223, as specified

## Goal

NoHands acts on any voice it hears: someone else in the room, a call on speaker, a video, or its own spoken feedback.
`attentionWord` is the only gate and is off by default, and the app's own voice is filtered only by comparing text
(`SelfEcho`), which fails when the recognizer hears the line differently.

This ticket adds speaker verification with FluidAudio's on-device CAM++ speaker embedding model. The user enrolls by
reading five phrases; NoHands keeps a voice print (192 numbers, no audio) and from then on scores each finished
utterance against it. A voice that does not match is ignored, with a row that says so. A stop phrase is accepted from
any voice, always. While NoHands speaks, and for one second after, an utterance whose sound matches NoHands' own voice
is dropped too, on top of the text comparison. Without a voice print nothing changes.

Measured on this Mac (Apple M5 Pro): the model is 28 MB, downloads in about 2 s on first use and loads in about 110 ms
afterwards. One embedding takes 19 to 25 ms for 0.6 to 3 s of speech once warm (140 ms for the first). A synthetic
voice scores 0.79 (0.6 s) to 0.92 (2.8 s) against its own print and 0.30 to 0.48 against the other voices.

## What gets built

### Core: `Sources/NoHandsCore/VoicePrint.swift` (new)

- `VoicePrint { vector: [Float], phrases: Int }`: `init?(embeddings:)` takes the mean of the unit-length embeddings and
  scales it back to unit length (nil for none, the wrong size, a non-finite value or no length); `score(_:)` is the
  cosine similarity; `encoded()` writes `{"model":"campplus-v2","phrases":n,"vector":[…],"version":1}`.
- `VoicePrint.decode(_:)` treats the file as untrusted: at most 64 KB, version 1, the same model, 1 to 100 phrases,
  exactly 192 finite numbers whose length is within 0.9 to 1.1 (scaled back to 1). Anything else is no print, which
  means verification is off, never "reject everyone".
- `SpeechSpan.voicedSeconds(_:)` (20 ms windows louder than RMS 0.01) gives an utterance's speech length, and
  `SpeechSpan.trimmed(_:)` trims an enrollment clip to its speech plus 100 ms.

### Core: `Sources/NoHandsCore/SpeakerRule.swift` (new): the accept rule

- `SpeakerVerdict`: `accept`, `stop`, `drop(.otherVoice | .ownVoice)`.
- `SpeakerCommandClass`: `stop`, `guarded`, `ordinary`.
- `SpeakerThresholds { accept, short, confident, ownVoice, shortSeconds }`, defaults from the calibration below.
- `SpeakerRule.verdict(score:ownVoiceScore:seconds:kind:thresholds:)`, in order:
  1. `stop` → `.stop` (never scored).
  2. NoHands was speaking (`ownVoiceScore` non-nil), that score is at least `ownVoice` and higher than the enrolled
     score → `.drop(.ownVoice)`.
  3. No enrolled score (the clip could not be found or embedded) → `.accept`: a failed check never rejects the user.
  4. The bar is `confident` for `guarded`; otherwise `short` under `shortSeconds` (1 s) of speech, else `accept`.
     Score at or above the bar → `.accept`, else `.drop(.otherVoice)`.
- `SpeakerRule.isSpeaking(at:spoken:tail:)`: the utterance ended after the line started and no later than 1 s after
  it ended (no limit while it plays), the same window `SelfEcho` uses.
- `SpeakerRule.commandClass(_:mode:grammar:attention:macros:frontmost:)`: a stop phrase is `stop`. In sleep mode everything else is `ordinary`. In command mode a grammar
  hit (with or without a focused field) is `guarded` when it is a kind the NH-191 near-miss pass refuses for its
  consequences: asks first, names a hard word (`CommandGrammar.hardWords`: close, quit, delete, send, lock, …) or an
  irreversible verb outside typed text, has a destructive action (`EndpointPolicy.isDestructive`), presses Return or
  Control-M/J (send), empties the trash, or is refused by the shortcut guard. In dictation, "scratch that",
  "delete word", "delete that" and edits that delete or replace words are `guarded`. A macro is `guarded` when any of
  its steps is. Everything else, dictated words and requests for the model included, is `ordinary`.

### Core: `AppConfig` keys

`speakerThreshold` (default 0.55), `speakerShortThreshold` (0.5), `speakerConfidentThreshold` (0.57), each clamped to
0…1, with `short ≤ threshold ≤ confident` enforced by lowering `short` and raising `confident`. A value of the wrong
type keeps the default. They do nothing without a voice print. (Defaults set by the calibration; see Calls.)

### Mac: `SpeakerEmbedder.swift` (new)

`protocol SpeakerEmbedding: Sendable { func embed(_ samples: [Float]) async throws -> [Float] }` and the actor
`SpeakerEmbedder` wrapping `CampPlusEmbedder`: loads (downloads) on first use. `embedIfReady` returns nil at once while
the model is not loaded and loads it in the background (after a failed load, not again for 10 minutes), so the speech
path never waits on a load or a download; enrollment uses the waiting `embed`.

### Mac: `VoicePrintStore.swift` (new)

`~/.config/nohands/voiceprint.json`, written with `ConfigFile.writePrivateFile` (folder 700, file 600, temp file and
rename) and read with `ConfigFile.readPrivateFile` (symlinks and non-regular files refused) then `VoicePrint.decode`.
`delete(at:)` unlinks the path (a symlink is removed, not followed) and says whether there was a file.

### Mac: `VoiceEnrollment.swift` (new)

Five fixed phrases (about two seconds each), `clipSeconds` 4, `minSpeechSeconds` 0.8, `minClips` 3.
`voicePrint(from:embedder:)` trims each clip, skips short ones, needs three, embeds and averages. `record(seconds:)`
records the microphone without echo cancellation. The audio is never written to disk.

### Mac: `VoiceGate.swift` (new)

- `SpeakerTap` (`Sendable`, behind a lock): the audio of each pause, early and full recognizer job, keyed by the job's
  instant, which is the `speechEnd` the job's transcript carries through the merge window. `take(at:)` returns the
  audio of the matching job from where the last take of that segment stopped (an early close followed by more speech
  in the same segment is not scored twice), then forgets that job and everything older. Entries older than 30 s or
  beyond 32 are pruned. A merged transcript is scored on its last segment.
- `@MainActor VoiceGate { print, embedder, thresholds, tap }`, `verdict(for:kind:speaker:)`: a stop returns at
  once without audio work; otherwise it takes the clip, embeds it once, scores it against the print and, when
  `SpeakerRule.isSpeaking` holds for the speaker's current line, against NoHands' own voice print, then asks
  `SpeakerRule.verdict`. It logs the score, length and verdict (numbers only). A missing clip, a model not loaded yet
  or a failed embedding is logged and accepted.
- NoHands' own voice print: the speaker synthesizes a fixed sentence in its voice (below); `warmOwnVoice` starts that
  when NoHands starts a line (only while a print is enrolled), and the gate embeds it once and keeps it for the run.

### Mac: `FeedbackSpeaker.swift`

- `FeedbackSpeaking` gains `voiceSample() async -> [Float]?` (default nil, so test fakes need no change).
- `FeedbackSpeaker` synthesizes the fixed sentence `"Done. I opened the page and scrolled down to the results."` with
  a separate `AVSpeechSynthesizer.write` (same Spoken Content voice settings, never played) on the first ask,
  converts it to 16 kHz mono (FluidAudio `AudioConverter`) and returns it from `voiceSample()`. `current` already
  says what it is saying and when.

### Mac: `VoicePipeline.swift` (narrow edits)

- `setVoicePrint(_:)` builds or clears the gate (and turns the tap on or off) with the pipeline's `speakerEmbedder`, which the app sets to its own shared one. Setting a print starts loading the speaker model in the background. Without a print there is no
  gate and nothing below runs.
- `start()`: the recognizer-job loop records each job into the tap (one line). `speak()` warms NoHands' own voice
  print while a gate exists (one line).
- `handle`: after the text echo check and before the job is routed, `voiceGateDrops(text, trace:, row:)`; a dropped
  utterance gets its row (or the listening row) marked ignored with `another voice ignored` (or `own voice ignored`),
  a log line without its words, and, for another voice, a command log entry with no phrase and outcome
  `ignored(another voice ignored)`. The speech cut that `ownVoiceHeard` did for anything that was not an echo now
  happens after the gate, so another voice does not cut NoHands off. The listening row is taken before the check
  awaits, so speech heard meanwhile gets its own row.
- The instant stop on partials (NH-205) and the stop path stay ungated.

### App: `AppDelegate.swift`

Menu items **Enroll My Voice…** (or **Enroll My Voice Again…**) and **Delete Voice Print** (shown when a print
exists). While the speech model is loading, Enroll My Voice… is refused with `wait for the speech model, then enroll` (listening must not start mid-enrollment), and the item is off while the microphone is denied. While enrollment runs,
listening cannot start, resume or retry, and the two items are off. It pauses listening, shows each phrase in the HUD for 4 s while recording, saves the print, hands it
to the pipeline and resumes. Delete removes the file and the gate at once. At launch the store is read and the print
handed to the pipeline.

### CLI

- `nohands-cli enroll [--files <wav>...] [--out <file>]`: records the five phrases (Enter before each) or reads WAV
  files, and saves the print. `enroll --delete [--out <file>]` deletes it. `enroll --score <wav>... [--out <file>]`
  prints each file's score, speech length and embedding time, for tuning thresholds by hand.
- `speech-bench <dir> --enroll <voice> [--system-voice <voice>] [--phrases <file>]`: renders the enrollment phrases with `say -v <voice>`,
  makes a print, renders NoHands' sentence in the system voice (default Samantha) for its own print, and scores every
  replayed corpus file. Files in the enrolled voice are the enrolled set, every other voice the second-speaker set.
  Phrases marked `"self": true` in the phrase list are also rendered in the system voice as the self-speech set and
  replayed. It prints, by speech length (under 1 s, 1–2 s, over 2 s), how many files were acted on with verification
  off and on (enrolled-voice reject rate, other-voice accept rate), and for the self-speech set with no check, the
  text check only, and text plus sound; plus score percentiles per set. Writes every file's scores to
  `<dir>/speaker-bench.json` (the existing `speech-bench.json` is unchanged).
- `scripts/speech-corpus.json`: `"self": true` on a handful of command phrases a spoken line might contain (the
  normal bench ignores the field).

## Calls I made

- **Voice print file**: JSON of numbers at `~/.config/nohands/voiceprint.json`, version and model tagged, read with
  strict checks; an unreadable file turns verification off rather than locking the user out, and is left on disk.
- **Fail open**: when the clip cannot be found or embedded, the utterance is accepted (logged). The gate filters other
  voices; it is not an authentication boundary, and the brief asks to prefer accepting the user.
- **Guarded class** follows NH-191's refusal reasons rather than calling `allowsNear` itself: `allowsNear` also refuses
  typing, text edits and other harmless spoken-text commands, which would put every "type …" behind the confident bar.
  Requests for the model are `ordinary`: they are long, so their score is reliable, and the task guards still ask first
  for irreversible steps.
- **Dictation is gated** like command mode: another voice typing into a field is the case the ticket names.
- **Merged utterances** are scored on their last segment: matching all merged segments needs the merge buffer, which
  NH-218 owns; the last segment is the same speaker's voice in practice.
- **Own voice**: only by the system voice's print, not by correlating with the echo-cancellation reference. Voice
  processing does not expose its reference, and the buffers NoHands plays are already removed by it when echo
  cancellation runs; the print covers the case without it. Both own-voice checks only run with a voice print enrolled,
  so nothing changes without one. The own print is made once per run from a fixed sentence; a Spoken Content voice
  changed mid-run is picked up at the next launch.
- **Other voice in the overlay**: the row shows no words, only `another voice ignored`; the command log keeps no
  phrase; the system log line carries no transcript. The listening row the merge window showed is replaced.
- **Enrollment in the menu** uses fixed 4 s clips with the phrase in the HUD (no Enter key to press); the CLI waits for
  Enter before each. Five phrases, three usable needed.
- **`--score` and `--out`** on `enroll`: tuning and testing aids; `--out` lets the bench and tests avoid the real file.
- **Thresholds** are config keys (three); the own-voice threshold (0.5) and the 1 s short limit are constants.
  Defaults come from the speaker bench on the 470-file synthetic corpus (Daniel enrolled, six other voices, clean to
  5 dB noise), with speech length measured as the gate does. Sweeping the bars, accept 0.55 / short 0.5 / confident
  0.57 rejected the enrolled voice on 7.6% of the files it acted on and let other voices act on 5.0% (12 of those 20
  are stop phrases, which pass by design). Accept 0.5 roughly doubled the other-voice rate (11.5%) for 1.5 points
  fewer rejections; 0.5 / 0.4 / 0.55 let other voices act on 22.5% in the first run. Confident 0.57 sits above every
  other-voice score on a guarded command (highest 0.54) and below every enrolled one (lowest 0.576). Synthetic voices
  are easier to tell apart than family members, so real other-voice rates will be higher.
- **Bench rendering**: enrollment phrases and self lines are rendered at the corpus's middle rate (180), clean; the
  corpus files keep their own rates and noise.

## Testing

- `SpeakerRuleTests`: one table for `verdict` (stop from any score, short and long, guarded, own voice while speaking,
  no score), one for `commandClass` (stop, guarded and ordinary phrases in command and dictation), one for `isSpeaking`.
- `VoicePrintTests`: one table for `decode` (valid, wrong version, model, count, non-finite, length, phrases, junk),
  plus mean-of-embeddings and score.
- `VoiceGateTests` (Mac): one table-driven test for `SpeakerTap.take` (exact instant, early close then full pass,
  unknown instant); with a fake embedder, another voice is dropped and logged without words, a stop passes from
  any voice, and with no print nothing changes.
- `AppConfigTests`: one table for the three keys (defaults, clamps, order, wrong type).
- `VoiceGateTests`: save then load round trip in a temp folder with modes 700/600, delete.
- Manual (not run here: needs the microphone or a running app): enrollment from the menu and from `nohands-cli enroll`;
  another person's command ignored with the row shown; NoHands' own spoken line ignored by sound; Delete Voice Print.
