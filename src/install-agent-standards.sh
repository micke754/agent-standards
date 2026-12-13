#!/usr/bin/env bash
# Bash counterpart of Install-AgentStandards.ps1. Both installers write the same files and the same
# .agent-standards/state.json, so either one can run after the other. Change them together;
# tests/Install-AgentStandards.Parity.Tests.ps1 runs both on the same scenarios and compares the results.
# macOS ships bash 3.2, so this script avoids associative arrays and other bash 4 features.
set -eo pipefail
export LC_ALL=C

usage() {
    cat <<'EOF'
Usage: src/install-agent-standards.sh [options]

  --harness LIST          codex, copilot, claude, pi or all, comma-separated. Default: codex.
  --home-root DIR         Install into DIR instead of your home. Ignores the harness environment variables.
  --profile NAME          Append src/profiles/NAME.md to every instructions file.
  --adoption-file FILE    JSON inventory of existing files to adopt on the first install.
  --shared-instructions   Write ~/.agents/AGENTS.md instead of one instructions file per harness.
  --apply                 Write the planned changes. Without it, the run is a dry run.
  -h, --help              Show this help.

The options match the PowerShell installer's -Harness, -HomeRoot, -Profile, -AdoptionFile,
-SharedInstructions and -Apply. Requires jq.
EOF
}

die() {
    printf '%s\n' "$1" >&2
    exit 1
}

# --- Options ---------------------------------------------------------------
harness_option=codex
home_root=''
profile_name=''
adoption_file=''
shared_instructions=0
apply=0
while [ $# -gt 0 ]; do
    case $1 in
        --harness | --home-root | --profile | --adoption-file)
            if [ $# -lt 2 ]; then die "$1 needs a value."; fi
            case $1 in
                --harness) harness_option=$2 ;;
                --home-root) home_root=$2 ;;
                --profile) profile_name=$2 ;;
                --adoption-file) adoption_file=$2 ;;
            esac
            shift 2
            ;;
        --harness=*) harness_option=${1#*=}; shift ;;
        --home-root=*) home_root=${1#*=}; shift ;;
        --profile=*) profile_name=${1#*=}; shift ;;
        --adoption-file=*) adoption_file=${1#*=}; shift ;;
        --shared-instructions) shared_instructions=1; shift ;;
        --apply) apply=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) die "Unknown option '$1'. Run with --help for usage." ;;
    esac
done

is_windows=0
case $(uname -s) in
    MINGW* | MSYS* | CYGWIN*) is_windows=1 ;;
esac

if ! command -v jq >/dev/null 2>&1; then
    die "jq is required to read installer state. Install it, for example with 'brew install jq', 'sudo apt-get install jq' or 'winget install jqlang.jq', then retry."
fi
if command -v sha256sum >/dev/null 2>&1; then
    sha_command=(sha256sum)
elif command -v shasum >/dev/null 2>&1; then
    sha_command=(shasum -a 256)
else
    die 'sha256sum or shasum is required.'
fi

# --- Helpers ---------------------------------------------------------------
# Helpers return values in REPLY or HASHES instead of printing them, so callers avoid a subshell per call and die() exits the script.

to_lower() {
    REPLY=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
}

# Paths compare case-insensitively, as in the PowerShell installer. nocasematch avoids a subshell per comparison.
equals_ignore_case() {
    local result=1
    shopt -s nocasematch
    if [[ $1 == "$2" ]]; then result=0; fi
    shopt -u nocasematch
    return $result
}

starts_with_ignore_case() {
    local result=1
    shopt -s nocasematch
    if [[ $1 == "$2"* ]]; then result=0; fi
    shopt -u nocasematch
    return $result
}

# Sets REPLY to an absolute path without ., .. or repeated separators. Like [IO.Path]::GetFullPath, it does not resolve links.
to_full_path() {
    local path=$1 segment result=''
    if [ "$is_windows" = 1 ]; then
        case $path in
            [A-Za-z]:* | *\\*) path=$(cygpath -u "$path") ;;
        esac
    fi
    case $path in
        /*) ;;
        *) path="$PWD/$path" ;;
    esac
    local -a segments kept
    local IFS=/
    set -f
    segments=($path)
    set +f
    kept=()
    for segment in "${segments[@]}"; do
        case $segment in
            '' | .) ;;
            ..) if [ ${#kept[@]} -gt 0 ]; then unset "kept[$((${#kept[@]} - 1))]"; fi ;;
            *) kept[${#kept[@]}]=$segment ;;
        esac
    done
    for segment in "${kept[@]}"; do result="$result/$segment"; done
    REPLY=${result:-/}
}

parent_path() {
    REPLY=${1%/*}
    if [ -z "$REPLY" ]; then REPLY=/; fi
}

# Sets REPLY to $1 without leading or trailing whitespace.
trim() {
    local text=$1
    text=${text#"${text%%[![:space:]]*}"}
    text=${text%"${text##*[![:space:]]}"}
    REPLY=$text
}

# Sets HASHES to the lowercase SHA-256 of each file, in argument order.
hash_files() {
    HASHES=()
    if [ $# -eq 0 ]; then return 0; fi
    local line
    while IFS= read -r line; do
        # sha256sum prefixes a line with a backslash when it escapes the file name; the hash follows.
        line=${line#\\}
        HASHES[${#HASHES[@]}]=${line:0:64}
    done < <("${sha_command[@]}" "$@")
    if [ ${#HASHES[@]} -ne $# ]; then die 'Could not hash every file.'; fi
}

assert_plain_path() {
    # Refuse links and non-folder parents from $1 up to, but not including, $2. Links above a managed folder,
    # such as macOS /var or a symlinked home, cannot redirect writes inside it, so they are allowed.
    local candidate stop leaf
    to_full_path "$1"
    candidate=$REPLY
    to_full_path "$2"
    stop=$REPLY
    if [ "$stop" = / ]; then stop=''; fi
    if ! starts_with_ignore_case "$candidate" "$stop/"; then
        die "Path is outside '${stop:-/}': $candidate"
    fi
    leaf=$candidate
    while [ ${#candidate} -gt ${#stop} ]; do
        if [ -L "$candidate" ]; then
            die "Refusing reparse point: $candidate"
        fi
        if [ "$candidate" != "$leaf" ] && [ -e "$candidate" ] && [ ! -d "$candidate" ]; then
            die "Parent is not a directory: $candidate"
        fi
        candidate=${candidate%/*}
    done
}

assert_no_overlap() {
    local root=$1
    if equals_ignore_case "$root" "$source_root" || starts_with_ignore_case "$root" "$source_root/" ||
        starts_with_ignore_case "$source_root" "$root/"; then
        die "Source and target directories must not overlap: $root"
    fi
}

# Returns success if newline-delimited $1 contains the line $2.
list_contains() {
    case "$1" in *"
$2
"*) return 0 ;; esac
    return 1
}

remove_empty_skill_folders() {
    # Walk up from a removed file and delete folders left empty, stopping at the skills root. Folders holding anything else stay.
    local skills_root="$1/skills" current=$2
    while :; do
        case $current in "$skills_root"/*) ;; *) return 0 ;; esac
        if [ ! -d "$current" ] || [ -n "$(ls -A "$current")" ]; then return 0; fi
        rmdir "$current"
        current=${current%/*}
    done
}

json_string() {
    local text=${1//\\/\\\\}
    text=${text//\"/\\\"}
    REPLY="\"$text\""
}

# Reads a JSON file with a jq filter that emits tab-separated rows, or refuses with the PowerShell installer's message.
read_json_rows() {
    local path=$1 filter=$2 error_file="$work_dir/jq-error"
    if ! JSON_ROWS=$(jq -r "$filter" <"$path" 2>"$error_file" | tr -d '\r'); then
        die "Invalid inventory '$path': $(tr -d '\r' <"$error_file")"
    fi
}

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source_root=${script_dir%/*}
portable_root="$script_dir/portable"
work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT
nl='
'

if [ -n "$home_root" ]; then
    to_full_path "$home_root"
    home_root=$REPLY
fi
if [ -n "$adoption_file" ]; then
    to_full_path "$adoption_file"
    adoption_file=$REPLY
fi

# Where each harness looks. Codex, Copilot and Pi read skills from ~/.agents/skills; Claude Code reads only its own folder, so it gets a copy.
harness_names=(codex copilot claude pi)
harness_env_vars=(CODEX_HOME COPILOT_HOME CLAUDE_CONFIG_DIR PI_CODING_AGENT_DIR)
harness_defaults=(.codex .copilot .claude .pi/agent)
harness_instructions=(AGENTS.md copilot-instructions.md CLAUDE.md AGENTS.md)
harness_instructions_lower=(agents.md copilot-instructions.md claude.md agents.md)
harness_copy_skills=(0 0 1 0)

to_lower "$harness_option"
requested_harnesses="$nl${REPLY//,/$nl}$nl"
old_ifs=$IFS
IFS=,
for requested in $harness_option; do
    to_lower "$requested"
    case $REPLY in
        codex | copilot | claude | pi | all) ;;
        *) IFS=$old_ifs; die "Unknown harness '$requested'. Use codex, copilot, claude, pi or all." ;;
    esac
done
IFS=$old_ifs
selected_harnesses=()
for index in 0 1 2 3; do
    if list_contains "$requested_harnesses" all || list_contains "$requested_harnesses" "${harness_names[$index]}"; then
        selected_harnesses[${#selected_harnesses[@]}]=$index
    fi
done

# Version 1 installs predate ~/.agents and kept skills under ~/.codex or ~/.copilot. Their baselines must still list these paths.
legacy_codex_paths='AGENTS.md
skills/domain-modeling/SKILL.md
skills/grill-with-docs/SKILL.md
skills/grill-with-docs/agents/openai.yaml
skills/grilling/SKILL.md
skills/review-readiness/SKILL.md
skills/review-readiness/agents/openai.yaml
skills/wayfinder/SKILL.md
skills/wayfinder/agents/openai.yaml'
legacy_copilot_paths='copilot-instructions.md'

# --- Catalog ---------------------------------------------------------------
# skills/<category>/<skill>/<file> installs flat to skills/<skill>/<file>. Categories organize source only.
skills_source="$portable_root/skills"
catalog=$(cd "$skills_source" && find . \( -type f -o -type l \) | sed 's|^\./|skills/|' | sort)
to_lower "$catalog"
catalog_lower=$REPLY

skill_paths=()        # Installed path, such as skills/tdd/SKILL.md.
skill_paths_lower=()
skill_sources=()      # Absolute source file.
skill_names=()        # One entry per skill, with the category it was first found in.
skill_names_lower=()
skill_categories=()
skill_paths_lower_list=$nl
license_pattern='^skills/[^/]+-LICENSE$'
skill_pattern='^skills/([^/]+)/([^/]+)/(.+)$'
while IFS= read -r source_path && IFS= read -r source_path_lower <&3; do
    if [ -z "$source_path" ]; then continue; fi
    if [[ $source_path =~ $license_pattern ]]; then
        installed_path=$source_path
        installed_path_lower=$source_path_lower
    else
        if ! [[ $source_path =~ $skill_pattern ]]; then
            die "Catalog file is outside a skills/<category>/<skill>/ folder: $source_path"
        fi
        category=${BASH_REMATCH[1]}
        skill=${BASH_REMATCH[2]}
        installed_path="skills/$skill/${BASH_REMATCH[3]}"
        [[ $source_path_lower =~ $skill_pattern ]]
        skill_lower=${BASH_REMATCH[2]}
        installed_path_lower="skills/$skill_lower/${BASH_REMATCH[3]}"
        known=-1
        index=0
        while [ $index -lt ${#skill_names_lower[@]} ]; do
            if [ "${skill_names_lower[$index]}" = "$skill_lower" ]; then known=$index; break; fi
            index=$((index + 1))
        done
        if [ $known -lt 0 ]; then
            skill_names[${#skill_names[@]}]=$skill
            skill_names_lower[${#skill_names_lower[@]}]=$skill_lower
            skill_categories[${#skill_categories[@]}]=$category
        elif [ "${skill_categories[$known]}" != "$category" ]; then
            die "Skill '$skill' exists in both '${skill_categories[$known]}' and '$category'; skill names must be unique."
        fi
    fi
    skill_paths[${#skill_paths[@]}]=$installed_path
    skill_paths_lower[${#skill_paths_lower[@]}]=$installed_path_lower
    skill_sources[${#skill_sources[@]}]="$portable_root/$source_path"
    skill_paths_lower_list="$skill_paths_lower_list$installed_path_lower$nl"
done <<<"$catalog" 3<<<"$catalog_lower"

# Sets REPLY to the source file for installed path $1, or to nothing.
skill_source_for() {
    local index=0
    REPLY=''
    while [ $index -lt ${#skill_paths[@]} ]; do
        if [ "${skill_paths[$index]}" = "$1" ]; then REPLY=${skill_sources[$index]}; return 0; fi
        index=$((index + 1))
    done
}

openai_sources=()
skill_md_sources=()
index=0
while [ $index -lt ${#skill_names[@]} ]; do
    if ! list_contains "$skill_paths_lower_list" "skills/${skill_names_lower[$index]}/skill.md"; then
        die "Skill folder '${skill_categories[$index]}/${skill_names[$index]}' has no SKILL.md."
    fi
    skill_source_for "skills/${skill_names[$index]}/agents/openai.yaml"
    if [ -n "$REPLY" ]; then openai_sources[${#openai_sources[@]}]=$REPLY; fi
    skill_source_for "skills/${skill_names[$index]}/SKILL.md"
    skill_md_sources[${#skill_md_sources[@]}]=$REPLY
    index=$((index + 1))
done

# Codex reads invocation policy from agents/openai.yaml; the other harnesses read SKILL.md frontmatter. They must agree.
codex_manual=''
if [ ${#openai_sources[@]} -gt 0 ]; then
    codex_manual=$(grep -liE 'allow_implicit_invocation:[[:space:]]*false' "${openai_sources[@]}" || true)
fi
other_manual=''
if [ ${#skill_md_sources[@]} -gt 0 ]; then
    other_manual=$(awk '
        FNR == 1 { frontmatter = ($0 ~ /^---\r?$/); manual = 0; next }
        frontmatter && FNR >= 3 && /^---/ { frontmatter = 0; if (manual) print FILENAME; next }
        frontmatter && tolower($0) ~ /^disable-model-invocation:[ \t\r]*true[ \t\r]*$/ { manual = 1 }
    ' "${skill_md_sources[@]}")
fi
codex_manual="$nl$codex_manual$nl"
other_manual="$nl$other_manual$nl"
index=0
while [ $index -lt ${#skill_names[@]} ]; do
    skill=${skill_names[$index]}
    skill_source_for "skills/$skill/agents/openai.yaml"
    codex_is_manual=0
    if [ -n "$REPLY" ] && list_contains "$codex_manual" "$REPLY"; then codex_is_manual=1; fi
    skill_source_for "skills/$skill/SKILL.md"
    other_is_manual=0
    if list_contains "$other_manual" "$REPLY"; then other_is_manual=1; fi
    if [ $codex_is_manual != $other_is_manual ]; then
        die "Skill '$skill' invocation policy differs: agents/openai.yaml allow_implicit_invocation: false requires SKILL.md disable-model-invocation: true, and the reverse."
    fi
    index=$((index + 1))
done

# --- Instructions ----------------------------------------------------------
# A profile adds versioned machine-specific rules, such as a work machine's tool restrictions, to every instructions file.
profile_text=''
if [ -n "$profile_name" ]; then
    profiles_root="$script_dir/profiles"
    available=''
    if [ -d "$profiles_root" ]; then
        available=$(cd "$profiles_root" && for file in *.md; do if [ -f "$file" ]; then printf '%s\n' "${file%.md}"; fi; done | sort)
    fi
    profile_pattern='^[a-z0-9-]+$'
    if ! [[ $profile_name =~ $profile_pattern ]] || ! list_contains "$nl$available$nl" "$profile_name"; then
        if [ -n "$available" ]; then
            available_list=${available//$nl/, }
        else
            available_list=none
        fi
        die "Unknown profile '$profile_name'. Available: $available_list."
    fi
    profile_path="$profiles_root/$profile_name.md"
    assert_plain_path "$profile_path" "$source_root"
    trim "$(cat "$profile_path")"
    profile_text=$REPLY
    if [ -z "$profile_text" ]; then
        die "Profile '$profile_name' must not be empty."
    fi
fi

# The writing rules come from the unslop skill, so /unslop and the always-on rules cannot drift apart.
skill_source_for 'skills/unslop/SKILL.md'
unslop_source=$REPLY
if [ -z "$unslop_source" ]; then
    die 'The catalog must contain skills/<category>/unslop/SKILL.md; installed instructions include its rules.'
fi
unslop_body=$(awk '
    NR == 1 && /^---\r?$/ { frontmatter = 1; held = $0 "\n"; next }
    frontmatter == 1 && NR >= 3 && /^---\r?$/ { frontmatter = 2; held = ""; next }
    frontmatter == 1 { held = held $0 "\n"; next }
    { print }
    END { if (frontmatter == 1) printf "%s", held }
' "$unslop_source")
trim "$unslop_body"
unslop_body=$(printf '%s' "$REPLY" | sed 's/^#/###/')
writing_rules="## Writing rules

Apply the unslop rules below to all prose you write: replies, documents, comments, commit message bodies and pull request text. The Communication section's exceptions take precedence. The \`unslop\` skill holds the same rules for rewriting a specific text.

$unslop_body"

# Instructions = shared standards, the writing rules, then the selected profile.
trim "$(cat "$portable_root/AGENTS.md")"
instructions=$REPLY
trim "$writing_rules"
instructions="$instructions

$REPLY"
if [ -n "$profile_text" ]; then
    instructions="$instructions

$profile_text"
fi
instructions_file="$work_dir/instructions.md"
printf '%s\n' "$instructions" >"$instructions_file"

# Source files must not be links inside this checkout.
for source_path in "${skill_sources[@]}"; do
    assert_plain_path "$source_path" "$source_root"
done
hash_files "$instructions_file" "${skill_sources[@]}"
instructions_hash=${HASHES[0]}
skill_hashes=("${HASHES[@]:1}")

# --- Targets ---------------------------------------------------------------
if [ -n "$home_root" ]; then
    user_home=$home_root
elif [ "$is_windows" = 1 ] && [ -n "$USERPROFILE" ]; then
    to_full_path "$USERPROFILE"
    user_home=$REPLY
else
    to_full_path "${HOME:?HOME is not set}"
    user_home=$REPLY
fi

target_names=()
target_roots=()
target_profiles=()       # Empty means null in state.
target_instructions=()   # Instructions file name, used to recognize it in state after a switch to shared mode.
target_instructions_lower=()
target_has_instructions=()
target_has_skills=()
target_paths_lower_lists=()

add_target() {
    local name=$1 root=$2 profile=$3 instructions_name=$4 instructions_lower=$5 has_instructions=$6 has_skills=$7 list=$nl
    if [ "$has_instructions" = 1 ]; then list="$nl$instructions_lower$nl"; fi
    if [ "$has_skills" = 1 ]; then list="$list${skill_paths_lower_list#$nl}"; fi
    target_names[${#target_names[@]}]=$name
    target_roots[${#target_roots[@]}]=$root
    target_profiles[${#target_profiles[@]}]=$profile
    target_instructions[${#target_instructions[@]}]=$instructions_name
    target_instructions_lower[${#target_instructions_lower[@]}]=$instructions_lower
    target_has_instructions[${#target_has_instructions[@]}]=$has_instructions
    target_has_skills[${#target_has_skills[@]}]=$has_skills
    target_paths_lower_lists[${#target_paths_lower_lists[@]}]=$list
}

# Shared mode suits machines such as Omarchy that link every harness's instructions file to ~/.agents/AGENTS.md.
to_full_path "$user_home/.agents"
if [ $shared_instructions = 1 ]; then
    add_target agents "$REPLY" "$profile_name" AGENTS.md agents.md 1 1
else
    add_target agents "$REPLY" '' AGENTS.md agents.md 0 1
fi
for index in "${selected_harnesses[@]}"; do
    name=${harness_names[$index]}
    env_var=${harness_env_vars[$index]}
    # Harness environment variables apply only to real installs; --home-root keeps test runs inside their temporary home.
    root=''
    if [ -z "$home_root" ]; then root=${!env_var}; fi
    if [ -z "$root" ]; then root="$user_home/${harness_defaults[$index]}"; fi
    to_full_path "$root"
    root=$REPLY
    instructions_name=${harness_instructions[$index]}
    has_instructions=0
    if [ $shared_instructions = 0 ]; then
        if [ -L "$root/$instructions_name" ]; then
            die "$root/$instructions_name is a link, probably to a shared instructions file such as Omarchy's ~/.agents/AGENTS.md. Install with --shared-instructions to write that file instead."
        fi
        has_instructions=1
    fi
    has_skills=${harness_copy_skills[$index]}
    # A harness with nothing to install and no earlier install is left untouched, so shared mode creates no empty state.
    if [ $has_instructions = 0 ] && [ "$has_skills" = 0 ] && [ ! -e "$root/.agent-standards/state.json" ]; then continue; fi
    target_profile=$profile_name
    if [ $shared_instructions = 1 ]; then target_profile=''; fi
    add_target "$name" "$root" "$target_profile" "$instructions_name" "${harness_instructions_lower[$index]}" "$has_instructions" "$has_skills"
done

target=0
while [ $target -lt ${#target_names[@]} ]; do
    root=${target_roots[$target]}
    other=0
    while [ $other -lt $target ]; do
        if equals_ignore_case "${target_roots[$other]}" "$root"; then
            die "Targets '${target_names[$other]}' and '${target_names[$target]}' resolve to the same folder: $root"
        fi
        other=$((other + 1))
    done
    assert_no_overlap "$root"
    parent_path "$root"
    assert_plain_path "$root" "$REPLY"
    if [ -e "$root" ] && [ ! -d "$root" ]; then
        die "Target is not a directory: $root"
    fi
    target=$((target + 1))
done

# Sets REPLY to the index of target $1, or to -1.
target_index() {
    local index=0
    REPLY=-1
    while [ $index -lt ${#target_names[@]} ]; do
        if [ "${target_names[$index]}" = "$1" ]; then REPLY=$index; return 0; fi
        index=$((index + 1))
    done
}

# --- Adoption --------------------------------------------------------------
# Hash rows are "ok", path, lowercase path and lowercase SHA-256, or "bad" when the entry lacks a usable path or hash.
hash_entry_row='if type == "object" and (.path | type) == "string" and (.path | length) > 0 and (.sha256 | type) == "string" and (.sha256 | test("^[a-fA-F0-9]{64}$"))
    then ["ok", .path, (.path | ascii_downcase), (.sha256 | ascii_downcase)] else ["bad"] end'
adoption_keys=$nl    # Lines of target|lowercase path.
adoption_hashes=()
adoption_key_list=()
if [ -n "$adoption_file" ]; then
    parent_path "$adoption_file"
    assert_plain_path "$adoption_file" "$REPLY"
    if [ ! -f "$adoption_file" ]; then die "Invalid inventory '$adoption_file': file not found."; fi
    read_json_rows "$adoption_file" "if type == \"object\" and (.files | type) == \"array\" then .files[] | (if type == \"object\" and (.target | type) == \"string\" and (.target | length) > 0 then .target else \"-\" end) as \$target | ([\$target] + ($hash_entry_row)) | @tsv else error(\"expected an object with a files array\") end"
    invalid_adoption="Invalid inventory '$adoption_file': each entry needs a selected target, one of its managed paths and a SHA-256 value."
    while IFS=$'\t' read -r entry_target status entry_path entry_path_lower entry_hash; do
        if [ -z "$entry_target" ]; then continue; fi
        if [ "$status" != ok ]; then die "$invalid_adoption"; fi
        target_index "$entry_target"
        if [ "$REPLY" -lt 0 ] || ! list_contains "${target_paths_lower_lists[$REPLY]}" "$entry_path_lower" ||
            list_contains "$adoption_keys" "$entry_target|$entry_path_lower"; then
            die "$invalid_adoption"
        fi
        adoption_keys="$adoption_keys$entry_target|$entry_path_lower$nl"
        adoption_key_list[${#adoption_key_list[@]}]="$entry_target|$entry_path_lower"
        adoption_hashes[${#adoption_hashes[@]}]=$entry_hash
    done <<<"$JSON_ROWS"
fi

# Sets REPLY to the adopted hash for key $1, or to nothing.
adoption_hash_for() {
    local index=0
    REPLY=''
    while [ $index -lt ${#adoption_key_list[@]} ]; do
        if [ "${adoption_key_list[$index]}" = "$1" ]; then REPLY=${adoption_hashes[$index]}; return 0; fi
        index=$((index + 1))
    done
}

# --- Plan ------------------------------------------------------------------
# One row per planned file across every target.
entry_targets=()
entry_paths=()
entry_actions=()
entry_current=()       # Empty when the destination is absent.
entry_desired=()       # Empty for a removal.
entry_destinations=()
entry_sources=()
entry_backups=()
plan_state_paths=()
plan_state_files=()
plan_state_changed=()
backup_root="$user_home/.agent-standards-backup/$(date -u +%Y%m%dT%H%M%SZ)"

add_entry() {
    entry_targets[${#entry_targets[@]}]=$1
    entry_paths[${#entry_paths[@]}]=$2
    entry_actions[${#entry_actions[@]}]=$3
    entry_current[${#entry_current[@]}]=$4
    entry_desired[${#entry_desired[@]}]=$5
    entry_destinations[${#entry_destinations[@]}]=$6
    entry_sources[${#entry_sources[@]}]=$7
    entry_backups[${#entry_backups[@]}]=$8
}

plan_target() {
    local target=$1 name=${target_names[$1]} root=${target_roots[$1]} boundary state_path has_state=0 legacy_state=0
    local version state_target overlay_is_bool files_is_array status path path_lower hash index
    local -a baseline_paths=() baseline_paths_lower=() baseline_hashes=()
    local baseline_lower_list=$nl paths_lower_list=${target_paths_lower_lists[$1]}
    parent_path "$root"
    boundary=$REPLY
    state_path="$root/.agent-standards/state.json"
    assert_plain_path "$state_path" "$boundary"
    if [ -f "$state_path" ]; then has_state=1; fi
    if [ -e "$state_path" ] && [ $has_state = 0 ]; then die "State path is not a file: $state_path"; fi

    if [ $has_state = 1 ]; then
        read_json_rows "$state_path" "if type != \"object\" then error(\"expected an object\") else . end
            | ([\"header\", (if .version == 2 then \"2\" elif .version == 1 then \"1\" else \"0\" end),
                (if (.target | type) == \"string\" then \"target:\" + .target else \"-\" end),
                ((.overlayRequired | type) == \"boolean\" | tostring), ((.files | type) == \"array\" | tostring)] | @tsv),
              (if (.files | type) == \"array\" then .files[] | ($hash_entry_row) | @tsv else empty end)"
        local rows=$JSON_ROWS
        IFS=$'\t' read -r status version state_target overlay_is_bool files_is_array <<<"${rows%%$nl*}"
        rows=${rows#*$nl}
        if [ "$rows" = "$JSON_ROWS" ]; then rows=''; fi
        local unsupported="Unsupported or incomplete installer state at '$state_path'; restore the known baseline before continuing."
        local invalid="Invalid inventory '$state_path': expected unique managed paths and SHA-256 values."
        if [ "$version" = 2 ]; then
            if [ "$state_target" != "target:$name" ]; then
                die "State at '$state_path' belongs to another target; expected '$name'."
            fi
        elif [ "$version" = 1 ] && { [ "$name" = codex ] || [ "$name" = copilot ]; }; then
            local legacy_paths=$legacy_codex_paths state_paths=$nl
            if [ "$name" = copilot ]; then legacy_paths=$legacy_copilot_paths; fi
            while IFS=$'\t' read -r status path path_lower hash; do
                if [ "$status" = ok ]; then state_paths="$state_paths$path$nl"; fi
            done <<<"$rows"
            while IFS= read -r path; do
                if ! list_contains "$state_paths" "$path"; then die "$unsupported"; fi
            done <<<"$legacy_paths"
            if [ "$overlay_is_bool" != true ]; then die "$unsupported"; fi
            legacy_state=1
        else
            die "$unsupported"
        fi
        if [ "$files_is_array" != true ]; then die "$invalid"; fi
        local retirable_pattern='^skills(/[A-Za-z0-9._-]+)+$'
        while IFS=$'\t' read -r status path path_lower hash; do
            if [ -z "$status" ]; then continue; fi
            if [ "$status" != ok ]; then die "$invalid"; fi
            # State may also list files no longer managed here, so they can be removed: retired skill files, or an
            # instructions file left behind by a switch to --shared-instructions.
            local retirable=0
            if [[ $path =~ $retirable_pattern ]]; then
                case "/$path/" in */./* | */../*) ;; *) retirable=1 ;; esac
            fi
            if [ "$path" = "${target_instructions[$target]}" ]; then retirable=1; fi
            if { ! list_contains "$paths_lower_list" "$path_lower" && [ $retirable = 0 ]; } ||
                list_contains "$baseline_lower_list" "$path_lower"; then
                die "$invalid"
            fi
            baseline_paths[${#baseline_paths[@]}]=$path
            baseline_paths_lower[${#baseline_paths_lower[@]}]=$path_lower
            baseline_hashes[${#baseline_hashes[@]}]=$hash
            baseline_lower_list="$baseline_lower_list$path_lower$nl"
        done <<<"$rows"
        if [ -n "$adoption_file" ] && case $adoption_keys in *"$nl$name|"*) true ;; *) false ;; esac; then
            die "--adoption-file is only for initial adoption, never for overriding a baseline ($name)."
        fi
    fi

    # Desired files: the instructions file first, then skills, in catalog order.
    local -a paths=() paths_lower=() sources=() desired=() destinations=() exists=() existing=()
    if [ "${target_has_instructions[$target]}" = 1 ]; then
        paths+=("${target_instructions[$target]}")
        paths_lower+=("${target_instructions_lower[$target]}")
        sources+=("$instructions_file")
        desired+=("$instructions_hash")
    fi
    if [ "${target_has_skills[$target]}" = 1 ]; then
        paths+=("${skill_paths[@]}")
        paths_lower+=("${skill_paths_lower[@]}")
        sources+=("${skill_sources[@]}")
        desired+=("${skill_hashes[@]}")
    fi
    index=0
    while [ $index -lt ${#paths[@]} ]; do
        local destination="$root/${paths[$index]}"
        assert_plain_path "$destination" "$boundary"
        if [ -f "$destination" ]; then
            exists[$index]=1
            existing+=("$destination")
        elif [ -e "$destination" ]; then
            die "Managed destination is not a file: $destination"
        else
            exists[$index]=0
        fi
        destinations[$index]=$destination
        index=$((index + 1))
    done
    hash_files ${existing[@]+"${existing[@]}"}
    local existing_index=0 current action baseline_index adopted
    index=0
    while [ $index -lt ${#paths[@]} ]; do
        local destination=${destinations[$index]}
        current=''
        if [ "${exists[$index]}" = 1 ]; then
            current=${HASHES[$existing_index]}
            existing_index=$((existing_index + 1))
        fi
        baseline_index=-1
        local search=0
        while [ $search -lt ${#baseline_paths_lower[@]} ]; do
            if [ "${baseline_paths_lower[$search]}" = "${paths_lower[$index]}" ]; then baseline_index=$search; break; fi
            search=$((search + 1))
        done
        adoption_hash_for "$name|${paths_lower[$index]}"
        adopted=$REPLY
        if [ $baseline_index -ge 0 ]; then
            if [ "$current" != "${baseline_hashes[$baseline_index]}" ]; then
                die "Installed drift at '$destination'; no files changed. Compare with the baseline and reconcile explicitly at source."
            fi
        elif [ -n "$current" ]; then
            if [ $has_state = 1 ]; then
                die "Newly managed destination '$destination' already exists; no files changed. Preserve it outside the managed path and reconcile explicitly at source before retrying."
            fi
            if [ "$adopted" != "$current" ]; then
                die "Unowned installed file '$destination'; explicit reviewed SHA-256 adoption required. No files changed."
            fi
        elif [ -n "$adopted" ]; then
            die "Adoption expected an existing file at '$destination'; no files changed."
        fi
        if [ -z "$current" ]; then
            action=Create
        elif [ "$current" != "${desired[$index]}" ]; then
            action=Update
        else
            action=Unchanged
        fi
        if [ $has_state = 0 ] && [ -n "$current" ]; then action="AdoptAnd$action"; fi
        add_entry "$name" "${paths[$index]}" "$action" "$current" "${desired[$index]}" "$destination" "${sources[$index]}" ''
        index=$((index + 1))
    done

    # Owned files no longer managed here are removed: a deleted or renamed skill, or skills from a version 1 install that now live in ~/.agents.
    local retired_rows='' retired_path retired_hash
    index=0
    while [ $index -lt ${#baseline_paths[@]} ]; do
        if ! list_contains "$paths_lower_list" "${baseline_paths_lower[$index]}"; then
            retired_rows="$retired_rows${baseline_paths[$index]}	${baseline_hashes[$index]}$nl"
        fi
        index=$((index + 1))
    done
    if [ -n "$retired_rows" ]; then
        retired_rows=$(printf '%s' "$retired_rows" | sort)
        local -a retired_paths=() retired_baselines=() retired_existing=()
        while IFS=$'\t' read -r retired_path retired_hash; do
            local destination="$root/$retired_path"
            assert_plain_path "$destination" "$boundary"
            if [ -e "$destination" ] && [ ! -f "$destination" ]; then
                die "Retired destination is not a file: $destination"
            fi
            if [ -f "$destination" ]; then retired_existing+=("$destination"); fi
            retired_paths+=("$retired_path")
            retired_baselines+=("$retired_hash")
        done <<<"$retired_rows"
        hash_files ${retired_existing[@]+"${retired_existing[@]}"}
        existing_index=0
        index=0
        while [ $index -lt ${#retired_paths[@]} ]; do
            local destination="$root/${retired_paths[$index]}" backup=''
            current=''
            if [ -f "$destination" ]; then
                current=${HASHES[$existing_index]}
                existing_index=$((existing_index + 1))
            fi
            if [ -n "$current" ] && [ "$current" != "${retired_baselines[$index]}" ]; then
                # A version 1 skill copy is leaving for ~/.agents, so refusing would block the move forever. Keep the edit in a backup instead.
                if [ $legacy_state = 0 ]; then
                    die "Installed drift at retired '$destination'; no files changed. Preserve your edits outside the managed path, then delete the file before retrying."
                fi
                backup="$backup_root/$name/${retired_paths[$index]}"
                assert_plain_path "$backup" "$user_home"
                if [ -e "$backup" ] || [ -L "$backup" ]; then die "Backup destination already exists: $backup"; fi
            fi
            if [ -z "$current" ]; then
                action=AlreadyRemoved
            elif [ -n "$backup" ]; then
                action=BackupAndRemove
            else
                action=Remove
            fi
            add_entry "$name" "${retired_paths[$index]}" "$action" "$current" '' "$destination" '' "$backup"
            index=$((index + 1))
        done
    fi

    # Same bytes as the PowerShell installer's ConvertTo-Json: two-space indentation, CRLF line breaks on Windows, then a final LF.
    local eol=$nl state_file="$work_dir/state-$target.json" profile_json=null files_json='[]' entry
    if [ "$is_windows" = 1 ]; then eol=$'\r\n'; fi
    if [ -n "${target_profiles[$target]}" ]; then
        json_string "${target_profiles[$target]}"
        profile_json=$REPLY
    fi
    local first=1
    entry=0
    while [ $entry -lt ${#entry_targets[@]} ]; do
        if [ "${entry_targets[$entry]}" = "$name" ] && [ -n "${entry_desired[$entry]}" ]; then
            if [ $first = 1 ]; then files_json="[$eol"; first=0; else files_json="$files_json,$eol"; fi
            json_string "${entry_paths[$entry]}"
            files_json="$files_json    {$eol      \"path\": $REPLY,$eol      \"sha256\": \"${entry_desired[$entry]}\"$eol    }"
        fi
        entry=$((entry + 1))
    done
    if [ $first = 0 ]; then files_json="$files_json$eol  ]"; fi
    json_string "$name"
    printf '%s\n' "{$eol  \"version\": 2,$eol  \"target\": $REPLY,$eol  \"profile\": $profile_json,$eol  \"files\": $files_json$eol}" >"$state_file"
    plan_state_paths[$target]=$state_path
    plan_state_files[$target]=$state_file
    plan_state_changed[$target]=1
    if [ $has_state = 1 ] && cmp -s "$state_file" "$state_path"; then plan_state_changed[$target]=0; fi
}

# Plan every target before writing any, so a refusal anywhere leaves every target untouched.
target=0
while [ $target -lt ${#target_names[@]} ]; do
    plan_target $target
    target=$((target + 1))
done

# --- Apply -----------------------------------------------------------------
if [ $apply = 1 ]; then
    present=()
    entry=0
    while [ $entry -lt ${#entry_targets[@]} ]; do
        target_index "${entry_targets[$entry]}"
        parent_path "${target_roots[$REPLY]}"
        assert_plain_path "${entry_destinations[$entry]}" "$REPLY"
        if [ -f "${entry_destinations[$entry]}" ]; then present+=("${entry_destinations[$entry]}"); fi
        entry=$((entry + 1))
    done
    hash_files ${present[@]+"${present[@]}"}
    present_index=0
    entry=0
    while [ $entry -lt ${#entry_targets[@]} ]; do
        present_hash=''
        if [ -f "${entry_destinations[$entry]}" ]; then
            present_hash=${HASHES[$present_index]}
            present_index=$((present_index + 1))
        fi
        if [ "$present_hash" != "${entry_current[$entry]}" ]; then
            die "Destination changed during planning: ${entry_destinations[$entry]}. No files changed."
        fi
        entry=$((entry + 1))
    done
    target=0
    while [ $target -lt ${#target_names[@]} ]; do
        entry=0
        while [ $entry -lt ${#entry_targets[@]} ]; do
            if [ "${entry_targets[$entry]}" = "${target_names[$target]}" ]; then
                destination=${entry_destinations[$entry]}
                if [ -z "${entry_desired[$entry]}" ]; then
                    if [ -n "${entry_current[$entry]}" ]; then
                        backup=${entry_backups[$entry]}
                        if [ -n "$backup" ]; then
                            mkdir -p "${backup%/*}"
                            cp "$destination" "$backup"
                        fi
                        rm -f "$destination"
                        remove_empty_skill_folders "${target_roots[$target]}" "${destination%/*}"
                    fi
                elif [ "${entry_current[$entry]}" != "${entry_desired[$entry]}" ]; then
                    if [ ! -d "${destination%/*}" ]; then mkdir -p "${destination%/*}"; fi
                    cp "${entry_sources[$entry]}" "$destination"
                fi
            fi
            entry=$((entry + 1))
        done
        if [ "${plan_state_changed[$target]}" = 1 ]; then
            mkdir -p "${plan_state_paths[$target]%/*}"
            cp "${plan_state_files[$target]}" "${plan_state_paths[$target]}"
        fi
        target=$((target + 1))
    done
fi

# --- Report ----------------------------------------------------------------
printf 'Target\tPath\tAction\tCurrentHash\tDesiredHash\tBackup\n'
entry=0
while [ $entry -lt ${#entry_targets[@]} ]; do
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${entry_targets[$entry]}" "${entry_paths[$entry]}" "${entry_actions[$entry]}" \
        "${entry_current[$entry]:--}" "${entry_desired[$entry]:--}" "${entry_backups[$entry]:--}"
    entry=$((entry + 1))
done
mode=DryRun
if [ $apply = 1 ]; then mode=Applied; fi
harness_list=''
targets_list=''
state_changed=False
for index in "${selected_harnesses[@]}"; do harness_list="$harness_list${harness_list:+,}${harness_names[$index]}"; done
target=0
while [ $target -lt ${#target_names[@]} ]; do
    targets_list="$targets_list${targets_list:+; }${target_names[$target]}=${target_roots[$target]}"
    if [ "${plan_state_changed[$target]}" = 1 ]; then state_changed=True; fi
    target=$((target + 1))
done
printf '\nMode: %s\nHarnesses: %s\nTargets: %s\nStateChanged: %s\nProfile: %s\n' \
    "$mode" "$harness_list" "$targets_list" "$state_changed" "${profile_name:-None}"
