#!/bin/bash
# Install grammar-check + translation hook for Claude Code
# Usage: bash install-grammar-check.sh
# Works on any Mac/Linux machine with Claude Code installed.
# Idempotent — safe to run multiple times.

set -e

SCRIPTS_DIR="$HOME/.claude/scripts"
SETTINGS_FILE="$HOME/.claude/settings.json"
HOOK_SCRIPT="$SCRIPTS_DIR/grammar-check.sh"

echo "==> Creating scripts directory..."
mkdir -p "$SCRIPTS_DIR"

echo "==> Writing grammar-check.sh..."
cat > "$HOOK_SCRIPT" << 'SCRIPT'
#!/bin/bash
# Grammar check + translation suggestion hook for Claude Code UserPromptSubmit.
# Disable temporarily by exporting GRAMMAR_CHECK_DISABLED=1.

[ "${GRAMMAR_CHECK_DISABLED}" = "1" ] && exit 0

INPUT=$(cat)

# Extract .prompt from JSON payload; fall back to raw stdin if jq unavailable or no field.
PROMPT=""
if command -v jq >/dev/null 2>&1; then
    PROMPT=$(printf '%s' "$INPUT" | jq -r '.prompt // .user_input // .message // empty' 2>/dev/null)
fi
[ -z "$PROMPT" ] && PROMPT="$INPUT"

# Trim leading/trailing whitespace
TRIMMED=$(printf '%s' "$PROMPT" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')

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
if [ "$RATIO" -ge 30 ]; then
    cat <<'EOF'
[Grammar Check Active]
The user's prompt above is written in English. First, answer the user's question fully and naturally. Then check THE USER'S PROMPT (their input message above) for grammar mistakes:
- If the prompt has grammar mistakes, append as the final line: "Grammar suggestion: [corrected version of the user's prompt]"
- If the prompt's grammar is already correct, do NOT append anything — end the response normally.
This grammar note (when present) must be the final line of the response, after all other content.
EOF
else
    cat <<'EOF'
[Translation Suggestion Active]
The user's prompt above is written in a non-English language. First, answer the user normally in their original language. Then, as the final line of your response, append the English translation of THE USER'S PROMPT (translate their input message above — NOT your own answer): "English translation of your prompt: [English translation of the user's message above]"
This translation line must be the final line of the response, after all other content.
EOF
fi
SCRIPT

chmod +x "$HOOK_SCRIPT"
echo "    Done: $HOOK_SCRIPT"

echo "==> Updating settings.json..."

# Create settings.json if it doesn't exist
if [ ! -f "$SETTINGS_FILE" ]; then
    echo '{}' > "$SETTINGS_FILE"
fi

# Check if jq is available
if ! command -v jq &> /dev/null; then
    echo ""
    echo "WARNING: jq is not installed. Cannot auto-update settings.json."
    echo "Install jq (brew install jq / apt install jq) and re-run, OR"
    echo "manually add this to ~/.claude/settings.json under hooks.UserPromptSubmit[0].hooks:"
    echo ""
    echo '  {'
    echo '    "type": "command",'
    echo '    "command": "~/.claude/scripts/grammar-check.sh",'
    echo '    "timeout": 5'
    echo '  }'
    echo ""
    exit 0
fi

HOOK_ENTRY='{"type":"command","command":"~/.claude/scripts/grammar-check.sh","timeout":5}'

# Check if hook already exists
if jq -e '.hooks.UserPromptSubmit[0].hooks[]? | select(.command | contains("grammar-check"))' "$SETTINGS_FILE" > /dev/null 2>&1; then
    echo "    Hook already exists, skipping."
else
    # Add hook to existing UserPromptSubmit array, or create the structure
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

echo ""
echo "==> Done! Grammar check + translation hook is now active."
echo "    Restart Claude Code (or open /hooks) to apply."
echo ""
echo "Tip: temporarily disable with: export GRAMMAR_CHECK_DISABLED=1"
