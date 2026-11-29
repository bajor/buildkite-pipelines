#!/usr/bin/env bash
# Fails when tracked source code contains a comment: a line, block, or
# documentation comment, a Python docstring, or a suppression such as
# `// swiftlint:disable` or `# noqa`. ast-grep parses each file with its
# tree-sitter grammar, so `//` inside a URL string or `#` inside a heredoc is
# not a comment. The rules are in lib/comments.yml.
#
# Reads each file as staged in the index, so a pre-commit hook checks what the
# commit will contain; in CI the index matches the checked-out commit.
# Allowed: a shebang with an absolute interpreter path that starts a file, and
# the `// swift-tools-version:` first line of a Swift package manifest. Files that the staged .gitattributes files mark linguist-vendored
# or linguist-generated are skipped. A file ast-grep cannot read fails.
set -euo pipefail

plugin_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/install-release.sh
source "$plugin_dir/lib/install-release.sh"
cd "$(git rev-parse --show-toplevel)"

readonly ast_grep_version="0.51.3"
readonly rules="$plugin_dir/lib/comments.yml"
readonly source_extension='\.(swift|ts|mts|cts|tsx|js|mjs|cjs|jsx|py|pyi|sh|bash|bats)$'
readonly swift_manifest='(^|/)Package(@swift-[0-9.]+)?\.swift$'
readonly swift_tools_line='^//[[:space:]]*swift-tools-version:[[:space:]]*[0-9]+(\.[0-9]+){0,2}[[:space:]]*$'
# Captures a shebang's interpreter after any directory and any
# `env [-options]`, for example `bash` in `#!/usr/bin/env -S bash -e`.
readonly shebang='^#![[:space:]]*([^[:space:]]*/)?(env([[:space:]]+-[^[:space:]]*)*[[:space:]]+([^[:space:]]*/)?)?([^[:space:]/]+)'
readonly absolute_shebang='^#![[:space:]]*/'
readonly coding_declaration='coding[:=]'
readonly skipped_file='^sg: entity\|file\|(.*): skipped=([[:alnum:]]+)$'
readonly file_summary='^sg: summary\|file: scannedFileCount=[0-9]+,skippedFileCount=([0-9]+)$'

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/comments.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd)"
readonly tree="$work_dir/tree" scripts="$work_dir/scripts" attributes="$work_dir/attributes"
readonly isolated="$work_dir/git" empty="$work_dir/empty" report="$work_dir/report"
readonly candidate_index="$work_dir/candidate-index"
readonly ast_grep_config="$work_dir/sgconfig.yml"
mkdir "$tree" "$scripts" "$attributes" "$empty"
: > "$report"
echo 'ruleDirs: []' > "$ast_grep_config"

fail() {
  echo "comments: $*" >&2
  exit 1
}

count_paths() {
  tr -cd '\0' < "$1" | wc -c | tr -d ' '
}

# Runs git with work tree $1 on $isolated, an empty repository that reads the
# checked repository's objects. Only files in $1 and the index in
# $GIT_INDEX_FILE give it attributes; info/attributes, attr.tree,
# GIT_ATTR_SOURCE, and the global and system attributes files cannot.
# GIT_COMMON_DIR would point it at the checked repository's config.
isolated_git() (
  local work_tree="$1"
  shift
  unset GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ATTR_SOURCE
  GIT_ATTR_NOSYSTEM=1 exec git -C "$work_tree" --git-dir="$isolated" --work-tree="$work_tree" \
    -c core.attributesFile=/dev/null -c attr.tree= "$@"
)

# Creates $isolated with the checked repository's object format, reading its
# objects through an alternate, so no object is copied.
create_isolated_repository() {
  local objects
  objects="$(cd "$(git rev-parse --git-path objects)" && pwd)"
  isolated_git "$empty" init -q --template= --object-format="$(git rev-parse --show-object-format)"
  mkdir -p "$isolated/objects/info"
  echo "$objects" > "$isolated/objects/info/alternates"
}

# Prints the object id of each NUL-separated index entry in file $1.
object_ids() {
  local entry meta
  while IFS= read -r -d '' entry; do
    meta="${entry%%$'\t'*}"
    meta="${meta#* }"
    echo "${meta%% *}"
  done < "$1"
}

# Writes the staged entries in file $1 to a new index file $2. It has no
# skip-worktree bits from a sparse checkout. Looking the blobs up in the
# checked repository first fetches any that a partial clone left out.
write_index() {
  object_ids "$1" | GIT_NO_REPLACE_OBJECTS=1 git cat-file --batch-check > /dev/null
  GIT_INDEX_FILE="$2" isolated_git "$empty" update-index -z --index-info < "$1"
}

# Checks out the NUL-separated paths in file $1 from index file $2 into
# directory prefix $3. When the index holds no .gitattributes entry, no
# attribute converts the staged bytes, because the work tree is empty.
check_out_index() {
  GIT_INDEX_FILE="$2" isolated_git "$empty" checkout-index -z --stdin --prefix="$3" < "$1"
}

# Prints the NUL-separated paths read from stdin whose staged .gitattributes
# do not set attribute $1. check-attr answers with path, name, value triples.
without_attribute() {
  local path value
  GIT_INDEX_FILE="$work_dir/no-index" isolated_git "$attributes" check-attr -z --stdin "$1" |
    while IFS= read -r -d '' path && IFS= read -r -d '' _ && IFS= read -r -d '' value; do
      [[ "$value" == set || "$value" == true ]] || printf '%s\0' "$path"
    done
}

# Writes to $1 the staged regular files that have a source extension or no
# extension at all, leaving out vendored and generated files, and indexes
# them in $candidate_index. Copies the staged .gitattributes files to
# $attributes.
select_files() {
  local entry meta path
  git ls-files --stage -z > "$work_dir/index"
  while IFS= read -r -d '' entry; do
    meta="${entry%%$'\t'*}"
    path="${entry#*$'\t'}"
    [[ "$meta" =~ ^100(644|755)\ [0-9a-f]+\ 0$ ]] || continue
    if [[ "${path##*/}" == .gitattributes ]]; then
      printf '%s\0' "$entry" >&3
      printf '%s\0' "$path" >&4
    elif [[ "$path" =~ $source_extension || "${path##*/}" != *.* ]]; then
      printf '%s\0' "$entry" >&5
      printf '%s\0' "$path"
    fi
  done < "$work_dir/index" > "$work_dir/candidates" 3> "$work_dir/attribute-entries" \
    4> "$work_dir/attribute-paths" 5> "$work_dir/candidate-entries"
  write_index "$work_dir/attribute-entries" "$work_dir/attribute-index"
  check_out_index "$work_dir/attribute-paths" "$work_dir/attribute-index" "$attributes/"
  write_index "$work_dir/candidate-entries" "$candidate_index"
  without_attribute linguist-vendored < "$work_dir/candidates" |
    without_attribute linguist-generated > "$1"
}

# Checks out the files listed in $1 from the index: files with a source
# extension into $tree, files without an extension into $scripts.
check_out() {
  local path
  while IFS= read -r -d '' path; do
    if [[ "$path" =~ $source_extension ]]; then
      printf '%s\0' "$path" >&3
    else
      printf '%s\0' "$path" >&4
    fi
  done < "$1" 3> "$work_dir/sources" 4> "$work_dir/extensionless"
  check_out_index "$work_dir/sources" "$candidate_index" "$tree/"
  check_out_index "$work_dir/extensionless" "$candidate_index" "$scripts/"
}

# Prints the extension whose grammar parses the interpreter of shebang line
# $1, or nothing when the check has no grammar for it.
interpreter_extension() {
  [[ "$1" =~ $shebang ]] || return 0
  case "${BASH_REMATCH[5]}" in
    sh | bash | dash) echo sh ;;
    python | python3 | python3.*) echo py ;;
    node) echo js ;;
  esac
}

# Renames each extensionless script in $scripts to the extension of its
# shebang's interpreter, so ast-grep picks the grammar, and records the
# path and extension pairs. Files without a shebang are not code and are
# dropped; a shebang without a grammar is reported.
type_scripts() {
  local path first extension
  : > "$work_dir/typed"
  while IFS= read -r -d '' path; do
    first=""
    IFS= read -r first < "$scripts/$path" || true
    extension="$(interpreter_extension "$first")"
    if [[ "$first" != '#!'* ]]; then
      rm "$scripts/$path"
    elif [[ -n "$extension" ]]; then
      [[ ! -e "$scripts/$path.$extension" ]] ||
        fail "cannot check $path as $path.$extension, a staged directory; rename one of them"
      mv "$scripts/$path" "$scripts/$path.$extension"
      printf '%s\0%s\0' "$path" "$extension" >> "$work_dir/typed"
    else
      echo "$path:1:1: error[unsupported-interpreter]: No grammar for this interpreter; use a supported file extension." >> "$report"
    fi
  done < "$work_dir/extensionless"
}

# Succeeds when line 1 of checked-out file $1 is a line the kernel or SwiftPM
# needs: a shebang with an absolute interpreter path, or the
# swift-tools-version line of a package manifest. A carriage return or a
# Unicode line or paragraph separator inside line 1 fails it, because a
# grammar would start a new line there that blanking line 1 would hide, and
# so does a Python coding declaration, which changes how the other lines
# decode.
allowed_first_line() {
  local first=""
  IFS= read -r first < "$1" || true
  first="${first%$'\r'}"
  [[ "$first" != *$'\r'* && "$first" != *$'\xe2\x80\xa8'* && "$first" != *$'\xe2\x80\xa9'* ]] || return 1
  [[ ! "$first" =~ $coding_declaration ]] || return 1
  [[ "$first" =~ $absolute_shebang || ("$1" =~ $swift_manifest && "$first" =~ $swift_tools_line) ]]
}

# Blanks line 1 of each checked-out file whose first line is allowed, so
# ast-grep does not report it; line numbers stay the same. The rules report
# any other shebang.
blank_allowed_first_lines() {
  local file
  find "$tree" "$scripts" -type f -print0 > "$work_dir/files"
  while IFS= read -r -d '' file; do
    if allowed_first_line "$file"; then
      { echo; tail -n +2 "$file"; } > "$work_dir/rewritten"
      mv "$work_dir/rewritten" "$file"
    fi
  done < "$work_dir/files"
}

# Downloads the pinned ast-grep into $work_dir and prints its path.
install_ast_grep() {
  local target expected_sha256
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) target="x86_64-unknown-linux-gnu" expected_sha256="22803eb0c5bf83164fb7fd76d4721d355ecf0c8466ef47342c1ec7d80897ca47" ;;
    Linux-aarch64) target="aarch64-unknown-linux-gnu" expected_sha256="5b44fd68e78744934b359b07badce347d4197ed50b341d50f1f99d056ecedb08" ;;
    Darwin-arm64) target="aarch64-apple-darwin" expected_sha256="7954eab1e2803d1485f263377be7f359db6d3915312b5d773cd575eb009330b1" ;;
    *) unsupported_platform comments ;;
  esac
  install_release_binary \
    "https://github.com/ast-grep/ast-grep/releases/download/${ast_grep_version}/app-${target}.zip" \
    "$expected_sha256" ast-grep "$work_dir"
}

# Reports each file that ast-grep's log $1 says it skipped, such as a file
# that is not UTF-8, showing path $2 when given. Fails when the log does not
# name every skipped file.
report_skipped() {
  local log="$1" shown="$2" line named=0 total=""
  while IFS= read -r line; do
    if [[ "$line" =~ $skipped_file ]]; then
      echo "${shown:-${BASH_REMATCH[1]}}:1:1: error[unreadable-file]: ast-grep skipped this file (${BASH_REMATCH[2]}), so its comments are unchecked." >> "$report"
      named=$((named + 1))
    elif [[ "$line" =~ $file_summary ]]; then
      total="${BASH_REMATCH[1]}"
    fi
  done < "$log"
  [[ -n "$total" ]] || fail "ast-grep did not report how many files it skipped"
  ((named == total)) || fail "ast-grep skipped $total files but named $named"
}

# Runs ast-grep on target $2 inside directory $1 and appends its diagnostics
# to the report, showing path $3 instead of the target when given.
scan() {
  local dir="$1" target="$2" shown="${3:-}" status=0 line
  (cd "$dir" && "$ast_grep" scan --config "$ast_grep_config" --rule "$rules" \
    --report-style short --color never --inspect entity \
    --no-ignore hidden --no-ignore dot --no-ignore exclude --no-ignore global \
    --no-ignore parent --no-ignore vcs -- "$target") > "$work_dir/diagnostics" 2> "$work_dir/log" || status=$?
  if ((status != 0)) && [[ ! -s "$work_dir/diagnostics" ]]; then
    grep -v '^sg: ' "$work_dir/log" >&2 || true
    fail "ast-grep exited with status $status"
  fi
  report_skipped "$work_dir/log" "$shown"
  while IFS= read -r line; do
    [[ -z "$shown" ]] || line="$shown:${line#"$target":}"
    echo "$line"
  done < "$work_dir/diagnostics" >> "$report"
}

create_isolated_repository
select_files "$work_dir/selected"
check_out "$work_dir/selected"
type_scripts
sources="$(count_paths "$work_dir/sources")"
checked=$((sources + $(count_paths "$work_dir/typed") / 2))
skipped=$(($(count_paths "$work_dir/candidates") - $(count_paths "$work_dir/selected")))

if ((checked > 0)); then
  blank_allowed_first_lines
  ast_grep="$(install_ast_grep)"
  ((sources == 0)) || scan "$tree" .
  while IFS= read -r -d '' path && IFS= read -r -d '' extension; do
    scan "$scripts" "$path.$extension" "$path"
  done < "$work_dir/typed"
fi

((skipped == 0)) || echo "Skipped $skipped files marked linguist-vendored or linguist-generated."
violations="$(wc -l < "$report" | tr -d ' ')"
if ((violations > 0)); then
  cat "$report"
  fail "$violations findings in $checked source files. State intent in names, types, tests, or Markdown instead of comments."
fi
echo "No comments in $checked source files."
