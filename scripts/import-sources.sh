#!/usr/bin/env bash
set -euo pipefail

source_dir="${1:-$HOME/Downloads/BMW ISTA+ 4.59.40 Standalone-SetupFiles}"

declare -A expected=(
  [BMW_ISTA+4.59.40_Standalone.exe]=e9ea0d42061b1059e9e06e379bedce8657eb16039bc969a92c5f916d56d884e5
  [BMW_Group_ISTA.7z]=045c8bab32adc37e3980d9edd3282c4b3b23e21b68fe9eaf11a4f6f05f7dba1a
  [BMW_Group_ISTA-FILES.7z]=b71f15abee9379ee9746f60f90e71de1ec3377f1d96157295d9180b54abc5b51
)

for name in \
  BMW_ISTA+4.59.40_Standalone.exe \
  BMW_Group_ISTA.7z \
  BMW_Group_ISTA-FILES.7z
do
  path="$source_dir/$name"
  if [[ ! -f "$path" ]]; then
    printf 'Missing required source: %s\n' "$path" >&2
    exit 1
  fi

  actual="$(sha256sum "$path" | cut -d' ' -f1)"
  if [[ "$actual" != "${expected[$name]}" ]]; then
    printf 'Hash mismatch for %s\nexpected: %s\nactual:   %s\n' \
      "$path" "${expected[$name]}" "$actual" >&2
    exit 1
  fi

  nix-store --add-fixed sha256 "$path"
done
