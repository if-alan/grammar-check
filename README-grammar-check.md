# Grammar Check & Translation Hook (Cursor)

> **Cursor only.** Other tools get English correction from `rules/RULES.md`.

A prompt-submit hook that checks the grammar of your English prompts or appends an English translation of your non-English prompts.

## What It Does

Every time you submit a prompt, the hook inspects the prompt and conditionally injects an instruction:

| Detected Language | Behavior |
|---|---|
| **English (≥30% stopwords)** | If your prompt has grammar mistakes, the AI appends a one-line `Grammar suggestion: …` (the corrected version of *your prompt*) at the very end of the response. If it's already correct, no note is added. |
| **Non-English** | The AI answers in your original language, then appends `English translation of your prompt: …` — the English translation of *your prompt*, not the answer — on the final line. |
| **Slash commands** (`/model`, `/help`, …) | Skipped — no note added. |
| **Very short prompts** (< 10 chars) | Skipped — no note added. |

## Toggle On/Off

Type one of these as the **entire prompt** in Cursor (case and extra spaces ignored; the `--` is optional, and a leading `/` also works):

| Prompt | Effect |
|---|---|
| `grammar-check --disable` | Turns the hook off. Persists across chats, projects and restarts. |
| `grammar-check --enable` | Turns it back on. |
| `grammar-check --status` | Shows `ON` or `OFF`. |

The prompt is intercepted by the hook and **not sent to the model** (no tokens used); Cursor shows a one-line confirmation. A prompt that merely mentions the command (e.g. `explain grammar-check --disable`) is treated as normal text. The toggle needs `jq`; without it, create or delete the state file by hand.

State is the file `~/.cursor/grammar-check.disabled` (exists = disabled). Re-running the installer keeps that state.

Scope: this only turns off the hook. English correction from `rules/RULES.md` (if synced into Cursor personal rules) is separate and keeps working.

## Files Installed (Cursor)

| Path | Purpose |
|---|---|
| `~/.cursor/hooks/grammar-check.sh` | The hook itself, run on every prompt submission. |
| `~/.cursor/hooks.json` | Hook registered under `hooks.beforeSubmitPrompt`. |
| `~/.cursor/grammar-check.disabled` | Created by `--disable` (not by the installer). Existence = disabled. |

## Requirements

- **Cursor**, **bash**
- **jq** *(recommended)* — parses the prompt JSON and updates `hooks.json`. `brew install jq` or `sudo apt install jq`. Without it the installer prints manual steps instead of aborting.

## Installation

```bash
bash agent/grammar-check/install-grammar-check.sh
```

The installer is **idempotent**. Suggestion-line placement is best-effort: Cursor can inject context but cannot force the last line. Restart Cursor afterwards.

## How It Works

On every prompt, Cursor runs the hook script, which:

- Parses the JSON payload from stdin (`.prompt`).
- Handles `grammar-check --enable|--disable|--status` (blocks the prompt with `continue:false` + `user_message`).
- Exits silently if disabled (state file or `GRAMMAR_CHECK_DISABLED=1`).
- Skips slash commands and prompts shorter than 10 characters.
- Tokenizes the prompt and computes the percentage of English stopwords.
- Emits a `[Grammar Check Active]` or `[Translation Suggestion Active]` instruction depending on the ratio, returned as `additional_context`.

## Disabling Temporarily

Prefer the prompt toggle above. Alternative (env var), set before launching Cursor from a terminal (a Dock-launched Cursor will not see it):

```bash
export GRAMMAR_CHECK_DISABLED=1
```

Unset it to re-enable. The env var wins over `--enable`: `--enable` / `--status` will report `OFF (GRAMMAR_CHECK_DISABLED=1 ...)` while it is set. To remove the hook entirely, see Uninstall.

## Tuning the Detection Threshold

Open `~/.cursor/hooks/grammar-check.sh` and edit this line:

```bash
if [ "$RATIO" -ge 30 ]; then
```

- **Lower** (e.g., `20`) — More prompts are treated as English, including mixed-language prompts.
- **Higher** (e.g., `40`) — Only clearly English-dominant prompts trigger the grammar check; mixed prompts get the translation note.

## Troubleshooting

| Symptom | Likely Cause / Fix |
|---|---|
| Hook does nothing after install | Restart Cursor. |
| `WARNING: jq is not installed` in installer output | Install `jq` and re-run, or follow the manual snippet printed by the installer. |
| Indonesian/non-English prompts wrongly tagged as English | Lower the stopword list overlap by raising the ratio threshold (see "Tuning"). |
| All English prompts get translation note instead of grammar note | Threshold may be too high — lower the value. |
| `grammar-check --enable` says OFF | `GRAMMAR_CHECK_DISABLED=1` is set in Cursor's environment; unset it and relaunch Cursor. |
| Toggle prompt is sent to the AI as normal text | Old hook installed (re-run installer, restart Cursor), `jq` missing, or the prompt has extra words. |
| Corrections still appear after `--disable` | They come from `rules/RULES.md` / Cursor personal rules, not this hook. |
| Want to verify the hook output manually | `echo '{"prompt":"hello world this is a test"}' \| bash ~/.cursor/hooks/grammar-check.sh` |

## Uninstall

```bash
bash install-grammar-check.sh --uninstall --dry-run   # preview
bash install-grammar-check.sh --uninstall
```

This removes `~/.cursor/hooks/grammar-check.sh`, `~/.cursor/grammar-check.disabled` (if present), and the hook entry in `~/.cursor/hooks.json` (backed up first; needs `jq`). Restart Cursor afterwards.

## License

Personal-use utility. Modify freely.
