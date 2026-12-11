#!/usr/bin/env bash
#
# post-create.sh — Finish bringing Project Forge up after create-all.sh
#
# Does the steps create-all.sh leaves manual:
#   1. Trigger CI for sample-api, greeting-service and signed-demo (build, scan, sign, push)
#   2. Wait for all three runs (nothing is built or pushed from this machine)
#   3. Restart the service deployments so pods re-pull immediately
#   4. Wait for the ArgoCD Applications to be Healthy + Synced
#   5. Print the ArgoCD admin password and the port-forward command
#
# Usage:
#   ./post-create.sh
#   ./post-create.sh --skip-wait                            # don't wait for ArgoCD health

set -o pipefail

SKIP_WAIT=false
for arg in "$@"; do
  case "$arg" in
    --skip-wait) SKIP_WAIT=true ;;
    *) echo "Unknown flag: $arg" >&2; exit 1 ;;
  esac
done

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REGION="$(aws configure get region 2>/dev/null)"
REGION="${REGION:-us-east-1}"
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text 2>/dev/null)"
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"
GITHUB_OWNER="SiliasOdion809"

# Fallback tags if they can't be read from the manifests
SAMPLE_API_TAG_DEFAULT="v0.1.1"
GREETING_TAG_DEFAULT="v0.1.0"

SAMPLE_API_SRC="$REPO_ROOT/live/addons/apps/sample-api"
GREETING_SRC="${GREETING_SRC:-}"

log()  { printf '\n\033[1;34m==>\033[0m %s\n' "$1"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$1"; }
err()  { printf '\033[1;31m[fail]\033[0m %s\n' "$1"; }

if [ -z "$ACCOUNT_ID" ]; then
  err "Could not determine AWS account — check your credentials."
  exit 1
fi

# Read the image tag for a service from its base deployment.yaml, else use the default.
tag_from_manifest() {
  local service="$1" default="$2" file tag
  file="$(find "$REPO_ROOT/live/addons/apps" -path "*${service}*" -name deployment.yaml 2>/dev/null | head -n 1)"
  if [ -n "$file" ]; then
    tag="$(grep -E "image:.*project-forge/${service}:" "$file" | head -n 1 | sed -E 's/.*:([^:[:space:]]+)[[:space:]]*$/\1/')"
  fi
  echo "${tag:-$default}"
}

image_exists() {
  aws ecr describe-images --region "$REGION" \
    --repository-name "project-forge/$1" --image-ids imageTag="$2" >/dev/null 2>&1
}

build_and_push() {
  local service="$1" src="$2" tag="$3"
  local image="$REGISTRY/project-forge/$service:$tag"

  if image_exists "$service" "$tag"; then
    warn "$service:$tag already exists in ECR (tags are immutable) — skipping build."
    return 0
  fi
  if [ ! -f "$src/Dockerfile" ]; then
    err "No Dockerfile found in $src"
    return 1
  fi

  log "Building and pushing $image"
  docker buildx build --platform linux/amd64 -t "$image" --push "$src"
}

# 1. Build, scan, sign and push through CI. Kyverno denies project-forge
#    images that CI did not sign, so nothing is built or pushed from here.
command -v gh >/dev/null 2>&1 || { err "gh CLI is required to trigger CI"; exit 1; }

trigger_ci() {
  local repo="$1" workflow="$2" before after i
  before="$(gh run list -R "$repo" --workflow "$workflow" --limit 1 --json databaseId -q '.[0].databaseId' 2>/dev/null)"
  log "Triggering $workflow in $repo"
  gh workflow run "$workflow" -R "$repo" --ref main || { err "Could not trigger $workflow in $repo"; return 1; }
  after="$before"
  for i in $(seq 1 30); do
    sleep 2
    after="$(gh run list -R "$repo" --workflow "$workflow" --limit 1 --json databaseId -q '.[0].databaseId' 2>/dev/null)"
    [ -n "$after" ] && [ "$after" != "$before" ] && break
  done
  if [ -z "$after" ] || [ "$after" = "$before" ]; then
    err "No new $workflow run appeared in $repo"
    return 1
  fi
  gh run watch "$after" -R "$repo" --exit-status || { err "$repo $workflow run $after failed"; return 1; }
}

trigger_ci "$GITHUB_OWNER/Project-Forge" build-sample-api.yml || exit 1
trigger_ci "$GITHUB_OWNER/greeting-service" build.yml || exit 1
trigger_ci "$GITHUB_OWNER/signed-demo" build.yml || exit 1

# 3. Restart deployments so pods re-pull instead of waiting out ImagePullBackOff
log "Restarting service deployments"
for svc in sample-api greeting-service signed-demo; do
  for env in dev staging prod; do
    kubectl rollout restart "deployment/$svc" -n "$env" 2>/dev/null \
      && echo "  restarted $svc in $env" \
      || echo "  (skipped $svc in $env — not found yet)"
  done
done

# 4. Wait for ArgoCD apps to be Healthy + Synced
if [ "$SKIP_WAIT" = false ]; then
  log "Waiting for ArgoCD Applications to be Healthy + Synced (up to ~10 min)"
  ALL_GOOD=false
  for i in $(seq 1 60); do
    kubectl get applications -n argocd --no-headers 2>/dev/null \
      | grep -E "sample-api|greeting-service|signed-demo" > /tmp/forge-apps.txt
    TOTAL="$(wc -l < /tmp/forge-apps.txt | tr -d ' ')"
    GOOD="$(grep -c "Synced.*Healthy" /tmp/forge-apps.txt)"
    echo "  $GOOD/$TOTAL healthy+synced"
    if [ "$TOTAL" -gt 0 ] && [ "$GOOD" -eq "$TOTAL" ]; then
      ALL_GOOD=true
      break
    fi
    sleep 10
  done
  kubectl get applications -n argocd
  if [ "$ALL_GOOD" = false ]; then
    warn "Not everything is healthy yet — check: kubectl get pods -A | grep -E 'sample-api|greeting-service|signed-demo'"
  fi
fi

# 5. ArgoCD access info
log "ArgoCD access"
echo "  Port-forward (run in its own terminal tab):"
echo "    kubectl port-forward svc/argocd-server -n argocd 8080:443"
echo "  Username: admin"
echo -n "  Password: "
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" 2>/dev/null | base64 -d
echo
echo "  URL: https://localhost:8080"

echo
BASTION_ID="$(cd "$REPO_ROOT/live/bastion" && terraform output -raw instance_id 2>/dev/null)" || BASTION_ID=""
RDS_HOST="$(aws rds describe-db-instances --query 'DBInstances[0].Endpoint.Address' --output text 2>/dev/null)" || RDS_HOST=""
if [ -z "$BASTION_ID" ]; then BASTION_ID="<bastion-instance-id>"; fi
if [ -z "$RDS_HOST" ] || [ "$RDS_HOST" = "None" ]; then RDS_HOST="<rds-endpoint>"; fi

cat <<EOF

==> Done. Remaining steps

  A. Start the SSM tunnel to RDS (leave this terminal open):
       aws ssm start-session \\
         --target "$BASTION_ID" \\
         --document-name AWS-StartPortForwardingSessionToRemoteHost \\
         --parameters "\$(jq -nc --arg h '$RDS_HOST' '{host:[\$h],portNumber:["5432"],localPortNumber:["5432"]}')"

  B. In a NEW terminal (outside the Python venv), start Backstage:
       cd ../forge-backstage
       export POSTGRES_HOST=localhost POSTGRES_PORT=5432 POSTGRES_USER=backstage_admin POSTGRES_DB=backstage
       export POSTGRES_PASSWORD=\$(aws secretsmanager get-secret-value --secret-id project-forge/backstage/db-credentials --query SecretString --output text | jq -r .password)
       export GITHUB_TOKEN=<classic PAT: repo + workflow>
       corepack enable && yarn start
     sample-api and greeting-service are declared in app-config.yaml, so they
     appear in the catalog automatically.

  C. Verify:
       kubectl get pods -A | grep -E "sample-api|greeting|signed-demo"
       kubectl get imagevalidatingpolicies
       kubectl -n argocd get applications
     If pods are still stuck once CI has pushed the signed images:
       for ns in dev staging prod; do kubectl -n \$ns rollout restart deploy/sample-api deploy/greeting-service deploy/signed-demo; done

  D. Open the platform UIs and see their logins (Grafana, Prometheus, Alertmanager, ArgoCD):
      ./scripts/open-ui.sh
    Grafana opens on http://localhost:3001 (Backstage uses 3000).
    Backstage (step B) serves on http://localhost:3000, its API on http://localhost:7007
    (Backstage defaults; check app-config.yaml if you changed them).

EOF