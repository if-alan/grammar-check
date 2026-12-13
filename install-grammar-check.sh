#!/bin/bash
# Install grammar-check + translation hook for Claude Code, Cursor, opencode, and Antigravity.
# Usage: bash install-grammar-check.sh [--target claude|claude-desktop|cursor|opencode|antigravity|all]
# Works on any Mac/Linux machine. Idempotent — safe to run multiple times.

set -e

TARGET="all"
while [ $# -gt 0 ]; do
    case "$1" in
        --target=*) TARGET="${1#*=}" ;;
        --target)
            shift
            [ -n "${1:-}" ] || { echo "--target requires a value" >&2; exit 1; }
            TARGET="$1"
            ;;
        -h|--help)
            echo "Usage: bash install-grammar-check.sh [--target claude|claude-desktop|cursor|opencode|antigravity|all]"
            exit 0
            ;;
        *) echo "Unknown option: $1 (use --target claude|claude-desktop|cursor|opencode|antigravity|all)" >&2; exit 1 ;;
    esac
    shift
done

validate_target() {
    local item
    IFS=',' read -ra _targets <<< "$TARGET"
    for item in "${_targets[@]}"; do
        case "$item" in
            claude|claude-desktop|cursor|opencode|antigravity|all) ;;
            *) echo "Invalid --target '$TARGET' (use claude|claude-desktop|cursor|opencode|antigravity|all)" >&2; exit 1 ;;
        esac
    done
}
validate_target

has_target() {
    local needle="$1"
    local item
    IFS=',' read -ra _tlist <<< "$TARGET"
    for item in "${_tlist[@]}"; do
        if [ "$item" = "all" ] || [ "$item" = "$needle" ]; then
            return 0
        fi
    done
    return 1
}

# ----------------------------------------------------------------------
# Shared detection core — one script, four output modes:
#   (default)     JSON stdin  -> raw instruction block   (Claude Code hook)
#   --json        JSON stdin  -> Cursor dialect {"additional_context": ...}
#   --text        raw text    -> raw instruction block   (opencode plugin)
#   --antigravity JSON stdin  -> Antigravity PreInvocationHookResult JSON
# ----------------------------------------------------------------------
write_core_script() {
    local DEST="$1"
    mkdir -p "$(dirname "$DEST")"
    cat > "$DEST" << 'SCRIPT'
#!/bin/bash
# Grammar check + translation suggestion hook.
# Disable temporarily by exporting GRAMMAR_CHECK_DISABLED=1.
# Modes: (default) Claude hook | --json Cursor hook | --text raw prompt input | --antigravity PreInvocation JSON

MODE="${1:-}"

noop_exit() {
    if [ "$MODE" = "--antigravity" ]; then
        echo '{}'
    fi
    exit 0
}

[ "${GRAMMAR_CHECK_DISABLED}" = "1" ] && noop_exit

INPUT=$(cat)

PROMPT=""
if [ "$MODE" = "--antigravity" ]; then
    command -v jq >/dev/null 2>&1 || noop_exit
    INV_NUM=$(printf '%s' "$INPUT" | jq -r '.invocationNum // 0' 2>/dev/null || echo "0")
    [ "$INV_NUM" != "0" ] && noop_exit
    PROMPT=$(printf '%s' "$INPUT" | jq -r '.lastUserInput // .prompt // .user_input // .message // empty' 2>/dev/null)
elif [ "$MODE" != "--text" ] && command -v jq >/dev/null 2>&1; then
    PROMPT=$(printf '%s' "$INPUT" | jq -r '.prompt // .user_input // .message // empty' 2>/dev/null)
fi
[ -z "$PROMPT" ] && [ "$MODE" != "--antigravity" ] && PROMPT="$INPUT"
[ -z "$PROMPT" ] && noop_exit

# Trim leading/trailing whitespace
TRIMMED=$(printf '%s' "$PROMPT" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')

# Skip empty or very short prompts (e.g., "ok", "ya", "yes")
[ ${#TRIMMED} -lt 10 ] && noop_exit

# Skip slash commands (/help, /model, /clear, etc.)
case "$TRIMMED" in
    /*) noop_exit ;;
esac

# English stopwords (high-signal function words; whole-word matching only)
ENGLISH_WORDS="the|is|are|was|were|have|has|had|will|would|can|could|should|do|does|did|not|and|but|or|for|with|this|that|what|how|why|when|where|who|which|been|being|from|into|through|during|before|after|above|below|between|each|some|such|than|then|there|these|those|because|while|although|however|therefore|thus|hence|also|just|only|very|much|many|other|both|every|nor|own|same|too|now|about|against|once|over|under|again|further|here|him|her|his|hers|its|their|them|they|you|your|yours|our|ours|me|my|mine|we|us|of|on|in|at|to|by|as|an|be"

# Tokenize: lowercase, split on non-letters
WORDS=$(printf '%s' "$PROMPT" | tr '[:upper:]' '[:lower:]' | tr -cs '[:alpha:]' '\n' | grep -v '^$')
TOTAL=$(printf '%s\n' "$WORDS" | grep -c '.')
[ "$TOTAL" -eq 0 ] && noop_exit

ENG=$(printf '%s\n' "$WORDS" | grep -cE "^($ENGLISH_WORDS)\$")

# Ratio in percent (bash integer math)
RATIO=$((ENG * 100 / TOTAL))

# Threshold 30% — typical English text has 30%+ stopwords; lower means non-English or code-heavy
# Note: assigned as plain strings (not captured heredocs) for bash 3.2 compatibility.
if [ "$RATIO" -ge 30 ]; then
    BLOCK="[Grammar Check Active]
The user's prompt above is written in English. First, answer the user's question fully and naturally. Then check THE USER'S PROMPT (their input message above) for grammar mistakes:
- If the prompt has grammar mistakes, append as the final line: \"Grammar suggestion: [corrected version of the user's prompt]\"
- If the prompt's grammar is already correct, do NOT append anything — end the response normally.
This grammar note (when present) must be the final line of the response, after all other content."
else
    BLOCK="[Translation Suggestion Active]
The user's prompt above is written in a non-English language. First, answer the user normally in their original language. Then, as the final line of your response, append the English translation of THE USER'S PROMPT (translate their input message above — NOT your own answer): \"English translation of your prompt: [English translation of the user's message above]\"
This translation line must be the final line of the response, after all other content."
fi

if [ "$MODE" = "--antigravity" ]; then
    jq -n --arg msg "$BLOCK" '{
      injectSteps: [{systemMessage: {systemMessage: $msg}}],
      terminationBehavior: ""
    }'
elif [ "$MODE" = "--json" ]; then
    # Cursor beforeSubmitPrompt dialect: top-level additional_context
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "$BLOCK" | jq -Rs '{additional_context: .}'
    else
        printf '{"additional_context": "%s"}\n' "$(printf '%s' "$BLOCK" | sed 's/"/\\"/g' | tr '\n' ' ')"
    fi
else
    printf '%s\n' "$BLOCK"
fi
SCRIPT
    chmod +x "$DEST"
}

require_jq_warn() {
    if ! command -v jq &> /dev/null; then
        echo ""
        echo "WARNING: jq is not installed. Cannot auto-update $1."
        echo "Install jq (brew install jq / apt install jq) and re-run, or add the entry manually."
        return 1
    fi
    return 0
}

# ----------------------------------------------------------------------
# Claude Code
# ----------------------------------------------------------------------
install_claude() {
    local SCRIPTS_DIR="$HOME/.claude/scripts"
    local SETTINGS_FILE="$HOME/.claude/settings.json"

    echo "==> [claude] Writing grammar-check.sh..."
    write_core_script "$SCRIPTS_DIR/grammar-check.sh"
    echo "    Done: $SCRIPTS_DIR/grammar-check.sh"

    echo "==> [claude] Updating settings.json..."
    if [ ! -f "$SETTINGS_FILE" ]; then
        echo '{}' > "$SETTINGS_FILE"
    fi

    if ! require_jq_warn "$SETTINGS_FILE"; then
        echo "Manually add this to ~/.claude/settings.json under hooks.UserPromptSubmit[0].hooks:"
        echo '  {"type":"command","command":"~/.claude/scripts/grammar-check.sh","timeout":5}'
        return 0
    fi

    HOOK_ENTRY='{"type":"command","command":"~/.claude/scripts/grammar-check.sh","timeout":5}'

    if jq -e '.hooks.UserPromptSubmit[0].hooks[]? | select(.command | contains("grammar-check"))' "$SETTINGS_FILE" > /dev/null 2>&1; then
        echo "    Hook already exists, skipping."
    else
        UPDATED=$(jq --argjson hook "$HOOK_ENTRY" '
            if .hooks.UserPromptSubmit then
                .hooks.UserPromptSubmit[0].hooks += [$hook]
            else
                .hooks = (.hooks // {}) | .hooks.UserPromptSubmit = [{"hooks": [$hook]}]
            end
        ' "$SETTINGS_FILE")

        echo "$UPDATED" > "$SETTINGS_FILE"
        echo "    Hook added to settings.json."
    fi
}

# ----------------------------------------------------------------------
# Cursor
# ----------------------------------------------------------------------
install_cursor() {
    local HOOKS_DIR="$HOME/.cursor/hooks"
    local HOOKS_FILE="$HOME/.cursor/hooks.json"

    echo "==> [cursor] Writing grammar-check.sh..."
    write_core_script "$HOOKS_DIR/grammar-check.sh"
    echo "    Done: $HOOKS_DIR/grammar-check.sh"

    echo "==> [cursor] Updating hooks.json..."
    if [ ! -f "$HOOKS_FILE" ]; then
        mkdir -p "$HOME/.cursor"
        echo '{"version":1,"hooks":{}}' > "$HOOKS_FILE"
    fi

    if ! require_jq_warn "$HOOKS_FILE"; then
        echo "Manually add this to ~/.cursor/hooks.json under hooks.beforeSubmitPrompt:"
        echo "  {\"command\": \"$HOOKS_DIR/grammar-check.sh --json\"}"
        return 0
    fi

    if jq -e '.hooks.beforeSubmitPrompt[]? | select((.command // "") | contains("grammar-check"))' "$HOOKS_FILE" > /dev/null 2>&1; then
        echo "    Hook already exists, skipping."
    else
        UPDATED=$(jq --arg cmd "$HOOKS_DIR/grammar-check.sh --json" '
            .hooks.beforeSubmitPrompt = ((.hooks.beforeSubmitPrompt // []) + [{"command": $cmd}])
        ' "$HOOKS_FILE")
        echo "$UPDATED" > "$HOOKS_FILE"
        echo "    Hook added to hooks.json (beforeSubmitPrompt)."
    fi

    echo ""
    echo "Note: Cursor's beforeSubmitPrompt can inject context but cannot force the"
    echo "suggestion to be the literal last line of the reply. Behavior is best-effort."
}

# ----------------------------------------------------------------------
# opencode
# ----------------------------------------------------------------------
install_opencode() {
    local OC_DIR="$HOME/.config/opencode"

    echo "==> [opencode] Writing grammar-check.sh..."
    write_core_script "$OC_DIR/scripts/grammar-check.sh"
    echo "    Done: $OC_DIR/scripts/grammar-check.sh"

    echo "==> [opencode] Writing plugins/grammar-check.js..."
    mkdir -p "$OC_DIR/plugins"
    cat > "$OC_DIR/plugins/grammar-check.js" << PLUGIN_EOF
// Grammar check + translation plugin for opencode.
// Disable temporarily by exporting GRAMMAR_CHECK_DISABLED=1.
const SCRIPT = \`\${process.env.HOME}/.config/opencode/scripts/grammar-check.sh\`

export const GrammarCheckPlugin = async () => {
  return {
    "chat.message": async (input, output) => {
      if (process.env.GRAMMAR_CHECK_DISABLED === "1") return
      try {
        const text = output.parts
          .filter((p) => p.type === "text")
          .map((p) => p.text ?? "")
          .join("\n")
          .trim()
        if (!text || text.length < 10 || text.startsWith("/")) return
        const proc = Bun.spawn(["bash", SCRIPT, "--text"], {
          stdin: "pipe",
          stdout: "pipe",
          stderr: "ignore",
        })
        proc.stdin.write(text)
        proc.stdin.end()
        const out = await new Response(proc.stdout).text()
        await proc.exited
        if (out.trim()) {
          output.parts.push({ type: "text", text: "\n" + out.trim() })
        }
      } catch {
        // never break the chat flow on hook failure
      }
    },
  }
}
PLUGIN_EOF
    echo "    Done: $OC_DIR/plugins/grammar-check.js"
}

# ----------------------------------------------------------------------
# Antigravity — standalone toggleable plugin
# ----------------------------------------------------------------------
install_antigravity() {
    local PLUGIN_DIR="$HOME/.gemini/config/plugins/grammar-check"

    echo "==> [antigravity] Installing plugin at $PLUGIN_DIR..."
    mkdir -p "$PLUGIN_DIR/hooks"

    cat > "$PLUGIN_DIR/plugin.json" << 'PLUGIN_EOF'
{
  "name": "grammar-check",
  "displayName": "Grammar Check & Translation",
  "version": "1.0.0",
  "description": "PreInvocation hook that checks English prompt grammar and appends translations for non-English prompts.",
  "suggestedPrompts": [
    "Explain how this function works",
    "Tolong jelaskan cara kerja fungsi ini",
    "Review my pull request changes for edge cases"
  ]
}
PLUGIN_EOF

    write_core_script "$PLUGIN_DIR/hooks/grammar-check.sh"

    cat > "$PLUGIN_DIR/hooks.json" << 'HOOKS_EOF'
{
  "grammar-check": {
    "PreInvocation": [
      {
        "type": "command",
        "command": "./hooks/grammar-check.sh --antigravity",
        "timeout": 5
      }
    ]
  }
}
HOOKS_EOF

    # Clean up legacy grammar-check hook migrated out of ai-kit plugin so it does not fire twice.
    local LEGACY_HOOKS="$HOME/.gemini/config/plugins/ai-kit/hooks.json"
    local LEGACY_SCRIPT="$HOME/.gemini/config/plugins/ai-kit/hooks/grammar-check.sh"
    if [ -f "$LEGACY_SCRIPT" ]; then
        rm -f "$LEGACY_SCRIPT"
        echo "    Removed legacy duplicate hook script: $LEGACY_SCRIPT"
    fi
    if [ -f "$LEGACY_HOOKS" ] && command -v jq >/dev/null 2>&1; then
        if jq -e 'has("grammar-check")' "$LEGACY_HOOKS" >/dev/null 2>&1; then
            local CLEANED
            CLEANED=$(jq 'del(.["grammar-check"])' "$LEGACY_HOOKS")
            if [ "$(printf '%s' "$CLEANED" | jq 'length')" = "0" ]; then
                rm -f "$LEGACY_HOOKS"
                echo "    Removed empty legacy hooks.json: $LEGACY_HOOKS"
            else
                printf '%s\n' "$CLEANED" > "$LEGACY_HOOKS"
                echo "    Removed legacy grammar-check entry from $LEGACY_HOOKS"
            fi
        fi
    fi
    rmdir "$HOME/.gemini/config/plugins/ai-kit/hooks" 2>/dev/null || true

    echo "    Done: $PLUGIN_DIR/{plugin.json,hooks.json,hooks/grammar-check.sh}"
}

# ----------------------------------------------------------------------
echo "==> Installing grammar-check (target: $TARGET)"
# ----------------------------------------------------------------------

has_target claude      && install_claude
has_target cursor      && install_cursor
has_target opencode    && install_opencode
has_target antigravity && install_antigravity

if has_target claude-desktop; then
    echo "==> [claude-desktop] Not supported on Claude Desktop. grammar-check is a prompt hook. Nothing to upload."
fi

cat <<'EOF_DONE'

==> Done! Grammar check + translation hook installed.

Restart the tool(s) to apply.
Tip: temporarily disable with: export GRAMMAR_CHECK_DISABLED=1
Tune the English-detection threshold by editing RATIO in each installed grammar-check.sh.
EOF_DONE
