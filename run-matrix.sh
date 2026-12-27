#!/usr/bin/env bash
# Runs the four-way nested-Bubblewrap matrix in a disposable namespace.
# Requires kubectl pointing at a cluster you are willing to create a
# namespace in. Nothing outside the namespace is touched.
set -euo pipefail
cd "$(dirname "$0")"

NS=sandbox-test
VARIANTS=(restricted relax-apparmor relax-seccomp unconfined-both)

cleanup() {
  kubectl delete namespace "$NS" --ignore-not-found --wait=false >/dev/null
}
trap cleanup EXIT

kubectl delete namespace "$NS" --ignore-not-found --wait=true >/dev/null
kubectl create namespace "$NS" >/dev/null
kubectl label namespace "$NS" pod-security.kubernetes.io/enforce=privileged --overwrite >/dev/null
kubectl create configmap sandbox-probe -n "$NS" --from-file=probe.sh=scripts/probe.sh >/dev/null

for v in "${VARIANTS[@]}"; do
  kubectl apply -f "manifests/${v}.yaml" >/dev/null
done

for v in "${VARIANTS[@]}"; do
  kubectl wait -n "$NS" --for=jsonpath='{.status.phase}'=Succeeded "pod/sandbox-${v}" --timeout=300s >/dev/null 2>&1 \
    || kubectl wait -n "$NS" --for=jsonpath='{.status.phase}'=Failed "pod/sandbox-${v}" --timeout=60s >/dev/null 2>&1 \
    || true
  echo "################ ${v}"
  kubectl logs -n "$NS" "pod/sandbox-${v}" || true
  echo
done
