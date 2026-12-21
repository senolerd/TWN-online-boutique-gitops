# TWN Online Boutique — GitOps on EKS

A portfolio project that takes Google's [Online Boutique](https://github.com/GoogleCloudPlatform/microservices-demo) microservices demo and wraps it in a full, self-service **CI/CD + GitOps + IaC** pipeline: Jenkins builds and scans container images, a Helm chart is generated and versioned automatically, and ArgoCD reconciles everything onto an AWS EKS cluster that is itself provisioned by Terraform — infra, platform, and application, each as its own layer.

The point of this repo isn't the shopping app (that's Google's demo) — it's everything *around* it: how images get built and scanned, how a Helm chart is produced instead of hand-maintained, how an app-of-apps GitOps pattern is bootstrapped from Terraform, and how ingress/networking is kept decoupled from the application pipeline.

## Technologies used

- **Cloud (AWS):** EKS, VPC (NAT Gateway, S3 gateway endpoint), ECR, IAM / EKS Pod Identity, ALB, ACM, Route 53
- **Infrastructure as Code:** Terraform (modular, layered state)
- **Containers & Kubernetes:** Podman (Docker-compatible), Kubernetes, Helm, Gateway API, AWS Load Balancer Controller, ExternalDNS
- **CI/CD & GitOps:** Jenkins (declarative pipeline + Groovy helper script), ArgoCD (app-of-apps, sync waves), Git/GitHub
- **Security:** Trivy image CVE scanning, repo-scoped deploy keys, least-privilege IAM
- **Observability:** Prometheus, Grafana (kube-prometheus-stack)
- **Tooling:** Make, Bash, Linux

## Table of contents

- [Technologies used](#technologies-used)
- [Architecture](#architecture)
- [Repository layout](#repository-layout)
- [CI pipeline (Jenkins)](#ci-pipeline-jenkins)
- [CD pipeline (ArgoCD)](#cd-pipeline-argocd)
- [Infrastructure (Terraform)](#infrastructure-terraform)
- [Networking](#networking)
- [Getting started](#getting-started)
- [Security notes](#security-notes)
- [Known limitations / next steps](#known-limitations--next-steps)
- [Credits](#credits)

## Architecture

```
┌────────────────────────────────────────────────────────────────────────────┐
│                                Jenkins (CI)                                │
│                                                                            │
│ clone boutique src --> build images (Podman) --> Trivy CVE scan            │
│      |                                                                     │
│      v                                                                     │
│ push images to ECR --> generate/refresh boutique-helm chart                │
│      |                                                                     │
│      v                                                                     │
│ commit + push updated chart to this repo  [skip ci]                        │
└────────────────────────────────────────────────────────────────────────────┘
                                 |  git push
                                 v
┌────────────────────────────────────────────────────────────────────────────┐
│                                ArgoCD (CD)                                 │
│                                                                            │
│ app-of-apps (argocd/apps)                                                  │
│   +- gateway-api-crds        (wave 10)                                     │
│   +- aws-load-balancer-ctrl  (wave 20)                                     │
│   +- platform app            (wave 30) --> argocd/platform                 │
│   |     +- GatewayClass / LoadBalancerConfiguration                        │
│   |     +- Gateway + HTTPRoute + TargetGroupConfiguration                  │
│   |     +- kube-prometheus-stack (Prometheus + Grafana)                    │
│   +- boutique-helm app       (wave 50) --> boutique-helm/                  │
│         +- 10 microservices + redis-cart                                   │
│         +- HTTPRoute + TargetGroupConfiguration (frontend)                 │
└────────────────────────────────────────────────────────────────────────────┘
                                 ^
                                 |  provisions / bootstraps
┌────────────────────────────────────────────────────────────────────────────┐
│                         Terraform (IaC, 3 layers)                          │
│                                                                            │
│ 00-infra              VPC + EKS cluster + node group + addons              │
│ 10-bootstrap-argocd   Installs ArgoCD via Helm onto the new cluster        │
│ 20-platform           Renders the ArgoCD Application/platform YAML         │
│                       that the app-of-apps root points at                  │
└────────────────────────────────────────────────────────────────────────────┘
```

**Design intent:** CI only ever produces artifacts (images + a Helm chart) and commits them to Git. CD (ArgoCD) is the only thing that talks to the cluster. Shared ingress infrastructure (GatewayClass, Gateway, load balancer configuration) is owned by the ArgoCD-managed `platform` app, while the app's own route ships with the app chart. Terraform and Jenkins never read each other's state: the only things the pipeline needs to know about the platform are the domain and the Gateway name (see [Networking](#networking)).

## Repository layout

| Path | Purpose |
|---|---|
| `Jenkinsfile` | CI pipeline definition (declarative, calls into `libs/utils.groovy`) |
| `libs/utils.groovy` | Shared pipeline logic: clone source, build/push images, generate the Helm chart, CVE scan, commit chart bump |
| `boutique-helm/` | The Helm chart for the Online Boutique app, generated by Jenkins on every build (deployments, services, `redis-cart`, and the frontend's Gateway API `HTTPRoute`/`TargetGroupConfiguration`) |
| `argocd/apps/` | App-of-apps child `Application` manifests, rendered by Terraform (`20-platform`) |
| `argocd/platform/` | Platform-level resources (Gateway API wiring, ArgoCD UI and Grafana routes, monitoring stack), also rendered by Terraform |
| `terraform-IaC/00-infra/` | VPC + EKS cluster + node group + core addons (modular: `vpc/`, `eks/`) |
| `terraform-IaC/10-bootstrap-argocd/` | Installs ArgoCD onto the freshly created cluster via the `argo-cd` Helm chart |
| `terraform-IaC/20-platform/` | Renders the app-of-apps root + child Application YAMLs and platform/ingress manifests |
| `extras/cluster.yaml` | Alternative `eksctl` cluster definition (quick spin-up path outside Terraform) |
| `Makefile` | Convenience wrapper to run the three Terraform layers in order (and tear them down in reverse) |

## CI pipeline (Jenkins)

The pipeline logic lives in [`libs/utils.groovy`](libs/utils.groovy), loaded with `load` rather than packaged as a Jenkins Shared Library. Shared Libraries are meant for code reused across many pipelines and repos; these helpers are specific to this project, so keeping them in the same repo keeps them versioned together with the `Jenkinsfile` without the overhead of a separate library repo.

Defined in [`Jenkinsfile`](Jenkinsfile), stages run on a single Jenkins agent:

1. **Download Source** — shallow-clones a pinned branch/release of `GoogleCloudPlatform/microservices-demo`.
2. **Build Images** — builds each of the 10 boutique microservices with **Podman** and labels images with the source SCM version.
3. **Image CVE Scan** — when `CVE_SCAN_ENABLED` is true, runs a **Trivy** scan on every built image for `HIGH`/`CRITICAL` (`CVE_SEVERITY`) fixable CVEs and archives each report (`<repo>-<image-tag>_cve_scan_result.json`) as a build artifact. The scan runs in its own stage, decoupled from the build loop, so **all** images are scanned and every vulnerable one is listed in a single run instead of the build stopping at the first failure. Once all scans finish, the stage acts as a hard gate: if any image failed, the build stops before anything reaches ECR. `CVE_USE_VULNERABLE_IMAGE=true` downgrades the gate to a loud warning and lets the build continue — intended only for testing the pipeline itself, never for dev/prod.
4. **Push Images to ECR** — creates the ECR repository if missing, pushes, then prunes the local image.
5. **Helm Chart Creation** — regenerates `boutique-helm/` from scratch for every build: one `Deployment`/`Service` manifest per microservice plus `redis-cart`, with image URIs and env vars (service discovery addresses) templated in via `values.yaml`. It also generates the frontend's `HTTPRoute` (`boutique.<AWS_ROUTE53_DOMAIN>`, attached to the `K8S_GATEWAY` Gateway) and its `TargetGroupConfiguration`, so the app's routing is versioned together with the app.
6. **Helm Chart Linting** — runs `helm lint` against the freshly generated chart; a bad template render fails the build here instead of surfacing later as an ArgoCD sync failure on the live cluster.
7. **Helm Chart Version Bump Up** — commits the regenerated chart back to this repo (authored as the CI bot identity) and pushes to `main` with `[skip ci]` in the message to avoid a build loop. The push authenticates with a **GitHub deploy key scoped to this one repository**, not a personal or account-wide credential, so a leaked Jenkins credential can't reach anything beyond this repo.

Image tags follow `<boutique-branch>-<short-sha>-b<build-number>` (e.g. `release-v0.10.7-5018f0d-b218`), and the Helm chart version is stamped the same way, so every deployed chart is traceable back to the exact Jenkins build and upstream commit that produced it.

![Jenkins builds: per-image CVE reports archived as artifacts, and the stage view with the CVE gate stopping build #284 before the ECR push](docs/images/2_1_jenkins_builds.png)

**Jenkins agent prerequisites:**

- `awscli`
- `helm`
- `podman` — required for image building/pushing. If Jenkins itself runs as a container, the host's Podman socket needs to be mounted in and the `podman` binaries installed in the Jenkins image. Example container run command (note: mounting the host socket like this is Podman-in-Podman-ish and not best practice — it's a pragmatic shortcut for a single-node portfolio setup, not a prescription):

  ```bash
  podman run -d --name jenkins \
    --userns=keep-id \
    -v jenkins_home:/var/jenkins_home \
    -v /run/user/$(id -u)/podman/podman.sock:/run/podman/podman.sock:z \
    --restart=always \
    -e "CONTAINER_HOST=unix:///run/podman/podman.sock" \
    -e "TZ=America/Chicago" \
    -p 8080:8080 \
    docker.io/jenkins/jenkins:2.568.3-lts
  ```
  Run this directly as the user whose rootless Podman session you want Jenkins talking to — not via `sudo` or as root — since `$(id -u)` resolves to whoever evaluates the command, and `/run/user/0/podman/podman.sock` won't exist for root's session.

  *** Original untouched project APIs Dockerfile's base image repos (FROM) doesn't have registry part. Project developers assume Docker container engineer is being used which doesn't need registry address for repo. Podman engineer needs to know what registries should be looked when a repository doesn't have registry part. With this echo on Podman host (not in the container) let to look docker.io while searching images (in this case base images of the APIs):
  ```
  echo 'unqualified-search-registries = ["docker.io"]' >> ~/.config/containers/registries.conf
  ```


<!-- // mkdir -p ~/.config/containers
// echo 'unqualified-search-registries = ["docker.io"]' >> ~/.config/containers/registries.conf
## CD pipeline (ArgoCD) -->

CD follows the **app-of-apps** pattern, with sync waves controlling order:

| Wave | Application | Source |
|---|---|---|
| 10 | `gateway-api-crds` | Upstream `kubernetes-sigs/gateway-api` CRDs |
| 20 | `aws-load-balancer-controller` | `aws/eks-charts` Helm chart, with Gateway API feature gate enabled |
| 30 | `platform` | `argocd/platform` — GatewayClass, LoadBalancerConfiguration, Gateway, ArgoCD UI HTTPRoute, and the monitoring stack (`kube-prometheus-stack` Application + Grafana HTTPRoute) |
| 50 | `boutique-helm` | `boutique-helm/` — the generated application chart |

The root `app-of-apps` Application and every child Application/platform manifest are **not hand-written** — they're rendered by Terraform (`terraform-IaC/20-platform`) as `local_file` resources into `argocd/apps/` and `argocd/platform/`, then committed. This keeps the GitOps source of truth in Git while letting Terraform own templating logic (hosted zone, VPC name, environment, ACM certificate lookup, etc.) that would otherwise be duplicated by hand in YAML.

A custom Argo CD health check (installed in `10-bootstrap-argocd`) teaches Argo how to assess the health of both `Application` and `Gateway` resources, so later sync waves correctly wait for earlier ones to actually become `Healthy` rather than just "created."

![ArgoCD applications: all apps Healthy and Synced](docs/images/1_1_argocd_app_tiles.png)

![ArgoCD app-of-apps tree](docs/images/1_2_argocd_app_of_apps_details_tree.png)

**Monitoring.** Prometheus and Grafana come from the upstream `kube-prometheus-stack` Helm chart, deployed as a child Application inside the `platform` app (namespace `monitoring`). Like the ArgoCD UI, Grafana is exposed through the shared public Gateway with its own `TargetGroupConfiguration` (pod-IP targets, `/healthz` health check) and `HTTPRoute` at `grafana.<hosted_zone_name>`. Ordering inside the platform app is again handled by sync waves: the chart (wave 60) before its target group config (70) and route (80).

![Grafana: compute resources for the boutique-prod namespace](docs/images/3_1_grafana_boutique-pods.png)

![Grafana: cluster-wide compute resources](docs/images/3_1_grafana_cluster.png)

## Infrastructure (Terraform)

Three independent state layers, applied in order (`terraform-IaC/00-infra` → `10-bootstrap-argocd` → `20-platform`):

- **`00-infra`** — VPC module (public/private subnets across multiple AZs) + EKS module (cluster, IAM roles, managed node group, core addons: `vpc-cni`, `kube-proxy`, `coredns`, `eks-pod-identity-agent`, `external-dns`). Supports a `dev`/`prod` `environment` switch that drives cluster/IAM naming, node instance size and the boutique namespace.
  - In both environments, private subnets egress through a **regional NAT Gateway**. Since the GitOps stack pulls images and Helm charts from public registries (quay.io, ghcr.io, Helm repos), an endpoint-only, no-internet cluster would mean mirroring all of them into ECR — so `dev` uses the same egress path as `prod`.
  - An **S3 gateway endpoint** on the private route table keeps S3 traffic (including ECR image layers, which are served from S3) off the NAT Gateway, avoiding NAT data-processing charges at no extra cost.
  - The `vpc-cni` addon has **prefix delegation** enabled: each ENI slot holds a /28 block instead of a single IP, raising the per-node pod limit (a `t3.medium` goes from ~17 to ~110 pods). The default limit was hit while deploying `kube-prometheus-stack`.
- **`10-bootstrap-argocd`** — installs ArgoCD via the official `argo-cd` Helm chart and wires up the resource health customizations mentioned above.
- **`20-platform`** — reads outputs from `00-infra` via `terraform_remote_state`, then renders every ArgoCD Application/platform YAML described in the table above. It doesn't touch the boutique chart; that's generated by Jenkins.

`make help` in the repo root documents the build order:

```
1 - make infra      : VPC + EKS
2 - make bootstrap  : Argo CD on EKS
3 - make platform   : root app (platform + apps via Argo CD)
    make clean      : ordered teardown
    make argo-password    : ArgoCD admin initial password (after 'aws eks update-kubeconfig')
    make grafana-password : Grafana admin password (after 'aws eks update-kubeconfig')
```

An alternative, Terraform-free path exists via [`extras/cluster.yaml`](extras/cluster.yaml) — an `eksctl` `ClusterConfig` for quickly spinning up a disposable test cluster.

> **Creating a node group via the AWS EKS console instead of Terraform/eksctl?** At the node group creation step, the console expects an instance IAM role (e.g. named `AmazonEKSNodeRole`). `eksctl` and this repo's Terraform create that role for you automatically; if you're clicking through the console by hand, create it yourself with these AWS-managed policies attached so node instances can reach AWS service endpoints (and pull from ECR without any credential/login step):
> - `AmazonEKS_CNI_Policy`
> - `AmazonEC2ContainerRegistryReadOnly`
> - `AmazonEKSWorkerNodePolicy`
> - `AmazonElasticContainerRegistryPublicReadOnly`

## Networking

Ingress follows the Gateway API split of responsibilities: the platform owns the shared entry point, and each app owns its own route.

- **Gateway API** (not classic Ingress) — `GatewayClass` → `Gateway` → `HTTPRoute`, backed by the **AWS Load Balancer Controller**'s Gateway API support (ALB).
- `LoadBalancerConfiguration` / `TargetGroupConfiguration` CRDs control ALB scheme and target-group health checks per route.
- TLS is wired up by looking up an existing **ACM certificate** for the configured hosted zone and attaching it to the Gateway's HTTPS listener.
- **ExternalDNS** (EKS addon, Pod Identity-authenticated) watches `Gateway`/`HTTPRoute` objects and manages the matching Route 53 records automatically.

The ArgoCD UI, Grafana and the boutique `frontend` each get their own `HTTPRoute` (`argocd.`, `grafana.` and `boutique.<hosted_zone_name>`), sharing one public `Gateway`.

**Platform/app contract.** The `GatewayClass`, `Gateway` and `LoadBalancerConfiguration` are rendered by Terraform into the `platform` app. The boutique `HTTPRoute` and `TargetGroupConfiguration` are generated by Jenkins into the app chart. The two sides share only two values: the domain (`hosted_zone_name` in `terraform.tfvars`, `AWS_ROUTE53_DOMAIN` in the `Jenkinsfile`) and the Gateway name (`K8S_GATEWAY`). Setting the domain in two places is a deliberate trade-off: it keeps CI independent of Terraform state, the same way an app team would only be told which domain and Gateway to use, not how the platform is built.

![ALB HTTPS listener: one host-based rule per HTTPRoute](docs/images/5_2_aws_alblistener_rules.png)

![Route 53 records created and owned by ExternalDNS](docs/images/5_1_aws_53_console.png)

<img src="docs/images/4_1_boutique_frontend.png" alt="Online Boutique frontend running on EKS" width="700">

## Getting started

> Prerequisites: an AWS account, Terraform, Helm, `kubectl`, and (for CI) a Jenkins instance with Podman, awscli, and Helm installed.

**AWS credentials for Terraform:** none of the `provider "aws"` blocks under `terraform-IaC/` hardcode credentials. `make infra` / `make bootstrap` / `make platform` just shell out to `terraform`, which resolves AWS auth through the standard AWS SDK credential chain — so the shell you run `make` from needs one of: a default profile from `aws configure`, an exported `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` pair (plus `AWS_SESSION_TOKEN` if temporary), or an active `AWS_PROFILE`/SSO session. This is a separate credential from CI's: Jenkins authenticates with its own scoped `aws_devops_cred` for image pushes and never touches Terraform or cluster state.

```bash
# 1. Provision VPC + EKS
make infra

# 2. Install ArgoCD on the new cluster
make bootstrap

# 3. Render and apply the app-of-apps root + platform apps (also commits
#    the rendered manifests back to this repo)
make platform

# Fetch the ArgoCD initial admin password
make argo-password

# Fetch the Grafana admin password (user: admin)
make grafana-password
```

Tear everything down in reverse with `make clean`.

Before the first run, update `terraform-IaC/00-infra/terraform.tfvars` for your own environment (CIDR ranges, `hosted_zone_name`, instance types, etc.) — defaults in this repo are specific to the author's sandbox AWS account and domain.

CI (Jenkins) is configured independently via the environment block at the top of [`Jenkinsfile`](Jenkinsfile) — the AWS credential ID, the GitHub deploy-key credential for the chart-bump push, target ECR region, and Trivy scan severity/behavior are all parameterized there.

## Security notes

- Every built image is scanned with **Trivy** for `HIGH`/`CRITICAL` CVEs, and the scan **gates the pipeline** — all images are scanned first, every failing image is reported, and then the build fails if any of them is vulnerable, so nothing vulnerable is pushed to ECR (unless `CVE_USE_VULNERABLE_IMAGE` is explicitly set for pipeline testing). Every report is archived as a Jenkins build artifact either way.
- The CI job's git push (Helm chart version bump) authenticates with a **GitHub deploy key scoped to this one repository**, not a personal or account-wide credential — compromising the Jenkins credential store can't leak push access beyond this repo.
- Node group and controller IAM roles/policies follow least-privilege, service-specific policies (`AmazonEKS_CNI_Policy`, `AmazonEC2ContainerRegistryReadOnly`, `AmazonEKSWorkerNodePolicy`, a dedicated AWS Load Balancer Controller policy, etc.) via **EKS Pod Identity** rather than broad node-instance permissions — and every such IAM role/policy name is suffixed with the cluster name (`${project_name}-${environment}`) so `dev` and `prod`, or a second project, can coexist in the same AWS account without an `EntityAlreadyExists` collision.
- Worker nodes run in private subnets with no public IPs; outbound traffic leaves through the NAT Gateway, and nothing on the nodes is directly reachable from the internet — only the routes published on the ALB-backed Gateway.
- ECR authentication for pulled images relies on the node group's IAM role (no static credentials baked into manifests); Terraform itself takes no AWS credentials as input either — it resolves auth from the standard AWS SDK credential chain active in the operator's shell (see [Getting started](#getting-started)).

## Known limitations / next steps

This is a single-operator portfolio setup; a few things are deliberately kept simple and would change for team or production use:

- **Terraform state is local.** For shared use it would move to an **S3 backend with native state locking** (`use_lockfile`, Terraform 1.10+). Since the bucket must exist before `terraform init`, it would be created by a small bootstrap layer with local state (versioning, encryption, `prevent_destroy`) that runs before `00-infra`, and kept out of `make clean`.
- **Upstream images fail the CVE gate.** The Online Boutique images, built from Google's unmodified Dockerfiles, currently contain HIGH/CRITICAL CVEs that already have fixed package versions available, so the scan stage stops the build by default. Fixing them belongs in the service Dockerfiles, which are the app team's responsibility, not in the CI pipeline: patching each service's image from the pipeline would mix app maintenance into platform code (and distroless base images have no package manager to patch with). `CVE_USE_VULNERABLE_IMAGE=true` allows a demo deployment anyway, with a visible warning in the build log.
- **CVE reports are archived, not delivered.** Trivy reports are stored as Jenkins build artifacts; the next step would be sending them to where the team works (chat notifications, a ticketing system or a vulnerability dashboard).
- **Jenkins runs on a single agent using the host's Podman socket.** A production setup would use ephemeral build agents.
- **Grafana and the ArgoCD UI are public**, protected only by their admin logins. A production setup would put them behind SSO or restrict access to them.

## Credits

- Application source code and Dockerfiles: [GoogleCloudPlatform/microservices-demo](https://github.com/GoogleCloudPlatform/microservices-demo) ("Online Boutique").
- Everything else (CI, the generated Helm chart, CD/GitOps wiring, Terraform IaC, networking) is this project's own work, built as a hands-on DevOps/platform-engineering portfolio piece.
