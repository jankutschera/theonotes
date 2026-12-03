# Listings for the Theo Notes MCP server

Drafts only. Nothing here has been submitted.

## OpenClaw / ClawHub

Skill folder: `openclaw/theonotes/`. ClawHub releases every published skill under **MIT-0**, so
publishing puts the text of that folder (not the app) under MIT-0.

- Name: `Theo Notes`
- Slug: `theonotes`
- Summary: Connect the Theo Notes app on a Mac to OpenClaw as a node-hosted MCP server, so agents
  can search, read and write the local Markdown notes library.
- Changelog: Initial release.

```sh
clawhub login
clawhub skill publish integrations/openclaw/theonotes --slug theonotes --name "Theo Notes" \
  --version 1.0.0 --changelog "Initial release." --dry-run   # then without --dry-run
```

## Grok Build plugin marketplace

Plugin: `plugins/theonotes` (shared with Claude Code; Grok reads `.grok-plugin/plugin.json`).
Catalog entry: `grok/marketplace-entry.json`, to be appended to `plugins` in
`.grok-plugin/marketplace.json` of <https://github.com/xai-org/plugin-marketplace>. Before
submitting, set `source.sha` to the commit on `main` that holds the plugin. Paste the
entry by hand (a JSON round-trip reformats their whole catalog), then run their two scripts.

- Pull request title: Add the Theo Notes plugin
- Description: Theo Notes is an open-source (GPL-3.0-only) Markdown notes app for Mac, iPhone and
  iPad. This plugin connects Grok Build to the MCP server inside the Mac app: search, read and
  write your local notes library (28 tools, stdio, macOS only). The user installs the app
  separately; the plugin downloads and installs nothing.
- Network endpoints: none, except that the tool `add_attachment_from_url` downloads the address
  it is given.
- Credentials and permissions: none. Local access to the Theo Notes library.
- Source ownership: the repository is the official source and is linked from
  <https://theonotes.app>. It is published by True Brew Birdie Ltd. under the maintainer's
  account.
