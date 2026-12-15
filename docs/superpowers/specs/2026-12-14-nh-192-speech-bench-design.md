# NH-192: A speech benchmark that scores accuracy, false triggers and latency

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-192](https://github.com/noahstotland/nohands/issues/192)
**Shipped:** in PR #198, with differences: [as-built](../as-built/2026-12-14-nh-192-speech-bench.md)

## Goal

Nothing measures how often NoHands hears a command right, acts on speech that was not a command, or how long it
takes. `nohands-cli bench` replays 16 files from one synthetic voice and prints latency, but it does not know what
each file should do, so it scores nothing. This ticket adds a corpus with expectations and one command that scores
it, so every later change to speech handling can be measured against a baseline.

## What gets built

### 1. The phrase list (committed): `scripts/speech-corpus.json`

One entry per phrase, about 175 phrases:

```json
{"text": "scroll down ten", "expect": "command", "family": "scroll"}
{"text": "jump to general", "expect": "command", "family": "app", "app": "com.tinyspeck.slackmacgap"}
{"text": "select the last sentence", "expect": "command", "family": "text edit", "focused": true}
{"text": "scratch that", "expect": "command", "family": "dictation command", "mode": "dictation", "after": ["hello there"]}
{"text": "let's meet at noon tomorrow", "expect": "dictation", "family": "dictation", "mode": "dictation"}
{"text": "find me a cheap flight to boston next friday", "expect": "model", "family": "task"}
{"text": "never mind", "expect": "stop", "family": "stop"}
{"text": "save it for later", "expect": "nothing", "family": "near miss"}
```

- `expect`: `command` (the grammar runs actions, a marked phrase that asks first, a macro or a route reset),
  `model` (a free-form request the grammar leaves to the model), `stop`, `dictation` (typed in dictation mode) or
  `nothing` (a distractor: ordinary speech, a near miss, speech not meant for the computer).
- Optional: `mode` (`command`, the default, `dictation` or `sleep`), `app` (the front app's bundle ID, for per-app
  phrases), `focused` (a text field has focus, for the text edits), `after` (phrases routed first, unspoken, so
  `scratch that` has something to scratch).
- **The right answer is not hand-written actions.** A `command` or `dictation` entry is correct when what was heard
  routes to the same outcome as the spoken text itself does, through the grammar on `main` at bench time. The
  grammar's own tests own what each phrase does; the bench owns whether speech gets there.
- Coverage: every row family of `docs/voice-commands.md` (keys and chords, shortcuts, text edits, rewrites, tabs,
  sites and search, media, volume, system chores, clicks and numbers, pointer, scroll and find, overlays, zoom,
  apps, folders and files, modes, spoken feedback, menu), one phrase per built-in app pack, numbers and labels,
  stop phrases, dictation sentences, task requests, and distractors (ordinary sentences with command words such as
  "that's right" and "save it for later", single command words said in passing such as "right" and "next", and
  speech not addressed to the computer).

### 2. The generator: `nohands-cli make-speech-corpus <dir>` and `scripts/make-speech-corpus.sh [dir]`

- The script checks `say` and builds `nohands-cli`, then runs `make-speech-corpus` (default `.build/speech-corpus`,
  which git ignores).
- The command renders each phrase `--copies` times (default 2, so about 350 files) with
  `/usr/bin/say -v <voice> -r <rate> --file-format=WAVE --data-format=LEI16@16000 -o <file> -- <text>`
  (arguments, no shell). Voices: Samantha, Daniel, Karen, Moira, Tessa, Rishi, Fred, the ones installed; rates
  140, 180 and 230 words a minute; noise: clean, 20, 10 and 5 dB signal-to-noise. Rendering `k` (phrase `i`, copy
  `c`, `k = i * copies + c`) takes voice `k mod V`, rate `k mod 3` and noise `k mod 4`, so with 7 voices every
  combination appears every 84 files and each phrase gets two different conditions.
- Each file gets 0.4 s of lead-in and 2 s of tail. Noise is pink noise from a seeded generator (seed `k`), scaled
  so the speech's active power over the noise is the target ratio, added over the whole file. The clean speech's
  end, measured before mixing, goes in the manifest as `speechEnd`, so noise cannot hide it.
- Writes the WAV files (16 kHz, 16-bit mono) and `manifest.json`: the phrase fields plus `file`, `voice`, `rate`,
  `snr` (null for clean) and `speechEnd`. Before rendering it routes every phrase's text and prints a warning for
  each one whose own text does not do what its `expect` says (for example a grammar change made a distractor a
  command); the bench reports those again.
- Exits 1 when no listed voice is installed. A missing voice is named and skipped.

### 3. The bench: `nohands-cli speech-bench <dir> [--real-time] [--json <file>] [--user-config]`

- Reads `<dir>/manifest.json` and runs each file through `EndpointReplay`: Silero VAD endpointing, the early close,
  the Parakeet transcriber, the vocabulary pass and the merge buffer, in the entry's mode. Then each released
  transcript goes through the stop check and the mode machine with the grammar, as `VoicePipeline.process` does.
  Executes nothing; no model is called.
- Default: as fast as the machine runs (no real-time pacing). `--real-time` paces the audio as `bench` does.
- Uses the built-in defaults (a fresh install), so runs are comparable; `--user-config` uses
  `~/.config/nohands/config.json` instead. The attention word is always off, as in `bench`.
- Per file: a verdict (`correct`, `wrong`, `model` for a command that fell through to the model, `missed` for a
  command that produced nothing, `false accept` for a distractor that ran a command or a stop, `invalid` for an
  entry whose own text does not do what `expect` says, or whose file cannot be replayed), the heard text, and timings.
- Prints one table per breakdown (by expectation, family, voice, rate, noise) with: files, accuracy, false accepts
  (distractors), share of `command` utterances routed to the model, word error rate, and end of speech to action
  p50 and p95. Then the overall line, recognizer compute p50 and p95, the real-time factor, and the endpoint delay
  and merge hold p50 and p95.
- Writes the same numbers and every file's result as JSON (default `<dir>/speech-bench.json`) so two runs can be
  compared.
- Latency: end of speech to action = endpoint delay (audio time from the true speech end to the chunk that closed
  the utterance) + recognizer compute of that pass (wall time) + merge hold (wall time from that transcript to its
  release). Real-time factor = all recognizer compute for the file / its audio length.

### 4. `EndpointReplay` (small additive change in `Sources/NoHandsMac/EndpointReplay.swift`)

- New parameters with defaults that keep today's behaviour: `mode` (the merge buffer's mode), `realTime` (when
  false, no pacing and an unbounded job queue), `trueEnd` (overrides the RMS estimate).
- After the last chunk, in both modes, it waits (up to the unfinished merge window) for a transcript still held in
  the merge window to be released, instead of dropping it. `bench` and `endpoint-test` then see that release too;
  their text is unchanged.
- New report fields: `holdMs`, `asrTotalMs`, `audioSeconds`.

### 5. Recording a real voice: `nohands-cli record-corpus <dir> [--phrases <file>] [--only <expect>]`

- For each phrase in the list not yet in `<dir>/manifest.json`: prints the phrase (and the mode it is meant for),
  waits for Enter, records the microphone until Enter, writes `<n>-own.wav` (16 kHz, 16-bit mono) and appends the
  entry with voice `own`, then rewrites the manifest. `s` skips, `q` quits; a rerun picks up where it stopped.
- Needs microphone permission for the terminal. Not run by this ticket.

### 6. Scoring in `NoHandsCore`: `Sources/NoHandsCore/SpeechBench.swift`

- `SpeechPhrase`, `SpeechCorpusEntry` (Codable manifest types), `SpeechExpect`.
- `SpeechCorpusPlan.entries(phrases:voices:rates:noise:copies:)`: the deterministic assignment above.
- `SpeechOutcome` and `SpeechBench.outcomes(_:mode:after:frontmost:focused:grammar:attention:)`: the stop check,
  then `ModeMachine.route`, for each released transcript in order.
- `SpeechBench.verdict(expect:reference:heard:)`.
- `SpeechScore.wordErrors(reference:hypothesis:)`: word-level edit distance after normalising case, punctuation,
  hyphens and digits ("10" scores as "ten").
- `SpeechTally`: per-group counts, accuracy, false-accept rate, model share, word error rate and latency
  percentiles (`LatencyStats.percentile`), and the `SpeechBenchReport` JSON shape.
- `NoiseMixer`: SplitMix64, pink noise, active-power SNR scaling. `WAVFile`: 16-bit PCM encode (files are read
  back with the converter the other commands use).

### 7. Docs

`docs/cli.md` lists `speech-bench`, `make-speech-corpus` and `record-corpus`. `Tests/Fixtures/audio/README.md`
points to the speech corpus. `.gitignore` ignores `speech-corpus/` folders.

## Calls I made

- **Expected actions come from the grammar on the spoken text, not from hand-written action JSON.** The ticket says
  "a grammar action list". `Action` has many grammar-only cases with no wire format, hand-written lists would
  drift while another ticket changes the grammar, and the brief says the bench must measure whatever is on `main`.
  The phrase list keeps an explicit `expect` kind, and an entry whose text no longer matches it is reported as
  `invalid`, not scored.
- **A distractor is always scored.** One whose own words run a command (a bare "right" said in passing, "click
  clack goes the train") is a false trigger whatever the recognizer hears, so it counts as a false accept rather
  than `invalid`. Such phrases are kept in their own family (`command word`) so the table shows them apart.
- **A distractor sent to the model is not a false accept.** With the attention word off every utterance the
  grammar leaves goes to the model, by design. The bench counts a false accept only when a distractor runs a
  grammar command or a stop, and reports the share of distractors sent to the model as its own number.
- **Generation runs in Swift (`make-speech-corpus`), the script wraps it.** The ticket asks for CLI support for
  mixing; one Swift command keeps the plan, the mixing and the manifest in one place, testable in `NoHandsCore`.
  The script still calls `say`'s exact format through the command.
- **Pink noise only**, at 20, 10 and 5 dB. Babble (background speech) is left for later: it needs another voice
  under every file and changes what "end of speech" means.
- **Defaults, not the user's config, unless `--user-config`.** A fresh-install config makes runs comparable across
  machines and over time.
- **Fast mode merges more than live.** Without pacing, the merge window never runs out inside a file, so pieces of
  one file always merge. The corpus is one utterance per file, so this matters little; `--real-time` keeps live
  timing. Endpoint delay is audio time either way.
- **Built-in packs only**, no installed packs, and the merge buffer has no front app (per-app phrases are routed
  with their app, but wait the normal merge window). The front app affects only their hold time.
- **`record-corpus` records until Enter** rather than until the VAD hears the end: simpler, and the bench measures
  the endpoint itself from the recording.
- **No test checks the phrase list against the grammar.** That would fail the parallel grammar ticket's tests; the
  generator and the bench report mismatches instead.
- `make-speech-corpus` is a third new subcommand, beyond the two the ticket names, because the generator lives in
  Swift.

## Testing

Unit tests in `Tests/NoHandsCoreTests/SpeechBenchTests.swift`, one table per rule: word error counting and
normalisation; routing a heard transcript to an outcome (stop first, dictation typing, per-app and focused
phrases, `after`); the verdict for each expectation; tallies, rates and percentiles per group; the corpus plan
(deterministic, every voice, rate and noise level used, unique file names); the noise mixer hitting the target
ratio deterministically; the WAV header and sample encoding. `scripts/test.sh` passes and
`swift build --disable-keychain` is clean.

Manual: run `scripts/make-speech-corpus.sh` and `nohands-cli speech-bench .build/speech-corpus` on this branch
(no permissions), and record the baseline in the as-built note. `record-corpus` needs the microphone and is not
run.
