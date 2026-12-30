# TWN Online Boutique — GitOps on EKS

A portfolio project that takes Google's [Online Boutique](https://github.com/GoogleCloudPlatform/microservices-demo) microservices demo and wraps it in a full, self-service **CI/CD + GitOps + IaC** pipeline: Terraform provisions an AWS EKS cluster and bootstraps the platform on it, Jenkins builds and scans the container images and generates a versioned Helm chart, and ArgoCD keeps the cluster in sync with that chart in Git.

The point of this repo isn't the shopping app (that's Google's demo). It's everything *around* it: how images get built and scanned, how a Helm chart is generated instead of hand-maintained, how a cluster goes from nothing to a running platform (ArgoCD, Gateway API, load balancer controller, monitoring) in two Terraform layers, and how ingress is split between the platform and the app so neither side has to know how the other is built.

## Technologies used

- **Cloud (AWS):** EKS, VPC (regional NAT Gateway, S3 gateway endpoint), ECR, IAM / EKS Pod Identity, ALB, ACM, Route 53
- **Infrastructure as Code:** Terraform (two layers with separate state; `aws`, `helm` and `kubectl` providers)
- **Containers & Kubernetes:** Podman (Docker-compatible), Kubernetes, Helm, Gateway API, AWS Load Balancer Controller, ExternalDNS
- **CI/CD & GitOps:** Jenkins (declarative pipeline + Groovy helper script), ArgoCD, Git/GitHub
- **Security:** Trivy image CVE scanning, least-privilege IAM through EKS Pod Identity
- **Observability:** Prometheus, Grafana (kube-prometheus-stack)
- **Tooling:** Make, Bash, Linux

## Table of contents

- [Architecture](#architecture)
- [Repository layout](#repository-layout)
- [CI pipeline (Jenkins)](#ci-pipeline-jenkins)
- [Infrastructure and platform bootstrap (Terraform)](#infrastructure-and-platform-bootstrap-terraform)
- [CD (ArgoCD)](#cd-argocd)
- [Networking](#networking)
- [Getting started](#getting-started)
- [Security notes](#security-notes)
- [Known limitations / next steps](#known-limitations--next-steps)
- [Credits](#credits)

## Architecture

```
┌────────────────────────────────────────────────────────────────────────────┐
│                         Terraform (IaC, 2 layers)                          │
│                                                                            │
│ 00-infra       VPC + EKS cluster + node group + addons (incl. ExternalDNS) │
│                IAM roles via Pod Identity, kubeconfig                      │
│      |  terraform_remote_state (local)                                     │
│      v                                                                     │
│ 10-bootstrap   ArgoCD (Helm)                                               │
│                Gateway API CRDs + AWS Load Balancer Controller (Helm)      │
│                GatewayClass / LoadBalancerConfiguration / Gateway          │
│                ArgoCD UI route                                             │
│                ArgoCD Application: kube-prometheus-stack + Grafana route   │
│                ArgoCD Application: online-boutique  --> this repo          │
└────────────────────────────────────────────────────────────────────────────┘
                                 |  cluster + ArgoCD ready
                                 v
┌────────────────────────────────────────────────────────────────────────────┐
│                                Jenkins (CI)                                │
│                                                                            │
│ clone boutique src --> build images (Podman) --> Trivy CVE scan (gate)     │
│      |                                                                     │
│      v                                                                     │
│ push images to ECR --> generate online-boutique/ --> helm lint             │
│      |                                                                     │
│      v                                                                     │
│ commit + push the chart to this repo's branch  [skip ci]                   │
└────────────────────────────────────────────────────────────────────────────┘
                                 |  git push
                                 v
┌────────────────────────────────────────────────────────────────────────────┐
│                                ArgoCD (CD)                                 │
│                                                                            │
│ online-boutique Application  (automated sync, prune, self-heal)            │
│   +- 10 microservices + redis-cart                                         │
│   +- TargetGroupConfiguration (wave 10) + HTTPRoute (wave 20) for frontend │
└────────────────────────────────────────────────────────────────────────────┘
```

**Design intent:** Terraform builds the cluster and installs everything the app depends on. CI produces artifacts (images and a Helm chart) and commits the chart to Git; it never talks to the cluster. ArgoCD is the only thing that deploys the app. Shared ingress (GatewayClass, Gateway, load balancer settings) belongs to the platform, while the app's own route ships inside the app chart. Terraform and Jenkins never read each other's state: they agree on three values only (see [Networking](#networking)).

## Repository layout

| Path | Purpose |
|---|---|
| `Jenkinsfile` | CI pipeline definition (declarative; all settings in its `environment` block; stages call into `libs/utils.groovy`) |
| `libs/utils.groovy` | Pipeline logic: clone source, build/scan/push images, generate and lint the Helm chart, commit the chart back |
| `online-boutique/` | The app's Helm chart. **Not hand-written and not present until the first Jenkins build**: Jenkins regenerates it on every run and commits it to the branch ArgoCD watches |
| `terraform-IaC/00-infra/` | VPC + EKS cluster + node group + EKS addons and their IAM roles (modules `vpc/` and `eks/`) |
| `terraform-IaC/10-bootstrap/` | Platform on the new cluster: ArgoCD, Gateway API, AWS Load Balancer Controller, monitoring, and the ArgoCD Application for the boutique chart. Files are numbered in install order |
| `Makefile` | Runs the two Terraform layers in order, tears them down in reverse, and fetches the ArgoCD/Grafana admin passwords |
| `docs/images/` | Screenshots used in this README |

## CI pipeline (Jenkins)

The pipeline logic lives in [`libs/utils.groovy`](libs/utils.groovy), loaded with `load` rather than packaged as a Jenkins Shared Library. Shared Libraries are meant for code reused across many pipelines and repos; these helpers are specific to this project, so keeping them in the same repo versions them together with the `Jenkinsfile` without a separate library repo.

Stages in [`Jenkinsfile`](Jenkinsfile), run on a single Jenkins agent:

1. **init** — loads `utils.groovy`, computes the version string, looks up the AWS account ID with the `aws_devops_cred` credential to build the ECR registry address, and sets each service's image URI.
2. **Download Source** — shallow-clones a pinned tag of `GoogleCloudPlatform/microservices-demo` (`BOUTIQUE_BRANCH`, currently `v0.10.8`).
3. **Build Images** — builds the 10 boutique microservices with **Podman** and labels each image with the source version. Before each build it comments out the Dockerfile's `ARG BUILDPLATFORM=…` / `ARG TARGETPLATFORM=…` lines, which Podman rejects, and builds for an explicit target platform, `IMG_TARGET_PLATFORM` (default `linux/amd64`). See [the Podman notes](#podman-vs-docker-differences) below.
4. **Image CVE Scan** — runs when `CVE_SCAN_ENABLED` is true (the default). Scans every image with **Trivy** for fixable `HIGH`/`CRITICAL` CVEs (`CVE_SEVERITY`) and archives each report as a build artifact. All images are scanned before any decision is made, so one run lists every vulnerable image instead of stopping at the first. Then the stage acts as a gate: if any image failed, the build stops before anything reaches ECR. `CVE_USE_VULNERABLE_IMAGE=true` turns the gate into a loud warning, meant only for testing the pipeline itself.
5. **Push images to ECR** — creates the ECR repository if it is missing, pushes, then removes the local image.
6. **Helm chart creation** — regenerates `online-boutique/` from scratch with `helm create` and then replaces its contents: a `Chart.yaml` stamped with the build version, a `values.yaml` with each service's name, port, image URI and replica count, one `Deployment` + `Service` template per microservice, `redis-cart`, and the frontend's `TargetGroupConfiguration` and `HTTPRoute`. The same stage runs **`helm lint`** on the result, so a broken template fails the build here instead of showing up later as a failed ArgoCD sync on the live cluster.
7. **Helm chart push** — commits the chart as the CI bot identity and pushes it to **the same branch the build ran on**, with `[skip ci]` in the message so the push doesn't start another build.

A `post { always { … } }` block runs `cleanUp()` after every build, passed or failed. It removes the build's local images and prunes dangling layers, so a build stopped by the CVE gate doesn't leave ten unpushed images behind on the agent.

`options { disableConcurrentBuilds() }` lets only one build run at a time. Builds are heavy for the single agent, and two overlapping builds would both try to push a chart to the same branch. Git accepts the first push and rejects the second as non-fast-forward, which fails that build after its images are already in ECR.

Image tags and the chart version share one format, `<boutique-tag>-<short-sha of this repo>-b<build-number>` (e.g. `v0.10.8-09dd694-b10`), so every deployed chart points back to the upstream release, the commit of this repo, and the Jenkins build that produced it.

![Jenkins builds: per-image CVE reports archived as artifacts, and the stage view with the CVE gate stopping a build before the ECR push](docs/images/2_1_jenkins_builds.png)

**Jenkins agent prerequisites:**

- `awscli`, `helm`, `git`
- `podman` — for building, pushing and scanning images. If Jenkins itself runs in a container, mount the host's rootless Podman socket into it and install the `podman` client in the Jenkins image. Example (mounting the host socket is a pragmatic shortcut for a single-node portfolio setup, not a best practice):

  ```bash
  podman run -d --name jenkins \
    --userns=keep-id \
    -v jenkins_home:/var/jenkins_home \
    -v /run/user/$(id -u)/podman/podman.sock:/run/podman/podman.sock:z \
    --restart=always \
    -e "CONTAINER_HOST=unix:///run/podman/podman.sock" \
    -p 8080:8080 \
    -e "TZ=America/Chicago" \
    docker.io/jenkins/jenkins:2.568.3-lts
  ```

  Run this as the user whose rootless Podman session Jenkins should use, not with `sudo`: `$(id -u)` resolves to whoever runs the command, and root's session has no socket at that path.

- **Unqualified image names.** The upstream Dockerfiles use base images without a registry prefix (e.g. `FROM node:...`), because Docker silently assumes `docker.io`. Podman doesn't assume a registry, so on the Podman host (not inside the Jenkins container) tell it where to look:

  ```bash
  mkdir -p ~/.config/containers
  echo 'unqualified-search-registries = ["docker.io"]' >> ~/.config/containers/registries.conf
  ```

#### Podman vs Docker differences

The upstream Dockerfiles are written for Docker. Two differences showed up when building them with Podman (5.4):

- **Unqualified image names:** see the `registries.conf` step above.
- **Platform build args with a default value.** The Dockerfiles declare `ARG BUILDPLATFORM=linux/amd64` (and, in `cartservice`, `ARG TARGETPLATFORM=linux/amd64`) and use them in `FROM --platform=…`. Docker's BuildKit accepts that. Podman's builder (Buildah) sets these two args itself and refuses a Dockerfile that gives them a default:

  ```
  Error: reading multiple stages: attempted to redefine "BUILDPLATFORM": invalid argument
  ```

  The Build Images stage comments those `ARG` lines out with `sed` and lets Podman set the values itself. Left to Podman, the target platform would be the Jenkins host's own, so the build also passes `--platform $IMG_TARGET_PLATFORM` (default `linux/amd64`, matching the x86 `t3` nodes). The image architecture is then a pipeline setting instead of an accident of where Jenkins runs.

## Infrastructure and platform bootstrap (Terraform)

Two independent state layers, applied in order. `10-bootstrap` reads the cluster details from `00-infra` through `terraform_remote_state`. The settings it needs (domain, chart repo URL, chart name, branch) are passed along the same path, so every value a deployment needs is edited in one file, `00-infra/terraform.tfvars`.

### `00-infra` — VPC and EKS

- **VPC module:** public and private subnets across four AZs. Private subnets egress through a **regional NAT Gateway**. The platform pulls images and Helm charts from public registries (quay.io, ghcr.io, Helm repos), so a no-internet, endpoints-only cluster would mean mirroring all of them into ECR.
- An **S3 gateway endpoint** on the private route table keeps S3 traffic (including ECR image layers, which are served from S3) off the NAT Gateway, avoiding NAT data-processing charges at no extra cost.
- **EKS module:** cluster, managed node group and addons `eks-pod-identity-agent`, `vpc-cni`, `kube-proxy`, `coredns` and `external-dns`. Addons that call AWS APIs get their own IAM role through **EKS Pod Identity**. The role for the AWS Load Balancer Controller is also created here, so the controller installed in the next layer can call AWS as soon as it starts.
- The `vpc-cni` addon has **prefix delegation** enabled: each ENI slot holds a /28 block instead of a single IP, raising the pod limit of a `t3.medium` from about 17 to about 110. The default limit was hit while deploying `kube-prometheus-stack`.
- An `environment` switch (`dev`/`prod`) drives cluster, VPC and IAM naming and the node instance type.
- After the cluster is created, a `local-exec` step writes a kubeconfig to `eks-kubeconfig` in the repo root (git-ignored).

### `10-bootstrap` — platform on the cluster

Uses the `helm` and `kubectl` providers, authenticated with a short-lived token from `aws_eks_cluster_auth`. Files are numbered in install order, and the order is enforced with `depends_on` plus `wait`:

| File | What it installs |
|---|---|
| `10-ArgoCD.tf` | ArgoCD via the official `argo-cd` Helm chart (TLS terminates at the ALB, so the ArgoCD server runs with `server.insecure`) |
| `20-GatewayApi-CRDs.tf` | Gateway API CRDs (`v1.6.0` standard install), downloaded from the upstream release and server-side applied |
| `21-AWS-LBC-controller.tf` | AWS Load Balancer Controller Helm chart with the `ALBGatewayAPI` feature gate enabled |
| `30-GatewayApi-resources.tf` | `GatewayClass`, `LoadBalancerConfiguration` (internet-facing), the shared `public-gw` `Gateway` with the ACM certificate, and the ArgoCD UI's `TargetGroupConfiguration` + `HTTPRoute` |
| `50-Prometheus-Grafana.tf` | `monitoring` namespace, an ArgoCD `Application` for `kube-prometheus-stack`, and Grafana's `TargetGroupConfiguration` + `HTTPRoute` |
| `60-online-boutique.tf` | The boutique namespace and the ArgoCD `Application` that points at `online-boutique/` on the configured branch of this repo; also outputs the ArgoCD and Grafana URLs |

Custom resources are applied with the `kubectl` provider's `kubectl_manifest` rather than the `kubernetes` provider's `kubernetes_manifest`. `kubernetes_manifest` needs the resource's CRD to exist at plan time, which is impossible when the same `apply` installs the CRDs (Gateway API) and the controller that brings its own CRDs (`TargetGroupConfiguration`, `LoadBalancerConfiguration`).

**Why Terraform bootstraps the platform directly.** The CRDs, the load balancer controller and the Gateway have a strict install order and rarely change after day one, so Terraform installs them with the ordering kept in one place (`depends_on`). One `make bootstrap` gives a ready platform, with no commit or push needed between `terraform apply` and a working cluster. ArgoCD is left with the parts that change over time: the app and the monitoring stack.

`make help` shows the order:

```
  1 - make infra      : AWS VPC and  EKS
  2 - make bootstrap  : Bootstraps platform w/ ArgoCD, GW Api CRDs, LBC, GW Api recs, Boutique and Grafana
      make clean      : ordered teardown

      make argo-password : Get argo admin initial password
      make grafana-password : Get grafana admin initial password
```

> **Creating a node group in the AWS console instead?** The console asks for a node instance IAM role (e.g. `AmazonEKSNodeRole`). Terraform here creates it for you; by hand, attach these AWS-managed policies so nodes can join the cluster and pull from ECR without any login step:
> - `AmazonEKSWorkerNodePolicy`
> - `AmazonEKS_CNI_Policy`
> - `AmazonEC2ContainerRegistryReadOnly`

## CD (ArgoCD)

ArgoCD manages two `Application`s, both created by `10-bootstrap` with automated sync, prune and self-heal:

| Application | Source | Namespace |
|---|---|---|
| `prometheus-app-tf` | `prometheus-community/kube-prometheus-stack` Helm chart (`92.3.0`) | `monitoring` |
| `online-boutique` | `online-boutique/` in this repo, on the branch set by `repo_revision` | `online-boutique` |

The loop: Jenkins pushes a new chart version to the branch, ArgoCD sees the new commit and rolls out the new images. Nobody runs `kubectl` or `helm upgrade` against the cluster. Inside the boutique chart, sync waves make the frontend's `TargetGroupConfiguration` (wave 10) exist before its `HTTPRoute` (wave 20), so the ALB target group gets the right health check (`/_healthz`) from the start.

![ArgoCD applications: online-boutique and kube-prometheus-stack, both Healthy and Synced](docs/images/1_1_argocd_app_tiles.png)

![ArgoCD resource tree of online-boutique: Services, Deployments, ReplicaSets and Pods for every microservice, plus the frontend's TargetGroupConfiguration and HTTPRoute](docs/images/1_2_boutique_app_details_tree.png)

**Monitoring.** Prometheus and Grafana come from `kube-prometheus-stack`. Grafana is exposed through the shared Gateway at `grafana.<hosted_zone_name>`, with its own `TargetGroupConfiguration` (pod-IP targets, `/healthz` health check).

![Grafana: compute resources for the boutique namespace](docs/images/3_1_grafana_boutique-pods.png)

![Grafana: cluster-wide compute resources](docs/images/3_1_grafana_cluster.png)

## Networking

Ingress follows the Gateway API split of responsibilities: the platform owns the shared entry point, and each app owns its own route.

- **Gateway API** (not classic Ingress): `GatewayClass` → `Gateway` → `HTTPRoute`, implemented by the **AWS Load Balancer Controller** as an ALB.
- `LoadBalancerConfiguration` sets the ALB scheme; `TargetGroupConfiguration` sets the target type (pod IPs) and health check path per backend service.
- TLS: Terraform looks up the issued **ACM certificate** for the hosted zone and attaches it to the Gateway's HTTPS listener.
- **ExternalDNS** (EKS addon, authenticated with Pod Identity) watches `Gateway`/`HTTPRoute` hostnames and creates the matching Route 53 records.

The ArgoCD UI, Grafana and the boutique `frontend` each have their own `HTTPRoute` (`argocd.`, `grafana.` and `boutique.<hosted_zone_name>`) on one shared public `Gateway`, so one ALB serves all three.

**Platform/app contract.** The platform side (Terraform) and the app side (Jenkins) share only three values, each set in both places:

| Value | Terraform (`00-infra/terraform.tfvars`) | Jenkins (`Jenkinsfile`) |
|---|---|---|
| Domain | `hosted_zone_name` | `AWS_ROUTE53_DOMAIN` |
| Gateway name | `public-gw` (in `30-GatewayApi-resources.tf`) | `K8S_GATEWAY` |
| Chart name | `chart_name` (ArgoCD reads `<chart_name>/`; it also names the namespace and the `Application`) | `CHART_NAME` (Jenkins writes `<CHART_NAME>/`) |

Setting them twice is a deliberate trade-off: CI stays independent of Terraform state, the same way an app team is told which domain and Gateway to use without being given access to how the platform is built.

![ALB HTTPS listener: one host-based rule per HTTPRoute](docs/images/5_2_aws_alblistener_rules.png)

![Route 53 records created and owned by ExternalDNS](docs/images/5_1_aws_53_console.png)

<img src="docs/images/4_1_boutique_frontend.png" alt="Online Boutique frontend running on EKS" width="700">

## Getting started

> Prerequisites: an AWS account with a Route 53 hosted zone and an issued ACM certificate for it, Terraform, Helm, `kubectl`, the AWS CLI, and (for CI) a Jenkins instance with Podman, the AWS CLI and Helm.

**Credentials.** No `provider "aws"` block hardcodes credentials. Terraform resolves AWS auth through the standard AWS SDK credential chain, so the shell you run `make` from needs a default profile, an `AWS_PROFILE`/SSO session, or exported access keys. Jenkins uses separate credentials of its own: `aws_devops_cred` for ECR and a GitHub credential for the chart push. It never touches Terraform state or the cluster.

**Before the first run:**

1. Edit `terraform-IaC/00-infra/terraform.tfvars`: `project_name`, `region`, CIDRs and subnets, `hosted_zone_name`, and the chart source (`repo_url`, `chart_name`, `repo_revision`, the branch ArgoCD will watch).
2. Edit the `environment` block of the [`Jenkinsfile`](Jenkinsfile) so the domain, Gateway name and chart name match the table above, and set your credential IDs and CI bot identity.
3. Create a Jenkins pipeline job for this repo on the same branch as `repo_revision`.

```bash
# 1. VPC + EKS (also writes ./eks-kubeconfig)
make infra

# 2. ArgoCD, Gateway API, Load Balancer Controller, monitoring,
#    and the ArgoCD Application for the boutique chart
make bootstrap

# 3. Run the Jenkins job. Until its first build pushes online-boutique/,
#    the online-boutique Application has nothing to sync.

# Admin passwords (user: admin)
make argo-password
make grafana-password
```

The ArgoCD and Grafana URLs are printed as outputs of `make bootstrap`. Tear everything down in reverse with `make clean`.

## Security notes

- Every built image is scanned with **Trivy** for fixable `HIGH`/`CRITICAL` CVEs, and the scan **gates the pipeline**: all images are scanned, every failing one is reported, and nothing is pushed to ECR if any failed (unless `CVE_USE_VULNERABLE_IMAGE` is set for pipeline testing). Reports are archived as Jenkins build artifacts.
- AWS access for cluster components goes through **EKS Pod Identity**, one IAM role per component (VPC CNI, ExternalDNS, AWS Load Balancer Controller), each with only its own policy, instead of broad permissions on the node role. IAM role/policy names include the cluster name (`<project>-<environment>`), so `dev` and `prod` can live in the same account without name collisions.
- Worker nodes run in private subnets with no public IPs. Outbound traffic leaves through the NAT Gateway; inbound traffic reaches only what is published as a route on the Gateway's ALB.
- HTTPS on the ALB uses an ACM certificate; no certificates or keys are stored in the repo.
- Nodes pull from ECR with their IAM role; no registry credentials are stored in manifests. Terraform takes no AWS credentials as input either.
- The Terraform `kubectl`/`helm` providers authenticate with a short-lived EKS token, not a stored kubeconfig.

## Known limitations / next steps

This is a single-operator portfolio setup; some things are deliberately kept simple and would change for team or production use:

- **Terraform state is local.** For shared use it would move to an **S3 backend with native state locking** (`use_lockfile`, Terraform 1.10+), with the bucket created by a small bootstrap layer before `00-infra` and kept out of `make clean`.
- **Upstream images fail the CVE gate.** The Online Boutique images, built from Google's unmodified Dockerfiles, contain HIGH/CRITICAL CVEs that already have fixes, so by default the scan stage stops the build. Fixing them belongs in the service Dockerfiles, which are the app team's job, not in the CI pipeline (and distroless base images have no package manager to patch with). The likely fix there would be moving the services to minimal, frequently rebuilt base images such as Chainguard's. That is not a drop-in swap of the `FROM` line: the services' entrypoints and build steps would probably need changes as well. `CVE_USE_VULNERABLE_IMAGE=true` allows a demo deployment anyway, with a visible warning in the build log.
- **CVE reports are archived, not delivered.** The next step would be sending them where the team works (chat, tickets or a vulnerability dashboard).
- **Jenkins runs on a single agent using the host's Podman socket.** A production setup would use ephemeral build agents.
- **Grafana and the ArgoCD UI are public**, protected only by their admin logins. A production setup would put them behind SSO or restrict who can reach them.

## Credits

- Application source code and Dockerfiles: [GoogleCloudPlatform/microservices-demo](https://github.com/GoogleCloudPlatform/microservices-demo) ("Online Boutique").
- Everything else (CI pipeline, the generated Helm chart, Terraform IaC and platform bootstrap, GitOps wiring, networking) is this project's own work, built as a hands-on DevOps/platform-engineering portfolio piece.
