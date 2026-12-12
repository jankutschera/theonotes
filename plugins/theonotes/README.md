# Theo Notes plugin

Search, read and write your [Theo Notes](https://theonotes.app) library from Claude Code or
Grok Build. macOS only.

## Requirements

Install the Theo Notes Mac app from <https://theonotes.app/download> and open it once. The plugin
installs no program of its own: `server/theonotes-mcp` is a short shell script that finds the
installed app and runs the `theonotes mcp-server` helper inside it over stdio.

## What it can do

31 tools for notes, search, tags, pins and attachments. Some of them edit, trash or delete; every
tool is annotated as read-only or destructive so your client can ask first.

## Limit what is visible

Claude Code: set **Only tags** / **Exclude tags** in the plugin settings under `/config`.

Grok Build: set a variable in the environment you start `grok` from:

```sh
THEONOTES_MCP_EXCLUDE_TAGS=private grok
THEONOTES_MCP_ONLY_TAGS=work,home/kids grok
```

## Network, data and credentials

- The server reads and writes the local library. No account, API key or telemetry.
- The only network request it makes itself is `add_attachment_from_url`, which downloads the
  address it is given.
- Tool results are part of your conversation, so your AI client sends them to its model provider.

## Licence

GPL-3.0-only. Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors. Full text:
<https://github.com/jankutschera/theonotes/blob/main/LICENSE>. The name and logo are covered by
the [trademark policy](https://github.com/jankutschera/theonotes/blob/main/TRADEMARK.md).
