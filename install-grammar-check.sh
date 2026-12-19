#!/bin/bash
# Install grammar-check + translation hook for Cursor.
# Every other target prints "not applicable" and exits 0: none of them has a prompt-submit hook.
# Usage: bash install-grammar-check.sh [--target claude|claude-desktop|cursor|opencode|antigravity|codex|gemini|gemini-app|all] [--uninstall [--dry-run]]
# Works on any Mac/Linux machine. Idempotent — safe to run multiple times.

set -e

TARGET="all"
UNINSTALL=false
DRY_RUN=false
while [ $# -gt 0 ]; do
    case "$1" in
        --target=*) TARGET="${1#*=}" ;;
        --target)
            shift
            [ -n "${1:-}" ] || { echo "--target requires a value" >&2; exit 1; }
            TARGET="$1"
            ;;
        --uninstall) UNINSTALL=true ;;
        --dry-run) DRY_RUN=true ;;
        -h|--help)
            echo "Usage: bash install-grammar-check.sh [--target claude|claude-desktop|cursor|opencode|antigravity|codex|gemini|gemini-app|all] [--uninstall [--dry-run]]"
            exit 0
            ;;
        *) echo "Unknown option: $1 (use --target claude|claude-desktop|cursor|opencode|antigravity|codex|gemini|gemini-app|all)" >&2; exit 1 ;;
    esac
    shift
done

if $DRY_RUN && ! $UNINSTALL; then
    echo "--dry-run only works together with --uninstall" >&2
    exit 1
fi

validate_target() {
    local item
    IFS=',' read -ra _targets <<< "$TARGET"
    for item in "${_targets[@]}"; do
        case "$item" in
            claude|claude-desktop|cursor|opencode|antigravity|codex|gemini|gemini-app|all) ;;
            *) echo "Invalid --target '$TARGET' (use claude|claude-desktop|cursor|opencode|antigravity|codex|gemini|gemini-app|all)" >&2; exit 1 ;;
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

UNINSTALL_NAME="grammar-check"
# Tool folders that keep a shared ~/.agents/skills link alive.
UNINSTALL_AGENTS_USERS=""
# "shared config|script its hook runs"
UNINSTALL_HOOKS=(
    ".cursor/hooks.json|.cursor/hooks/grammar-check.sh"
)

# The on/off state file is written by the hook, not by this installer.
uninstall_extra() {
    local state="$HOME/.cursor/grammar-check.disabled"
    if ! has_target cursor; then return 0; fi
    if ! uninstall_gone "$state"; then uninstall_remove "$state"; fi
}

# >>> uninstall helpers >>>
# Identical in every installer on purpose: each folder stays self-contained.
#
# --uninstall runs this same installer into an empty temporary HOME to learn what it
# creates, then removes only what matches from the real HOME. No second file list to
# keep in sync. Anything that differs (edited, or from another version) is kept.
# Folders are never deleted, only reported when they end up empty.
UNINSTALL_SELF="$0"
UNINSTALL_ROOT="$(cd "$(dirname "$0")" && pwd)"
UNINSTALL_STAMP="${AI_KIT_UNINSTALL_STAMP:-$(date +%Y%m%d-%H%M%S)}"
UNINSTALL_REMOVED=0
UNINSTALL_KEPT=0
UNINSTALL_BACKUPS=()

# True when a path is absent, or a dry run already listed it for removal.
uninstall_gone() {
    if [ ! -e "$1" ] && [ ! -L "$1" ]; then return 0; fi
    grep -qxF -- "$1" "$UNINSTALL_PLAN"
}

uninstall_keep() {
    echo "    Kept: $1 ($2)"
    UNINSTALL_KEPT=$((UNINSTALL_KEPT + 1))
}

uninstall_remove() {
    local backup
    if $DRY_RUN; then
        echo "    Would remove: $1"
    else
        rm -f "$1"
        echo "    Removed: $1"
    fi
    printf '%s\n' "$1" >> "$UNINSTALL_PLAN"
    UNINSTALL_REMOVED=$((UNINSTALL_REMOVED + 1))
    for backup in "$1".bak-*; do
        if [ -e "$backup" ]; then UNINSTALL_BACKUPS+=("$backup"); fi
    done
}

# Apply a jq filter ($v = value) to a shared config file, with a backup.
# Returns 1 when the file could not be handled, so callers can keep what it points to.
uninstall_edit_json() {
    local file="$1" what="$2" value="$3" filter="$4" before after backup
    if ! command -v jq >/dev/null 2>&1; then
        echo "    WARNING: jq is not installed. Remove $what from $file by hand, then re-run."
        return 1
    fi
    if ! before="$(jq . "$file" 2>/dev/null)" || ! after="$(jq --arg v "$value" "$filter" "$file" 2>/dev/null)"; then
        echo "    WARNING: could not parse $file. Remove $what from it by hand, then re-run."
        return 1
    fi
    if [ "$before" = "$after" ]; then return 0; fi
    UNINSTALL_REMOVED=$((UNINSTALL_REMOVED + 1))
    if $DRY_RUN; then
        echo "    Would remove $what from $file"
        return 0
    fi
    backup="$file.bak-$UNINSTALL_STAMP"
    if [ ! -e "$backup" ]; then cp -p "$file" "$backup"; fi
    # Redirect instead of mv, so a symlinked config and its permissions survive.
    printf '%s\n' "$after" > "$file"
    echo "    Removed $what from $file (backup: $backup)"
}

# Drop hook entries whose command runs $v, in Claude (nested) and Cursor (flat) layouts.
UNINSTALL_HOOK_FILTER='
    def mine: ((.command? // "") | tostring | contains($v));
    def clean:
        if type == "array" then
            map(select(mine | not)
                | if ((.hooks? // null) | type) == "array" and (.hooks | any(.[]; mine))
                  then (.hooks |= map(select(mine | not))) | select(.hooks | length > 0)
                  else . end)
        else . end;
    if (.hooks? | type) == "object" then
        .hooks |= with_entries(.value as $old | .value |= clean
            | select(.value != [] or $old == []))
    else . end'

uninstall_same_zip() {
    local pair
    pair="$(mktemp -d "$UNINSTALL_WORK/zip.XXXXXX")"
    unzip -q "$1" -d "$pair/a" 2>/dev/null && unzip -q "$2" -d "$pair/b" 2>/dev/null \
        && diff -rq "$pair/a" "$pair/b" >/dev/null 2>&1
}

# Generated files can embed the HOME they were written for; compare with it swapped back.
uninstall_same_file() {
    local home_escaped
    if cmp -s "$1" "$2"; then return 0; fi
    case "$1" in *.zip) uninstall_same_zip "$1" "$2"; return ;; esac
    grep -qF -- "$UNINSTALL_REF" "$1" || return 1
    home_escaped="$(printf '%s' "$HOME" | sed 's/[&|\\]/\\&/g')"
    LC_ALL=C sed "s|$UNINSTALL_REF|$home_escaped|g" "$1" | cmp -s - "$2"
}

# Remove one path (relative to HOME) if it is still what this installer creates.
uninstall_path() {
    local ref="$UNINSTALL_REF/$1" real="$HOME/$1" link
    if uninstall_gone "$real"; then return 0; fi
    # Optional hook: true when another installer still needs this path (it reports why).
    if declare -F uninstall_held >/dev/null && uninstall_held "$1"; then return 0; fi
    if printf '%s' "$UNINSTALL_PROTECTED" | grep -qxF -- "$1"; then
        uninstall_keep "$real" "its hook entry is still registered"
    elif [ -L "$real" ]; then
        link="$(readlink "$real")"
        if [ -L "$ref" ] && { [ "$link" = "$(readlink "$ref")" ] || [ "$real" -ef "$ref" ]; }; then
            uninstall_remove "$real"
        elif [[ "$link" == "$UNINSTALL_ROOT/"* ]]; then
            uninstall_remove "$real"
        else
            uninstall_keep "$real" "links elsewhere: $link"
        fi
    elif [ -L "$ref" ]; then
        uninstall_keep "$real" "not a link created by this installer"
    elif [ -f "$real" ] && uninstall_same_file "$ref" "$real"; then
        uninstall_remove "$real"
    else
        uninstall_keep "$real" "differs from what this installer writes"
    fi
}

# ~/.agents/skills is shared by several tools: keep the link while another one uses it.
uninstall_agents_skill() {
    local name source dir user
    name="$(basename "$1")"
    source="$(readlink "$UNINSTALL_REF/$1")"
    for dir in $UNINSTALL_AGENTS_USERS; do
        case "$dir" in
            */prompts) user="$HOME/$dir/$name.md" ;;
            *) user="$HOME/$dir/$name" ;;
        esac
        if uninstall_gone "$user" || [ ! -L "$user" ]; then continue; fi
        if [ "$user" -ef "$source" ] || [ "$user" -ef "$source/SKILL.md" ]; then
            if ! uninstall_gone "$HOME/$1"; then
                uninstall_keep "$HOME/$1" "still used by ~/$dir"
            fi
            return 0
        fi
    done
    uninstall_path "$1"
}

# True when a folder holds no files or links, other than $2 (optional) and .DS_Store.
uninstall_dir_clear() {
    local entry
    while IFS= read -r entry; do
        if [ "$entry" != "${2:-}" ] && ! uninstall_gone "$entry"; then return 1; fi
    done < <(find "$1" ! -type d ! -name .DS_Store)
}

run_uninstall() {
    local spec config script rel dir link item files empty=()
    UNINSTALL_WORK="$(mktemp -d "${TMPDIR:-/tmp}/ai-kit-uninstall.XXXXXX")"
    trap 'rm -rf "$UNINSTALL_WORK"' EXIT
    UNINSTALL_REF="$UNINSTALL_WORK/home"
    UNINSTALL_PLAN="${AI_KIT_UNINSTALL_PLAN:-$UNINSTALL_WORK/plan}"
    UNINSTALL_PROTECTED=""
    files="$UNINSTALL_WORK/files"
    mkdir "$UNINSTALL_REF"
    touch "$UNINSTALL_PLAN"

    echo "==> Uninstalling $UNINSTALL_NAME (target: $TARGET$(if $DRY_RUN; then echo ', dry run'; fi))"
    if ! env -u XDG_CONFIG_HOME HOME="$UNINSTALL_REF" bash "$UNINSTALL_SELF" --target "$TARGET" \
        </dev/null >"$UNINSTALL_WORK/log" 2>&1; then
        echo "ERROR: could not work out what $UNINSTALL_NAME installs. Nothing was removed." >&2
        tail -n 20 "$UNINSTALL_WORK/log" >&2
        exit 1
    fi
    (cd "$UNINSTALL_REF" && find . \( -type f -o -type l \) | sed 's|^\./||' | LC_ALL=C sort) > "$files"

    # Hook entries go first, so a config never points at a script that is already gone.
    for spec in ${UNINSTALL_HOOKS[@]+"${UNINSTALL_HOOKS[@]}"}; do
        config="${spec%%|*}"
        script="${spec#*|}"
        if [ ! -f "$UNINSTALL_REF/$config" ] || ! grep -qF -- "$script" "$HOME/$config" 2>/dev/null; then
            continue
        fi
        if ! uninstall_edit_json "$HOME/$config" "the $(basename "$script") hook" "$script" "$UNINSTALL_HOOK_FILTER"; then
            UNINSTALL_PROTECTED="$UNINSTALL_PROTECTED$script"$'\n'
        fi
    done

    while IFS= read -r rel; do
        case "$rel" in
            .claude/settings.json|.cursor/hooks.json|.cursor/sandbox.json) ;; # shared configs
            .agents/skills/*|.gemini/config/plugins/*/plugin.json) ;;         # handled below
            *) uninstall_path "$rel" ;;
        esac
    done < "$files"

    while IFS= read -r rel; do
        uninstall_agents_skill "$rel"
    done < <(grep '^\.agents/skills/' "$files" || true)

    # Dangling links into this folder: skills or commands renamed or deleted since the install.
    while IFS= read -r dir; do
        for link in "$HOME/$dir"/*; do
            if [ -L "$link" ] && [ ! -e "$link" ] && [[ "$(readlink "$link")" == "$UNINSTALL_ROOT/"* ]] \
                && ! uninstall_gone "$link"; then
                uninstall_remove "$link"
            fi
        done
    done < <(cd "$UNINSTALL_REF" && find . -type l -exec dirname {} \; | sed 's|^\./||' | sort -u)

    if declare -F uninstall_extra >/dev/null; then uninstall_extra; fi

    # A plugin manifest can be shared (rules + skills): remove it with the last plugin file.
    while IFS= read -r rel; do
        if uninstall_gone "$HOME/$rel"; then continue; fi
        if uninstall_dir_clear "$(dirname "$HOME/$rel")" "$HOME/$rel"; then
            uninstall_path "$rel"
        else
            uninstall_keep "$HOME/$rel" "other files in this plugin still need it"
        fi
    done < <(grep '^\.gemini/config/plugins/.*/plugin\.json$' "$files" || true)

    while IFS= read -r dir; do
        if [ -d "$HOME/$dir" ] && uninstall_dir_clear "$HOME/$dir"; then empty+=("$HOME/$dir"); fi
    done < <(sed -n -E 's#^(\.gemini/config/plugins/[^/]+|\.gemini/plugins/[^/]+|\.gemini/gemini-app-uploads|\.claude-desktop-uploads)/.*#\1#p' "$files" | sort -u)

    if [ ${#empty[@]} -gt 0 ]; then
        echo "    Empty kit folders left in place (safe to delete by hand):"
        for item in "${empty[@]}"; do echo "      $item"; done
    fi
    if [ ${#UNINSTALL_BACKUPS[@]} -gt 0 ]; then
        echo "    Backups from earlier installs (not restored; move one back if you want it):"
        for item in "${UNINSTALL_BACKUPS[@]}"; do echo "      $item"; done
    fi
    if $DRY_RUN; then
        echo "==> Dry run: $UNINSTALL_REMOVED to remove, $UNINSTALL_KEPT to keep. Nothing was changed."
    else
        echo "==> $UNINSTALL_NAME: $UNINSTALL_REMOVED removed, $UNINSTALL_KEPT kept."
    fi
    if [ "$UNINSTALL_KEPT" -gt 0 ]; then
        echo "    For files kept as \"differs\": delete them by hand, or re-run the installer (it replaces them) and uninstall again."
    fi
}

if $UNINSTALL; then
    run_uninstall
    exit 0
fi
# <<< uninstall helpers <<<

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

echo "==> Installing grammar-check (target: $TARGET)"
IFS=',' read -ra _targets <<< "$TARGET"
for item in "${_targets[@]}"; do
    case "$item" in
        cursor|all) ;;
        *) echo "    not applicable: $item (grammar-check is a Cursor prompt-submit hook; $item has no hook. English correction comes from rules/RULES.md)" ;;
    esac
done

if has_target cursor; then
    install_cursor
    echo ""
    echo "==> Done. Restart Cursor to apply."
    if [ -f "$HOME/.cursor/grammar-check.disabled" ]; then
        echo "Note: grammar-check is currently DISABLED (state kept). Enable with the prompt: grammar-check --enable"
    fi
    echo "Toggle from the Cursor prompt box: grammar-check --disable | --enable | --status"
    echo "Env override (launch Cursor from a terminal): export GRAMMAR_CHECK_DISABLED=1"
else
    echo "==> Nothing installed: no Cursor target selected."
fi
