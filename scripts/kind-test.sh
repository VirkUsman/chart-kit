#!/usr/bin/env bash
# Install, upgrade, break, roll back and test the chart on a throwaway kind cluster.
#
#   CLUSTER=chartkit ./scripts/kind-test.sh
#
# Without USE_EXISTING=1 it creates its own cluster with its own kubeconfig
# file (so no other kube context is touched) and deletes it on exit.
set -uo pipefail

CLUSTER="${CLUSTER:-chartkit}"
NS="${NS:-kit}"
REL="${REL:-kit}"
CHART="${CHART:-charts/chart-kit}"
VALUES="$CHART/ci/full-values.yaml"
HELM="${HELM:-helm}"
PASS=0
FAIL=0

check() { # check "name" command...
  local name="$1"; shift
  if "$@" >/tmp/chartkit-check.out 2>&1; then
    PASS=$((PASS + 1)); printf '  ok    %s\n' "$name"
  else
    FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$name"; sed 's/^/        /' /tmp/chartkit-check.out | tail -8
  fi
}

if [ "${USE_EXISTING:-0}" != "1" ]; then
  export KUBECONFIG
  KUBECONFIG="$(mktemp -t chartkit-kubeconfig.XXXXXX)"
  cleanup() { kind delete cluster --name "$CLUSTER" >/dev/null 2>&1; rm -f "$KUBECONFIG"; }
  trap cleanup EXIT
  # Nodes pull the images themselves. `kind load docker-image` fails on a
  # Docker with the containerd image store (ctr: content digest not found).
  kind create cluster --name "$CLUSTER" --kubeconfig "$KUBECONFIG" --wait 120s >/dev/null || exit 2
fi

kubectl create namespace "$NS" >/dev/null
kubectl -n "$NS" create secret generic kit-db --from-literal=url='postgres://kit:not-a-real-password@db:5432/kit' >/dev/null
K="kubectl -n $NS"
H="$HELM -n $NS"

# Pods that are not on their way out. A pod being replaced stays listed, still
# Running, until its grace period ends.
web_pods() {
  $K get pods -l app.kubernetes.io/component=web -o json \
    | python3 -c 'import json,sys; print(" ".join(sorted(p["metadata"]["name"] for p in json.load(sys.stdin)["items"] if "deletionTimestamp" not in p["metadata"])))'
}
revision() { $H history "$REL" -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)[-1]["revision"])'; }

echo "== install"
check "install with --wait" $H install "$REL" "$CHART" -f "$VALUES" --wait --timeout 120s
check "web has 2 ready pods" test "$($K get deploy "$REL-chart-kit-web" -o jsonpath='{.status.readyReplicas}')" = 2
check "worker has 1 ready pod" test "$($K get deploy "$REL-chart-kit-worker" -o jsonpath='{.status.readyReplicas}')" = 1
check "helm test passes" $H test "$REL" --timeout 90s
check "NetworkPolicy is enforced: an unlisted pod cannot reach web" bash -c "! $K run intruder-$RANDOM --rm -i --restart=Never --image=busybox:1.37.0 --image-pull-policy=IfNotPresent --command -- wget -qO- -T 4 http://$REL-chart-kit/healthz"
check "PDB allows exactly one disruption" test "$($K get pdb "$REL-chart-kit-web" -o jsonpath='{.status.disruptionsAllowed}')" = 1

echo "== pod security"
P="$(web_pods | awk '{print $1}')"
check "web runs as uid 101" test "$($K exec "$P" -- id -u)" = 101
check "root filesystem is read-only" bash -c "! $K exec $P -- sh -c 'touch /usr/share/nginx/html/x'"
check "/tmp is writable" $K exec "$P" -- sh -c 'touch /tmp/x'
check "secret reaches the container by reference" bash -c "$K exec $P -- printenv DATABASE_URL | grep -q 'not-a-real-password'"
check "no token is mounted" bash -c "! $K exec $P -- ls /var/run/secrets/kubernetes.io/serviceaccount"

echo "== upgrade: same config must not roll pods"
BEFORE="$(web_pods)"
check "upgrade with unchanged values" $H upgrade "$REL" "$CHART" -f "$VALUES" --wait --timeout 120s
check "pods were not replaced" test "$(web_pods)" = "$BEFORE"

check "migration Job ran on the first upgrade and was cleaned up" bash -c "$K get events --field-selector reason=Completed -o jsonpath='{.items[*].involvedObject.name}' | grep -q migrate"
check "no migration Job object is left behind" test -z "$($K get jobs -o name)"

echo "== upgrade: changed config must roll pods"
check "upgrade with a new greeting" $H upgrade "$REL" "$CHART" -f "$VALUES" --set config.greeting="rolled by checksum" --wait --timeout 120s
AFTER="$(web_pods)"
check "every web pod was replaced" bash -c "! printf '%s\n' $AFTER | grep -qxFf <(printf '%s\n' $BEFORE)"
check "new greeting is served" bash -c "$K run curl-$RANDOM --rm -i --restart=Never --labels=app.kubernetes.io/instance=$REL,app.kubernetes.io/component=test --image=busybox:1.37.0 --image-pull-policy=IfNotPresent --command -- wget -qO- -T 5 http://$REL-chart-kit/hello | grep -q 'rolled by checksum'"
check "migration ran again on upgrade" bash -c "[ \$($K get events --field-selector reason=Completed -o jsonpath='{.items[*].involvedObject.name}' | tr ' ' '\n' | grep -c migrate) -ge 2 ]"
GOOD="$(revision)"

echo "== failed upgrade, then rollback"
check "upgrade to a tag that does not exist fails" bash -c "! $H upgrade $REL $CHART -f $VALUES --set image.tag=0.0.0-missing --wait --timeout 45s"
check "old pods kept serving through the failure" test "$($K get deploy "$REL-chart-kit-web" -o jsonpath='{.status.availableReplicas}')" -ge 2
check "helm rollback" $H rollback "$REL" "$GOOD" --wait --timeout 120s
check "rollback made a new revision" test "$(revision)" -gt "$GOOD"
check "web is back to 2 ready pods" test "$($K get deploy "$REL-chart-kit-web" -o jsonpath='{.status.readyReplicas}')" = 2
check "helm test passes after rollback" $H test "$REL" --timeout 90s

echo "== uninstall"
check "helm uninstall" $H uninstall "$REL" --wait
check "nothing from the release is left" bash -c "for i in \$(seq 20); do [ -z \"\$($K get all,pdb,networkpolicy,ingress,cm,sa,job -l app.kubernetes.io/instance=$REL -o name)\" ] && exit 0; sleep 2; done; $K get all,pdb,networkpolicy,ingress,cm,sa,job -l app.kubernetes.io/instance=$REL -o name; exit 1"

echo
echo "kind checks: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
