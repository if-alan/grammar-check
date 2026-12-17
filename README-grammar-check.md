# Grammar Check & Translation Hook (Cursor)

> **Scope:** the hook is installed **for Cursor only**. Claude Code, opencode and Antigravity already load `rules/RULES.md` (the "English proficiency support" rule), so running the installer for those targets **removes** any previously installed grammar-check hook. Trade-off: no automatic translation line for non-English prompts there. The rest of this document describes the hook's behavior; 

A prompt-submit hook that checks the grammar of your English prompts or appends an English translation of your non-English prompts.

## What It Does

Every time you submit a prompt, the hook inspects the prompt and conditionally injects an instruction:

| Detected Language | Behavior |
|---|---|
| **English (≥30% stopwords)** | If your prompt has grammar mistakes, the AI appends a one-line `Grammar suggestion: …` (the corrected version of *your prompt*) at the very end of the response. If it's already correct, no note is added. |
| **Non-English** | the AI answers in your original language, then appends `English translation of your prompt: …` — the English translation of *your prompt*, not the answer — on the final line. |
| **Slash commands** (`/model`, `/help`, …) | Skipped — no note added. |
| **Very short prompts** (< 10 chars) | Skipped — no note added. |

## Files Installed (Cursor)

| Path | Purpose |
|---|---|
| `~/.cursor/hooks/grammar-check.sh` | The hook itself, run on every prompt submission. |
| `~/.cursor/hooks.json` | Hook registered under `hooks.beforeSubmitPrompt`. |

## Requirements

- **Cursor**, **bash**
- **jq** *(recommended)* — parses the prompt JSON and updates `hooks.json` / `settings.json`. `brew install jq` or `sudo apt install jq`. Without it the installer prints manual steps instead of aborting.

## Installation

```bash
bash agent/grammar-check/install-grammar-check.sh                    # all targets
bash agent/grammar-check/install-grammar-check.sh --target cursor    # install the Cursor hook
bash agent/grammar-check/install-grammar-check.sh --target claude,opencode,antigravity   # remove legacy hooks
```

| Target | Action |
|---|---|
| `cursor` | Installs `~/.cursor/hooks/grammar-check.sh` and registers it under `hooks.beforeSubmitPrompt` in `~/.cursor/hooks.json` (context injection only; suggestion-line placement is best-effort). |
| `claude` | Removes the `grammar-check.sh` hook from `~/.claude/settings.json` (backup: `settings.json.bak.grammar-check`) and deletes `~/.claude/scripts/grammar-check.sh`. Other hooks are kept. |
| `opencode` | Removes `~/.config/opencode/plugins/grammar-check.js` and `scripts/grammar-check.sh`. |
| `antigravity` | Removes `~/.gemini/config/plugins/grammar-check/` (and the legacy entry inside the `ai-kit` plugin). |
| `claude-desktop` | Nothing (no hooks on Desktop). |

The installer is **idempotent**. Removing hooks needs `jq` for `settings.json`; without it the installer prints the manual step. Restart the tool afterwards.

## How It Works

On every prompt, Cursor runs the hook script, which:

- Parses the JSON payload from stdin (`.prompt`).
- Skips slash commands and prompts shorter than 10 characters.
- Tokenizes the prompt and computes the percentage of English stopwords.
- Emits a `[Grammar Check Active]` or `[Translation Suggestion Active]` instruction depending on the ratio, returned as `additional_context`.

## Disabling Temporarily

Cursor hook only. Set the variable before launching Cursor from a terminal (a Dock-launched Cursor will not see it):

```bash
export GRAMMAR_CHECK_DISABLED=1
```

Unset it (`unset GRAMMAR_CHECK_DISABLED`) to re-enable. To disable permanently, remove the entry from `~/.cursor/hooks.json`.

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
| Want to verify the hook output manually | `echo '{"prompt":"hello world this is a test"}' \| bash ~/.cursor/hooks/grammar-check.sh --json` |

## Uninstall

Remove `~/.cursor/hooks/grammar-check.sh` and its entry under `hooks.beforeSubmitPrompt` in `~/.cursor/hooks.json`, then restart Cursor.

## License

Personal-use utility. Modify freely.
