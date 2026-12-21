# Typing lag on 2026-12-21 (Mac editor, Theo Notes 1.3.0 build 12)

## Question
Typed characters kept appearing in the Mac editor for many seconds after fast input (about 17:37:35-17:37:40 local, EET). Is the cause Theo Notes, the input route, or system load?

## Verdict
**System load, most likely driven by the always-on `Skydive` app. Confidence: medium. No Theo Notes bug was found, so there is no fix or PR.**
Not proven: the GUI run that would separate "Skydive load" from "Theo Notes menu bar item" has not been done (see "Night run").

## What was measured (all read-only; Jan's library and the installed app were not touched)

| Evidence | Result |
|---|---|
| Load average at 17:41 | **377 / 301 / 208** (1/5/15 min) on 10 cores, 157 runnable processes, 1587 processes, 14k threads. Normal is below 10. |
| Top CPU now | WindowServer 73%, **Skydive 50% (running 2 d 18 h)**, coreaudiod 33%, Chrome helper 12%. |
| `Skydive.app` | `~/.codex/skydive/Skydive.app`, bundle `com.openai.sky.dive` (OpenAI/Codex). Whether this is the tool Jan calls "Skydive text commands" is inferred from the name only. |
| Skydive log, 17:37:00-17:39:00 | 3140 log lines. A ScreenCaptureKit screenshot **every ~0.55 s (about 18 per 10 s), without a break**, plus an event tap and accessibility "UIIntelligence" collectors across app views. |
| Theo Notes CPU report `Theo Notes_2026-12-21-173923...cpu_resource.diag` (in `/Library/Logs/DiagnosticReports`) | Process started 17:37:02 and was frontmost. 90 CPU-s in 124 s (73% average). Memory 30 MB to 154 MB. |
| Where the Theo Notes main thread spent time | 16 of 23 samples in `-[NSStatusItem _updateReplicants]` (menu bar icon snapshot redraw, run from a timer). **No sample in editor, text storage, search, sync or Markdown code.** The editor itself runs in a WebKit WebContent process, which has no report. |
| Editor per-keystroke cost, headless (CodeMirror state with Theo Notes' real extension set, one transaction per character, 450 characters) | 103 chars: **0.13 ms**; 21k chars: **0.69 ms**; 328k chars: **0.82 ms**. One bulk insert of the same text: about 0.3-1 ms. Does not include DOM layout or the bridge round trip. |
| Per-keystroke work in `web/editor/src/bridge/client.ts` | `queueChanges` sends the change set (not the whole note) once per transaction and waits for an ack from Swift. Linear in typed characters, not in note length. |
| Memory | 48% free, 24 GB compressed, 291k pageouts total. Not conclusive. |

## Reasoning
1. The editor's own work per character is sub-millisecond even for a 330k-character note, so a delay of many seconds does not come from per-keystroke whole-document work.
2. The machine was heavily overloaded. Load average 377 means input events, WindowServer redraws and the WebContent process all wait for CPU. The Orca composer was also slow at the same time, which an app-specific bug would not explain.
3. Skydive is a standing load: a screen capture about twice a second plus accessibility traversal, at 50% CPU, next to a WindowServer at 73%. It is also the most likely sender of the fast synthetic input, which arrives as a burst of events through the same overloaded path.
4. Theo Notes did burn CPU in that window, but on the menu bar item redraw, not on typing. That is worth fixing or at least understanding (below), but it does not explain characters arriving late in the editor.

## Not checked
- WebContent CPU and event delivery timing during the burst (no sample exists; needs a live run).
- Whether Skydive's input goes through key events, paste or accessibility value setting. No log shows the typed text.
- Why the status item redraw ran so often. Could be a normal AppKit response to screen capture or load, or a SwiftUI re-evaluation of `MenuBarExtra` (`Apps/TheoNotesMac/Sources/TheoNotesApp.swift:46`). Unknown.
- Bridge ack round trip under load (only the editor side was benchmarked).

## What goes into the next version
1. **Nothing is required for typing speed**: no whole-document work per keystroke exists to remove.
2. Cheap, low-risk candidate: add a hang/latency signal so this question is answerable next time (log a timing for bridge `changes` round trips above a threshold, kept local). Not built, since it was not asked for.
3. Investigate the menu bar item redraw cost on a Dev build (below). If it re-renders on a timer without a reason, fix it and add a test.
4. Advice for Jan: quit or pause Skydive, then repeat the same fast input. If the lag is gone, the cause is confirmed.

## Night run (only if step 4 does not settle it)
Allowed window 02:00-07:00 EET, Dev build, temporary library, every window closed by 06:45. About 40 minutes:
1. Build Dev, start with a temporary library, create a 300-line note.
2. Send 450 characters through synthetic key events (a) with Skydive running and (b) with it quit; record the time until the last character is visible, via `xctrace` Time Profiler on Theo Notes and its WebContent process.
3. Sample the menu bar item for 2 minutes with the Show in menu bar setting on and off, and compare CPU.
4. Compare the results with the table above.

Not done now because the Mac is Jan's work machine outside that window.
