# K3s IaC — Deployment Guide

## Prerequisites

- **Control node:** Ansible 2.15+, Python 3.8+, `kubectl`, `helm` installed
- **Target nodes:** Ubuntu/CentOS/RHEL with `curl`, `systemd`, SSH access
- **Network:** All nodes reachable from control node, MetalLB IP range available

## Quick Start

### 1. Install Ansible Collections
```bash
ansible-galaxy collection install -r requirements.yml --force
```

### 2. Choose Environment & Source Config
```bash
# Local single-node
source deployments/local-testing/env.config

# Lab multi-node
source deployments/lab-testing/env.config

# Production HA
source deployments/production/env.config
```

### 3. Deploy
```bash
# Option A — Using the install script
./deployments/install.sh local-testing

# Option B — Direct ansible-playbook
ansible-playbook playbooks/main.yml \
  -i inventories/local-testing/hosts.yml \
  --extra-vars "@configs/local-testing.yaml"
```

### 4. Deploy Specific Components
```bash
# Only MetalLB
ansible-playbook playbooks/main.yml \
  -i inventories/local-testing/hosts.yml \
  --extra-vars "@configs/local-testing.yaml" \
  --tags metallb

# Only monitoring stack
ansible-playbook playbooks/main.yml \
  -i inventories/local-testing/hosts.yml \
  --extra-vars "@configs/local-testing.yaml" \
  --tags monitoring
```

### 5. Teardown
```bash
./deployments/teardown.sh local-testing
```

## GitHub Actions Integration

### Setting Up Self-Hosted Runners (ARC)

1. Set environment variables before deploying:
   ```bash
   export GITHUB_CONFIG_URL=https://github.com/your-org
   export GITHUB_PAT=ghp_your_token_here
   ```

2. Deploy with ARC enabled (lab-testing or production configs already enable it)

3. Runners auto-register with your GitHub org and scale based on demand

### Artifacts on MinIO

- Runners have MinIO credentials mounted as environment variables
- Use `mc` (MinIO Client) in your workflow to push/pull artifacts:
  ```yaml
  - name: Upload artifact
    run: |
      mc alias set minio http://$MINIO_ENDPOINT $MINIO_ACCESS_KEY $MINIO_SECRET_KEY
      mc cp build-output.tar.gz minio/artifacts/
  ```

### Logs on Loki

- Promtail ships all pod logs (including runner pods) to Loki automatically
- View logs in Grafana: `{namespace="arc-runners"}`
- Loki logs are backed up via CronJob to local/NFS storage

## Available Tags

| Tag | Components |
|-----|-----------|
| `k3s` | K3s master + workers |
| `master` | Master node only |
| `workers` | Worker nodes only |
| `components` | All cluster components |
| `metallb` | MetalLB load balancer |
| `ingress` | NGINX or Traefik ingress |
| `cert-manager` | Cert-Manager |
| `minio` | MinIO object storage |
| `monitoring` | Prometheus + Loki + Grafana |
| `prometheus` | Prometheus only |
| `loki` | Loki + Promtail only |
| `grafana` | Grafana only |
| `arc` | GitHub ARC controller + runners |
| `backup` | Backup CronJobs |

## Accessing Services

| Service | URL |
|---------|-----|
| Kubernetes API | `https://<master-ip>:6443` |
| Grafana | `http://<lb-ip>:3000` (admin/admin) |
| MinIO Console | `http://<lb-ip>:9001` |
| Prometheus | `http://<lb-ip>:9090` |
