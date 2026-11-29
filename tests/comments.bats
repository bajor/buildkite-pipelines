# Downloads ast-grep, so these tests need network access to github.com.
load helpers

setup() {
  init_repo
}

@test "passes code whose comment markers are only inside strings, regexes, and heredocs" {
  cat > App.swift <<'EOF'
let url = "https://example.com/a//b"
let glob = "/**/*.swift"
let marker = "\(url) /* not a comment */"
let multi = """
    /**/*.swift \(glob)/* text */
    """
EOF
  cat > page.ts <<'EOF'
const pattern = /\/\//g;
export const text = `// not ${pattern.source}`;
EOF
  cat > tool.py <<'EOF'
marker = "# not a comment"
greeting = f"#{marker}"
EOF
  cat > run.sh <<'EOF'
echo "# not" '# not'
cat <<TEXT
# heredoc text
TEXT
EOF
  echo "# Heading" > README.md
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"No comments in 4 source files."* ]]
}

@test "fails on a line comment in every supported file type and names its location" {
  for extension in swift ts mts cts tsx js mjs cjs jsx; do
    echo "let x = 1 // note" > "src.$extension"
  done
  for extension in py pyi sh bash bats; do
    echo "x=1 # note" > "src.$extension"
  done
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  for extension in swift ts mts cts tsx js mjs cjs jsx; do
    [[ "$output" == *"src.$extension:1:11: error["*"-comment]"* ]]
  done
  for extension in py pyi sh bash bats; do
    [[ "$output" == *"src.$extension:1:5: error["*"-comment]"* ]]
  done
  [[ "$output" == *"14 findings in 14 source files"* ]]
}

@test "fails on block, documentation, and HTML-like comments and on docstrings in parentheses" {
  cat > Model.swift <<'EOF'
/// Documents the model.
struct Model {}
/* block */
let label = "\(Model() /* in interpolation */)"
EOF
  cat > api.ts <<'EOF'
/** Documents the value. */
export const value = 1;
EOF
  cat > tool.py <<'EOF'
def f():
    """Documents f."""
    return 1
def g():
    ("Documents g.")
    return 1
EOF
  printf 'var x = 1;\n<!-- an HTML-like comment\nx = 2;\n--> closing comment\n' > legacy.cjs
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Model.swift:1:1: error[swift-comment]"* ]]
  [[ "$output" == *"Model.swift:3:1: error[swift-comment]"* ]]
  [[ "$output" == *"Model.swift:4:24: error[swift-comment]"* ]]
  [[ "$output" == *"api.ts:1:1: error[typescript-comment]"* ]]
  [[ "$output" == *"tool.py:2:5: error[python-docstring]"* ]]
  [[ "$output" == *"tool.py:5:5: error[python-docstring]"* ]]
  [[ "$output" == *"legacy.cjs:2:1: error[javascript-comment]"* ]]
  [[ "$output" == *"legacy.cjs:4:1: error[javascript-comment]"* ]]
}

@test "fails on a comment anywhere in a Swift interpolation and on a string /* that may run past its string" {
  cat > Interpolation.swift <<'EOF'
let x = 1
print("\(x, /* trailing */)")
print("\(/* first */ /* second */ x)")
EOF
  cat > Glob.swift <<'EOF'
let include = "/*"
// Skips generated sources.
let exclude = "**/*.generated.swift"
EOF
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Interpolation.swift:2:13: error[swift-comment]"* ]]
  [[ "$output" == *"Interpolation.swift:3:10: error[swift-comment]"* ]]
  [[ "$output" == *"Interpolation.swift:3:22: error[swift-comment]"* ]]
  [[ "$output" == *"Glob.swift:1:16: error[swift-comment]"* ]]
}

@test "allows a shebang that starts a file and the swift-tools-version line of a manifest" {
  printf '#!/usr/bin/env python3\nprint(1)\n' > tool.py
  printf '#!/usr/bin/env bash\r\necho ok\r\n' > run.sh
  printf '#!/usr/bin/swift\nprint(1)\n' > Script.swift
  printf '#!/usr/bin/env -S deno run\nconsole.log(1);\n' > cli.ts
  printf '// swift-tools-version:6.0\nimport PackageDescription\n' > Package.swift
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 0 ]
}

@test "fails on a shebang or swift-tools-version line anywhere else" {
  printf '\n#!/bin/sh\necho ok\n' > run.sh
  printf '// swift-tools-version:6.0\n' > Sources.swift
  printf 'import PackageDescription\n// swift-tools-version:6.0\n' > Package.swift
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"run.sh:2:1: error[bash-comment]"* ]]
  [[ "$output" == *"Sources.swift:1:1: error[swift-comment]"* ]]
  [[ "$output" == *"Package.swift:2:1: error[swift-comment]"* ]]
}

@test "fails on a first line that is not an absolute-path shebang or that hides a second line" {
  printf '#! Explains this module.\nprint(1)\n' > note.py
  printf '#! Explains this file.\nprint(1)\n' > Note.swift
  printf '#!/usr/bin/env python3\r# hidden\rprint(1)\r' > cr.py
  printf '#!/usr/bin/env node\xe2\x80\xa8/* hidden */ console.log(1)\n' > cli.js
  printf '#!/usr/bin/env python3 -*- coding: utf-7 -*-\nx = 1  +ACM- hidden\n' > utf7.py
  mkdir Tools
  printf '// swift-tools-version:6.0 and a note\n' > Tools/Package.swift
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"note.py:1:1: error[python-comment]"* ]]
  [[ "$output" == *"Note.swift:1:1: error[swift-comment]"* ]]
  [[ "$output" == *"cr.py:1:1: error[python-comment]"* ]]
  [[ "$output" == *"cli.js:1:1: error[javascript-comment]"* ]]
  [[ "$output" == *"utf7.py:1:1: error[python-comment]"* ]]
  [[ "$output" == *"Tools/Package.swift:1:1: error[swift-comment]"* ]]
}

@test "checks the staged version of a file, not the working tree" {
  echo "let a = 1 // staged" > App.swift
  git add App.swift
  echo "let a = 1" > App.swift
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"App.swift:1:11: error[swift-comment]"* ]]
}

@test "checks the staged bytes when .gitattributes sets a working-tree encoding" {
  echo "*.sh working-tree-encoding=UTF-16LE" > .gitattributes
  git add .gitattributes
  blob="$(echo "echo ok # note" | git hash-object -w --no-filters --stdin)"
  git update-index --add --cacheinfo "100644,$blob,run.sh"
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"run.sh:1:9: error[bash-comment]"* ]]
}

@test "checks every staged file when run from a subdirectory with a skip-worktree entry" {
  mkdir sub
  echo "x = 1  # top" > top.py
  echo "x = 1  # sub" > sub/nested.py
  commit_all
  git update-index --skip-worktree top.py
  rm top.py
  cd sub
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"top.py:1:8: error[python-comment]"* ]]
  [[ "$output" == *"sub/nested.py:1:8: error[python-comment]"* ]]
}

@test "checks a file outside the sparse cone of a partial clone" {
  mkdir sub
  echo "x = 1  # outside" > top.py
  echo "y = 2" > sub/inside.py
  commit_all
  git config uploadpack.allowFilter true
  cd "$BATS_TEST_TMPDIR"
  git clone -q --filter=blob:none --no-checkout "file://$BATS_TEST_TMPDIR/repo" partial
  cd partial
  git sparse-checkout set --no-cone /sub/
  git checkout -q main
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"top.py:1:8: error[python-comment]"* ]]
}

@test "fails on a file that ast-grep cannot read" {
  printf 'name = "caf\xe9"  # comment\n' > latin.py
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"latin.py:1:1: error[unreadable-file]"* ]]
}

@test "ignores an ast-grep configuration in a directory above a relative TMPDIR" {
  printf 'languageGlobs:\n  html: ["*.py"]\n' > sgconfig.yml
  echo "x = 1  # note" > tool.py
  commit_all
  mkdir .tmp
  TMPDIR=.tmp run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool.py:1:8: error[python-comment]"* ]]
}

@test "checks an extensionless script by its shebang's interpreter and skips other files" {
  mkdir .githooks
  printf '#!/usr/bin/env bash\necho ok # note\n' > .githooks/pre-commit
  printf '#!/usr/bin/env -S python3 -u\nprint(1)  # note\n' > tool
  printf '#!/bin/sh\necho ok # note\n' > ./--globs=x
  printf 'test:\n\t# not read\n' > Makefile
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *".githooks/pre-commit:2:9: error[bash-comment]"* ]]
  [[ "$output" == *"tool:2:11: error[python-comment]"* ]]
  [[ "$output" == *"--globs=x:2:9: error[bash-comment]"* ]]
  [[ "$output" != *"Makefile"* ]]
}

@test "fails when a script's name with its extension is a staged directory" {
  mkdir -p bin/deploy.sh
  printf '#!/usr/bin/env bash\necho ok # note\n' > bin/deploy
  echo "notes" > bin/deploy.sh/NOTES
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot check bin/deploy as bin/deploy.sh"* ]]
}

@test "fails on an extensionless script whose interpreter has no grammar" {
  printf '#!/usr/bin/env ruby\nputs 1\n' > tool
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool:1:1: error[unsupported-interpreter]"* ]]
}

@test "skips files that .gitattributes marks vendored or generated" {
  mkdir vendor generated
  echo "let x = 1 // upstream" > vendor/Lib.swift
  echo "const x = 1; // generated" > generated/out.js
  printf 'vendor/** linguist-vendored\ngenerated/** linguist-generated=true\n' > .gitattributes
  echo "let y = 2" > App.swift
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipped 2 files marked linguist-vendored or linguist-generated."* ]]
}

@test "ignores attributes that are not in a staged .gitattributes file and leaves .git/config unchanged" {
  echo "x = 1  # note" > tool.py
  commit_all
  echo "*.py linguist-vendored" > "$BATS_TEST_TMPDIR/attributes"
  echo "*.py linguist-generated" > .git/info/attributes
  attributes_blob="$(echo "* linguist-generated" | git hash-object -w --stdin)"
  tree="$(printf '100644 blob %s\t.gitattributes\n' "$attributes_blob" | git mktree)"
  cp .git/config "$BATS_TEST_TMPDIR/config"
  run env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.attributesFile \
    GIT_CONFIG_VALUE_0="$BATS_TEST_TMPDIR/attributes" "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool.py:1:8: error[python-comment]"* ]]
  run env GIT_ATTR_SOURCE="$tree" "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool.py:1:8: error[python-comment]"* ]]
  run env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=attr.tree GIT_CONFIG_VALUE_0="$tree" \
    "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool.py:1:8: error[python-comment]"* ]]
  run env GIT_COMMON_DIR="$PWD/.git" "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool.py:1:8: error[python-comment]"* ]]
  cmp .git/config "$BATS_TEST_TMPDIR/config"
}

@test "reports only the comment in valid code that its grammar cannot fully parse" {
  cat > Loop.swift <<'EOF'
func run(file: FileHandle) async throws {
  for try await line in try file.bytes.lines {
    print(line) // note
  }
}
EOF
  cat > Box.ts <<'EOF'
export interface Box<out T = unknown> {
  value: T;
}
EOF
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Loop.swift:3:17: error[swift-comment]"* ]]
  [[ "$output" == *"1 findings in 2 source files"* ]]
}
