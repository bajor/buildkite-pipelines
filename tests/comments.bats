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

@test "fails on block comments, documentation comments, and Python docstrings" {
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
EOF
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Model.swift:1:1: error[swift-comment]"* ]]
  [[ "$output" == *"Model.swift:3:1: error[swift-comment]"* ]]
  [[ "$output" == *"Model.swift:4:24: error[swift-comment]"* ]]
  [[ "$output" == *"api.ts:1:1: error[typescript-comment]"* ]]
  [[ "$output" == *"tool.py:2:5: error[python-docstring]"* ]]
}

@test "allows a shebang that starts a file and the swift-tools-version line of a manifest" {
  printf '#!/usr/bin/env python3\nprint(1)\n' > tool.py
  printf '#!/usr/bin/env bash\necho ok\n' > run.sh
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

@test "checks the staged version of a file, not the working tree" {
  echo "let a = 1 // staged" > App.swift
  git add App.swift
  echo "let a = 1" > App.swift
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"App.swift:1:11: error[swift-comment]"* ]]
}

@test "checks an extensionless script by its shebang's interpreter and skips other files" {
  mkdir .githooks
  printf '#!/usr/bin/env bash\necho ok # note\n' > .githooks/pre-commit
  printf '#!/usr/bin/env -S python3 -u\nprint(1)  # note\n' > tool
  printf 'test:\n\t# not read\n' > Makefile
  commit_all
  run "$PLUGIN_DIR/checks/comments.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *".githooks/pre-commit:2:9: error[bash-comment]"* ]]
  [[ "$output" == *"tool:2:11: error[python-comment]"* ]]
  [[ "$output" != *"Makefile"* ]]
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
