# Theo Notes wiki

What contributors and coding agents have learned about the app: how it is built, what was decided, what broke and how it was fixed. The pages summarise sources in this repository (code, `docs/`, commits, pull requests) and link to them. When a page and its source disagree, the source wins: fix the page.

How to use and maintain it: [AGENTS.md](../AGENTS.md), section "Wiki". History of the wiki: [log.md](log.md).

## Pages

- [architecture.md](architecture.md): how is the code organised, how does a keystroke become a stored note, how do the app, command line and MCP server share one library, which sync paths exist, what syncs and what stays per device (settings allowlist, saved searches, daily note template, formatting bar), why the private server is hidden.
- [decisions.md](decisions.md): why is it built this way: data rules, 1.4 feature choices (title suggestions, saved searches, formatting bar layout, Copy Wiki Link), folder sync rules, updates, CI and clean-room rules.
- [bugs-and-fixes.md](bugs-and-fixes.md): symptom, cause, fix and test of past bugs (typing lag, search by meaning, folder sync data-loss faults, sketches, release script, flaky CI tests), open issues, stale docs. Check before debugging.
- [testing.md](testing.md): how do I run the tests and guards, why does the run stop or time out, how are tests kept off a real library, how do I check by hand with `--data-dir`, which tests are flaky.
- [releasing.md](releasing.md): how does a merged change reach users (Mac disk image, update feed, `latest.json`, GitHub release, TestFlight), how do I prove a release is live, what are the traps.
- [conventions.md](conventions.md): which files change together for a new MCP tool and the current tool count, how dependencies are updated, which wording the guards reject, which documents are not published, what DESIGN.md requires.
