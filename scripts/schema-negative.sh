#!/usr/bin/env bash
# Every --set below is a mistake values.schema.json has to refuse.
# Exit 1 if any of them renders.
set -u
chart="${1:?chart dir}"
helm="${HELM:-helm}"
bad=(
  'image.tag=latest'
  'image.tag='
  'image.pullPolicy=Sometimes'
  'web.replicaCount=0'
  'web.replicaCount=two'
  'web.containerPort=80'
  'web.resources.limits=null'
  'worker.resources.requests=null'
  'podSecurityContext.runAsNonRoot=false'
  'containerSecurityContext.readOnlyRootFilesystem=false'
  'containerSecurityContext.allowPrivilegeEscalation=true'
  'service.type=ExternalName'
  'service.port=70000'
  'autoscaling.targetCPUUtilizationPercentage=5'
  'migration.backoffLimit=50'
  'webb.replicaCount=2'
  'secretRefs[0].env=lower,secretRefs[0].secret=s,secretRefs[0].key=k'
  'secretRefs[0].env=DB,secretRefs[0].secret=s'
  'config.env.bad-name=x'
)
fail=0
for s in "${bad[@]}"; do
  if "$helm" template r "$chart" --set "$s" >/dev/null 2>&1; then
    echo "ACCEPTED (should be refused): $s"; fail=$((fail + 1))
  else
    echo "refused: $s"
  fi
done
echo "${#bad[@]} bad values, $fail accepted"
exit "$fail"
