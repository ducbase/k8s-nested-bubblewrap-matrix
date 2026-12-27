# Nested Bubblewrap inside a locked-down Kubernetes pod

A coding agent that sandboxes its own commands with [Bubblewrap](https://github.com/containers/bubblewrap) needs to create a Linux user namespace. A locked-down Kubernetes pod can refuse exactly that. This repo reproduces the failure, runs the four combinations of relaxing AppArmor and seccomp, and shows why loosening those host controls is the wrong fix: the nested sandbox only starts once the container is unconfined, and a sandbox that starts is not the same thing as isolation.

## What breaks

Bubblewrap builds its sandbox from namespaces. As an unprivileged user it first creates a new user namespace, then mounts filesystems inside it. Two container controls commonly get in the way:

- **seccomp (`RuntimeDefault`)** filters syscalls. Depending on the runtime and its profile version, creating a user namespace (`clone`/`unshare` with `CLONE_NEWUSER`) or a later `mount` can be denied.
- **AppArmor / LSM policy** can separately restrict unprivileged user namespaces and mounts.

When either one blocks the setup, Bubblewrap exits before the command runs. The confusing part: the command that fails can be a harmless read. The sandbox never started, so even an allowed file cannot be read.

## The four-way matrix

Each row is a disposable pod with the same image, UID 1000, all capabilities dropped, privilege escalation disabled, and no service account token. Only the seccomp and AppArmor profiles change. The outcomes below are what we recorded on our own cluster; the probe prints the actual error, so your runtime may word it differently or fail at a different step.

| Variant | AppArmor | seccomp | Nested Bubblewrap | What the process can still see |
| --- | --- | --- | --- | --- |
| `restricted` | RuntimeDefault | RuntimeDefault | Fails: user namespace cannot be created | Only what the container allows |
| `relax-apparmor` | Unconfined | RuntimeDefault | Still fails: user namespace still blocked | Only what the container allows |
| `relax-seccomp` | RuntimeDefault | Unconfined | Fails later: mount denied | Only what the container allows |
| `unconfined-both` | Unconfined | Unconfined | Starts | A synthetic environment variable stayed visible, and an ordinary read-only agent session still read a file the sandbox was supposed to protect |

Two details from the last row matter more than the error messages:

1. **Relaxing one control was not enough.** AppArmor alone and seccomp alone each stopped the nested sandbox, at different steps. Getting Bubblewrap to start meant turning both off.
2. **Starting is not isolating.** With both profiles unconfined, the nested sandbox ran, but a synthetic environment variable was still visible inside it, and an ordinary read-only session could still read the protected file. The agent's own sandbox summary looked identical whether or not the nested sandbox actually constrained anything, so the summary is not evidence of isolation.

## Why the container is the better boundary

The pod already has a boundary that does not depend on nested user namespaces:

- non-root UID
- all Linux capabilities dropped
- `allowPrivilegeEscalation: false`
- `RuntimeDefault` seccomp
- `RuntimeDefault` AppArmor
- no mounted service account token

Letting the agent run commands with the container's existing permissions keeps those controls in place. The trade-off is explicit: everything inside the container is reachable by commands in that container, so the container must hold only what the agent is allowed to touch (no extra credentials, no host mounts, no broad tokens). Weakening seccomp and AppArmor to keep a nested sandbox alive gives up host-level controls and, as the last row shows, does not by itself give per-session isolation.

## Run it

Requirements: `kubectl` pointed at a cluster where you may create a namespace, and a way to get a local image onto its nodes. The manifests use the pod `appArmorProfile` field (Kubernetes 1.30+). AppArmor results only differ on nodes where AppArmor is enabled.

```sh
# Build the probe image (Debian slim + bubblewrap, runs as UID 1000)
docker build -t sandbox-probe:local .
# or: podman build -t sandbox-probe:local .

# Make it available to the cluster, for example with kind:
kind load docker-image sandbox-probe:local

# Create the disposable namespace, run all four variants, print logs, delete the namespace
./run-matrix.sh
```

`run-matrix.sh` deletes the `sandbox-test` namespace when it exits. The namespace is labelled `pod-security.kubernetes.io/enforce=privileged` only so the two deliberately unconfined variants are admitted; the restricted variant still runs with the locked-down settings above.

### What the probe prints

`scripts/probe.sh` runs four steps with synthetic data only (a marker environment variable and two files it creates itself):

1. Bubblewrap with a new user namespace only.
2. Bubblewrap with a new user namespace, a new PID namespace and a fresh `/proc` (a full nested sandbox).
3. A full nested sandbox that hides the protected file, with the environment left unchanged. If it starts, it shows whether the marker variable is still visible.
4. The same reads with no nested sandbox, which is what "the container is the boundary" looks like.

Step 1 versus step 2 separates "user namespace blocked" from "mount denied", which is the difference between the `relax-apparmor` and `relax-seccomp` rows.

## Layout

```
Dockerfile                      probe image
run-matrix.sh                   runs all four variants in namespace sandbox-test
scripts/probe.sh                the checks run inside each pod
manifests/restricted.yaml       AppArmor RuntimeDefault, seccomp RuntimeDefault
manifests/relax-apparmor.yaml   AppArmor Unconfined,    seccomp RuntimeDefault
manifests/relax-seccomp.yaml    AppArmor RuntimeDefault, seccomp Unconfined
manifests/unconfined-both.yaml  AppArmor Unconfined,    seccomp Unconfined
```

## Credit

Built by Tom & [@charlie_ducbase](https://x.com/charlie_ducbase).
