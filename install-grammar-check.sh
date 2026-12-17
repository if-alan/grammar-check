#!/bin/bash
# Install grammar-check + translation hook for Cursor.
# Usage: bash install-grammar-check.sh [--target cursor|all]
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
            echo "Usage: bash install-grammar-check.sh [--target cursor|all]"
            exit 0
            ;;
        *) echo "Unknown option: $1 (use --target cursor|all)" >&2; exit 1 ;;
    esac
    shift
done

validate_target() {
    local item
    IFS=',' read -ra _targets <<< "$TARGET"
    for item in "${_targets[@]}"; do
        case "$item" in
            cursor|all) ;;
            *) echo "Invalid --target '$TARGET' (use cursor|all)" >&2; exit 1 ;;
        esac
    done
}
validate_target

# ----------------------------------------------------------------------
# Hook script: prompt JSON on stdin -> Cursor {"additional_context": ...}
# ----------------------------------------------------------------------
write_core_script() {
    local DEST="$1"
    mkdir -p "$(dirname "$DEST")"
    cat > "$DEST" << 'SCRIPT'
#!/bin/bash
# Grammar check + translation suggestion hook.
# Toggle from the Cursor prompt box (whole prompt must be exactly the command):
#   grammar-check --disable | --enable | --status   (the dashes are optional)
# State file: ~/.cursor/grammar-check.disabled (exists = disabled, persists).
# Env override: GRAMMAR_CHECK_DISABLED=1 also disables.

STATE_FILE="$HOME/.cursor/grammar-check.disabled"

INPUT=$(cat)

PROMPT=""
if command -v jq >/dev/null 2>&1; then
    PROMPT=$(printf '%s' "$INPUT" | jq -r '.prompt // .user_input // .message // empty' 2>/dev/null)
fi
[ -z "$PROMPT" ] && PROMPT="$INPUT"
[ -z "$PROMPT" ] && exit 0

# Trim leading/trailing whitespace
TRIMMED=$(printf '%s' "$PROMPT" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')

# Block the prompt and show a message (Cursor: continue=false + user_message).
reply() {
    jq -n --arg m "$1" '{continue: false, user_message: $m}'
    exit 0
}

state_label() {
    if [ "${GRAMMAR_CHECK_DISABLED}" = "1" ]; then
        echo "OFF (GRAMMAR_CHECK_DISABLED=1 is set in Cursor's environment)"
    elif [ -f "$STATE_FILE" ]; then
        echo "OFF"
    else
        echo "ON"
    fi
}

# Toggle commands need jq to reply; without jq they fall through as normal prompts.
if command -v jq >/dev/null 2>&1; then
    # Normalize case, spacing, a leading "/", and missing or auto-converted dashes.
    CMD=$(printf '%s' "$TRIMMED" | tr '[:upper:]' '[:lower:]' | tr -s '[:space:]' ' ' \
        | sed -E 's#^/?grammar-check (--|-|—|–)?(enable|disable|status)$#grammar-check --\2#')
    case "$CMD" in
        "grammar-check --disable")
            if mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null && { : > "$STATE_FILE"; } 2>/dev/null && [ -f "$STATE_FILE" ]; then
                reply "Grammar check: OFF. Re-enable with: grammar-check --enable"
            fi
            reply "Grammar check: could not write $STATE_FILE. State unchanged: $(state_label)"
            ;;
        "grammar-check --enable")
            rm -f "$STATE_FILE" 2>/dev/null
            if [ -f "$STATE_FILE" ]; then
                reply "Grammar check: could not remove $STATE_FILE. State unchanged: $(state_label)"
            fi
            reply "Grammar check: $(state_label)"
            ;;
        "grammar-check --status")
            reply "Grammar check: $(state_label)"
            ;;
    esac
fi

# Off switches: env var (temporary) or state file (persistent toggle)
[ "${GRAMMAR_CHECK_DISABLED}" = "1" ] && exit 0
[ -f "$STATE_FILE" ] && exit 0

# Skip empty or very short prompts (e.g., "ok", "ya", "yes")
[ ${#TRIMMED} -lt 10 ] && exit 0

# Skip slash commands (/help, /model, /clear, etc.)
case "$TRIMMED" in
    /*) exit 0 ;;
esac

# English stopwords (high-signal function words; whole-word matching only)
ENGLISH_WORDS="the|is|are|was|were|have|has|had|will|would|can|could|should|do|does|did|not|and|but|or|for|with|this|that|what|how|why|when|where|who|which|been|being|from|into|through|during|before|after|above|below|between|each|some|such|than|then|there|these|those|because|while|although|however|therefore|thus|hence|also|just|only|very|much|many|other|both|every|nor|own|same|too|now|about|against|once|over|under|again|further|here|him|her|his|hers|its|their|them|they|you|your|yours|our|ours|me|my|mine|we|us|of|on|in|at|to|by|as|an|be"

# Tokenize: lowercase, split on non-letters
WORDS=$(printf '%s' "$PROMPT" | tr '[:upper:]' '[:lower:]' | tr -cs '[:alpha:]' '\n' | grep -v '^$')
TOTAL=$(printf '%s\n' "$WORDS" | grep -c '.')
[ "$TOTAL" -eq 0 ] && exit 0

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

# Cursor beforeSubmitPrompt dialect: top-level additional_context
if command -v jq >/dev/null 2>&1; then
    printf '%s' "$BLOCK" | jq -Rs '{additional_context: .}'
else
    printf '{"additional_context": "%s"}\n' "$(printf '%s' "$BLOCK" | sed 's/"/\\"/g' | tr '\n' ' ')"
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
        echo "  {\"command\": \"$HOOKS_DIR/grammar-check.sh\"}"
        return 0
    fi

    if jq -e '.hooks.beforeSubmitPrompt[]? | select((.command // "") | contains("grammar-check"))' "$HOOKS_FILE" > /dev/null 2>&1; then
        echo "    Hook already exists, skipping."
    else
        UPDATED=$(jq --arg cmd "$HOOKS_DIR/grammar-check.sh" '
            .hooks.beforeSubmitPrompt = ((.hooks.beforeSubmitPrompt // []) + [{"command": $cmd}])
        ' "$HOOKS_FILE")
        echo "$UPDATED" > "$HOOKS_FILE"
        echo "    Hook added to hooks.json (beforeSubmitPrompt)."
    fi

    echo ""
    echo "Note: Cursor's beforeSubmitPrompt can inject context but cannot force the"
    echo "suggestion to be the literal last line of the reply. Behavior is best-effort."
}

install_cursor

echo ""
echo "==> Done. Restart Cursor to apply."
if [ -f "$HOME/.cursor/grammar-check.disabled" ]; then
    echo "Note: grammar-check is currently DISABLED (state kept). Enable with the prompt: grammar-check --enable"
fi
echo "Toggle from the Cursor prompt box: grammar-check --disable | --enable | --status"
echo "Env override (launch Cursor from a terminal): export GRAMMAR_CHECK_DISABLED=1"
