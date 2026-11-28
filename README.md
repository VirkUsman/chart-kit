# chart-kit

_Built with AI assistance._

A Helm 3 chart for one web service and one background worker. Around the two
Deployments it ships the objects a real deploy needs: a Service, an Ingress, an
HPA, a PodDisruptionBudget, a NetworkPolicy, a ServiceAccount, a ConfigMap whose
checksum is stamped on the pods, Secret references, and a migration Job that
runs before every upgrade. A `values.schema.json` refuses the mistakes that
usually reach a cluster.

The app is nginx-unprivileged and busybox on purpose. The chart is the product.

```
charts/chart-kit/templates/   web and worker Deployments, Service, Ingress, HPA,
                              PDB, NetworkPolicy, ConfigMap, migration hook, test pod
charts/chart-kit/values.schema.json
charts/chart-kit/tests/       helm-unittest suites (42 tests)
charts/chart-kit/ci/          the everything-on values file
scripts/schema-negative.sh    19 bad values that must be refused
scripts/kind-test.sh          install, upgrade, break, roll back, uninstall on kind
```

## Install

    kubectl create secret generic kit-db --from-literal=url=postgres://...
    helm install kit charts/chart-kit --set 'secretRefs[0].env=DATABASE_URL' \
      --set 'secretRefs[0].secret=kit-db' --set 'secretRefs[0].key=url'
    helm test kit

The chart never creates a Secret and has no key that could hold a value. It only
says which key of which existing Secret goes into which environment variable.

## What the chart decides

- **Config changes roll pods.** The ConfigMap is rendered into a SHA-256 that sits
  in `checksum/config` on both pod templates. Change `config.greeting` and the
  Deployments roll; change nothing and they do not.
- **Pods run non-root, read-only.** uid 101, `readOnlyRootFilesystem`, no
  privilege escalation, all capabilities dropped, seccomp `RuntimeDefault`, no
  ServiceAccount token mounted. The schema rejects values that turn any of
  these off. `/tmp` is an emptyDir, which is all nginx and the worker need.
- **A rollout never removes capacity first.** `maxUnavailable: 0`, so a bad image
  leaves the old pods serving.
- **The migration Job is `pre-upgrade` only.** See "What the cluster found".
- **When the HPA is on, the Deployment leaves `replicas` unset**, so a `helm
  upgrade` does not fight the autoscaler.
- **The NetworkPolicy opens the web port and DNS and nothing else**, plus whatever
  `networkPolicy.allowFrom` and `networkPolicy.egress` add.
- **The schema is strict at every level.** A misspelt key (`webb.replicaCount`)
  fails instead of being ignored. `latest` tags, zero replicas, ports below 1024,
  missing memory limits, lowercase env names and `ExternalName` services are
  refused.

## Measured on this machine

Helm 3.16.4, helm-unittest 1.0.3, kubeconform 0.8.0, kind 0.33.0 (node image
Kubernetes 1.37.0), on a laptop.

- `helm lint` passes with default values and with `ci/full-values.yaml`.
- `helm unittest`: 42 tests, 61 assertions, all pass (M).
- `scripts/schema-negative.sh`: 19 bad values, 19 refused (M).
- `kubeconform -strict` over the rendered chart, default values and everything-on
  values, against Kubernetes 1.29.0, 1.31.0 and 1.33.0: 6 runs, 9 and 11
  resources each, 0 invalid (M).
- `scripts/kind-test.sh` on a real kind cluster: 27 checks, 27 pass (M). It
  installs, runs `helm test`, upgrades with unchanged values (pods must not be
  replaced), upgrades with a new greeting (every web pod must be replaced and the
  new text served), upgrades to an image tag that does not exist (must fail, old
  pods must keep serving), rolls back, runs `helm test` again, and uninstalls
  with nothing left behind. It also checks uid 101, a read-only filesystem, no
  mounted token, the Secret reaching the container, the migration Job running on
  upgrade and cleaning itself up, and an unlisted pod being refused by the
  NetworkPolicy.

Run it:

    make all          # lint, unittest, schema-negative, kubeconform
    make kind-test    # needs docker, kind, kubectl; creates and deletes cluster "chartkit"

The kind script uses its own kubeconfig file, so no other context is touched.
`make unittest` needs `helm plugin install https://github.com/helm-unittest/helm-unittest --version v1.0.3`.

## What the cluster found

The unit tests and kubeconform passed before any of these showed up.

1. **`.helmignore` dropped the test pod.** `tests/` matches any directory with
   that name, including `templates/tests/`, so the pod behind `helm test` was
   left out of the chart. A unit test that selected it said so. The pattern is
   `/tests/` now.
2. **The migration hook as `pre-install` could never run.** Hooks run before the
   release's own objects exist. The Job's pod was refused with
   `serviceaccount "kit-chart-kit" not found` and `helm install --wait` timed
   out. It is `pre-upgrade` only, which means a first install runs no
   migration. A first install has nothing to migrate in this chart; yours may
   need a separate init step.
3. **The NetworkPolicy blocked `helm test`.** The policy selected every pod with
   the chart's name and instance labels, and the test pod has both. It got
   DNS-only egress, so the test could not reach the Service. The policy now
   selects only the web, worker and migrate pods, and lets the test pod in when
   `allowFrom` is restricted. kind's default CNI does enforce NetworkPolicy,
   which is how this showed up at all, and a check now asserts it.

Two mistakes were in the test script, not the chart: `kind load docker-image`
failed on a Docker using the containerd image store (the nodes pull the images
themselves now), and the "every pod was replaced" check counted old pods that
were still terminating.

## Not proven here

- **kind is not a managed cluster.** Nothing here ran on EKS, GKE or AKS.
- **The Ingress and the HPA are rendered and schema-checked, not exercised.**
  kind has no ingress controller and no metrics server here, so no request came
  in through the Ingress and the HPA never scaled anything.
- **The migration is `echo` and `sleep`.** The hook ordering, cleanup and
  failure path are real. A migration that takes locks or runs for ten minutes
  is not.
- **One node.** The PodDisruptionBudget was read, not tested with a drain.
- **The GitHub Actions workflow has not run on GitHub.** It runs the same
  `make` targets and `kind-test.sh` with versions pinned. The action tags
  (setup-helm 4.3.0, kind-action 1.12.0, checkout 4.2.2) exist, and
  `USE_EXISTING=1` skips the script's own cluster, but neither has been run.
- **kubeconform checks shapes, not admission.** A cluster with Pod Security
  admission set to `restricted` was not tried.
