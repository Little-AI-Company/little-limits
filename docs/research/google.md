# Google Antigravity research

Source and terms review on December 1, 2026 for Google account quota capture, local model behavior history, and MCP setup in Little Limits.

## Terms boundary

Google's updated [Antigravity Terms of Service](https://antigravity.google/terms/) set two technical boundaries for third-party tools:

1. **No credential extraction or direct API replay (clause a):** Third-party software must not read, copy, or replay Antigravity OAuth tokens or subscription entitlements outside the official Antigravity runtime.
2. **No runtime modification or model-proxy use (clause b):** Third-party software must not patch or bypass the Antigravity binary or local language server, or drive the runtime as a general model proxy for external clients.

Enforcement under the updated terms is scoped to Antigravity access and does not suspend the user's broader Google account.

Supported extension points provided by the unmodified Antigravity CLI (`agy`) remain permitted:

- Configuring a `statusLine` command in `~/.gemini/antigravity-cli/settings.json`.
- Reading local conversation transcripts written by the user's own Antigravity sessions on this Mac.
- Registering Little Limits as a read-only local MCP server with `agy mcp add`.

Little Limits therefore never reads Antigravity OAuth tokens, never contacts Google endpoints, and never probes the local Antigravity language server.

## Quota source: Antigravity CLI status line

`agy` runs a configured `statusLine` shell command and passes a JSON document on standard input whenever it updates the terminal status line.

### Settings file (`~/.gemini/antigravity-cli/settings.json`)

When no custom `statusLine` object is present, Little Limits writes:

```json
{
  "statusLine": {
    "type": "command",
    "command": "'/Users/<user>/Library/Application Support/AI Usage Stats/UsageCapture' --provider google --profile <uuid> --storage-directory '/Users/<user>/Library/Application Support/AI Usage Stats'",
    "enabled": true,
    "stack_with_default": true
  }
}
```

Setting `stack_with_default: true` keeps Antigravity's built-in status bar visible when the user had no custom status-line script. When the user already configured a command-type `statusLine`, Little Limits passes `--original-command <command>` to `UsageCapture`, runs the original command first with the raw standard input bytes, and preserves its standard output and exit status. Removing the Google account restores the previous `statusLine` object (or removes the key if none existed) only if the installed wrapper command has not been edited by hand.

### Observed payload fields

| Field | Meaning in Little Limits |
| --- | --- |
| `email` | Normalized account email. Bound to `AccountProfile.providerAccountID` and `providerEmail` on the first valid reading; later readings from a different email are rejected instead of overwriting the profile. |
| `plan_tier` | Optional plan label (`Free`, `Starter`, `Pro`, `Ultra`, `Google AI Pro`, `Google AI Ultra`, `Team`, `Business`, `Enterprise`, or the trimmed string). `"unknown"` is treated as missing (`nil`). |
| `quota.<bucket_id>.remaining_fraction` | Number in `0...1`. Converted to `utilizationPercent = (1 - remaining_fraction) * 100`, clamped to `0...100`. |
| `quota.<bucket_id>.reset_time` | Optional ISO-8601 UTC timestamp for the window's next reset. Preferred over `reset_in_seconds` when present. |
| `quota.<bucket_id>.reset_in_seconds` | Optional fallback offset from observation time when `reset_time` is absent. |
| `quota.<bucket_id>.disabled` | Optional boolean. When `true`, `UsageWindow.isActive` is recorded as `false` so inactive buckets are excluded from current percentages and reset alerts. |

Known bucket identifiers map to Little Limits window titles and durations:

- `gemini-5h` or `*-5h`: `5 hours` (`300` minutes).
- `gemini-weekly`: `7 days` (`10,080` minutes).
- `<scope>-weekly` (for example `gemini-flash-weekly`): `7 days (<Scope>)` (`10,080` minutes), keeping model-scoped limits separate from the general weekly pool.

### Material limits

- Like Claude Code status-line capture, a Google profile has no usage reading until `agy` runs and invokes its status-line command at least once. Refreshing in Little Limits re-reads the local capture file and cannot poll Google directly.
- Antigravity's status-line payload does not expose prepaid Google AI credit balances, promotional credit grants, or banked limit resets. Credit balances remain `"Unavailable"` unless the user enters a dated manual balance; earned resets report `"Not supported"`.

## Local model history: Antigravity transcripts

Antigravity writes per-conversation JSON Lines transcripts under:

- `~/.gemini/antigravity-cli/brain/<conversation-id>/.system_generated/logs/transcript_full.jsonl` (and compact `transcript.jsonl`)
- `~/.gemini/antigravity/brain/<conversation-id>/.system_generated/logs/transcript_full.jsonl` (and compact `transcript.jsonl`)
- Any custom `<appDataDir>/brain/<conversation-id>/.system_generated/logs/` directory belonging to a configured Google account.

When both `transcript_full.jsonl` and `transcript.jsonl` exist in the same logs folder, `LogIngestor` reads `transcript_full.jsonl` so `run_command` arguments are not truncated, and skips `steps/`, `chunks/`, and `scratch/` subdirectories.

Each line is a step object (`step_index`, `type`, `created_at`, and type-specific fields):

- `USER_INPUT`: starts a new user turn (`turnIndex += 1`). Workspace paths in metadata hash into a salted `ProjectKey` without storing path text.
- `PLANNER_RESPONSE`: records `model` (normalized to canonical lowercase slugs such as `gemini-4-carbon-high` and formatted in the UI as `Gemini 4 Carbon High`), `message` character length, `thought` character length, and `tool_calls` count.
  - Because transcripts do not carry token counts, `UsageKnown` is `false`; `thinkingShare` uses `thoughtChars / (thoughtChars + messageChars)` as a character-share fallback when `thought` is present, while `outputSpeed` remains unpopulated rather than guessing token counts from characters.
  - When `tool_calls` is non-empty, `created_at` of the `PLANNER_RESPONSE` (`S`) is `requestedAt`, `created_at` of the first following `GENERIC` step (`S + 1`) is `completedAt`, and the `k`-th `run_command` tool call resolves its exit code from `GENERIC` step `S + 1 + k` (`"Command exited with code <N>."`) or from a later `<SYSTEM_MESSAGE>` carrying the background task ID.
  - When `tool_calls` is empty, `requestedAt` is `nil` so user reading time before the next prompt is never counted as model latency.
- Shell commands run via `run_command` (`CommandLine`) pass through `CommandClassifier`, storing only the argument-free program name, flags/categories, inline-script purpose, character length, line count, and exit code.

## Data compatibility rollout

Adding `Provider.google` to `accounts.json` would prevent Little Limits `0.5.0` from decoding `accounts.json` if a user downgraded. Readers for `.google`, `.antigravityCLI`, and `.antigravityStatusLine` ship first (`ModelMetricsQuery` and `HomeForecastHistory` also skip unrecognized provider or source strings in SQLite instead of failing). Account creation and Antigravity transcript ingestion stay gated behind the default-off `GoogleSupportEnabled` preference in Settings until a reader release has shipped.
