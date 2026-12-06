# Codex review backlog

Findings from the Codex review that were answered with "not now" and are still open.

- `scripts/copy-guard.py` (PR 31, P2): `SENTENCE_END` needs whitespace right after the full stop, so
  `**Import from Evernote.** Import from Bear.` and `"Import from Evernote." Import from Bear.` count as one
  sentence and the Evernote mention hides a Bear-only sentence. Fix: let the pattern skip closing quotes and
  emphasis markers after the full stop, and add the two lines to the self-test.
