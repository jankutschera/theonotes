# Theo Notes in the ChatGPT desktop app and Codex (Mac)

The Mac app ships a local MCP server. The ChatGPT desktop app and Codex can run it, so you can
search, read and write your notes from a local thread. There is no listing in the ChatGPT plugin
directory; you add the server by hand, once.

Install the [Theo Notes Mac app](https://theonotes.app/download) and open it once first.

## Steps

1. In the ChatGPT desktop app, open **Settings → MCP servers** and select **Add server**.
2. Fill in:
   - Name: `theonotes`
   - Type: **STDIO**
   - Command: `/Applications/Theo Notes.app/Contents/Helpers/theonotes`
   - Argument: `mcp-server`
3. Save, then select **Restart**.
4. Start a local Codex thread and type `/mcp`.
5. Try a read-only request: "Search my Theo Notes for *trip*. Do not change anything."

For Codex in Terminal, this adds the same server. The desktop app, Codex CLI and the IDE extension
share this configuration:

```sh
codex mcp add theonotes -- "/Applications/Theo Notes.app/Contents/Helpers/theonotes" mcp-server
```

## What you should see

`/mcp` lists `theonotes`, and the search calls the `search_notes` tool and returns notes from your
library. The app does not need to be running.

**Troubleshooting:** if the server does not start, check that the command is the full path, without
quotes in the settings field; if the app is in your personal Applications folder, use
`/Users/<you>/Applications/Theo Notes.app/Contents/Helpers/theonotes`.

## What the assistant can reach

- The server can also edit, trash and delete notes. App Lock does not apply to it.
- To hide notes, add two more arguments: `--exclude-tags` and then a tag such as `private`. Use
  `--only-tags` to allow only certain tags.
- The server reads your library on your Mac, but tool results become part of the conversation, so
  they are sent to OpenAI.

## Sharing with a small test group

Codex can also install packaged plugins from a repository-scoped marketplace; see OpenAI's
[Build plugins](https://developers.openai.com/codex/plugins/build) guide. You do not need this for
the steps above.

OpenAI's current menu names are in the
[Codex MCP documentation](https://developers.openai.com/codex/mcp).

ChatGPT and Codex are trademarks of OpenAI; Theo Notes is not affiliated with OpenAI.
