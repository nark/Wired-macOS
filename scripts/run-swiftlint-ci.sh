#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
config_path="$repo_root/.swiftlint.yml"

if ! command -v swiftlint >/dev/null 2>&1; then
  echo "swiftlint is required but was not found in PATH" >&2
  exit 127
fi

reporter="xcode"
if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
  reporter="github-actions-logging"
fi

lint_all() {
  (
    cd "$repo_root"
    swiftlint lint --config "$config_path" --reporter "$reporter"
  )
}

lint_changed() {
  local base="$1"
  local head="$2"
  local files=()

  while IFS= read -r -d '' file; do
    [[ -f "$repo_root/$file" ]] || continue
    files+=("$file")
  done < <(
    cd "$repo_root"
    git diff --name-only -z "$base" "$head" -- '*.swift'
  )

  if [[ ${#files[@]} -eq 0 ]]; then
    echo "No changed Swift files to lint."
    return 0
  fi

  # One run for all files: swiftlint fails when every file it is given is excluded, which a lone test file would be.
  local output=""
  if output="$(cd "$repo_root" && swiftlint lint --force-exclude --reporter "$reporter" "${files[@]}" 2>&1)"; then
    printf '%s\n' "$output"
    return 0
  fi
  printf '%s\n' "$output"
  [[ "$output" == *"No lintable files found"* ]]
}

case "${1:-}" in
  all)
    lint_all
    ;;
  changed)
    if [[ $# -ne 3 ]]; then
      echo "Usage: $0 changed <base-sha> <head-sha>" >&2
      exit 64
    fi
    lint_changed "$2" "$3"
    ;;
  *)
    echo "Usage: $0 {all|changed <base-sha> <head-sha>}" >&2
    exit 64
    ;;
esac
