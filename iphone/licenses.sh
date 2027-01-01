#!/usr/bin/env bash
# The licenses of what is built into speedrun-iphone: every Go module it links, from the module
# cache (go.sum pins each one's content).
set -euo pipefail
cd "$(dirname "$0")"
echo "speedrun-iphone: Apache License 2.0 (LICENSE). It includes the Go standard library (BSD-3-Clause) and these modules."
go list -deps -f '{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}} {{.Dir}}{{end}}{{end}}' . | sort -u | while read -r module version dir; do
  [ -n "$module" ] || continue
  file=$(find "$dir" -maxdepth 1 -iname 'licen[sc]e*' -type f | sort | sed -n 1p)
  [ -n "$file" ] || { echo "no license found for $module" >&2; exit 1; }
  printf '\n==== %s %s\n\n' "$module" "$version"
  cat "$file"
done
