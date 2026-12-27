#!/bin/sh
# Runs inside one test pod. Reports whether nested Bubblewrap can create a
# user namespace and mount a fresh /proc, and what stays visible inside a
# nested sandbox that does start. Only synthetic data is used.

echo "== variant: ${VARIANT:-unknown}"
echo "uid=$(id -u) gid=$(id -g)"
echo "Seccomp: $(awk '/^Seccomp:/ {print $2}' /proc/self/status) (0=disabled, 2=filtered)"
echo "NoNewPrivs: $(awk '/^NoNewPrivs:/ {print $2}' /proc/self/status)"
echo "CapEff: $(awk '/^CapEff:/ {print $2}' /proc/self/status)"
if [ -r /proc/self/attr/current ]; then
  echo "LSM label: $(cat /proc/self/attr/current)"
else
  echo "LSM label: unavailable"
fi

WORK=/work
if [ ! -d "$WORK" ] || [ ! -w "$WORK" ]; then
  WORK=/tmp/work
fi
mkdir -p "$WORK/project"
echo "synthetic project file" > "$WORK/project/allowed.txt"
echo "synthetic protected file" > "$WORK/protected.txt"
export SANDBOX_TEST_MARKER="synthetic-marker-visible"

try_bwrap() {
  label=$1
  shift
  if "$@" > /tmp/bwrap.out 2> /tmp/bwrap.err; then
    echo "$label: started (exit 0)"
    sed 's/^/  /' /tmp/bwrap.out
  else
    echo "$label: FAILED (exit $?): $(cat /tmp/bwrap.err)"
  fi
}

echo
echo "== step 1: new user namespace only"
try_bwrap "userns" bwrap --unshare-user --die-with-parent \
  --ro-bind / / --dev /dev --chdir "$WORK/project" cat allowed.txt

echo
echo "== step 2: new user + PID namespace, fresh /proc (full nested sandbox)"
try_bwrap "full-sandbox" bwrap --unshare-user --unshare-pid --die-with-parent \
  --ro-bind / / --dev /dev --proc /proc --chdir "$WORK/project" cat allowed.txt

echo
echo "== step 3: full nested sandbox that hides the protected file, environment left as is"
try_bwrap "hiding-sandbox" bwrap --unshare-user --unshare-pid --die-with-parent \
  --ro-bind / / --dev /dev --proc /proc \
  --tmpfs "$WORK" --ro-bind "$WORK/project" "$WORK/project" \
  --chdir "$WORK/project" sh -c "cat allowed.txt; echo marker=\${SANDBOX_TEST_MARKER:-unset}; if cat '$WORK/protected.txt' 2>/dev/null; then echo 'protected: READABLE'; else echo 'protected: hidden'; fi"

echo
echo "== step 4: same reads with no nested sandbox (container is the boundary)"
cat "$WORK/project/allowed.txt" > /dev/null && echo "allowed.txt: readable"
echo "marker=${SANDBOX_TEST_MARKER:-unset}"
if cat "$WORK/protected.txt" > /dev/null 2>&1; then
  echo "protected.txt: readable by the container user"
fi
