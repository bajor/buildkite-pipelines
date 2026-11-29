#!/usr/bin/env bash
# Fails when tracked source code contains a comment: a line, block, or
# documentation comment, a Python docstring, or a suppression such as
# `// swiftlint:disable` or `# noqa`. ast-grep parses each file with its
# tree-sitter grammar, so `//` inside a URL string or `#` inside a heredoc is
# not a comment. The rules are in lib/comments.yml.
#
# Reads each file as staged in the index, so a pre-commit hook checks what the
# commit will contain; in CI the index matches the checked-out commit.
# Allowed: a shebang that starts a file, and the `// swift-tools-version:`
# first line of a Swift package manifest. Files that .gitattributes marks
# linguist-vendored or linguist-generated are skipped.
set -euo pipefail

plugin_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/install-release.sh
source "$plugin_dir/lib/install-release.sh"

readonly ast_grep_version="0.51.3"
readonly rules="$plugin_dir/lib/comments.yml"
readonly source_extension='\.(swift|ts|mts|cts|tsx|js|mjs|cjs|jsx|py|pyi|sh|bash|bats)$'
readonly swift_manifest='(^|/)Package(@swift-[0-9.]+)?\.swift$'
readonly swift_tools_line='^//[[:space:]]*swift-tools-version:'
# Captures a shebang's interpreter after any directory and any
# `env [-options]`, for example `bash` in `#!/usr/bin/env -S bash -e`.
readonly shebang='^#![[:space:]]*([^[:space:]]*/)?(env([[:space:]]+-[^[:space:]]*)*[[:space:]]+([^[:space:]]*/)?)?([^[:space:]/]+)'

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/comments.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT
readonly tree="$work_dir/tree" scripts="$work_dir/scripts" report="$work_dir/report"
mkdir "$tree" "$scripts"
: > "$report"

fail() {
  echo "comments: $*" >&2
  exit 1
}

count_paths() {
  tr -cd '\0' < "$1" | wc -c | tr -d ' '
}

# Prints the NUL-separated paths read from stdin whose staged .gitattributes
# do not set attribute $1. check-attr answers with path, name, value triples.
without_attribute() {
  local path value
  git check-attr --cached -z --stdin "$1" |
    while IFS= read -r -d '' path && IFS= read -r -d '' _ && IFS= read -r -d '' value; do
      [[ "$value" == set || "$value" == true ]] || printf '%s\0' "$path"
    done
}

# Writes to $1 the staged regular files that have a source extension or no
# extension at all, leaving out vendored and generated files.
select_files() {
  local entry meta path
  git ls-files --stage -z > "$work_dir/index"
  while IFS= read -r -d '' entry; do
    meta="${entry%%$'\t'*}"
    path="${entry#*$'\t'}"
    [[ "$meta" =~ ^100(644|755)\ [0-9a-f]+\ 0$ ]] || continue
    if [[ "$path" =~ $source_extension || "${path##*/}" != *.* ]]; then
      printf '%s\0' "$path"
    fi
  done < "$work_dir/index" > "$work_dir/candidates"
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
  git checkout-index -z --stdin --prefix="$tree/" < "$work_dir/sources"
  git checkout-index -z --stdin --prefix="$scripts/" < "$work_dir/extensionless"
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
      mv "$scripts/$path" "$scripts/$path.$extension"
      printf '%s\0%s\0' "$path" "$extension" >> "$work_dir/typed"
    else
      echo "$path:1:1: error[unsupported-interpreter]: No grammar for this interpreter; use a supported file extension." >> "$report"
    fi
  done < "$work_dir/extensionless"
}

# Blanks line 1 of a checked-out file when it is a shebang, or the
# swift-tools-version line of a Swift package manifest. The kernel and SwiftPM
# need these lines, so they are not comments; line numbers stay the same.
blank_allowed_first_lines() {
  local file first
  find "$tree" "$scripts" -type f -print0 > "$work_dir/files"
  while IFS= read -r -d '' file; do
    first=""
    IFS= read -r first < "$file" || true
    if [[ "$first" == '#!'* || ("$file" =~ $swift_manifest && "$first" =~ $swift_tools_line) ]]; then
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

# Runs ast-grep on target $2 inside directory $1 and appends its diagnostics
# to the report, showing path $3 instead of the target when given.
scan() {
  local dir="$1" target="$2" shown="${3:-}" status=0 line
  (cd "$dir" && "$ast_grep" scan --rule "$rules" --report-style short --color never \
    --no-ignore hidden --no-ignore dot --no-ignore exclude --no-ignore global \
    --no-ignore parent --no-ignore vcs "$target") > "$work_dir/diagnostics" 2> "$work_dir/errors" || status=$?
  if ((status != 0)) && [[ ! -s "$work_dir/diagnostics" ]]; then
    cat "$work_dir/errors" >&2
    fail "ast-grep exited with status $status"
  fi
  while IFS= read -r line; do
    [[ -z "$shown" ]] || line="$shown:${line#"$target":}"
    echo "$line"
  done < "$work_dir/diagnostics" >> "$report"
}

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
