#!/usr/bin/env bash
set -euo pipefail

repository="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

queue="$work/queue"
bin="$work/bin"
log="$work/log"
mkdir -p "$queue/jobs" "$bin" "$log"

cat >"$bin/uname" <<'S'
#!/usr/bin/env bash
case "$1" in
  -s) echo Linux ;;
  -m) echo x86_64 ;;
esac
S

cat >"$bin/nix" <<'S'
#!/usr/bin/env bash
echo /nix/store/fake-hummingbird-gtk.drv
S

cat >"$queue/qsub-nix" <<'S'
#!/usr/bin/env bash
set -euo pipefail
queue="$(cd "$(dirname "$0")" && pwd)"
id="$2"
for suffix in {a..z}; do
  name="$id$suffix-nix-hummingbird-gtk"
  if mkdir "$queue/jobs/$name" 2>/dev/null; then
    echo "$name" >"$FAKE_LOG/$FAKE_TAG.submitted"
    printf '%s\t%s\tpending\n' "$3" "$name"
    exit 0
  fi
done
exit 1
S

cat >"$queue/qwait" <<'S'
#!/usr/bin/env bash
set -euo pipefail
echo "$3" >"$FAKE_LOG/$FAKE_TAG.waited"
echo "2026-01-01T00:00:00Z $3 rc=0 min=0"
S

chmod +x "$bin/uname" "$bin/nix" "$queue/qsub-nix" "$queue/qwait"

run_hook() {
  PATH="$bin:$PATH" HUMMINGBIRD_QUEUE_DIR="$queue" FAKE_LOG="$log" FAKE_TAG="$1" \
    "$repository/scripts/check-gtk-build" >/dev/null
}

run_hook first &
first=$!
run_hook second &
second=$!
wait "$first"
wait "$second"

[[ "$(<"$log/first.submitted")" != "$(<"$log/second.submitted")" ]]
[[ "$(<"$log/first.submitted")" == "$(<"$log/first.waited")" ]]
[[ "$(<"$log/second.submitted")" == "$(<"$log/second.waited")" ]]
echo "check-gtk-build: concurrent hooks wait on their own distinct jobs"
