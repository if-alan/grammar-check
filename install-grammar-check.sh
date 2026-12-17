#!/bin/bash
# Install grammar-check + translation hook for Cursor only.
# Claude Code, opencode and Antigravity already load rules/RULES.md (English proficiency rule),
# so for those targets this script REMOVES any previously installed grammar-check hook.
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
# Claude Code — rules/RULES.md covers this; remove the legacy hook
# ----------------------------------------------------------------------
cleanup_claude() {
    local SCRIPT="$HOME/.claude/scripts/grammar-check.sh"
    local SETTINGS_FILE="$HOME/.claude/settings.json"

    echo "==> [claude] Handled by rules/RULES.md (English proficiency rule). Removing legacy hook if present..."
    if [ -f "$SETTINGS_FILE" ] && grep -q "grammar-check" "$SETTINGS_FILE"; then
        if ! require_jq_warn "$SETTINGS_FILE"; then
            echo "Manually remove the grammar-check.sh entry from hooks.UserPromptSubmit in $SETTINGS_FILE"
            return 0
        fi
        local BACKUP="$SETTINGS_FILE.bak.grammar-check"
        cp "$SETTINGS_FILE" "$BACKUP"
        local UPDATED
        UPDATED=$(jq '
            if .hooks.UserPromptSubmit then
                .hooks.UserPromptSubmit |= (
                    map(.hooks |= map(select((.command // "") | contains("grammar-check") | not)))
                    | map(select((.hooks | length) > 0))
                )
                | if (.hooks.UserPromptSubmit | length) == 0 then del(.hooks.UserPromptSubmit) else . end
            else . end
        ' "$SETTINGS_FILE") || { echo "    jq failed; settings.json untouched." >&2; return 1; }
        printf '%s\n' "$UPDATED" > "$SETTINGS_FILE"
        echo "    Removed hook from settings.json (backup: $BACKUP)."
    else
        echo "    No hook entry in settings.json."
    fi
    if [ -f "$SCRIPT" ]; then
        rm -f "$SCRIPT"
        echo "    Removed $SCRIPT"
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
# opencode — rules/RULES.md covers this; remove the legacy plugin
# ----------------------------------------------------------------------
cleanup_opencode() {
    local OC_DIR="$HOME/.config/opencode"
    local f removed=false

    echo "==> [opencode] Handled by rules/RULES.md (AGENTS.md). Removing legacy plugin if present..."
    for f in "$OC_DIR/plugins/grammar-check.js" "$OC_DIR/scripts/grammar-check.sh"; do
        if [ -f "$f" ]; then
            rm -f "$f"
            echo "    Removed $f"
            removed=true
        fi
    done
    [ "$removed" = true ] || echo "    Nothing to remove."
}

# ----------------------------------------------------------------------
# Antigravity — rules/RULES.md covers this; remove the legacy plugin
# ----------------------------------------------------------------------
cleanup_antigravity() {
    local PLUGINS="$HOME/.gemini/config/plugins"
    local PLUGIN_DIR="$PLUGINS/grammar-check"
    local f

    echo "==> [antigravity] Handled by rules/RULES.md (ai-kit plugin). Removing legacy plugin if present..."
    if [ -d "$PLUGIN_DIR" ]; then
        for f in plugin.json hooks.json hooks/grammar-check.sh; do
            rm -f "$PLUGIN_DIR/$f"
        done
        rmdir "$PLUGIN_DIR/hooks" "$PLUGIN_DIR" 2>/dev/null || true
        if [ -d "$PLUGIN_DIR" ]; then
            echo "    Removed plugin files; kept $PLUGIN_DIR (contains other files)."
        else
            echo "    Removed $PLUGIN_DIR"
        fi
    else
        echo "    Nothing to remove."
    fi

    # Legacy grammar-check hook that used to live inside the ai-kit plugin.
    local LEGACY_HOOKS="$PLUGINS/ai-kit/hooks.json"
    local LEGACY_SCRIPT="$PLUGINS/ai-kit/hooks/grammar-check.sh"
    [ -f "$LEGACY_SCRIPT" ] && rm -f "$LEGACY_SCRIPT" && echo "    Removed legacy hook script: $LEGACY_SCRIPT"
    if [ -f "$LEGACY_HOOKS" ] && command -v jq >/dev/null 2>&1 \
        && jq -e 'has("grammar-check")' "$LEGACY_HOOKS" >/dev/null 2>&1; then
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
    rmdir "$PLUGINS/ai-kit/hooks" 2>/dev/null || true
}

# ----------------------------------------------------------------------
echo "==> grammar-check (target: $TARGET)"
# ----------------------------------------------------------------------

has_target claude      && cleanup_claude
has_target opencode    && cleanup_opencode
has_target antigravity && cleanup_antigravity
has_target cursor      && install_cursor

if has_target claude-desktop; then
    echo "==> [claude-desktop] Not supported (prompt hook). English correction comes from engineering-rules."
fi

cat <<'EOF_DONE'

==> Done.

Only Cursor gets the grammar-check hook. Claude Code, opencode and Antigravity rely on
rules/RULES.md (English proficiency rule) — run rules/install-rules.sh for those targets.
Restart the tool(s) to apply.
Tip: temporarily disable the Cursor hook with: export GRAMMAR_CHECK_DISABLED=1
EOF_DONE
