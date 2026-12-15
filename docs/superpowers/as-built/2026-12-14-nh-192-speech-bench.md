# As-built: NH-192 speech benchmark

**Shipped:** in PR #198
**Ticket:** NH-192
**Spec:** [2026-12-14-nh-192-speech-bench-design.md](../specs/2026-12-14-nh-192-speech-bench-design.md)

## Differs from the spec

- **The words an action carries are compared loosely.** The spec says a `command` or `dictation` entry is correct
  when what was heard "routes to the same outcome" as the spoken text. As built, the two outcomes also match when
  they are equal after `SpeechScore.words`. That ignores case, punctuation and whether a number is written in digits
  or words. It keeps a number's sign: a minus before a digit (not after a word) reads "minus", so a step of -10 never
  matches +10, while "F-16" is still "f sixteen". "%" reads "percent". The same words feed the word error rate. The first
  baseline run marked "type hello world" heard as "Type Hello World." wrong only for its capitals and full stop.
  Every dictation sentence would have failed on the recognizer's punctuation the same way.
- **`speech-bench --verbose`** prints a line for every file. Without it, only files that are not `correct` get a line.
- **Function names:** the plan is `SpeechCorpusPlan.renderings(...)`, not `entries(...)`. It is joined by
  `pendingRecordings(...)` for `record-corpus`. `SpeechBench.outcomes` also takes `macros:`. With `--user-config`,
  the user's macros are part of routing in the bench and in the phrase check, so a distractor that names a macro is
  a false accept. Installed packs are still not loaded.
- **235 phrases and 470 files, not about 175 and 350.** Covering every family in the voice command table took more
  phrases.

## Baseline

Run on 2026-12-14 at `93190f7` (debug build) on an Apple M5 Pro running macOS 26.6. Other builds were running on
the same Mac, so the wall-time figures (recognizer compute, merge hold) may read high. Default settings
(`silenceMs` 1000, `earlySilenceMs` 350, `mergeWindowMs` 500, Parakeet v2), attention word off, fast mode.

```sh
scripts/make-speech-corpus.sh                                  # 470 files in 83 s
.build/debug/nohands-cli speech-bench .build/speech-corpus     # 470 files in 206 s
```

Accuracy is correct over scored files. False accepts are distractors that ran a command or a stop. "Commands to
model" is the share of `command` utterances whose words went to the model instead. WER is word errors over
reference words. p50 and p95 are end of speech to action: endpoint delay (audio time) + recognizer compute + merge
hold, over files where something was released.

A rerun at `0425e6b`, after all the review fixes and with `origin/main` merged in, gave the same verdict for every
file and the same word errors (timings within a few ms).

Overall: 470 files, 379 correct (80.6%), 66 sent to the model instead of acting (61 commands, 5 stops), 17 wrong,
2 missed, 6 false accepts out of 68 distractors, no invalid entries. Endpoint delay p50 1156 ms, p95 1356 ms.
Recognizer p50 32 ms, p95 46 ms, real-time factor 0.015. Merge hold p50 501 ms, p95 511 ms.

By expectation

| Expect | Files | Accuracy | False accepts | Commands to model | WER | p50 | p95 |
|---|---|---|---|---|---|---|---|
| command | 314 | 76.1% | - | 19.4% | 15.5% | 1186ms | 2645ms |
| dictation | 30 | 83.3% | - | - | 2.4% | 1750ms | 2014ms |
| model | 40 | 100.0% | - | - | 5.9% | 1796ms | 1927ms |
| nothing | 68 | 91.2% | 6/68 | - | 3.6% | 1732ms | 1890ms |
| stop | 18 | 72.2% | - | - | 23.3% | 579ms | 1879ms |

By noise

| Noise | Files | Accuracy | False accepts | Commands to model | WER | p50 | p95 |
|---|---|---|---|---|---|---|---|
| 10 dB | 117 | 78.6% | 2/17 | 19.2% | 10.1% | 1663ms | 2596ms |
| 20 dB | 118 | 81.4% | 2/17 | 17.7% | 6.9% | 1643ms | 1895ms |
| 5 dB | 117 | 73.5% | 0/17 | 33.3% | 18.5% | 1718ms | 2005ms |
| clean | 118 | 89.0% | 2/17 | 7.6% | 4.6% | 1294ms | 2620ms |

By rate (words a minute)

| Rate | Files | Accuracy | False accepts | Commands to model | WER | p50 | p95 |
|---|---|---|---|---|---|---|---|
| 140 | 157 | 82.8% | 2/23 | 16.2% | 8.5% | 1643ms | 1996ms |
| 180 | 157 | 84.1% | 2/23 | 18.1% | 7.6% | 1629ms | 2596ms |
| 230 | 156 | 75.0% | 2/22 | 24.0% | 13.7% | 1654ms | 2005ms |

By voice

| Voice | Files | Accuracy | False accepts | Commands to model | WER | p50 | p95 |
|---|---|---|---|---|---|---|---|
| Daniel | 67 | 79.1% | 0/9 | 20.0% | 9.5% | 1634ms | 1866ms |
| Fred | 67 | 64.2% | 2/10 | 38.6% | 25.3% | 1706ms | 2014ms |
| Karen | 67 | 82.1% | 0/9 | 20.0% | 10.3% | 1599ms | 1949ms |
| Moira | 67 | 85.1% | 1/10 | 15.6% | 5.8% | 1637ms | 2679ms |
| Rishi | 67 | 86.6% | 0/10 | 11.1% | 6.0% | 1636ms | 2712ms |
| Samantha | 68 | 85.3% | 2/10 | 11.1% | 5.6% | 1311ms | 1864ms |
| Tessa | 67 | 82.1% | 1/10 | 20.0% | 7.1% | 1675ms | 2707ms |

By family

| Family | Files | Accuracy | False accepts | Commands to model | WER | p50 | p95 |
|---|---|---|---|---|---|---|---|
| app | 4 | 100.0% | - | 0.0% | 0.0% | 1293ms | 1350ms |
| app and window | 20 | 70.0% | - | 25.0% | 29.4% | 567ms | 1893ms |
| click and numbers | 24 | 70.8% | - | 16.7% | 18.8% | 1346ms | 2743ms |
| command word | 12 | 66.7% | 4/12 | - | 21.4% | 1583ms | 1837ms |
| dictation | 30 | 83.3% | - | - | 2.4% | 1750ms | 2014ms |
| dictation command | 8 | 75.0% | - | 0.0% | 12.5% | 1254ms | 1871ms |
| files | 12 | 75.0% | - | 8.3% | 11.4% | 553ms | 1911ms |
| key | 16 | 68.8% | - | 31.2% | 32.1% | 530ms | 1801ms |
| media | 18 | 83.3% | - | 16.7% | 9.5% | 542ms | 1968ms |
| menu | 4 | 50.0% | - | 25.0% | 28.6% | 1325ms | 1633ms |
| mode | 8 | 75.0% | - | 25.0% | 16.7% | 586ms | 1816ms |
| navigation | 8 | 75.0% | - | 25.0% | 18.8% | 522ms | 2000ms |
| near miss | 28 | 92.9% | 2/28 | - | 4.0% | 1715ms | 1885ms |
| not addressed | 28 | 100.0% | 0/28 | - | 1.7% | 1770ms | 1944ms |
| overlay | 14 | 92.9% | - | 7.1% | 3.8% | 551ms | 3004ms |
| per app | 30 | 73.3% | - | 26.7% | 22.6% | 1759ms | 1902ms |
| pointer | 10 | 80.0% | - | 20.0% | 16.7% | 572ms | 2818ms |
| rewrite | 4 | 75.0% | - | 25.0% | 14.3% | 1698ms | 1744ms |
| routes | 2 | 100.0% | - | 0.0% | 0.0% | 1853ms | 1897ms |
| scroll and find | 12 | 91.7% | - | 0.0% | 2.6% | 580ms | 1428ms |
| shortcut | 16 | 62.5% | - | 37.5% | 44.4% | 609ms | 2679ms |
| site and search | 10 | 80.0% | - | 0.0% | 10.0% | 1249ms | 1501ms |
| spell | 4 | 50.0% | - | 25.0% | 16.7% | 2712ms | 2761ms |
| spoken feedback | 4 | 75.0% | - | 25.0% | 35.7% | 533ms | 2596ms |
| stop | 18 | 72.2% | - | - | 23.3% | 579ms | 1879ms |
| system | 26 | 80.8% | - | 19.2% | 9.1% | 539ms | 2730ms |
| tabs | 14 | 50.0% | - | 50.0% | 23.8% | 1211ms | 1836ms |
| task | 40 | 100.0% | - | - | 5.9% | 1796ms | 1927ms |
| text edit | 20 | 95.0% | - | 5.0% | 2.6% | 457ms | 1861ms |
| type | 4 | 50.0% | - | 25.0% | 31.2% | 1264ms | 1758ms |
| volume | 12 | 75.0% | - | 25.0% | 16.7% | 1294ms | 1875ms |
| window placement | 10 | 90.0% | - | 10.0% | 5.6% | 486ms | 1619ms |

## What the numbers show and do not show

- **Short commands are the weak spot.** Most misses are one- or two-word commands heard as another word ("tab" as
  "Time.", "save" as "Say.", "first tab" as "First time.", "halt" as "Hold."). Those words then go to the model, so
  the user waits on a model call instead of the instant key press. Tabs, spell, type and menu (50%), shortcuts
  (62.5%) and keys (68.8%) score lowest. Longer phrases (tasks, scroll and find, text edits) score 92% to 100%.
- **The false accepts come from the grammar, not the recognizer.** All 6 are distractors whose own words are a
  command: "click clack goes the train" (clicks an element by name), a bare "right" and "home" (press the key) and
  "copy that" (copies). With the attention word off, any phrase like these runs. No ordinary sentence was misheard
  into a command.
- **Noise and speed hurt as expected.** Accuracy falls from 89.0% clean to 73.5% at 5 dB, and to 75.0% at 230 words
  a minute. Fred, the oldest synthetic voice, is the hardest (64.2%).
- **Latency is set by the silence settings.** Recognition takes about 32 ms (66 times faster than real time). A
  complete grammar command closes early, at about 0.5 s. Everything else waits the 1 s silence plus the 0.5 s merge
  window, about 1.6 to 1.8 s.
- **What this does not show:** real people. `say` voices are clean, consistent and evenly paced, and the noise is
  steady synthetic pink noise, not a room, a TV or other people talking. Real accuracy is likely lower, and the
  endpoint behaves differently on real pauses. Run `record-corpus` for a real-voice set. The bench also leaves out
  the attention word, installed packs, and what the model would have done with the words it was sent.
