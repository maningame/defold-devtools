#!/usr/bin/env bash
# The plain Lua tests on every interpreter at hand: Lua 5.1 (the engine's Lua on HTML5) and LuaJIT (elsewhere).
#
#   test/run.sh
set -eo pipefail
cd "$(dirname "$0")/.."

ran=0
for lua in lua5.1 luajit; do
  command -v "$lua" > /dev/null || continue
  echo "== $lua"
  for t in test/*_test.lua; do
    "$lua" "$t"
  done
  ran=1
done
[ "$ran" = 1 ] || { echo "no lua5.1 or luajit" >&2; exit 1; }
