#!/usr/bin/env bash
# Unit-test the SLO rules with promtool in a short-lived pod (same image as Prometheus).
# Usage: ./scripts/test-slo-rules.sh   (needs the cluster up and the slo-rules app synced)
set -euo pipefail
cd "$(dirname "$0")/.."

NS=monitoring
PROM_POD=prometheus-monitoring-kube-prometheus-prometheus-0
TEST=live/addons/slo-rules/tests/forge-availability-slo.test.yaml
[ -f "$TEST" ] || { echo "missing $TEST"; exit 1; }

WORK=$(mktemp -d)
cleanup() {
  kubectl -n "$NS" delete pod slo-promtool --ignore-not-found --wait=false >/dev/null 2>&1 || true
  kubectl -n "$NS" delete configmap slo-test --ignore-not-found >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT
# Clear leftovers from an earlier interrupted run.
kubectl -n "$NS" delete pod slo-promtool --ignore-not-found >/dev/null 2>&1 || true
kubectl -n "$NS" delete configmap slo-test --ignore-not-found >/dev/null 2>&1 || true

IMAGE=$(kubectl -n "$NS" get pod "$PROM_POD" -o jsonpath='{.spec.containers[?(@.name=="prometheus")].image}')
echo "promtool image: $IMAGE"

# The live PrometheusRule spec (JSON is valid YAML, so promtool reads it as a rule file).
kubectl -n "$NS" get prometheusrule forge-availability-slo -o jsonpath='{.spec}' > "$WORK/rules.json"
kubectl -n "$NS" create configmap slo-test \
  --from-file=rules.json="$WORK/rules.json" --from-file=test.yaml="$TEST" >/dev/null

kubectl -n "$NS" apply -f - >/dev/null <<PODEOF
apiVersion: v1
kind: Pod
metadata:
  name: slo-promtool
  namespace: $NS
spec:
  restartPolicy: Never
  securityContext:
    runAsNonRoot: true
    runAsUser: 65534
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: promtool
      image: $IMAGE
      command: ["promtool", "test", "rules", "/tests/test.yaml"]
      env:
        - name: TMPDIR
          value: /tmp
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: ["ALL"]
      resources:
        requests:
          cpu: 10m
          memory: 64Mi
        limits:
          memory: 256Mi
      volumeMounts:
        - name: tests
          mountPath: /tests
        - name: tmp
          mountPath: /tmp
  volumes:
    - name: tests
      configMap:
        name: slo-test
    - name: tmp
      emptyDir: {}
PODEOF

phase=""
for _ in $(seq 1 60); do
  phase=$(kubectl -n "$NS" get pod slo-promtool -o jsonpath='{.status.phase}' 2>/dev/null || true)
  case "$phase" in Succeeded|Failed) break ;; esac
  sleep 2
done

kubectl -n "$NS" logs slo-promtool || true
[ "$phase" = "Succeeded" ] || { echo "promtool tests FAILED (pod phase: ${phase:-unknown})"; exit 1; }
echo "promtool tests passed"
