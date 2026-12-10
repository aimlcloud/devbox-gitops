# DevBox GitOps Setup Runbook

## 1. Goal and current design

This runbook records the work completed in the RKE2 DevBox GitOps lab and the commands needed to continue the installation.

- GitOps repository: `https://github.com/aimlcloud/devbox-gitops.git`
- Default branch: `main`
- Argo CD namespace: `argocd`
- Application folders: `applications/`
- Root App-of-Apps manifest: `bootstrap/application.yaml`
- Kubernetes version observed: `v1.36.5+rke2r1`

### Node roles

| Node | Kubernetes label | Role | Current/last observed state |
|---|---|---|---|
| `master` | `node-role=platform` | Platform services | Ready; tainted `node-role=platform:NoSchedule` |
| `worker-1` | `node-role=desktop` | Developer desktops | VM intentionally powered off during preparation |
| `worker-2` | `node-role=workload` | Application workloads | VM intentionally powered off during preparation |

The workers being `NotReady` while powered off is expected. Do not install Longhorn until both worker VMs are started and their dedicated storage filesystems are mounted.

## 2. Repository layout

The intended GitOps layout is:

```text
 devbox-gitops/
 ├── applications/
 │   ├── gitea/
 │   │   ├── application.yaml
 │   │   ├── namespace.yaml             # retained; child Application also has CreateNamespace
 │   │   └── values.yaml
 │   ├── grafana/
 │   │   ├── application.yaml
 │   │   └── values.yaml
 │   ├── loki/
 │   │   ├── application.yaml
 │   │   └── values.yaml
 │   ├── longhorn/
 │   │   ├── application.yaml
 │   │   └── values.yaml
 │   └── prometheus/
 │       ├── application.yaml
 │       ├── namespace.yaml             # retained; child Application also has CreateNamespace
 │       └── values.yaml
 └── bootstrap/
     └── application.yaml
```

Downloaded chart defaults, rendered manifests and backup copies are working files, not required chart inputs. Do not add them to the public Git repository unless there is a specific reason. In particular, do not commit Kubernetes Secret manifests, passwords, tokens, kubeconfigs or credential files.

## 3. GitHub repository URL in child Applications

The old internal Gitea URL was found in five child Applications and replaced with:

```text
https://github.com/aimlcloud/devbox-gitops.git
```

The Helm chart repository URLs were deliberately left unchanged.

Verify the GitOps source references:

```bash
cd /home/master/devbox-gitops

grep -RIn 'repoURL:' applications/*/application.yaml

OLD='http://git.int.devbox/platform/devbox-gitops.git'
grep -RInF "$OLD" applications || echo "No old GitOps URL found"
```

The expected GitOps source in every multi-source child Application is:

```yaml
- repoURL: https://github.com/aimlcloud/devbox-gitops.git
  targetRevision: main
  ref: values
```

## 4. Child Argo CD Applications

Five child Applications were prepared:

| Application | Helm chart | Chart version | Destination namespace |
|---|---|---:|---|
| Gitea | `gitea/gitea` | `12.7.0` | `gitea` |
| Prometheus | `prometheus-community/prometheus` | `31.0.2` | `monitoring` |
| Loki | Grafana Community Loki chart | `21.6.5` | `monitoring` |
| Grafana | Grafana Community chart | `14.7.0` | `monitoring` |
| Longhorn | `longhorn/longhorn` | `1.12.2` | `longhorn-system` |

Each child Application uses a multi-source configuration: source 1 is its Helm chart; source 2 is the GitHub repository with `ref: values`; its Helm values file is under `$values/applications/<app>/values.yaml`.

The Applications use `CreateNamespace=true`. The `gitea` namespace was also created manually during preparation:

```bash
kubectl create namespace gitea
```

If it already exists, `kubectl` will report `AlreadyExists`; that is not a problem.

## 5. Gitea Helm configuration prepared

Chart repository and version:

```bash
helm repo add gitea https://dl.gitea.com/charts/
helm repo update
helm show values gitea/gitea --version 12.7.0 > gitea-default-values.yaml
```

The active `applications/gitea/values.yaml` was configured with the following design:

- Gitea replica count: 1.
- Gitea, PostgreSQL and Valkey select `node-role: platform` and tolerate `node-role=platform:NoSchedule`.
- PostgreSQL enabled; PostgreSQL HA disabled.
- Standalone Valkey enabled; Valkey cluster disabled.
- Gitea HTTP NodePort: `30080`.
- Gitea SSH NodePort: `30022`.
- Gitea admin uses `gitea-admin-secret`.
- PostgreSQL uses `gitea-postgresql-secret`.
- Valkey uses `gitea-valkey-secret`.
- Gitea database password, cache URI, session URI and queue URI are injected through `gitea.additionalConfigFromEnvs` using Kubernetes `secretKeyRef` entries.

The relevant Secret references in `values.yaml` should look like:

```yaml
gitea:
  admin:
    existingSecret: gitea-admin-secret
    username: gitea_admin
    password: ""
    passwordMode: keepUpdated
  additionalConfigFromEnvs:
    - name: GITEA__DATABASE__PASSWD
      valueFrom:
        secretKeyRef:
          name: gitea-postgresql-secret
          key: password
    - name: GITEA__CACHE__HOST
      valueFrom:
        secretKeyRef:
          name: gitea-valkey-secret
          key: valkey-connection-uri
    - name: GITEA__SESSION__PROVIDER_CONFIG
      valueFrom:
        secretKeyRef:
          name: gitea-valkey-secret
          key: valkey-connection-uri
    - name: GITEA__QUEUE__CONN_STR
      valueFrom:
        secretKeyRef:
          name: gitea-valkey-secret
          key: valkey-connection-uri

postgresql:
  enabled: true
  global:
    postgresql:
      auth:
        username: gitea
        database: gitea
        password: ""
        postgresPassword: ""
        existingSecret: gitea-postgresql-secret
        secretKeys:
          adminPasswordKey: postgres-password
          userPasswordKey: password

postgresql-ha:
  enabled: false

valkey:
  enabled: true
  auth:
    existingSecret: gitea-valkey-secret
    existingSecretPasswordKey: valkey-password
    password: ""
  global:
    valkey:
      password: ""

valkey-cluster:
  enabled: false
```

The actual values file also contains the platform scheduling settings, Longhorn persistence and other Gitea configuration. Do not replace the whole file with only this excerpt.

### 5.1 Gitea test storage sizes

The final values were set to:

| PVC/workload | Requested size | StorageClass |
|---|---:|---|
| Gitea data (`gitea-shared-storage`) | `5Gi` | `longhorn` |
| PostgreSQL data | `3Gi` | `longhorn` |
| Valkey data | `1Gi` | `longhorn` |

Commands used:

```bash
cd /home/master/devbox-gitops/applications/gitea

yq -i '
  .persistence.size = "5Gi" |
  .postgresql.primary.persistence.size = "3Gi" |
  .valkey.primary.persistence.size = "1Gi"
' values.yaml
```

### 5.2 Create Gitea namespace and Kubernetes Secrets

The `gitea` namespace was created on the master with:

```bash
kubectl create namespace gitea
```

All three Secrets were then generated and created in namespace `gitea`. This is the command pattern used; random passwords are generated locally and are not written into Git:

```bash
set -euo pipefail

# Do not overwrite existing credentials accidentally.
for secret in gitea-admin-secret gitea-postgresql-secret gitea-valkey-secret; do
  if kubectl get secret "$secret" -n gitea >/dev/null 2>&1; then
    echo "ERROR: $secret already exists. Stop and inspect it before proceeding."
    exit 1
  fi
done

ADMIN_PASSWORD=$(openssl rand -hex 32)
DB_PASSWORD=$(openssl rand -hex 32)
PG_ADMIN_PASSWORD=$(openssl rand -hex 32)
VALKEY_PASSWORD=$(openssl rand -hex 32)
VALKEY_URI="redis://:${VALKEY_PASSWORD}@gitea-valkey-primary.gitea.svc.cluster.local:6379/0?pool_size=100&idle_timeout=180s&"

kubectl create secret generic gitea-admin-secret \
  -n gitea \
  --from-literal=username=gitea_admin \
  --from-literal=password="$ADMIN_PASSWORD"

kubectl create secret generic gitea-postgresql-secret \
  -n gitea \
  --from-literal=password="$DB_PASSWORD" \
  --from-literal=postgres-password="$PG_ADMIN_PASSWORD"

kubectl create secret generic gitea-valkey-secret \
  -n gitea \
  --from-literal=valkey-password="$VALKEY_PASSWORD" \
  --from-literal=valkey-connection-uri="$VALKEY_URI"

unset ADMIN_PASSWORD DB_PASSWORD PG_ADMIN_PASSWORD VALKEY_PASSWORD VALKEY_URI
```

**In this lab, the three Secrets have already been created. Do not rerun the creation block against existing Secrets.** The verification output showed:

```text
NAME                      TYPE     DATA
 gitea-admin-secret        Opaque   2
 gitea-postgresql-secret   Opaque   2
 gitea-valkey-secret       Opaque   2
```

Expected keys:

| Secret | Keys |
|---|---|
| `gitea-admin-secret` | `username`, `password` |
| `gitea-postgresql-secret` | `password`, `postgres-password` |
| `gitea-valkey-secret` | `valkey-password`, `valkey-connection-uri` |

Verification command (does not display secret values):

```bash
kubectl get secrets -n gitea

for secret in gitea-admin-secret gitea-postgresql-secret gitea-valkey-secret; do
  echo "===== $secret ====="
  kubectl describe secret "$secret" -n gitea
done
```

The Valkey password was also checked against the password embedded in its connection URI without printing either value:

```bash
VALKEY_PASS=$(kubectl get secret gitea-valkey-secret \
  -n gitea -o jsonpath='{.data.valkey-password}' | base64 -d)
VALKEY_URI=$(kubectl get secret gitea-valkey-secret \
  -n gitea -o jsonpath='{.data.valkey-connection-uri}' | base64 -d)

case "$VALKEY_URI" in
  "redis://:${VALKEY_PASS}@"*) echo "Valkey password and connection URI match" ;;
  *) echo "ERROR: Valkey password mismatch" ;;
esac
unset VALKEY_PASS VALKEY_URI
```

### 5.3 IMPORTANT: preserve the generated Gitea credentials

The original generation command unset its password variables after creating the Secrets. The passwords were not printed or saved during that command. Before installing Gitea, save a protected local copy from Kubernetes so the Gitea admin password is available for first login. Run as root on the master:

```bash
umask 077
CRED_FILE=/root/gitea-credentials.txt
{
  printf 'GITEA_ADMIN_USERNAME=%s\n' "$(kubectl get secret gitea-admin-secret -n gitea -o jsonpath='{.data.username}' | base64 -d)"
  printf 'GITEA_ADMIN_PASSWORD=%s\n' "$(kubectl get secret gitea-admin-secret -n gitea -o jsonpath='{.data.password}' | base64 -d)"
  printf 'POSTGRES_GITEA_PASSWORD=%s\n' "$(kubectl get secret gitea-postgresql-secret -n gitea -o jsonpath='{.data.password}' | base64 -d)"
  printf 'POSTGRES_ADMIN_PASSWORD=%s\n' "$(kubectl get secret gitea-postgresql-secret -n gitea -o jsonpath='{.data.postgres-password}' | base64 -d)"
  printf 'VALKEY_PASSWORD=%s\n' "$(kubectl get secret gitea-valkey-secret -n gitea -o jsonpath='{.data.valkey-password}' | base64 -d)"
  printf 'VALKEY_CONNECTION_URI=%s\n' "$(kubectl get secret gitea-valkey-secret -n gitea -o jsonpath='{.data.valkey-connection-uri}' | base64 -d)"
} > "$CRED_FILE"
chmod 600 "$CRED_FILE"
ls -l "$CRED_FILE"
echo "Credentials saved to $CRED_FILE; do not display, commit, or share this file."
```

Back this file up to an approved password manager or secure offline location. Do not put it in the Git repository.

### 5.4 Gitea render validation already performed

A first render to `/tmp/gitea-rendered.yaml` failed because of file permissions. Rendering to `/root/gitea-rendered.yaml` succeeded:

```bash
helm template gitea gitea/gitea \
  --version 12.7.0 \
  --namespace gitea \
  -f /home/master/devbox-gitops/applications/gitea/values.yaml \
  > /root/gitea-rendered.yaml

echo "Render exit code: $?"
```

The rendered resources referenced all three Secrets and all four Gitea Secret-backed environment variables. The final PVC inspection confirmed:

- `gitea-shared-storage`: `5Gi`, `longhorn`
- PostgreSQL claim template: `3Gi`, `longhorn`
- Valkey claim template: `1Gi`, `longhorn`

Gitea has not yet been synced/installed.

## 6. Prometheus, Loki and Grafana test storage

The following values were changed and verified:

### Prometheus

```bash
cd /home/master/devbox-gitops/applications/prometheus

yq -i '
  .server.persistentVolume.size = "2Gi" |
  .server.persistentVolume.storageClass = "longhorn" |
  .alertmanager.persistence.size = "1Gi" |
  .alertmanager.persistence.storageClass = "longhorn"
' values.yaml

# Verify
yq '.server.persistentVolume.size,
    .server.persistentVolume.storageClass,
    .alertmanager.persistence.size,
    .alertmanager.persistence.storageClass' values.yaml
```

Verified values: Prometheus server `2Gi`, Alertmanager `1Gi`, both `longhorn`.

### Loki

Loki is configured in Monolithic mode with one Single Binary replica. The active persistence block was changed:

```bash
cd /home/master/devbox-gitops/applications/loki
yq -i '.singleBinary.persistence.size = "3Gi"' values.yaml

yq '.deploymentMode,
    .singleBinary.replicas,
    .singleBinary.persistence.enabled,
    .singleBinary.persistence.size,
    .singleBinary.persistence.storageClass' values.yaml
```

Verified values: `Monolithic`, `1`, `true`, `3Gi`, `longhorn`.

### Grafana

```bash
cd /home/master/devbox-gitops/applications/grafana
yq -i '.persistence.size = "1Gi"' values.yaml

yq '.persistence.enabled,
    .persistence.size,
    .persistence.storageClassName' values.yaml
```

Verified values: persistence enabled, `1Gi`, `longhorn`.

### Aggregate application PVC requests

| Application/component | PVC request |
|---|---:|
| Gitea | 5Gi |
| PostgreSQL | 3Gi |
| Valkey | 1Gi |
| Prometheus | 2Gi |
| Alertmanager | 1Gi |
| Loki | 3Gi |
| Grafana | 1Gi |
| **Total** | **16Gi** |

With three Longhorn replicas, a rough planning estimate is about 16Gi of replica data capacity on each of the three nodes (about 48Gi across all nodes), before Longhorn metadata, snapshots, filesystem overhead and disk reservation. Each VM is planned to receive a dedicated 40GB storage disk. Confirm actual formatted filesystem capacity and Longhorn available/reserved capacity before relying on three replicas.

## 7. Longhorn 1.12.2 configuration prepared

Helm repository and version:

```bash
helm repo add longhorn https://charts.longhorn.io
helm repo update
helm show values longhorn/longhorn --version 1.12.2 > longhorn-default-values.yaml
helm pull longhorn/longhorn --version 1.12.2 --untar --untardir /tmp/longhorn-chart
```

The downloaded chart was confirmed as `longhorn` version `1.12.2`.

The prepared `applications/longhorn/values.yaml` is:

```yaml
# Longhorn 1.12.2 - DevBox testing environment

global:
  tolerations:
    - key: node-role
      operator: Equal
      value: platform
      effect: NoSchedule

defaultSettings:
  defaultDataPath: /var/lib/longhorn/
  createDefaultDiskLabeledNodes: false
  defaultReplicaCount: 3
  storageMinimalAvailablePercentage: 25
  taintToleration: "node-role=platform:NoSchedule"

persistence:
  defaultClass: true
  defaultClassReplicaCount: 3

longhornManager:
  tolerations:
    - key: node-role
      operator: Equal
      value: platform
      effect: NoSchedule

longhornDriver:
  tolerations:
    - key: node-role
      operator: Equal
      value: platform
      effect: NoSchedule

longhornUI:
  replicas: 1
  tolerations:
    - key: node-role
      operator: Equal
      value: platform
      effect: NoSchedule
```

`createDefaultDiskLabeledNodes: false` means Longhorn creates a default disk on each node as it is added, using `/var/lib/longhorn/`. Therefore, each VM's dedicated filesystem must already be mounted at that path before Longhorn discovers the node. Verify with `findmnt` and `mountpoint` before Longhorn installation.

The Longhorn chart passed lint:

```bash
helm lint /tmp/longhorn-chart/longhorn -f values.yaml
```

Output: `1 chart(s) linted, 0 chart(s) failed`.

It was rendered to `/tmp/longhorn-rendered.yaml`. Inspection confirmed that the `longhorn-manager` DaemonSet, `longhorn-driver-deployer` Deployment and `longhorn-ui` Deployment tolerate the master's `node-role=platform:NoSchedule` taint.

The chart renders its StorageClass definition inside ConfigMap `longhorn-storageclass`. The embedded StorageClass was verified as:

- Name: `longhorn`
- Provisioner: `driver.longhorn.io`
- Default class: true
- `numberOfReplicas: "3"`
- `allowVolumeExpansion: true`
- Reclaim policy: `Delete`
- Data engine: `v1`

Because the reclaim policy is `Delete`, deleting a PVC can delete its Longhorn volume. Do not delete test PVCs unless that is intended.

## 8. Longhorn Argo CD Application prepared

`applications/longhorn/application.yaml` uses:

- Helm repository: `https://charts.longhorn.io`
- Chart: `longhorn`
- Version: `1.12.2`
- GitHub values source: `https://github.com/aimlcloud/devbox-gitops.git`
- Values path: `$values/applications/longhorn/values.yaml`
- Namespace: `longhorn-system`
- `CreateNamespace=true`
- Automated sync with prune and self-heal

## 9. Bootstrap App-of-Apps prepared

`bootstrap/application.yaml` is configured to read the GitHub repository, path `applications`, branch `main`, and recursively include only `**/application.yaml` files. It creates the child Application resources in namespace `argocd`.

Bootstrap content:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: devbox-bootstrap
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/aimlcloud/devbox-gitops.git
    targetRevision: main
    path: applications
    directory:
      recurse: true
      include: '**/application.yaml'
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      selfHeal: true
```

This bootstrap has been YAML-validated, but it has not yet been applied. Because the child Applications have automated sync enabled, applying the bootstrap will cause child Applications to be created and then reconcile. Apply it only after GitHub contains the desired files and the cluster/storage prerequisites are ready.

## 10. Git validation and repository state

The five child Application YAML files were validated with `yq`, and the old internal Gitea URL search returned no matches:

```bash
cd /home/master/devbox-gitops

OLD='http://git.int.devbox/platform/devbox-gitops.git'
grep -RInF "$OLD" applications || echo "No old Git URL found"

for f in applications/*/application.yaml; do
  echo "Checking $f"
  yq '.' "$f" >/dev/null || exit 1
done

yq '.' bootstrap/application.yaml >/dev/null
```

The Git remote was observed as `origin https://github.com/aimlcloud/devbox-gitops.git`. However, the `git status --short` output was empty during an earlier check, so verify that all intended files are tracked and committed before assuming GitHub is up to date:

```bash
su - master
cd ~/devbox-gitops

git remote -v
git branch --show-current
git status
git ls-files bootstrap applications
git log -5 --oneline
```

Before committing, inspect the exact changes and exclude default-value dumps, rendered YAML, backups and secrets. Stage only intended source files:

```bash
git add bootstrap/application.yaml
git add applications/gitea/application.yaml applications/gitea/values.yaml
git add applications/grafana/application.yaml applications/grafana/values.yaml
git add applications/loki/application.yaml applications/loki/values.yaml
git add applications/longhorn/application.yaml applications/longhorn/values.yaml
git add applications/prometheus/application.yaml applications/prometheus/values.yaml

git status --short
git diff --cached --check
git diff --cached
```

Only after reviewing the staged diff and confirming no credentials are included:

```bash
git commit -m "Prepare DevBox infrastructure GitOps applications"
git push origin main
```

If Git says there is nothing to commit, inspect `git log`, `git ls-files` and the GitHub `main` branch to determine whether changes are already committed/pushed. Do not assume a clean status means GitHub is current.

## 11. Installation sequence still pending

Do not apply the bootstrap or sync child Applications until these checks are complete:

1. Start `worker-1` and `worker-2` VMs.
2. On each of `master`, `worker-1`, `worker-2`, verify the dedicated disk filesystem is mounted at `/var/lib/longhorn/`:

   ```bash
   findmnt /var/lib/longhorn
   df -hT /var/lib/longhorn
   mountpoint /var/lib/longhorn
   ```

   Do not accept a directory on the root filesystem as a substitute for the dedicated mounted disk.

3. From the master, verify Kubernetes nodes and labels:

   ```bash
   kubectl get nodes -o wide --show-labels
   kubectl get nodes -o custom-columns='NAME:.metadata.name,TAINTS:.spec.taints'
   ```

   Expected roles: `master=node-role:platform`, `worker-1=node-role:desktop`, `worker-2=node-role:workload`. All three should be `Ready`.

4. Confirm Longhorn-required packages/kernel prerequisites are installed on all nodes. At minimum, verify `open-iscsi`/`iscsid` and NFS client utilities according to the Longhorn prerequisites for the chosen deployment. Check the actual OS and service names on each VM.

5. Confirm the GitHub `main` branch contains the latest intended YAML files.

6. Apply the bootstrap from the repo checkout (once the root Application is intended to start all child apps):

   ```bash
   kubectl apply -f /home/master/devbox-gitops/bootstrap/application.yaml
   kubectl get applications -n argocd
   ```

7. Monitor Longhorn:

   ```bash
   kubectl get pods -n longhorn-system -o wide
   kubectl get nodes.longhorn.io -n longhorn-system
   kubectl get storageclass
   kubectl get pvc -A
   ```

   Verify each Longhorn node has the intended disk path, disk capacity and schedulability. Verify the `longhorn` StorageClass has three replicas before relying on it.

8. Verify the application PVCs bind and workloads become healthy:

   ```bash
   kubectl get pvc -A
   kubectl get pods -A -o wide
   kubectl get applications -n argocd
   ```

9. Gitea is configured with HTTP NodePort `30080` and SSH NodePort `30022`; verify the rendered Services and actual node reachability after it is healthy.

## 12. Important current-state summary

Completed/prepared:

- GitHub remote URL selected and old internal GitOps URLs replaced in five child Applications.
- Five child Application YAML files validated.
- Bootstrap manifest created and YAML-validated.
- Longhorn 1.12.2 values and Application prepared; chart lint and render passed.
- Gitea `gitea` namespace created.
- Three Gitea Kubernetes Secrets created and their keys verified.
- Valkey password and connection URI match verified.
- Gitea render succeeded to `/root/gitea-rendered.yaml`; Secret references and PVC sizes verified.
- Prometheus, Loki and Grafana test persistence values reduced and checked.

Not yet completed:

- Confirm saving the generated Gitea credentials to a root-only file/password manager.
- Confirm Git files are committed and pushed to GitHub `main`.
- Start the two worker VMs and verify all three dedicated disk mounts.
- Sync/install Longhorn through Argo CD and verify all three Longhorn nodes and the StorageClass.
- Sync/install Gitea, Prometheus, Loki and Grafana and validate pods, PVCs and services.

Keep the bootstrap unapplied until the worker/storage checks are complete, because the child Applications have automated sync enabled.

---

## 13. Gitea architecture and built-in container registry

> **Current-state update (10 December 2026):** This section records the later Gitea deployment and registry work. It supersedes the earlier preparation-only statements in Sections 5, 11 and 12 where those statements say Gitea has not yet been installed. The live cluster and command output from the later work are the source of truth for the current state.

### 13.1 What Gitea provides in the DevBox platform

Gitea is the self-hosted Git service for the DevBox environment. In this lab it also provides an integrated OCI-compatible container registry. That means the same Gitea application provides Git repositories and package/ container-image storage; a separate Harbor deployment is not required for this initial lab.

The registry is a feature inside Gitea's Packages functionality. It is not a separate Kubernetes application or a separate registry Pod.

### 13.2 Architecture and request flow

```text
                  Developer / Platform administrator
                               |
                 +-------------+-------------+
                 |                           |
             Git over HTTP                Docker CLI
                 |                           |
                 +-------------+-------------+
                               |
                    NodePort 192.168.1.10
                         TCP 30080
                               |
                         gitea-http
                  Kubernetes Service :3000
                               |
                     Gitea application Pod
                       (Packages enabled)
                         /           \
                        /             \
             PostgreSQL              Valkey
             application             cache / session /
             metadata                queue support
                        |
                 Persistent volumes
                  backed by Longhorn
                        |
              Gitea package / OCI image
                     storage data
```

**Container image push flow**

```text
Local Docker image
       |
       | docker tag
       v
192.168.1.10:30080/gopiath/test-image:v1
       |
       | docker login (Gitea username + access token)
       | docker push
       v
Gitea HTTP NodePort :30080
       |
       v
Gitea Packages / Container Registry
       |
       +---- package metadata in Gitea
       |
       +---- image layers and manifests in Gitea storage
       |
       v
Gitea UI -> user profile -> Packages
```

### 13.3 Gitea components in this deployment

| Component | Purpose | DevBox deployment detail |
|---|---|---|
| Gitea application | Web UI, Git hosting, authentication, API and Packages/registry endpoints | Helm release `gitea`; one replica in the current lab configuration |
| `gitea-http` Service | Exposes Gitea HTTP and registry API traffic inside Kubernetes | NodePort `30080` on the node; Service port `3000` |
| `gitea-ssh` Service | Git-over-SSH access | NodePort `30022`; Service port `22` |
| PostgreSQL | Stores Gitea relational application metadata, users, repositories metadata and package metadata | PostgreSQL enabled; standalone, not PostgreSQL HA |
| Valkey | Cache, session and queue backend | Standalone Valkey enabled; cluster mode disabled |
| Gitea persistent storage | Stores repository data, attachments and package/blob data | Gitea shared PVC was configured as `5Gi` on StorageClass `longhorn` |
| PostgreSQL PVC | Persistent database data | `3Gi` on `longhorn` |
| Valkey PVC | Persistent Valkey data | `1Gi` on `longhorn` |
| Longhorn | Kubernetes persistent-volume storage layer | Provides the backing storage for the PVCs |

**Important distinction:** PostgreSQL stores application metadata; it is not the place where Docker image layers should be thought of as relational database rows. The image/package content is stored in Gitea's persistent storage. Keep all Gitea, PostgreSQL and Valkey PVCs. Do not delete PVCs as a troubleshooting shortcut.

### 13.4 Enable the Gitea Packages / container registry feature

The Gitea Helm values file in GitOps is:

```text
/home/master/devbox-gitops/applications/gitea/values.yaml
```

The Packages feature must be enabled in the Gitea configuration. The relevant values block is:

```yaml
gitea:
  config:
    packages:
      ENABLED: true
```

The live Gitea configuration was checked in the running application and showed:

```ini
[packages]
ENABLED = true
```

The Gitea configuration also uses the lab's externally reachable base URL:

```ini
[server]
ROOT_URL = http://192.168.1.10:30080/
DOMAIN = 192.168.1.10
```

The registry endpoint used by Docker is:

```text
http://192.168.1.10:30080
```

The registry API path is `/v2/`. A request to `/v2/` can return `401 Unauthorized` when no credentials are supplied. That response is normal for an authenticated registry and, by itself, does not mean the registry is disabled.

#### Verify the setting without printing secrets

Do not `cat` the entire `app.ini`, because it can contain secret values. To inspect only the Packages setting from the Gitea Pod, first identify the Pod:

```bash
kubectl get pods -n gitea
```

Then run the following, replacing `<gitea-pod-name>` with the actual Gitea Pod name:

```bash
kubectl exec -n gitea <gitea-pod-name> -- \
  awk '/^\[packages\]/{show=1; print; next} /^\[/{show=0} show && /^ENABLED[[:space:]]*=/{print}' \
  /data/gitea/conf/app.ini
```

Expected output:

```ini
[packages]
ENABLED = true
```

The live setting was confirmed as enabled during the registry setup. The GitOps values change was committed as `e8e8d97` (`Configure Gitea container registry`) and pushed to the GitHub `main` branch.

### 13.5 Create a Gitea user for image publishing

Use a normal Gitea user for image publishing rather than using the Gitea administrator account for routine Docker operations.

In the Gitea UI:

1. Sign in to Gitea.
2. Create or use a non-administrator account. The example account used in the lab commands is `gopiath`.
3. Sign in as that account.
4. Open **User Settings → Applications**.
5. Generate a personal access token for registry use. Give it a descriptive name such as `container-registry`.
6. If the UI offers package scopes, grant the permissions needed to read and write packages.
7. Copy the token when it is generated and store it securely.

Use the token as the Docker password. Do not put the token in a shell command, Git repository, runbook, screenshot or chat message. Docker's interactive password prompt avoids placing it in the command history.

### 13.6 Configure Docker to use the lab's HTTP registry

The current lab endpoint uses plain HTTP. Docker assumes HTTPS for registries unless the endpoint is explicitly configured as an insecure registry.

On the machine running the Docker Engine (in this lab, `master`), create or edit:

```text
/etc/docker/daemon.json
```

For a new file, use:

```bash
mkdir -p /etc/docker

cat > /etc/docker/daemon.json <<'EOF'
{
  "insecure-registries": [
    "192.168.1.10:30080"
  ]
}
EOF
```

If the file already exists, **do not overwrite it blindly**. Merge the `insecure-registries` entry into the existing JSON while preserving other settings.

Validate the JSON and restart Docker:

```bash
python3 -m json.tool /etc/docker/daemon.json
systemctl restart docker
systemctl status docker --no-pager
```

This restarts the standalone Docker Engine only. Do not restart `rke2-server` for this Docker client configuration.

**Security note:** An insecure registry sends traffic over HTTP without TLS. This is acceptable only as a controlled lab arrangement on a trusted network. Use HTTPS with a trusted certificate before exposing the registry to untrusted networks or using it for production workloads.

### 13.7 Build a small demonstration image

Create a working directory:

```bash
mkdir -p ~/http-demo
cd ~/http-demo
```

Create a sample web page:

```bash
cat > index.html <<'EOF'
<!DOCTYPE html>
<html>
<head>
    <title>DevBox HTTP Demo</title>
</head>
<body>
    <h1>Hello from DevBox!</h1>
    <h2>Gitea Container Registry Test</h2>
    <p>Our first custom Docker image is running successfully.</p>
</body>
</html>
EOF
```

Create the Dockerfile:

```bash
cat > Dockerfile <<'EOF'
FROM nginx:alpine

LABEL maintainer="DevBox Platform"
LABEL application="http-demo"

COPY index.html /usr/share/nginx/html/index.html

EXPOSE 80

CMD ["nginx", "-g", "daemon off;"]
EOF
```

Build the image:

```bash
docker build -t http-demo:1.0 .
```

Confirm it exists locally:

```bash
docker images | grep http-demo
```

Run it locally and test the web response:

```bash
docker run -d --name http-demo -p 8080:80 http-demo:1.0
curl http://localhost:8080
```

Expected page content includes `Hello from DevBox!` and `Gitea Container Registry Test`.

If a container with this name already exists, inspect it before removing or replacing it. Do not delete unrelated containers.

### 13.8 Log in to the Gitea registry

Use the Gitea username and the access token generated in Section 13.5:

```bash
docker login 192.168.1.10:30080 -u gopiath
```

At the `Password:` prompt, enter the token. Do not paste the token into the command itself.

Expected success:

```text
Login Succeeded
```

Troubleshooting interpretation:

| Error/result | Meaning / next check |
|---|---|
| `server gave HTTP response to HTTPS client` | Docker is still attempting HTTPS. Check `/etc/docker/daemon.json`, validate JSON and restart Docker. |
| `http://.../v2/: unauthorized` during login | Docker reached the HTTP registry, but authentication was not accepted. Check the username and use a valid Gitea access token. |
| `Login Succeeded` | Docker authenticated to the registry. Proceed to tag and push. |

### 13.9 Tag and push the image

The registry image naming format is:

```text
REGISTRY_HOST:PORT/GITEA_USERNAME/IMAGE_NAME:TAG
```

For this lab:

```text
192.168.1.10:30080/gopiath/test-image:v1
```

Tag the locally built `http-demo:1.0` image with that registry name:

```bash
docker tag http-demo:1.0 \
  192.168.1.10:30080/gopiath/test-image:v1
```

Verify both names refer to the local image:

```bash
docker images | grep -E 'http-demo|test-image'
```

Push it:

```bash
docker push 192.168.1.10:30080/gopiath/test-image:v1
```

A successful push uploads the image manifest and any missing image layers to Gitea. If Docker reports an authorization/permission error, check that the token belongs to `gopiath` and has package write permission.

### 13.10 View the image in the Gitea UI

Open:

```text
http://192.168.1.10:30080
```

Then:

1. Sign in as `gopiath`.
2. Open the user profile menu.
3. Select **Packages**.
4. Find the container package `test-image`.
5. Open it and check the `v1` version/tag.

Expected image reference:

```text
192.168.1.10:30080/gopiath/test-image:v1
```

If it is not visible, first confirm the `docker push` command completed successfully and check that you are viewing Packages for the same Gitea user/owner used in the image name.

### 13.11 What has been demonstrated and what remains

Completed/confirmed in the later registry session:

- Gitea's live `[packages] ENABLED = true` setting was verified.
- Docker was configured to trust the HTTP registry endpoint `192.168.1.10:30080`.
- The first login attempts changed from an HTTPS protocol error to an HTTP `unauthorized` response, confirming Docker was reaching the HTTP endpoint.
- A subsequent `docker login` as `gopiath` succeeded.

Complete the following verification before marking the image-publishing test fully complete:

- Confirm the `docker push` command returned successfully.
- Confirm `test-image` with tag `v1` is visible under the `gopiath` Packages page.
- Record the final image reference and push date in the lab notes.

### 13.12 Next stage: allow RKE2 nodes to pull from Gitea

Docker's `/etc/docker/daemon.json` applies to the Docker Engine on the machine where it is configured. RKE2 Kubernetes nodes use RKE2's bundled containerd, not this Docker daemon.

Therefore, the Docker insecure-registry setting does **not** automatically configure image pulls for Kubernetes Pods. The next separate task is to configure the RKE2 containerd registry settings (normally `/etc/rancher/rke2/registries.yaml`) on every node that may pull the image, then plan the required RKE2 service restarts carefully.

Do not perform that node-level change as part of the Docker login/push procedure. First complete and verify the Gitea package push. For a long-lived or production environment, prefer an HTTPS registry endpoint with a trusted CA rather than an HTTP insecure registry.

