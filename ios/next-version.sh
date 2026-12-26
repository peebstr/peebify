#!/usr/bin/env bash
# Prints the version to release: the argument, or a "Version: 0.4.0" line ending a commit message
# since the last release, or the last release with its final number raised.
set -euo pipefail

last=$(git tag -l 'v*' --sort=-v:refname | sed -n 1p)
next=${1:-$(git log ${last:+"$last.."}HEAD --format='%(trailers:key=Version,valueonly)' | sed '/^$/d' | sed -n 1p)}
if [[ -z $next ]]; then
  [[ -z $last ]] && next=0.1.0 || next="${last%.*}.$((${last##*.} + 1))"
fi
next=${next#v}

[[ $next =~ ^0\.[0-9]+\.[0-9]+$ ]] || { echo "Version $next is not 0.x.x" >&2; exit 1; }
newest=$(printf '%s\n' "${last#v}" "$next" | sort -V | tail -1)
[[ v$next != "$last" && $newest == "$next" ]] || { echo "Version $next is not newer than $last" >&2; exit 1; }
echo "$next"
