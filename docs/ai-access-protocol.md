# AI access from anywhere: wire protocol

How the app code talks to the AI access service. The service lets an AI app (Claude, ChatGPT) read the notes a person chose to share and add new ones, also when every device of the person is off. This page is the contract that `Packages/TheoNotesCore/Sources/TheoNotesCore/AIAccess` implements; the service is built against the same page. Shared test data: `Fixtures/ai-access/vectors-v1.json`. Labels: [crypto-labels.md](crypto-labels.md).

The feature requires an active subscription. Without one the service answers `402 subscription_required`; the Swift error is `AIAccessTransportError.subscriptionRequired`.

## Principle

Each device keeps an **AI copy** of the shared notes on the service. Every note is encrypted on the device before it is sent. The service stores no key that opens it. The key K reaches the service only inside the one signed request that completes a connection, where the OAuth library stores it encrypted under the token only the AI app holds. While it answers a call from the AI app, the service opens the shared notes in memory and keeps nothing. This depends on the service doing what it says; the app cannot check that.

## Keys and labels

| Value | Definition |
|---|---|
| Seed | The 32-byte library seed every device of a person already holds. Never sent. |
| K (copy key) | HKDF-SHA256(ikm = seed, salt = empty, info = `notes-ai-copy:1:` + decimal epoch, 32 bytes). The epoch starts at 1 and rises when the person changes the key. |
| Signing key | Ed25519 private key from HKDF-SHA256(seed, salt = empty, info = `notes-ai-auth:1`, 32 bytes). |
| Account id | Lowercase hex of SHA-256(raw 32-byte public key), first 32 characters. |

## Sealed rows

AES-256-GCM, random 12-byte IV, 16-byte tag appended to the ciphertext. On the wire `iv` and `ct` are standard base64 (with padding). AAD (UTF-8):

| Row | AAD |
|---|---|
| Note | `notes-ai-copy:1:<account>:<note id>` |
| Scope | `notes-ai-copy:1:<account>:scope` |
| Inbox item | `notes-ai-copy:1:<account>:inbox:<inbox id>` |

Note payload, JSON with sorted keys: `{"id","title","text","tags":[...],"created","modified"}`, dates ISO 8601 UTC strings. Text over 1,000,000 UTF-8 bytes is cut there (never inside a character) and ends with `\n\n[Truncated for AI access]`. One sealed note has at most 1,400,000 bytes of ciphertext (payload bytes plus the 16-byte tag); JSON escaping can make the payload larger than the text, so the text is cut further, still ending with the marker, until the finished payload fits. The service answers `413 note_too_large` otherwise.

Scope payload: `{"allNotes":bool,"onlyTags":[...],"excludeTags":[...]}`.

Note version `v` = lowercase hex of HMAC-SHA256(K, `notes-ai-version:1` + payload bytes). An HMAC, so the service cannot test guesses of a note's content.

Inbox note id: SHA-256(`notes-ai-inbox:1:` + inbox id), first 16 bytes, version nibble 8, variant bits `10`, formatted lowercase and hyphenated like every note id.

## Signed device requests

Every `/v1/...` call carries:

| Header | Value |
|---|---|
| `X-Notes-Account` | the account id |
| `X-Notes-Public-Key` | raw public key, base64 or base64url, only until the service knows the account |
| `X-Notes-Nonce` | 8 to 64 characters of `A-Z a-z 0-9 _ -`, random, single use per account |
| `X-Notes-Expires` | Unix seconds; at most 300 s ahead |
| `X-Notes-Signature` | Ed25519 signature of the message below, base64 or base64url |

Message, lines joined with `\n`, no trailing newline. `<host>` is the host of the request URL in lowercase, with the port only when it is not the default of the scheme, so a request signed for one host is useless on another:

```
notes-ai-request:1
<METHOD>
<host>
<path?query>
<account>
<nonce>
<expires>
<padded base64 SHA-256 of the body bytes>
```

The service creates the account on the first valid request when SHA-256 of the public key matches the account id. A reused nonce is `401`; an expired request is `401`. Keys and signatures are accepted as base64 or base64url; the body hash in the message is always padded standard base64 (the hash of an empty body included).

## Errors

JSON `{"error": "<code>"}`. Codes by status:

| Status | Codes |
|---|---|
| 400 | `invalid_code`, `invalid_key`, `invalid_json`, `invalid_base64`, `invalid_id`, `invalid_ids`, `wrong_number` (with `triesLeft`) |
| 401 | `invalid_request` (signature, expiry or header problem), `replayed_request` (nonce already used); on the AI app's route `invalid_token` |
| 402 | `subscription_required` |
| 404 | `no_scope`, `unknown_code`, `not_found`, `licence_unknown` (the service does not know the subscription key yet: try again later) |
| 409 | `version_conflict` (with `current`), `epoch_mismatch`, `scope_changed`, `not_confirmed`, `connection_changed`, `inbox_not_empty`, `licence_move_limit` (the key was moved to another account too often), `licence_not_newer` (with `until`: the account already has a subscription that runs longer), `already_approved`, `not_ready` |
| 410 | `start_again`, `licence_revoked`, `licence_ended` (the key belongs to a subscription that has ended) |
| 413 | `note_too_large`, `copy_too_large` |
| 429 | `rate_limited`, also on account registration, approve and authorize; on the AI app's route a JSON-RPC error `rate_limited` |
| 503 | `try_again` |

`409` (except the ones above that name a state to repair), `429` and `503` mean "try again later". No error code ever makes the app delete or change a note. A device that cannot tell what happened does nothing and runs again later.

Connections (`GET /v1/grants`, `DELETE /v1/grants/:id`), `DELETE /v1/account`, the subscription key calls below and the inbox (`POST /v1/inbox/claim`, `POST /v1/inbox/ack`) work without an active subscription, by design: a person can always remove access, delete the uploaded copy, enter a key and collect what AI apps wrote before the subscription ended. On the AI app's route a tool call answers a tool error `subscription_required` when the subscription has ended, so the AI app can tell the person.

### Subscription key

| Call | Body | Answer |
|---|---|---|
| `POST /v1/licence` (signed) | `{key}`, the subscription key as text | `200 {state, until}`; `400 invalid_key` (format or signature); `404 licence_unknown` (the service does not know the key yet: try again later); `410 licence_revoked`; `410 licence_ended`; `409 licence_move_limit` (the key was moved to another account too often); `409 licence_not_newer` (with `until`: the account already has a subscription that runs longer, nothing was changed) |
| `GET /v1/licence` (signed) | | `200 {state, until, deleteAfter}` |

`state` is one of `active`, `ending`, `past_due`, `ended`, `revoked`, `none`. `until` and `deleteAfter` are ISO 8601 text in UTC (`2027-01-09T10:00:00Z`, fractional seconds allowed), not numbers; `until` is absent when the service names no date, and `deleteAfter` is present only when the shared copy is scheduled for deletion. A device that cannot read the answer (network error, timeout, `429`, `5xx`, an unknown state or a malformed date) keeps the last state it knew: none of these means "ended". The key is never written to a log, an error message or a test report.

A request body over 2.5 MB is refused with `413`.

### Rate limits

Too many requests answer `429` (for the AI app's tool calls, a JSON-RPC error `rate_limited`). A device treats it as "try again later": it never reads it as a lost approval and never deletes anything because of it. Approval requests and first-time account registrations are limited per IP address, so after a `429` there the device waits longer between attempts (minutes, not seconds).

## Shared scope and copy

One scope per account. The service keeps one row `{version, epoch, iv, ct}`; its existence means AI access is on.

| Call | Body | Answer |
|---|---|---|
| `GET /v1/scope` | | `{version, epoch, iv, ct}` or `404 no_scope` |
| `PUT /v1/scope` | `{ifVersion, epoch, iv, ct}` | `{version}` (old + 1; `ifVersion` 0 only when no row exists), `409 version_conflict` `{current: {version, epoch, iv, ct}}`, `409 epoch_mismatch` |
| `GET /v1/copy/versions` | | `{epoch, scopeVersion, notes: [{id, v}], bytes}`; `bytes` counts ciphertext bytes plus 256 per note, the same way as the cap |
| `PUT /v1/copy/notes/:id` | `{v, iv, ct, epoch, scopeVersion}` | `204`, `409 epoch_mismatch`, `409 scope_changed`, `413 note_too_large` (a note over 1,400,000 bytes of ciphertext), `413 copy_too_large` (the copy is capped at 20 MB per account, counted as ciphertext bytes plus 256 per note, and at 10,000 notes) |
| `DELETE /v1/copy/notes/:id?scopeVersion=` | | `204`, `409 scope_changed` |

A device reads the scope first. If it cannot (no row, network error, decryption fails, epoch differs) it does nothing. Every upload and delete carries the scope version the run started with; a stale one is refused and the device restarts with the new scope.

## Connecting an AI app

The AI app is pointed at the service's `/mcp` address. OAuth 2.1 with PKCE S256 and refresh rotation; redirect URIs accepted at registration are the AI vendors' callbacks and `http://localhost:<port>/callback` or `http://127.0.0.1:<port>/callback`. Access tokens live 3,600 s; 60 calls per minute per connection.

The approval is bound to the browser that started it:

1. The AI app opens `/authorize`. The service sets the cookie `__Host-ai_bind` (32 random bytes; `Secure; HttpOnly; SameSite=Strict; Path=/; Max-Age=600`), keeps only its SHA-256, and shows an 8-character code (alphabet `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`, single use, 10 minutes), a `theonotes://ai-approve?code=<code>` link and a QR code.
2. `POST /v1/approve` (signed) `{code, write}` answers `{client, redirectHost, started, number}`; `started` is a number, Unix seconds, and `number` a string. `number` is 6 digits, valid 5 minutes, 5 tries; the service keeps only a hash. No key is sent.
3. The app shows the number. The person types it into the browser page. `POST /authorize/confirm` (cookie) `{code, number}` answers `200 {state: "confirmed"}` or `400 {error: "wrong_number", triesLeft}`. A missing or foreign cookie counts as a wrong try; the fifth wrong try or an expired number deletes the pending record (`410 start_again`).
4. `GET /v1/approve/status?code=` (signed) answers `{state}` with `waiting`, `approved` or `confirmed`.
5. Only when the state is `confirmed` does the app send `POST /v1/approve/finish` (signed) `{code, k}`, `k` the base64 of K for the current epoch. The service completes the connection in that request (`204`). Before confirmation it answers `409 not_confirmed` and stores nothing from the body. If AI access was turned off or the key changed during the login it answers `409 connection_changed`: nothing was connected and nothing is deleted; the person can start again.
6. The browser page polls `GET /authorize/wait?code=` (cookie) and redirects to the AI app.

`GET /v1/grants` answers `[{id, client, created, lastUsed}]`; `created` and `lastUsed` are numbers (Unix seconds), `lastUsed` is `null` until the connection was used; `DELETE /v1/grants/:id` ends one connection.

## Tools for the AI app

Streamable HTTP, stateless. Every tool sets `title`, `readOnlyHint`, `destructiveHint` (false) and `openWorldHint` (false).

| Tool | Scope | Result |
|---|---|---|
| `search {query, limit ≤ 20}` | read | `{results: [{id, title, url}]}`, `url` = `theonotes://open?id=<id>` |
| `fetch {id}` | read | `{id, title, text, url, metadata: {tags, created, modified}}` |
| `list_tags {}` | read | `{tags: [{name, count}]}` |
| `create_note {title, text, tags?}` | write | `{queued: true, inboxId}` |
| `append_to_note {id, text}` | write | `{queued: true, inboxId}` |

Nothing the AI app can call deletes or overwrites a note. Writes go into an inbox sealed with K.

## Inbox

Item payload (sealed, AAD inbox): `{"op":"create","client","title","text","tags"}` or `{"op":"append","client","noteId","baseText","newText"}` with `newText = baseText + "\n\n" + text`.

| Call | Body | Answer |
|---|---|---|
| `POST /v1/inbox/claim` | `{device, max ≤ 50}` | `{items: [{id, iv, ct, created}]}`, oldest first; `created` is Unix seconds set by the service (a note a device creates from an item takes its created and modified dates from it, so every device makes the same note) |
| `POST /v1/inbox/ack` | `{device, ids}` | `204` |

`device` is a random install id (not secret). A claim leases each free item to one device for 120 s; during the lease no other device gets it. Only the holder's acknowledgement deletes an item; an unacknowledged item can be claimed again after the lease.

Applying (device side), exactly once with several devices online: a create writes the note with the derived inbox note id unless that id already exists (Trash included); an append writes `newText` when the note still equals `baseText`, skips when it already equals `newText`, otherwise merges three ways (base `baseText`, local current, remote `newText`) and on conflict appends the block at the end unless the text already contains it. A missing target becomes a new note titled "Added by <client>". The device acknowledges only after its local write committed.

## Key change and turning off

| Call | Answer |
|---|---|
| `POST /v1/epoch` (signed) | `{epoch}`. Before asking for a new epoch the device claims and applies every waiting inbox entry; if that fails the key change stops with an error and nothing is lost. An entry that cannot be opened is acknowledged and reported as skipped, so it does not come back forever; it never changes a note. An empty claim does not prove the inbox is empty (an entry leased by another device is hidden for the lease time), so the service ends all connections and then refuses the call with `409 inbox_not_empty` while any inbox item exists, leased or not. The device applies the waiting entries again and retries every 10 seconds for up to about 150 seconds (a lease lasts 120); after that it stops and tells the person to try again in a few minutes. The call: raises the epoch, deletes every copy row and inbox item, ends every connection, keeps the scope row's version (the device rewrites it sealed with the new K). |
| `DELETE /v1/account` (signed) | Deletes copy, inbox, scope, connections, nonces and the account row. |

A connection whose epoch differs from the account's epoch gets `401`, so the AI app asks for a new approval.
