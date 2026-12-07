# ${{ values.serviceName }}

${{ values.description }}

Scaffolded from Project-Forge's `fastapi-service` golden-path template.

## How this service ships

This repo was created automatically, together with a GitOps pull request into
[Project-Forge](https://github.com/SiliasOdion809/Project-Forge) that adds its
Kubernetes manifests and ArgoCD ApplicationSet under `live/addons/apps/`.

Images are built, scanned, signed and pushed by CI (`.github/workflows/build.yml`):

1. Build the image from the `Dockerfile`.
2. Trivy scan: fixable HIGH/CRITICAL vulnerabilities fail the build.
3. SBOM (SPDX) uploaded as a workflow artifact.
4. On `main`: push to ECR as `project-forge/${{ values.serviceName }}:<version>`
   using GitHub OIDC (no stored AWS keys), then sign the image digest with
   Cosign (keyless).

## One manual step per new service

The ECR repository must exist before the first push. In Project-Forge, add a
module block for `project-forge/${{ values.serviceName }}` in `live/ecr` and run
`terraform apply`. The first CI run fails with a clear message until then; after
applying, re-run it from the Actions tab (Run workflow).

## Releasing a new version

1. Bump `version` in `release.env`.
2. Bump the image tag (and `APP_VERSION`) in Project-Forge, in
   `live/addons/apps/${{ values.serviceName }}/k8s/base/deployment.yaml`.

CI builds, scans and signs the new tag, and ArgoCD rolls it out. If ArgoCD syncs
before CI has finished signing, the new pods are denied by Kyverno until the
signature exists, then recover on their own.

## Local development

```bash
pip install -r requirements.txt
uvicorn app.main:app --reload --port ${{ values.port }}
```