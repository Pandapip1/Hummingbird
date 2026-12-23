#!/usr/bin/env bash
set -euo pipefail

repository="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

stale_pins_revision=5c95a53
pins="$repository/nix/swiftpm-pins.nix"
check="$repository/scripts/check-swiftpm-pins"

git -C "$repository" show "$stale_pins_revision:nix/swiftpm-pins.nix" >"$work/stale-pins.nix"

resolved_from_pins() {
  PINS="$pins" MODE="$1" nix eval --json --impure --expr '
  let
    pins = import (/. + builtins.getEnv "PINS");
    mode = builtins.getEnv "MODE";
    pinned = map (dependency: {
      inherit (dependency) identity location;
      kind = "remoteSourceControl";
      state = { inherit (dependency) revision version; };
    }) (builtins.attrValues pins.deps);
    unlisted = {
      identity = "unlisted-package";
      kind = "remoteSourceControl";
      location = "https://example.com/unlisted-package.git";
      state = { revision = "0000000000000000000000000000000000000000"; version = "1.0.0"; };
    };
    packages =
      if mode == "extra-in-resolved" then pinned ++ [ unlisted ]
      else if mode == "pin-without-package" then builtins.tail pinned
      else pinned;
  in
  { inherit (pins) originHash; pins = packages; version = 3; }
  '
}

expect_failure() {
  local description="$1" pattern="$2"
  shift 2
  if "$@" 2>"$work/err"; then
    echo "error: $description passed" >&2
    exit 1
  fi
  grep -q "$pattern" "$work/err"
}

resolved_from_pins complete >"$work/complete.json"
resolved_from_pins extra-in-resolved >"$work/extra-in-resolved.json"
resolved_from_pins pin-without-package >"$work/pin-without-package.json"

"$check" "$pins" "$work/complete.json"
expect_failure "a stale pin file" "originHash" "$check" "$work/stale-pins.nix" "$work/complete.json"
expect_failure "a package missing from the pin file" "unlisted-package: in Package.resolved but not in the pin file" \
  "$check" "$pins" "$work/extra-in-resolved.json"
expect_failure "a pin missing from Package.resolved" "not in Package.resolved" \
  "$check" "$pins" "$work/pin-without-package.json"

echo "check-swiftpm-pins: matching pins pass; stale, missing and extra pins fail"
