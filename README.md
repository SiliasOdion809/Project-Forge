# Project Forge
 
A self-service Internal Developer Platform (IDP) built from scratch on AWS — designed to demonstrate the kind of platform-engineering work that lets developers ship infrastructure and applications safely, without needing to touch Terraform or `kubectl` directly.
 
Forge is built in phases, each one a working, independently-verifiable piece of infrastructure — not a toy demo. Every phase is provisioned with Terraform, backed by remote state, and documented with the actual design tradeoffs made along the way.
 
---
 
## Tech Stack
 
![Terraform](https://img.shields.io/badge/Terraform-844FBA?style=flat&logo=terraform&logoColor=white)
![AWS](https://img.shields.io/badge/AWS-232F3E?style=flat&logo=amazonaws&logoColor=white)
![Kubernetes](https://img.shields.io/badge/Kubernetes-326CE5?style=flat&logo=kubernetes&logoColor=white)
![Amazon EKS](https://img.shields.io/badge/Amazon_EKS-FF9900?style=flat&logo=amazoneks&logoColor=white)
![ArgoCD](https://img.shields.io/badge/ArgoCD-EF7B4D?style=flat&logo=argo&logoColor=white)
![Backstage](https://img.shields.io/badge/Backstage-9BF0E1?style=flat&logo=backstage&logoColor=black)
![GitHub Actions](https://img.shields.io/badge/GitHub_Actions-2088FF?style=flat&logo=githubactions&logoColor=white)
 
---
 
## Why this project exists
 
Most infrastructure portfolios stop at "I can deploy an app to Kubernetes." Forge goes further: it's the platform other engineers would use to ship *their* services safely — self-service provisioning, GitOps delivery, security enforced at admission, real observability with SLOs, cost visibility, and a resilience test with actual numbers. Each phase below is built to reflect what a mid-size engineering org's platform team is actually hired to do.
 
---
 
## Roadmap
 
- [x] **Phase 1 — Foundation**: VPC, EKS cluster, node group, IRSA-ready OIDC provider (see below)
- [x] **Phase 2 — GitOps delivery**: ArgoCD (App-of-Apps pattern), ApplicationSets for dev→staging→prod promotion
- [x] **Phase 3 — Self-service layer**: Backstage portal, golden-path service template, auto-populated service catalog
- [x] **Phase 4 — Security**: Kyverno admission policies, signed supply chain (Trivy gate, SPDX SBOM, Cosign keyless signing) and signature verification at admission
- [ ] **Phase 5 — Observability** *(in progress)*: Prometheus/Grafana, Loki + Alloy and SLOs with burn-rate alerting are built; OpenTelemetry collector and tracing are not built yet
- [ ] **Phase 6 — FinOps**: OpenCost/Kubecost, Karpenter for cost-aware autoscaling
- [ ] **Phase 7 — Resilience capstone**: Chaos Mesh fault injection, documented incident response
---
 
## Repository structure
 
```
Project-Forge/
├── bootstrap/                 # One-time: Terraform state backend (S3 + DynamoDB)
├── live/
│   ├── network/               # Root module: VPC, subnets, NAT/IGW
│   ├── cluster/               # Root module: EKS cluster + node group
│   ├── kyverno-irsa/          # (Phase 4) IAM role (IRSA) so Kyverno admission can read ECR
│   ├── ecr/                   # Root module: ECR repositories (sample-api, greeting-service)
│   ├── github-oidc/           # (Phase 4) GitHub Actions OIDC provider + CI role for pushing to ECR
│   ├── addons/                # ArgoCD, ingress, cert-manager, app-of-apps + ApplicationSets
│   │   └── kyverno-policies/  # (Phase 4) Admission policies, incl. verify-image-signatures
│   ├── rds/                   # (Phase 3) RDS Postgres for Backstage, reached via SSM bastion
│   └── bastion/               # SSM-only bastion host for the RDS tunnel
├── modules/
│   ├── vpc/                   # Reusable VPC module
│   ├── eks/                   # Reusable EKS module
│   ├── ecr/                   # Reusable ECR module
│   ├── rds/                   # Reusable RDS module
│   └── bastion/               # SSM-only bastion (no SSH, no public IP)
├── templates/
│   └── fastapi-service/       # (Phase 3) golden-path Backstage scaffolder template
│       ├── skeleton/          # New service's own repo: FastAPI app, Dockerfile, release.env, signed build.yml, catalog-info.yaml
│       ├── gitops-skeleton/   # Kustomize manifests + ApplicationSet merged into this repo via PR
│       └── template.yaml      # Backstage Template definition (parameters + steps)
├── catalog/                   # Backstage catalog entries
├── .github/workflows/         # build-sample-api.yml (signed build) + golden-path PR auto-merge
├── create-all.sh              # Rebuild the platform: Terraform layers, ArgoCD, root-app
├── post-create.sh             # Trigger CI for sample-api, greeting-service + signed-demo, wait, restart pods
└── destroy-all.sh             # Tear everything down
```
 
*(Backstage itself lives in a separate repo, `forge-backstage`, since it's an app the platform runs rather than infrastructure Forge provisions — see Phase 3 below.)*
 
---
 
## Phase 1: Foundation — VPC & EKS Cluster
 
This phase provisions the core AWS infrastructure Forge runs on: an isolated network and a managed Kubernetes control plane, built entirely with Terraform and backed by remote state.
 
### Architecture
 
```
                     ┌─────────────────────────────┐
                     │           AWS Account         │
                     │                                │
                     │   ┌────────────────────────┐   │
                     │   │   VPC (10.0.0.0/16)     │   │
                     │   │                          │   │
                     │   │  ┌───────────────────┐  │   │
                     │   │  │  Public Subnets    │  │   │
                     │   │  │  (us-east-1a/1b)   │  │   │
                     │   │  │  NAT Gateway, IGW   │  │   │
                     │   │  └─────────┬──────────┘  │   │
                     │   │            │              │   │
                     │   │  ┌─────────▼──────────┐  │   │
                     │   │  │  Private Subnets    │  │   │
                     │   │  │  (us-east-1a/1b)    │  │   │
                     │   │  │  EKS Node Group     │  │   │
                     │   │  └────────────────────┘  │   │
                     │   └────────────────────────┘   │
                     │                                │
                     │   EKS Control Plane (managed)  │
                     │   OIDC Provider (IRSA-ready)    │
                     └─────────────────────────────┘
```
 
### What's provisioned
 
| Component | Details |
|---|---|
| **State backend** | S3 bucket (versioned, encrypted, public access blocked) + DynamoDB table for state locking |
| **Networking** | 1 VPC, 2 public + 2 private subnets across two AZs, 1 Internet Gateway, 1 NAT Gateway (single NAT for cost efficiency — see tradeoffs below) |
| **Compute** | EKS cluster (control plane) + one managed node group in private subnets |
| **Identity** | OIDC provider attached to the cluster, enabling IAM Roles for Service Accounts (IRSA) for later phases (ArgoCD, cert-manager, Kyverno) |
 
### Design decisions & tradeoffs
 
- **Single NAT Gateway, not one per AZ** — reduces cost (~$32/mo per additional NAT) at the expense of losing AZ-level fault isolation for outbound traffic. Acceptable for a portfolio/dev-grade environment; a production system would use one NAT per AZ.
- **Nodes in private subnets only** — no direct internet exposure for worker nodes; outbound traffic routes through the NAT Gateway.
- **Two root modules, one state bucket** — `live/network` and `live/cluster` are separate Terraform root modules with independent state files (`network/terraform.tfstate`, `cluster/terraform.tfstate`) in the same S3 bucket, connected via `terraform_remote_state`. This avoids a structural limitation where Kubernetes/Helm provider resources can't safely depend on data from EKS resources created in the same `apply` run.
- **EKS API authentication mode** — cluster uses AWS's newer Access Entries model (`authentication_mode = "API"`) instead of the legacy `aws-auth` ConfigMap, with `bootstrap_cluster_creator_admin_permissions = true` set explicitly to guarantee the creating IAM identity gets cluster-admin access.
### Reproducing this phase
 
```bash
# 1. Bootstrap the state backend (one-time, per AWS account)
cd bootstrap
terraform init && terraform apply
 
# 2. Update the bucket name in live/network/backend.tf and live/cluster/backend.tf
#    (backend config can't reference Terraform variables, so this is manual)
 
# 3. Provision the network
cd ../live/network
terraform init && terraform apply
 
# 4. Provision the cluster (reads network outputs via remote state)
cd ../cluster
terraform init && terraform apply
 
# 5. Configure kubectl access
aws eks update-kubeconfig --region us-east-1 --name project-forge
kubectl get nodes
```
 
**Note:** EKS cluster creation takes ~13–15 minutes; node group creation is typically 2–3 minutes but can take longer depending on account-level EC2 service quotas.
 
---
 
## Phase 2: GitOps Delivery — ArgoCD & Environment Promotion
 
This phase installs ArgoCD and demonstrates the App-of-Apps + ApplicationSet pattern with a real deployed service — not a placeholder.
 
### What's provisioned
 
| Component | Details |
|---|---|
| **Container registry** | ECR repository (`project-forge/sample-api`), Terraform-managed — immutable tags, scan-on-push, 10-image lifecycle policy |
| **GitOps controller** | ArgoCD, installed via official manifests, App-of-Apps root (`root-app`) watching `live/addons/apps/` |
| **Sample service** | `sample-api` — a FastAPI backend with `/health`, `/`, `/api/v1/items`, built as a multi-stage Docker image, pushed to the ECR repo above |
| **Environment promotion** | Kustomize base + `dev`/`staging`/`prod` overlays (namespace-per-environment, replica counts 1/2/3), driven by a single `ApplicationSet` (list generator) — one commit updates all three environments automatically |
 
### Architecture
 
```
Git push → ArgoCD detects change → auto-sync → cluster reconciles
                                          │
                      ┌───────────────────┼───────────────────┐
                      ▼                   ▼                   ▼
                 dev namespace     staging namespace      prod namespace
                 replicas: 1       replicas: 2            replicas: 3
                 sample-api:v0.1.2 sample-api:v0.1.2     sample-api:v0.1.2
```
 
One image, one Git commit, three environments — that's the actual point of this pattern: promotion means bumping a tag in Git, not redeploying by hand.
 
### Design decisions & tradeoffs
 
- **Immutable ECR tags** — once pushed, a tag can never be overwritten, preventing silent image swaps. This is why promotion happens via explicit version bumps (`v0.1.0` → `v0.1.1`) in the Kustomize base, not a floating `latest` tag.
- **Multi-stage Docker build, non-root user** — keeps build tooling out of the runtime image and avoids running the container as root, a baseline practice that later becomes enforceable policy in Phase 4 (Kyverno).
### Incidents & what they taught
 
Two real production-grade failures happened building this phase, both left in as-is because they're more instructive than a clean run:
 
**1. Cross-platform image mismatch.** Images built on Apple Silicon (`arm64`) failed to run on EKS's `amd64` node group — `ImagePullBackOff` with "no match for platform in manifest." Fixed with `docker buildx build --platform linux/amd64 --push`. A common, real gotcha for anyone developing on Apple Silicon and deploying to x86 cloud infrastructure.
 
**2. CRD deletion cascade.** The ApplicationSet CRD initially failed to install via plain `kubectl apply` (metadata annotation exceeded Kubernetes' 256KB limit). The first fix attempt, `kubectl replace --force`, deletes-then-recreates rather than patching — this triggered a cascading delete of the entire ArgoCD stack and a stuck-finalizer deadlock (the CRD couldn't finish deleting because the controller that processes its finalizers had itself just been deleted). Recovered by reinstalling via `kubectl apply --server-side`, which is the correct way to apply large CRDs without triggering delete-then-recreate semantics.
 
### Reproducing this phase
 
```bash
# 1. Provision the ECR repository
cd live/ecr
terraform init && terraform apply
 
# 2. Build and push the sample-api image (must target linux/amd64 — see incident notes above)
cd ../addons/apps/sample-api
docker buildx build --platform linux/amd64 \
  -t <account-id>.dkr.ecr.us-east-1.amazonaws.com/project-forge/sample-api:v0.1.1 \
  --push .
 
# 3. Install ArgoCD (server-side apply — required for the ApplicationSet CRD, see incident notes)
kubectl create namespace argocd
kubectl apply --server-side -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
 
# 4. Apply the App-of-Apps root — this auto-syncs everything else,
#    including the sample-api ApplicationSet, with no further manual kubectl needed
kubectl apply -f live/addons/argocd/root-app.yaml
```
 
> **Superseded in Phase 4:** step 2 above (building and pushing the image by hand) is how Phase 2 worked. Kyverno now denies any `project-forge/*` image that was not signed by its repository's CI workflow, so a hand-pushed image will not run. Build and sign it with CI instead: `gh workflow run build-sample-api.yml --ref main` (see Phase 4).

---
 
## Phase 3: Self-Service Layer — Backstage, Golden Path, GitOps Automation
 
Phases 1 and 2 proved Forge could run infrastructure reliably. Phase 3 turns it into something other engineers could actually *use*: a developer portal with a real, auto-populated service catalog, and a golden-path template that takes a developer from "I need a new service" to running pods across dev/staging/prod — without ever touching Terraform, `kubectl`, or ArgoCD directly. This is the difference between "infrastructure that works" and "a platform that onboards people."
 
### What's provisioned
 
| Component | Details |
|---|---|
| **Developer portal** | [Backstage](https://backstage.io), run locally for now (see tradeoffs below), backed by a real Terraform-provisioned RDS Postgres instance, reached over an SSM port-forwarding tunnel — no public ingress, no SSH key, no bastion with a public IP |
| **Database** | `live/rds` (root module) + `modules/rds` (reusable module): a single-AZ RDS Postgres instance in the private subnets, credentials in AWS Secrets Manager |
| **Bastion access** | `modules/bastion`: a minimal EC2 instance with no public IP and no SSH, reachable only via AWS Systems Manager Session Manager, used purely to port-forward a local connection to RDS |
| **Service catalog** | Auto-populated via a `catalog-info.yaml` Component entity committed alongside each service's own source code; `sample-api` (Phase 2) and `greeting-service` (scaffolded via the golden path) are both registered |
| **Golden-path template** | `fastapi-service` — a Backstage Software Template (`templates/fastapi-service/template.yaml`) that, from one form, creates a brand-new GitHub repository for the service, opens a GitOps pull request into this repo with the service's Kustomize manifests and ApplicationSet, and registers the new service in the catalog |
| **Zero-touch GitOps merge** | `.github/workflows/auto-merge-golden-path-prs.yml` — a GitHub Actions workflow in this repo that auto-merges pull requests opened by the template, gated by a branch-naming convention (`add-<service>-service`), so onboarding a new service requires no manual PR approval |
| **Demo services** | `sample-api` (hand-built in Phase 2) and `greeting-service` (fully scaffolded through the golden path, end to end, as the template's proof-of-concept) — both running Healthy/Synced across dev, staging and prod |
 
### Architecture
 
```
Developer opens Backstage → "Create" → fastapi-service template
                                        │
                       fills in: serviceName, description,
                       owner, port, target repo
                                        │
              ┌─────────────────────────┼─────────────────────────┐
              ▼                         ▼                         ▼
     1. New GitHub repo          2. GitOps PR opened        3. Catalog entry
        created                     into Project-Forge          registered
        (service source,            (branch: add-<svc>-         in Backstage
         Dockerfile,                 service)
         catalog-info.yaml)               │
                                 4. Auto-merge workflow
                                    (gated on branch name)
                                          │
                                          ▼
                                 live/addons/apps/<service>/
                                 (Kustomize base + overlays
                                  + ApplicationSet)
                                          │
                                 5. ArgoCD's root-app (App-of-Apps,
                                    prune: true, selfHeal: true)
                                    auto-discovers the new
                                    ApplicationSet
                                          │
                       ┌──────────────────┼──────────────────┐
                       ▼                  ▼                  ▼
                 dev namespace      staging namespace    prod namespace
                                          │
                                 6. CI: build, scan, sign, push
                                    the container image to ECR
                                    (ECR repo added via a second
                                    module block in live/ecr)
                                          │
                                          ▼
                                 pods flip Healthy + Synced
```
 
Steps 1–5 are genuinely zero-touch — a developer fills in one form and the repo, PR, merge, and ArgoCD registration all happen without anyone clicking "approve" or running `kubectl apply`. Step 6 (image build/push) was deliberately manual when this phase shipped; Phase 4 automated it with CI (see tradeoffs below and Phase 4).
 
### Design decisions & tradeoffs
 
- **GitOps PR + auto-merge, not a direct push to `main`.** Backstage's built-in scaffolder actions can't push straight to `main` of an existing repository — `publish:github:pull-request` only opens a pull request. Rather than leaving "merge the PR" as a manual step, a scoped GitHub Actions workflow auto-merges PRs that match the template's branch-naming convention. This keeps the onboarding flow genuinely self-service while still leaving a normal, auditable commit history on `main` — closer to how a real platform team would actually want this to behave than either "fully silent" (no record of what changed) or "a human has to click merge every time" (defeats the point of self-service).
- **Backstage runs locally, not in-cluster, for now.** Containerizing Backstage and deploying it through the same ArgoCD pattern used for application services is a natural next step. It's deferred here deliberately, to keep this phase's scope focused on the self-service *workflow* (template → repo → GitOps PR → catalog) rather than Backstage's own deployment.
- **Image build/push was a manual step per new service.** The golden-path template doesn't yet wire up CI to build and push the container image automatically — a newly scaffolded service's pod sits in `ImagePullBackOff` until its ECR repository is created (via Terraform) and an image is built and pushed. The template's own generated `README.md` documents this explicitly so it's never a surprise. Wiring this into CI (so the golden path really is code-to-running-pods with zero manual steps) is the natural extension of this phase, and a good candidate to pull forward alongside Phase 4's security gating (image signing, SBOM, vulnerability scanning all need to hook into this same build step anyway). **Resolved in Phase 4:** the template now ships a `build.yml` workflow and a `release.env`, so a generated service builds, scans, signs and pushes its image whenever `build.yml` runs on `main`. The ECR repository module block in `live/ecr` is the only step still done by hand.
### Incidents & what they taught
 
Two real failures surfaced while building this phase, both left documented in detail because they were genuinely instructive, not just "oops, typo":
 
**1. Cookiecutter naming convention used with the wrong scaffolder action.** The GitOps skeleton's folders and files were originally named using Backstage's `__serviceName__` cookiecutter-style convention (e.g. `live/addons/apps/__serviceName__/`). But the template's steps use the `fetch:template` action, not `fetch:cookiecutter` — and `fetch:template` only renders Nunjucks placeholders (`${{ values.serviceName }}`) inside file *content*, not inside file or directory *names* via the double-underscore convention.
 
   The first full end-to-end test (service name `hello-service`) made this failure mode genuinely confusing: Backstage reported all 5 steps green, the GitOps PR opened and auto-merged exactly as designed, and the generated files' *content* was correctly templated — the ApplicationSet's `metadata.name` and `path` fields both correctly said `hello-service`. Only the literal on-disk folder name was still `__serviceName__`. ArgoCD then failed with:
```
ComparisonError: ... app path does not exist
```
   because the path ArgoCD was told to sync from (`live/addons/apps/hello-service/k8s/overlays/dev`) genuinely didn't exist — the real folder was `live/addons/apps/__serviceName__/...`.
 
   **Fix:** renamed the skeleton's folders and files to use the literal `${{ values.serviceName }}` template expression as the path segment itself (which `fetch:template` *does* support for path templating), e.g. `mv '__serviceName__' '${{ values.serviceName }}'`. Also had to clean up the broken `hello-service` artifacts properly: deleting the generated ArgoCD Applications by hand didn't stick, because `root-app`'s `prune: true, selfHeal: true` policy kept recreating them from the still-present (broken) files in Git — the fix had to happen at the Git level (`git rm` the broken paths, commit, push), letting ArgoCD's next sync prune the ApplicationSet and cascade-delete its generated Applications for good.
 
   Re-verified clean with a second full run (`greeting-service`), which came up `Synced`/`Healthy` on the first try, confirming the fix.
 
**2. Backstage ↔ RDS over an SSM tunnel needed real connectivity debugging.** Getting Backstage's backend talking to its RDS database reliably took working through several layered issues: the `libpq`/`psql` client not being on `PATH` in fresh terminal sessions; a stale `session-manager-plugin` process left running from a previous tunnel attempt, silently preventing a new one from binding; and, at one point, an SSM `start-session --parameters` payload with a trailing whitespace character accidentally baked into the RDS hostname, causing the agent to accept the session and then immediately close it — a failure mode that looked identical to "server closed the connection unexpectedly" and took checking the raw JSON parameters character-by-character to catch. Rebuilding the parameters string programmatically from clean shell variables (rather than hand-editing a wrapped JSON blob) made this reproducible and fixed for good.
 
   A related, separate incident: the RDS instance's catalog data was unexpectedly found completely empty (`\dt` returned "Did not find any tables") partway through this phase. `aws rds describe-db-instances` showed the instance's `InstanceCreateTime` was from earlier the same day — meaning the instance had been recreated at some point, wiping prior state, even though no intentional `terraform apply` against `live/rds` was recalled since initial setup. Recovery was straightforward (Backstage's own knex migrations rebuild the catalog schema automatically on startup, and `sample-api` was re-registered from its `catalog-info.yaml`), but the root cause of the recreation itself was never conclusively identified — left here as an open, honestly-documented gap rather than a confident but unverified explanation.
 
### Reproducing this phase
 
```bash
# 1. Provision RDS Postgres for Backstage (and the SSM-only bastion, if not already up)
cd live/rds
terraform init && terraform apply
 
# 2. Start an SSM port-forwarding tunnel to RDS (no public ingress, no SSH)
aws ssm start-session \
  --target <bastion-instance-id> \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters "{\"host\":[\"<rds-endpoint>\"],\"portNumber\":[\"5432\"],\"localPortNumber\":[\"5432\"]}"
 
# 3. Run Backstage locally (separate repo: forge-backstage)
cd ../../forge-backstage
export POSTGRES_HOST=localhost POSTGRES_PORT=5432 \
       POSTGRES_USER=backstage_admin POSTGRES_DB=backstage
export POSTGRES_PASSWORD=$(aws secretsmanager get-secret-value \
  --secret-id project-forge/backstage/db-credentials \
  --query SecretString --output text | jq -r .password)
export GITHUB_TOKEN=<classic PAT with repo + workflow scopes>
yarn start
 
# 4. In the Backstage UI: Create → FastAPI Service
#    Fill in: service name, description, owner, port, and the target
#    repo owner/name. This one form:
#      - creates a brand-new GitHub repo for the service
#      - opens a GitOps PR into Project-Forge (auto-merged by the
#        workflow in .github/workflows/auto-merge-golden-path-prs.yml)
#      - registers the new service in the Backstage catalog
#    ArgoCD then picks up the new ApplicationSet automatically — no
#    manual kubectl or argocd CLI step required.
 
# 5. One manual step per new service: its ECR repository (Terraform).
#    The image itself is built, scanned, signed and pushed by CI (Phase 4);
#    Kyverno rejects an image that was pushed by hand.
cd live/ecr   # add a new module block pointing at modules/ecr for the new service
terraform apply
cd -
gh workflow run build.yml -R <owner>/<service> --ref main   # first signed image
```
 
---
 
## Phase 4: Security — Signed Supply Chain & Admission Control

Phases 1–3 let a developer go from a form to running pods. Phase 4 asks the harder question: *should those pods be allowed to run?* Every image in Forge is now built, vulnerability-scanned, SBOM'd and cryptographically signed by CI, and the cluster refuses to start any `project-forge/*` image that was not signed by its own repository's CI workflow. A hand-pushed image is rejected at admission — being present in the registry is not enough to be trusted.

### What's provisioned

| Component | Details |
|---|---|
| **Signed build pipeline** | `.github/workflows/build-sample-api.yml` for `sample-api`, and the golden-path template's `build.yml` for every generated service. On every push to `main`: build the image, Trivy scan, generate an SPDX SBOM, push to ECR, sign with Cosign. Releases are driven by a `release.env` file (`service=` / `version=`) |
| **Vulnerability gate** | Trivy fails the build on fixable HIGH/CRITICAL findings. The scan runs *before* the push, so a failing image never reaches ECR and is never signed |
| **Keyless signing** | Cosign keyless: GitHub's OIDC token proves which workflow ran, Sigstore issues a short-lived certificate, and the signature is recorded in the Rekor transparency log. No signing key to store or rotate. The signer identity is the workflow reference (`…/<repo>/.github/workflows/<file>@refs/heads/main`) |
| **CI → AWS trust** | `live/github-oidc`: GitHub Actions OIDC provider plus the `project-forge-ci` role, with an `ecr-push` policy scoped to `project-forge/*` — no long-lived AWS keys in GitHub |
| **Admission control** | Kyverno (ArgoCD-managed Helm chart) with policies in `live/addons/kyverno-policies/`: baseline policies (no `latest` tags, resource requirements, non-root containers) and `verify-image-signatures`, an `ImageValidatingPolicy` for every image under `project-forge/*` |
| **Registry access for Kyverno** | `live/kyverno-irsa`: an IAM role bound by IRSA to the `kyverno-admission-controller` service account, so admission can resolve digests and fetch signatures from ECR |

### Architecture

```
git push to main
      │
      ▼
GitHub Actions  (build.yml / build-sample-api.yml)
  build → Trivy gate → SBOM → push to ECR → Cosign sign (keyless)
          fixable HIGH/CRITICAL                 │            │
          fails the run                         ▼            ▼
                                        immutable tag   signature in ECR
                                                        + Rekor log entry

ArgoCD syncs a manifest (tag bump)  →  Pod is created
                                          │
                                          ▼
                              Kyverno admission (verify-image-signatures)
                              1. resolve tag → digest (pod runs tag@sha256:…)
                              2. verify the Cosign signature against the
                                 allowed workflow identity
                                          │
                       ┌──────────────────┴──────────────────┐
                       ▼                                     ▼
          signed by <owner>/<repo>                 unsigned or wrong identity
          build.yml on main → admitted             → denied at admission
```

### Proof it works

With the policy in `Deny`, a signed image is admitted and an unsigned one is not. Restarting `greeting-service` (built and signed by CI as `v0.1.1`) rolled out normally. Applying a pod that runs the hand-pushed, unsigned `greeting-service:v0.1.0` was rejected:

```
admission webhook "ivpol.validate.kyverno.svc-fail-finegrained-verify-image-signatures"
denied the request: Policy verify-image-signatures failed: Image must be signed by its
repository CI workflow on main.; verification details: image
"<account-id>.dkr.ecr.us-east-1.amazonaws.com/project-forge/greeting-service:v0.1.0@sha256:fcb155…",
attestor "cosign": failed to verify cosign signatures: no signatures found
```

All running `sample-api`, `signed-demo` and `greeting-service` pods carry a pinned `tag@sha256:…` reference, which is how the admission controller resolved them.

### Design decisions & tradeoffs

- **Audit first, then Deny.** The policy ran in `Audit` while services were retrofitted, and flipped to `Deny` only once every running image was signed. That ordering paid off: audit mode is what exposed the one-identity limit below before it could block a single pod.
- **Keyless, with the workflow as the identity.** There are no keys to leak or rotate. The tradeoff is that signing metadata (repository and workflow names) lands in the public Rekor log, which is fine for public repositories but worth knowing.
- **One identity, one regexp.** Kyverno 1.20 accepts a single keyless identity per attestor. One `subjectRegExp` matches `sample-api`'s workflow *or* any `build.yml` in a lowercase-named repo under the account, on `refs/heads/main`. The tradeoff: trust is account-wide for `build.yml` on a protected `main`, not per service. Tightening it means per-service policies.
- **Trust rests on `main` and branch protection.** Generated repositories get a protected `main`, so a signature from `main` implies the change went through the PR path. The CI role's AWS trust has the same shape: any repo of the account, on `main`, may push into `project-forge/*`.
- **Gate on *fixable* HIGH/CRITICAL only.** Findings with no available fix can't be acted on and would only train people to bypass the gate. The gate itself is never lowered to get a build through.
- **Digests, not tags.** `mutateDigest` and `verifyDigest` are on, and ECR tags are immutable, so what is verified is exactly what runs.
- **Admission is the control; background scanning is off.** Only the admission controller has ECR credentials, so a background scan could never verify anything and only produced 401 noise. `evaluation.background` is disabled on this policy.
- **`failurePolicy: Fail` with a single admission replica.** Fail-closed is the secure default, but an outage of the admission controller blocks Pod creation. Running more than one replica is the obvious next hardening step.
- **Pods only.** The policy matches `pods` and the controller autogen rules are disabled, so every Pod is checked at creation, including those created by Deployments after a restart.
- **The ECR repository per service is still a manual Terraform step** (a module block in `live/ecr`). Everything after it is automated.
- **Releasing is two commits.** Bump `version=` in the service repo's `release.env` so CI builds, scans and signs the new tag; then bump the tag in the GitOps manifest. Doing it in the other order leaves pods in `ImagePullBackOff`.

### Incidents & what they taught

**1. Kyverno refused the two-identity policy.** Widening verification from `sample-api` to all of `project-forge/*` needed a second signer identity, so the policy listed two. Admission then failed every verification with `unsupported: multiple identities are not supported at this time`. Because the policy was still in `Audit`, nothing was blocked — it surfaced as `PolicyViolation` events on freshly created pods. The fix was one `subjectRegExp` that covers both workflows, and the lesson was to read the admission controller's own log rather than infer from policy reports.

**2. Policy reports lied about admission.** Right after widening the policy, reports showed `error: 401 Unauthorized` for `sample-api` and `does not have a digest` for the other services. The 401s came from Kyverno's background scanner, which has no ECR credentials (only the admission controller has the IRSA role); the digest failures were old tag-only pods that predated the policy. Neither said anything about admission. Disabling background evaluation for this policy removed the noise, and fresh pods then showed what admission actually decided.

**3. The template rendered the workflow it was supposed to ship.** Backstage's `fetch:template` renders `${{ … }}`, which is also GitHub Actions' expression syntax. The generated `build.yml` came out with empty values (`IDENTITY: /`, and Trivy failing with `could not parse reference: .`). `copyWithoutRender: [.github/**]` had no effect in this Backstage version. The fix was to wrap the whole workflow in `{% raw %}` … `{% endraw %}` on their own lines.

**4. The raw tag's trailing newline.** Closing the workflow with `{% endraw %}` glued onto the last line (`fi{% endraw %}`) and stripping it with `sed '$d'` deleted real content, which broke the signing step with `unexpected end of file`. Since then every step's `run` script is extracted from the YAML and checked with `bash -n` before it's committed.

**5. The cluster was full.** A new pod sat in `Pending` with `0/2 nodes are available: 2 Too many pods`. A `t3.medium` holds 17 pods, and two nodes were at 17 each. Raising `node_desired_size` to 3 fixed it; the lesson is that pod count per node, not CPU or memory, is the first limit a small EKS node group hits.

**6. The CI role couldn't ask whether a repository exists.** The push step called `ecr:DescribeRepositories`, which the scoped `ecr-push` policy doesn't grant. Rather than widening the role, the step uses `aws ecr describe-images`, whose error codes distinguish a missing repository (`RepositoryNotFoundException`) from a missing tag (`ImageNotFoundException`) and print an actionable message for each.

**7. Generated repositories have a protected `main`.** `publish:github` protects `main` (one review, enforced for admins), so a CI fix has to go through a pull request. For demo repos the review count is lowered temporarily, the PR is merged, and the count is restored straight away.

**8. The Trivy gate stopped the retrofit of an older service.** `greeting-service` predated the signing pipeline. Its first CI run failed the scan: three HIGH Starlette advisories from a pinned old FastAPI, and four OS packages (OpenSSL, zstd) in the base image. It was fixed by moving to the template's current dependency pins and adding `apt-get upgrade` to the final image stage. The gate stayed exactly as it was.

**9. A destroyed-and-rebuilt environment starts with an empty registry.** After tearing the platform down and recreating it, ECR was empty, and a hand-pushed image would now be rejected anyway. `post-create.sh` therefore triggers each service's CI workflow and waits for it, instead of building with Docker locally.

### Reproducing this phase

```bash
# Rebuild the whole platform (Phases 1–4) from an empty account state
./create-all.sh      # Terraform layers (network, cluster, kyverno-irsa, ecr, github-oidc, rds, bastion), ArgoCD, root-app
./post-create.sh     # triggers CI for sample-api, greeting-service and signed-demo, waits for all three, restarts pods

# Release a new version of a service
#   1. bump version= in the service repo's release.env   → CI builds, scans, signs and pushes the tag
#   2. bump the tag in live/addons/apps/<service>/k8s/base/deployment.yaml   → ArgoCD rolls it out

# Prove the gate is on
kubectl get imagevalidatingpolicy verify-image-signatures -o jsonpath='{.spec.validationActions}'   # ["Deny"]
```

To add a new service: scaffold it from Backstage, add a module block for its ECR repository in `live/ecr` and apply it, then run its `build.yml` workflow once. To see the gate refuse something, push any image to a `project-forge/*` repository by hand and try to run it.

---

## Phase 5: Observability — Metrics, Logs & SLOs

> **Status:** metrics, logs and availability SLOs are built and verified. OpenTelemetry tracing is **not built yet** (see [What is not built](#what-is-not-built-yet)).

Phase 5 gives the platform eyes. Everything runs **in the cluster** and is deployed by ArgoCD like every other add-on: three new Applications and one rules folder under `live/addons/`, discovered automatically by `root-app`.

### What's provisioned

| Piece | Source | Purpose |
|---|---|---|
| Capacity | `live/cluster/main.tf` | Node group raised to `desired 4 / max 5` (a `t3.medium` holds 17 pods) |
| `monitoring` | `kube-prometheus-stack` chart 96.2.0 | Prometheus, Alertmanager, Grafana, kube-state-metrics, node-exporter |
| `loki` | `loki` chart 7.7.0 | Log storage: single binary, filesystem storage |
| `alloy` | `alloy` chart 1.16.1 | Log shipper: one pod per node |
| `slo-rules` | `live/addons/slo-rules/` | Availability SLO recording rules and burn-rate alerts |
| `scripts/open-ui.sh` | repo | Port-forwards Grafana, Prometheus, Alertmanager and ArgoCD and prints their logins |
| `scripts/test-slo-rules.sh` | repo | Unit-tests the SLO alerts with `promtool` |

All chart versions are pinned. Upgrading is a reviewed change in Git, never a surprise on sync.

### Architecture

```
 pods in every namespace
   │  stdout/stderr                        kube-state-metrics · node-exporter · kubelet
   ▼                                                      │ metrics
 Alloy (DaemonSet, one per node)                          ▼
   tails only the pods on its own node          Prometheus ── rules ──► Alertmanager
   labels: namespace, pod, container, app            │     (SLO recording rules,    (no receiver yet)
   │ push                                            │      burn-rate alerts)
   ▼                                                 │
 Loki ──────────────► Grafana ◄──────────────────────┘
                      (dashboards + Explore, Loki is a provisioned datasource)
```

### Proof it works

- `forge:deployment_healthy` returns **9 series** (3 services × dev/staging/prod) and the worst 5-minute unavailability is `0`.
- Prometheus lists `ForgeAvailabilityFastBurn` and `ForgeAvailabilitySlowBurn`, both inactive on a healthy cluster.
- Loki's label API returns logs for `argocd`, `dev`, `kube-system`, `kyverno`, `monitoring`, `prod` and `staging`.
- `./scripts/test-slo-rules.sh` passes three `promtool` unit tests (below).

### SLO design

The services expose no application metrics yet, so the SLO is an **availability** SLO built from Kubernetes' own data.

- **SLI:** every 30 seconds a Deployment is *healthy* (1) when available replicas ≥ desired replicas, otherwise 0.
- **SLO:** 99% healthy, so the error budget is 1%.
- **Alerts** use multi-window burn rates, so a short blip does not page:

| Alert | Fires when | Severity |
|---|---|---|
| `ForgeAvailabilityFastBurn` | burn rate > 14.4× over both 1h and 5m | critical |
| `ForgeAvailabilitySlowBurn` | burn rate > 6× over both 6h and 30m | warning |

- **Data guard:** each alert also requires enough samples in its long window (about 50 minutes for fast burn, 5 hours for slow burn). Prometheus here has no persistent storage, so every rebuild starts empty, and pods are legitimately unavailable while they start. Without the guard every rebuild would alert.
- **Tests** (`live/addons/slo-rules/tests/`, run by `scripts/test-slo-rules.sh`): a real outage fires fast burn and does *not* yet fire slow burn; a service that is down only at cold start fires nothing; a seven-hour outage fires slow burn.

### Design decisions & tradeoffs

- **In-cluster, ArgoCD-managed** instead of a managed AWS service: cheaper and everything is reproducible from Git, at the cost of operating it ourselves and needing a fourth node.
- **No persistent storage.** Prometheus keeps 3 days in the pod's disk and Loki writes to an `emptyDir`; both are lost when the pod restarts or the cluster is rebuilt. That fits a platform rebuilt from code. A real deployment needs the EBS CSI driver and PVCs.
- **EKS control-plane scrapes are disabled** (etcd, scheduler, controller-manager, kube-proxy). AWS runs those and they are unreachable, so scraping them would only create permanent false alerts.
- **Kyverno interaction needed no exceptions.** The three baseline policies are scoped to `dev`, `staging` and `prod`, and the signature policy only matches images from this project's ECR registry. The `monitoring` namespace and its third-party images fall outside both, and every component still sets resource requests and a memory limit. Those third-party images are pinned by chart version, not signed by this project.
- **Alloy reads logs through the Kubernetes API**, filtered to its own node, so no host paths are mounted and no line is stored four times.
- **Grafana is `ClusterIP` only**, reached through `kubectl port-forward`. It still uses the chart's default admin password, which is acceptable only because it is never exposed.
- **Availability SLO first.** Request-based SLOs (success rate, latency) need instrumented services.

### Incidents & what they taught

- **Grafana was OOMKilled.** At a 256Mi memory limit the Grafana container died while loading dashboards (`Reason: OOMKilled`, exit code 137, four restarts in 29 minutes) and the port-forward kept dropping with `lost connection to pod`. Raising the limit to 512Mi fixed it. *Lesson: a flapping port-forward can be a crashing container; check the pod's last state before blaming the network.*
- **Loki crash-looped on a read-only filesystem.** With `singleBinary.persistence.enabled: false`, chart 7.7.0 mounts no data volume at all, so Loki failed with `mkdir /var/loki: read-only file system`. Adding an `emptyDir` through `extraVolumes` fixed it. *Lesson: read the pod's actual volumes, not the values file's intent.*
- **The Prometheus image has no shell.** It lacks `mkdir`, so running `promtool` through `kubectl exec` failed. The test script now runs `promtool` in a short-lived pod from the same image. *Lesson: minimal images are good for security and bad for debugging; plan the tooling around them.*

### What is not built yet

- **OpenTelemetry collector and tracing:** no service emits OTLP yet, so a collector would receive nothing.
- **Request-based SLOs:** they need instrumented services.
- **Alert delivery:** Alertmanager has no receiver, so a firing alert shows only in the Prometheus and Alertmanager UIs.
- **Persistent storage** for metrics and logs, and a Grafana admin password from a Secret.

### Reproducing this phase

1. `./create-all.sh`, then `./post-create.sh`. The monitoring, Loki, Alloy and SLO Applications deploy by themselves with the rest of the add-ons.
2. Check them: `kubectl -n argocd get apps` (all `Synced` and `Healthy`) and `kubectl -n monitoring get pods`.
3. `./scripts/open-ui.sh` opens Grafana (http://localhost:3001), Prometheus (9090), Alertmanager (9093) and ArgoCD (https://localhost:8080) and prints their logins. In Grafana, open **Explore**, pick **Loki** and run `{namespace="dev"}`.
4. `./scripts/test-slo-rules.sh` runs the alert unit tests and should end with `promtool tests passed`.

## Author
 
**Silias** — Cloud & DevOps Engineer
[GitHub](https://github.com/SiliasOdion809) · [Upwork](#)
 