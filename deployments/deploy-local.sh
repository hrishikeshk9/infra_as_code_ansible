#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# deploy-local.sh — Deploy full stack on local K3s (no sudo, no ansible)
# Deploys: MetalLB, Cert-Manager, MinIO, Loki+Promtail, Prometheus, Grafana
# Optional: GitHub ARC (when GITHUB_CONFIG_URL and GITHUB_PAT are set)
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Source env.config if it exists (provides GITHUB_CONFIG_URL, GITHUB_PAT, etc)
if [[ -f "$SCRIPT_DIR/local-testing/env.config" ]]; then
  source "$SCRIPT_DIR/local-testing/env.config"
fi

export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"

# ARC config — set via env vars or env.config
GITHUB_CONFIG_URL="${GITHUB_CONFIG_URL:-}"
GITHUB_PAT="${GITHUB_PAT:-}"
ARC_RUNNER_NAMESPACE="${ARC_RUNNER_NAMESPACE:-arc-runners}"
ARC_MIN_RUNNERS="${ARC_MIN_RUNNERS:-0}"
ARC_MAX_RUNNERS="${ARC_MAX_RUNNERS:-5}"

echo "============================================"
echo " K3s Local-Testing — Full Stack Deploy"
echo "============================================"
echo "Context: $(kubectl config current-context)"
echo "Node:    $(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')"
if [[ -n "$GITHUB_CONFIG_URL" && -n "$GITHUB_PAT" ]]; then
  echo "ARC:     ENABLED (${GITHUB_CONFIG_URL})"
  TOTAL_STEPS=9
else
  echo "ARC:     DISABLED (set GITHUB_CONFIG_URL + GITHUB_PAT to enable)"
  TOTAL_STEPS=8
fi
echo ""

# --- Helper: wait for deployment ready ---
wait_for_deploy() {
  local ns=$1 name=$2 timeout=${3:-300}
  echo "  Waiting for $ns/$name to be ready (${timeout}s timeout)..."
  kubectl rollout status deployment/"$name" -n "$ns" --timeout="${timeout}s" 2>&1 || {
    echo "  WARNING: $ns/$name not ready within timeout, continuing..."
    return 1
  }
}

wait_for_statefulset() {
  local ns=$1 name=$2 timeout=${3:-300}
  echo "  Waiting for $ns/$name statefulset to be ready (${timeout}s timeout)..."
  kubectl rollout status statefulset/"$name" -n "$ns" --timeout="${timeout}s" 2>&1 || {
    echo "  WARNING: $ns/$name not ready within timeout, continuing..."
    return 1
  }
}

wait_for_daemonset() {
  local ns=$1 name=$2 timeout=${3:-300}
  echo "  Waiting for $ns/$name daemonset to be ready (${timeout}s timeout)..."
  kubectl rollout status daemonset/"$name" -n "$ns" --timeout="${timeout}s" 2>&1 || {
    echo "  WARNING: $ns/$name not ready within timeout, continuing..."
    return 1
  }
}

# =============================================================
# 1. Create Namespaces
# =============================================================
echo "[1/${TOTAL_STEPS}] Creating namespaces..."
for ns in metallb-system ingress-nginx cert-manager minio monitoring backup arc-systems arc-runners; do
  kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f - 2>&1 | grep -v "unchanged"
done
echo "  Done."

# =============================================================
# 2. MetalLB
# =============================================================
echo ""
echo "[2/${TOTAL_STEPS}] Deploying MetalLB v0.13.12..."
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.13.12/config/manifests/metallb-native.yaml 2>&1 | tail -3

echo "  Waiting for MetalLB controller..."
# MetalLB controller might take a moment
for i in $(seq 1 30); do
  READY=$(kubectl get deployment controller -n metallb-system -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo "0")
  if [[ "$READY" -ge 1 ]]; then
    echo "  MetalLB controller ready."
    break
  fi
  sleep 5
done

echo "  Configuring IP pool (127.0.0.50-127.0.0.70)..."
cat <<'EOF' | kubectl apply -f -
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: local-pool
  namespace: metallb-system
spec:
  addresses:
    - 127.0.0.50-127.0.0.70
---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: local-l2
  namespace: metallb-system
spec:
  ipAddressPools:
    - local-pool
EOF
echo "  MetalLB done."

# =============================================================
# 3. Cert-Manager
# =============================================================
echo ""
echo "[3/${TOTAL_STEPS}] Deploying Cert-Manager..."
helm repo add jetstack https://charts.jetstack.io 2>/dev/null || true
helm repo update jetstack 2>&1 | tail -1

helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager \
  --set crds.enabled=true \
  --set replicaCount=1 \
  --set global.leaderElection.namespace=cert-manager \
  --wait --timeout 5m 2>&1 | tail -3

wait_for_deploy cert-manager cert-manager 120
echo "  Cert-Manager done."

# =============================================================
# 4. MinIO (standalone + bucket creation)
# =============================================================
echo ""
echo "[4/${TOTAL_STEPS}] Deploying MinIO (standalone)..."
helm repo add minio https://charts.min.io/ 2>/dev/null || true
helm repo update minio 2>&1 | tail -1

helm upgrade --install minio minio/minio \
  --namespace minio \
  --set mode=standalone \
  --set replicas=1 \
  --set persistence.size=1Gi \
  --set rootUser=minioadmin \
  --set rootPassword=minioadmin \
  --set "extraEnvVars[0].name=MINIO_ROOT_PASSWORD" \
  --set "extraEnvVars[0].value=minioadmin" \
  --set resources.requests.memory=256Mi \
  --set resources.requests.cpu=100m \
  --set buckets[0].name=artifacts,buckets[0].policy=none,buckets[0].purge=false \
  --set buckets[1].name=runner-cache,buckets[1].policy=none,buckets[1].purge=false \
  --set consoleIngress.enabled=false \
  --wait --timeout 5m 2>&1 | tail -3

echo "  Waiting for MinIO pod..."
for i in $(seq 1 60); do
  PHASE=$(kubectl get pods -n minio -l app=minio -o jsonpath='{.items[0].status.phase}' 2>/dev/null || echo "Pending")
  if [[ "$PHASE" == "Running" ]]; then
    echo "  MinIO pod running."
    break
  fi
  sleep 5
done

# Expose MinIO as NodePort for local access
kubectl patch svc minio -n minio --type merge -p '{"spec":{"type":"NodePort"}}' 2>/dev/null || true
kubectl patch svc minio-console -n minio --type merge -p '{"spec":{"type":"NodePort"}}' 2>/dev/null || true

MINIO_PORT=$(kubectl get svc minio -n minio -o jsonpath='{.spec.ports[0].nodePort}' 2>/dev/null || echo "?")
MINIO_CONSOLE_PORT=$(kubectl get svc minio-console -n minio -o jsonpath='{.spec.ports[0].nodePort}' 2>/dev/null || echo "?")
echo "  MinIO API: http://127.0.0.1:${MINIO_PORT}"
echo "  MinIO Console: http://127.0.0.1:${MINIO_CONSOLE_PORT}"
echo "  MinIO done."

# =============================================================
# 5. Loki + Promtail (log aggregation)
# =============================================================
echo ""
echo "[5/${TOTAL_STEPS}] Deploying Loki + Promtail..."
helm repo add grafana https://grafana.github.io/helm-charts 2>/dev/null || true
helm repo update grafana 2>&1 | tail -1

helm upgrade --install loki grafana/loki-stack \
  --namespace monitoring \
  --set loki.persistence.enabled=true \
  --set loki.persistence.size=2Gi \
  --set promtail.enabled=true \
  --set grafana.enabled=false \
  --set loki.isDefault=false \
  --set loki.resources.requests.memory=128Mi \
  --set loki.resources.requests.cpu=50m \
  --wait --timeout 5m 2>&1 | tail -3

echo "  Waiting for Loki..."
for i in $(seq 1 30); do
  READY=$(kubectl get pods -n monitoring -l app=loki -o jsonpath='{.items[0].status.containerStatuses[0].ready}' 2>/dev/null || echo "false")
  if [[ "$READY" == "true" ]]; then
    echo "  Loki ready."
    break
  fi
  sleep 5
done

wait_for_daemonset monitoring loki-promtail 120 || true
echo "  Loki + Promtail done."

# =============================================================
# 6. Prometheus
# =============================================================
echo ""
echo "[6/${TOTAL_STEPS}] Deploying Prometheus..."
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts 2>/dev/null || true
helm repo update prometheus-community 2>&1 | tail -1

helm upgrade --install prometheus prometheus-community/prometheus \
  --namespace monitoring \
  --set server.replicaCount=1 \
  --set server.retention=15d \
  --set server.persistentVolume.size=2Gi \
  --set alertmanager.enabled=false \
  --set pushgateway.enabled=false \
  --set prometheus-node-exporter.enabled=false \
  --set server.resources.requests.memory=256Mi \
  --set server.resources.requests.cpu=100m \
  --wait --timeout 5m 2>&1 | tail -3

wait_for_deploy monitoring prometheus-server 180 || true
echo "  Prometheus done."

# =============================================================
# 7. Grafana (with Prometheus + Loki datasources)
# =============================================================
echo ""
echo "[7/${TOTAL_STEPS}] Deploying Grafana..."

# Create datasource config
cat <<'EOF' | kubectl apply -f -
apiVersion: v1
kind: ConfigMap
metadata:
  name: grafana-datasources
  namespace: monitoring
  labels:
    grafana_datasource: "true"
data:
  datasources.yaml: |
    apiVersion: 1
    datasources:
      - name: Prometheus
        type: prometheus
        url: http://prometheus-server.monitoring.svc.cluster.local
        access: proxy
        isDefault: true
      - name: Loki
        type: loki
        url: http://loki.monitoring.svc.cluster.local:3100
        access: proxy
        isDefault: false
EOF

helm upgrade --install grafana grafana/grafana \
  --namespace monitoring \
  --set replicas=1 \
  --set adminUser=admin \
  --set adminPassword=admin \
  --set sidecar.datasources.enabled=true \
  --set sidecar.datasources.label=grafana_datasource \
  --set sidecar.dashboards.enabled=true \
  --set sidecar.dashboards.label=grafana_dashboard \
  --set persistence.enabled=false \
  --set service.type=NodePort \
  --set resources.requests.memory=128Mi \
  --set resources.requests.cpu=50m \
  --wait --timeout 5m 2>&1 | tail -3

wait_for_deploy monitoring grafana 180 || true

GRAFANA_PORT=$(kubectl get svc grafana -n monitoring -o jsonpath='{.spec.ports[0].nodePort}' 2>/dev/null || echo "?")
echo "  Grafana: http://127.0.0.1:${GRAFANA_PORT} (admin/admin)"
echo "  Grafana done."

# =============================================================
# 8. GitHub Actions Runner Controller (ARC)
# =============================================================
if [[ -n "$GITHUB_CONFIG_URL" && -n "$GITHUB_PAT" ]]; then
  echo ""
  echo "[8/${TOTAL_STEPS}] Deploying GitHub Actions ARC..."

  # --- 8a. ghcr.io auth (OCI charts require authentication) ---
  echo "  Authenticating to ghcr.io..."
  echo "$GITHUB_PAT" | helm registry login ghcr.io --username "x-access-token" --password-stdin 2>&1 | tail -1

  # --- 8b. ARC Controller ---
  echo "  Installing ARC controller..."
  helm upgrade --install arc \
    --namespace arc-systems \
    oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set-controller \
    --wait --timeout 5m 2>&1 | tail -3

  wait_for_deploy arc-systems arc-gha-rs-controller 180 || true
  echo "  ARC controller ready."

  # --- 8c. GitHub PAT secret ---
  echo "  Creating GitHub PAT secret..."
  kubectl create secret generic github-arc-secret \
    --namespace "$ARC_RUNNER_NAMESPACE" \
    --from-literal=github_token="$GITHUB_PAT" \
    --dry-run=client -o yaml | kubectl apply -f - 2>&1 | tail -1

  # --- 8d. MinIO credentials secret for runner pods ---
  MINIO_CIP_ARC=$(kubectl get svc minio -n minio -o jsonpath='{.spec.clusterIP}')
  echo "  Creating MinIO credentials secret for runners..."
  kubectl create secret generic minio-credentials \
    --namespace "$ARC_RUNNER_NAMESPACE" \
    --from-literal=MINIO_ENDPOINT="http://${MINIO_CIP_ARC}:9000" \
    --from-literal=MINIO_ACCESS_KEY=minioadmin \
    --from-literal=MINIO_SECRET_KEY=minioadmin \
    --from-literal=MINIO_BUCKET_ARTIFACTS=artifacts \
    --from-literal=MINIO_BUCKET_CACHE=runner-cache \
    --dry-run=client -o yaml | kubectl apply -f - 2>&1 | tail -1

  # --- 8e. Runner Scale Set ---
  echo "  Deploying runner scale set..."
  echo "    GitHub URL: $GITHUB_CONFIG_URL"
  echo "    Runners:    min=${ARC_MIN_RUNNERS}, max=${ARC_MAX_RUNNERS}"

  helm upgrade --install arc-runner-set \
    --namespace "$ARC_RUNNER_NAMESPACE" \
    oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set \
    --set githubConfigUrl="$GITHUB_CONFIG_URL" \
    --set githubConfigSecret.github_token="$GITHUB_PAT" \
    --set minRunners="$ARC_MIN_RUNNERS" \
    --set maxRunners="$ARC_MAX_RUNNERS" \
    --set containerMode.type="dind" \
    --set 'template.spec.containers[0].name=runner' \
    --set 'template.spec.containers[0].image=ghcr.io/actions/actions-runner:latest' \
    --set 'template.spec.containers[0].envFrom[0].secretRef.name=minio-credentials' \
    --wait --timeout 5m 2>&1 | tail -3

  echo "  ARC runner scale set deployed."
  echo "  Runners will auto-scale on workflow dispatch."
  echo "  Runner logs are collected by Promtail → Loki (label: namespace=\"$ARC_RUNNER_NAMESPACE\")"
  echo "  ARC done."
else
  echo ""
  echo "[8/${TOTAL_STEPS}] Skipping GitHub ARC (GITHUB_CONFIG_URL or GITHUB_PAT not set)"
fi

# =============================================================
# 9. Smoke Test — validate Loki logs + MinIO artifacts
# =============================================================
echo ""
echo "[${TOTAL_STEPS}/${TOTAL_STEPS}] Running smoke test..."

MINIO_CIP=$(kubectl get svc minio -n minio -o jsonpath='{.spec.clusterIP}')
TIMESTAMP=$(date +%s)

# Clean up any previous smoke test
kubectl delete job smoke-test -n default 2>/dev/null || true
kubectl delete configmap smoke-test-script -n default 2>/dev/null || true
sleep 2

cat <<SMOKEEOF | kubectl apply -f -
apiVersion: v1
kind: ConfigMap
metadata:
  name: smoke-test-script
  namespace: default
data:
  run.sh: |
    #!/bin/sh
    echo "=== Smoke Test Started (deploy run ${TIMESTAMP}) ==="
    for i in \$(seq 1 5); do
      echo "[INFO] smoke-test log line \$i at \$(date -Iseconds)"
      sleep 1
    done
    echo "[INFO] Creating artifact..."
    echo "Deploy smoke test at \$(date -Iseconds)" > /tmp/artifact.txt
    echo "Run ID: ${TIMESTAMP}" >> /tmp/artifact.txt
    echo "Status: SUCCESS" >> /tmp/artifact.txt
    mc alias set m http://${MINIO_CIP}:9000 minioadmin minioadmin >/dev/null 2>&1
    mc cp /tmp/artifact.txt m/artifacts/smoke-tests/smoke-${TIMESTAMP}.txt
    if [ \$? -eq 0 ]; then
      echo "[INFO] Artifact uploaded to MinIO: smoke-tests/smoke-${TIMESTAMP}.txt"
    else
      echo "[ERROR] Artifact upload to MinIO failed"
      exit 1
    fi
    echo "=== Smoke Test Completed ==="
---
apiVersion: batch/v1
kind: Job
metadata:
  name: smoke-test
  namespace: default
  labels:
    app: smoke-test
spec:
  ttlSecondsAfterFinished: 300
  backoffLimit: 1
  template:
    metadata:
      labels:
        app: smoke-test
    spec:
      restartPolicy: Never
      containers:
        - name: smoke
          image: minio/mc:latest
          command: ["/bin/sh", "/scripts/run.sh"]
          volumeMounts:
            - name: script
              mountPath: /scripts
      volumes:
        - name: script
          configMap:
            name: smoke-test-script
            defaultMode: 0755
SMOKEEOF

echo "  Waiting for smoke test job (60s max)..."
kubectl wait --for=condition=complete job/smoke-test -n default --timeout=60s 2>&1 || {
  echo "  FAIL: Smoke test job did not complete."
  kubectl logs -n default -l app=smoke-test --tail=20 2>&1
  echo "============================================"
  echo " Deployment done BUT smoke test FAILED"
  echo "============================================"
  exit 1
}

echo "  Smoke test job completed."

# --- Verify artifact in MinIO ---
echo "  Verifying artifact in MinIO..."
ARTIFACT_CHECK=$(kubectl run smoke-minio-check -n default --rm -i --restart=Never \
  --image=minio/mc:latest --command -- /bin/sh -c \
  "mc alias set m http://${MINIO_CIP}:9000 minioadmin minioadmin >/dev/null 2>&1 && mc stat m/artifacts/smoke-tests/smoke-${TIMESTAMP}.txt 2>&1" 2>&1)

if echo "$ARTIFACT_CHECK" | grep -q "smoke-${TIMESTAMP}.txt"; then
  echo "  PASS: Artifact verified in MinIO (smoke-tests/smoke-${TIMESTAMP}.txt)"
else
  echo "  FAIL: Artifact not found in MinIO"
  echo "  $ARTIFACT_CHECK"
fi

# --- Verify logs in Loki ---
echo "  Verifying logs in Loki (waiting 10s for ingestion)..."
sleep 10
NOW=$(date +%s)
START=$((NOW - 120))
LOKI_CHECK=$(kubectl run smoke-loki-check -n monitoring --rm -i --restart=Never \
  --image=curlimages/curl:8.9.1 --command -- \
  curl -s "http://loki:3100/loki/api/v1/query_range?query=%7Bapp%3D%22smoke-test%22%7D&limit=3&start=${START}000000000&end=${NOW}000000000" 2>&1)

if echo "$LOKI_CHECK" | grep -q "smoke-test"; then
  echo "  PASS: Logs verified in Loki for {app=\"smoke-test\"}"
else
  echo "  FAIL: Logs not found in Loki"
  echo "  $LOKI_CHECK"
fi

# =============================================================
# Summary
# =============================================================
echo ""
echo "============================================"
echo " Deployment Complete!"
echo "============================================"
echo ""
kubectl get pods --all-namespaces -o wide 2>&1 | grep -v "kube-system\|Completed" || true
echo ""
echo "Services:"
kubectl get svc --all-namespaces --no-headers 2>&1 | grep -E "NodePort|LoadBalancer" || true
echo ""
echo "============================================"
