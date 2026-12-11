#!/usr/bin/env bash
# Open port-forwards to the platform UIs and print their logins.
# Usage: ./scripts/open-ui.sh      (Ctrl-C stops every forward)
set -u

command -v kubectl >/dev/null || { echo "kubectl not found"; exit 1; }
kubectl cluster-info >/dev/null 2>&1 || {
  echo "Cannot reach the cluster. Is it up, and is your kubeconfig current?"; exit 1; }

PIDS=""
cleanup() {
  echo; echo "Stopping port-forwards..."
  for p in $PIDS; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done
  exit 0
}
trap cleanup INT TERM

# secret <namespace> <name> <key>  -> decoded value, or empty
secret() {
  kubectl -n "$1" get secret "$2" -o "jsonpath={.data.$3}" 2>/dev/null | base64 -d 2>/dev/null
}

# forward <label> <namespace> <service> <local-port> <remote-port>
# Re-opens the forward automatically if the connection drops.
forward() {
  label=$1; ns=$2; svc=$3; lport=$4; rport=$5
  if ! kubectl -n "$ns" get svc "$svc" >/dev/null 2>&1; then
    echo "  skip  $label: service $ns/$svc not found"; return
  fi
  if lsof -nP -iTCP:"$lport" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "  skip  $label: local port $lport is already in use"; return
  fi
  ( while true; do
      kubectl -n "$ns" port-forward "svc/$svc" "$lport:$rport" >/dev/null 2>&1
      sleep 2
    done ) &
  PIDS="$PIDS $!"
  echo "  ok    $label -> localhost:$lport"
}

echo "Starting port-forwards..."
forward Grafana      monitoring monitoring-grafana                        3001 80
forward Prometheus   monitoring monitoring-kube-prometheus-prometheus     9090 9090
forward Alertmanager monitoring monitoring-kube-prometheus-alertmanager   9093 9093
forward ArgoCD       argocd     argocd-server                             8080 443

GRAFANA_PW=$(secret monitoring monitoring-grafana admin-password)
ARGO_PW=$(secret argocd argocd-initial-admin-secret password)

cat <<OUT

=========================================================
 Grafana       http://localhost:3001
               user: admin   password: ${GRAFANA_PW:-(not found)}
               (Explore -> Loki for logs)

 Prometheus    http://localhost:9090      (no login)
 Alertmanager  http://localhost:9093      (no login)

 ArgoCD        https://localhost:8080     (accept the browser certificate warning)
               user: admin   password: ${ARGO_PW:-(not found: secret may have been deleted)}
=========================================================
 Forwards reconnect automatically. Press Ctrl-C to stop them all.

OUT

wait
