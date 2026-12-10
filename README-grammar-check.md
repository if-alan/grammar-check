# Grammar Check & Translation Hook for Claude Code

A `UserPromptSubmit` hook that automatically checks the grammar of your English prompts or appends an English translation of your non-English prompts. The note appears as the **last line** of Claude's response, so it never interrupts the actual answer.

## What It Does

Every time you submit a prompt to Claude Code, the hook inspects the prompt and conditionally injects an instruction:

| Detected Language | Behavior |
|---|---|
| **English (≥30% stopwords)** | If your prompt has grammar mistakes, Claude appends a one-line `Grammar suggestion: …` (the corrected version of *your prompt*) at the very end of the response. If it's already correct, no note is added. |
| **Non-English** | Claude answers in your original language, then appends `English translation of your prompt: …` — the English translation of *your prompt*, not the answer — on the final line. |
| **Slash commands** (`/model`, `/help`, …) | Skipped — no note added. |
| **Very short prompts** (< 10 chars) | Skipped — no note added. |

## Files Installed

| Path | Purpose |
|---|---|
| `~/.claude/scripts/grammar-check.sh` | The hook itself, invoked by Claude Code on every prompt submission. |
| `~/.claude/settings.json` | Hook is registered under `hooks.UserPromptSubmit`. |

## Requirements

- **Claude Code** (any recent version)
- **bash** (pre-installed on macOS and Linux)
- **jq** *(recommended)* — used to parse the prompt JSON robustly and to update `settings.json` automatically. Install via:
  - macOS: `brew install jq`
  - Linux (Debian/Ubuntu): `sudo apt install jq`
  - Linux (Fedora/RHEL): `sudo dnf install jq`

If `jq` is missing, the installer prints manual setup instructions instead of aborting.

## Installation

### Option 1 — Run directly

From the repository root:

```bash
bash grammar-check/install-grammar-check.sh
```

Add `--target claude|cursor|opencode|antigravity|all` to limit installation (default `all`). On opencode it installs a `chat.message` plugin; on Cursor a `beforeSubmitPrompt` hook that injects context only (suggestion-line placement is best-effort); on Antigravity it installs a `PreInvocation` plugin at `~/.gemini/config/plugins/grammar-check/`.

### Option 2 — Copy to a fresh machine

1. Copy `install-grammar-check.sh` to the new machine (USB, cloud sync, scp, etc.).
2. Run it:

   ```bash
   bash /path/to/install-grammar-check.sh
   ```

3. Restart Claude Code (or open the `/hooks` menu inside Claude Code) so the new hook is loaded.

The installer is **idempotent** — running it multiple times will not duplicate the hook entry in `settings.json`.

## How It Works

1. The installer creates `~/.claude/scripts/` if it doesn't exist.
2. It writes `grammar-check.sh` (the actual hook) to that directory and makes it executable.
3. It then updates `~/.claude/settings.json` and registers the hook under `hooks.UserPromptSubmit[0].hooks`.
4. On every prompt you submit, Claude Code runs the hook script. The script:
   - Parses the JSON payload from stdin (extracting `.prompt`).
   - Skips slash commands and prompts shorter than 10 characters.
   - Tokenizes the prompt and computes the percentage of English stopwords.
   - Emits a `[Grammar Check Active]` or `[Translation Suggestion Active]` instruction depending on the ratio.
   - Claude reads that injected instruction and appends the appropriate note as the final line of its response.

## Disabling Temporarily

To turn the hook off for a single shell session without editing any files:

```bash
export GRAMMAR_CHECK_DISABLED=1
claude
```

Unset the variable (`unset GRAMMAR_CHECK_DISABLED`) or open a fresh terminal to re-enable it.

To disable permanently, remove the `grammar-check.sh` entry from the `hooks.UserPromptSubmit` array in `~/.claude/settings.json`.

## Tuning the Detection Threshold

Open `~/.claude/scripts/grammar-check.sh` and edit this line:

```bash
if [ "$RATIO" -ge 30 ]; then
```

- **Lower** (e.g., `20`) — More prompts are treated as English, including mixed-language prompts.
- **Higher** (e.g., `40`) — Only clearly English-dominant prompts trigger the grammar check; mixed prompts get the translation note.

## Troubleshooting

| Symptom | Likely Cause / Fix |
|---|---|
| Hook does nothing after install | Claude Code was running during install. Restart it or open `/hooks` to reload. |
| `WARNING: jq is not installed` in installer output | Install `jq` and re-run, or follow the manual snippet printed by the installer. |
| Indonesian/non-English prompts wrongly tagged as English | Lower the stopword list overlap by raising the ratio threshold (see "Tuning"). |
| All English prompts get translation note instead of grammar note | Threshold may be too high — lower the value. |
| Want to verify the hook output manually | `echo '{"prompt":"hello world this is a test"}' \| bash ~/.claude/scripts/grammar-check.sh` |

## Uninstall

1. Remove the script:

   ```bash
   rm ~/.claude/scripts/grammar-check.sh
   ```

2. Remove the hook entry from `~/.claude/settings.json` under `hooks.UserPromptSubmit[0].hooks` (the entry whose `command` ends with `grammar-check.sh`).
3. Restart Claude Code.

## License

Personal-use utility. Modify freely.
