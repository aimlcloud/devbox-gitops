
cat > configure-monitoring-values.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(pwd)"

echo "=========================================="
echo " Monitoring GitOps Values Configuration"
echo "=========================================="

# Verify required files
for app in grafana loki prometheus; do
    if [[ ! -f "$ROOT/applications/$app/values.yaml" ]]; then
        echo "ERROR: Missing applications/$app/values.yaml"
        exit 1
    fi
done

# Verify yq
if ! command -v yq >/dev/null 2>&1; then
    echo "ERROR: yq is not installed."
    exit 1
fi

echo "Using: $(yq --version)"

# Back up existing values
BACKUP_SUFFIX=".backup.$(date +%Y%m%d-%H%M%S)"

for app in grafana loki prometheus; do
    cp "applications/$app/values.yaml" \
       "applications/$app/values.yaml$BACKUP_SUFFIX"
done

echo
echo "Backups created successfully."

# Common platform toleration
TOLERATION='[
  {
    "key": "node-role",
    "operator": "Equal",
    "value": "platform",
    "effect": "NoSchedule"
  }
]'

# ==========================================
# 1. GRAFANA
# ==========================================

echo
echo "Configuring Grafana..."

GRAFANA="applications/grafana/values.yaml"

yq -i '.replicas = 1' "$GRAFANA"
yq -i '.nodeSelector = {"node-role": "platform"}' "$GRAFANA"
yq -i ".tolerations = $TOLERATION" "$GRAFANA"

yq -i '.persistence.enabled = true' "$GRAFANA"
yq -i '.persistence.type = "pvc"' "$GRAFANA"
yq -i '.persistence.storageClassName = "longhorn"' "$GRAFANA"
yq -i '.persistence.size = "10Gi"' "$GRAFANA"

yq -i '.service.enabled = true' "$GRAFANA"
yq -i '.service.type = "NodePort"' "$GRAFANA"
yq -i '.service.nodePort = 30030' "$GRAFANA"

echo "Grafana configuration completed."

# ==========================================
# 2. LOKI
# ==========================================

echo
echo "Configuring Loki..."

LOKI="applications/loki/values.yaml"

yq -i '.deploymentMode = "Monolithic"' "$LOKI"

yq -i '.loki.commonConfig.replication_factor = 1' "$LOKI"
yq -i '.loki.storage.type = "filesystem"' "$LOKI"

yq -i '.loki.schemaConfig.configs = [
  {
    "from": "2024-04-01",
    "store": "tsdb",
    "object_store": "filesystem",
    "schema": "v13",
    "index": {
      "prefix": "loki_index_",
      "period": "24h"
    }
  }
]' "$LOKI"

yq -i '.singleBinary.enabled = true' "$LOKI"
yq -i '.singleBinary.replicas = 1' "$LOKI"

yq -i '.singleBinary.nodeSelector = {"node-role": "platform"}' "$LOKI"
yq -i ".singleBinary.tolerations = $TOLERATION" "$LOKI"

yq -i '.singleBinary.persistence.enabled = true' "$LOKI"
yq -i '.singleBinary.persistence.storageClass = "longhorn"' "$LOKI"
yq -i '.singleBinary.persistence.size = "20Gi"' "$LOKI"
yq -i '.singleBinary.persistence.accessModes = ["ReadWriteOnce"]' "$LOKI"
yq -i '.singleBinary.persistence.whenDeleted = "Retain"' "$LOKI"
yq -i '.singleBinary.persistence.whenScaled = "Retain"' "$LOKI"
yq -i '.singleBinary.persistence.enableStatefulSetAutoDeletePVC = false' "$LOKI"

yq -i '.minio.enabled = false' "$LOKI"

echo "Loki configuration completed."

# ==========================================
# 3. PROMETHEUS
# ==========================================

echo
echo "Configuring Prometheus..."

PROM="applications/prometheus/values.yaml"

# Prometheus server
yq -i '.server.replicaCount = 1' "$PROM"
yq -i '.server.nodeSelector = {"node-role": "platform"}' "$PROM"
yq -i ".server.tolerations = $TOLERATION" "$PROM"

yq -i '.server.persistentVolume.enabled = true' "$PROM"
yq -i '.server.persistentVolume.storageClass = "longhorn"' "$PROM"
yq -i '.server.persistentVolume.size = "8Gi"' "$PROM"

# Alertmanager
yq -i '.alertmanager.nodeSelector = {"node-role": "platform"}' "$PROM"
yq -i ".alertmanager.tolerations = $TOLERATION" "$PROM"

# Kube State Metrics
yq -i '."kube-state-metrics".nodeSelector = {"node-role": "platform"}' "$PROM"
yq -i ".\"kube-state-metrics\".tolerations = $TOLERATION" "$PROM"

# Node Exporter: DaemonSet across eligible nodes
yq -i ".\"prometheus-node-exporter\".tolerations = $TOLERATION" "$PROM"

# Disable Pushgateway
yq -i '."prometheus-pushgateway".enabled = false' "$PROM"

echo "Prometheus configuration completed."

# ==========================================
# 4. YAML VALIDATION
# ==========================================

echo
echo "Validating YAML files..."

for app in grafana loki prometheus; do
    FILE="applications/$app/values.yaml"
    yq '.' "$FILE" >/dev/null
    echo "VALID: $FILE"
done

# ==========================================
# 5. FINAL CONFIGURATION SUMMARY
# ==========================================

echo
echo "=========================================="
echo " GRAFANA"
echo "=========================================="

yq '{
  replicas: .replicas,
  nodeSelector: .nodeSelector,
  tolerations: .tolerations,
  persistence: {
    enabled: .persistence.enabled,
    storageClassName: .persistence.storageClassName,
    size: .persistence.size
  },
  service: {
    type: .service.type,
    port: .service.port,
    nodePort: .service.nodePort
  }
}' "$GRAFANA"

echo
echo "=========================================="
echo " LOKI"
echo "=========================================="

yq '{
  deploymentMode: .deploymentMode,
  replicationFactor: .loki.commonConfig.replication_factor,
  storageType: .loki.storage.type,
  schemaConfig: .loki.schemaConfig,
  singleBinary: {
    enabled: .singleBinary.enabled,
    replicas: .singleBinary.replicas,
    nodeSelector: .singleBinary.nodeSelector,
    tolerations: .singleBinary.tolerations,
    persistence: .singleBinary.persistence
  },
  minioEnabled: .minio.enabled
}' "$LOKI"

echo
echo "=========================================="
echo " PROMETHEUS"
echo "=========================================="

yq '{
  server: {
    replicaCount: .server.replicaCount,
    nodeSelector: .server.nodeSelector,
    tolerations: .server.tolerations,
    persistentVolume: .server.persistentVolume
  },
  alertmanager: {
    enabled: .alertmanager.enabled,
    nodeSelector: .alertmanager.nodeSelector,
    tolerations: .alertmanager.tolerations
  },
  kubeStateMetrics: {
    enabled: ."kube-state-metrics".enabled,
    nodeSelector: ."kube-state-metrics".nodeSelector,
    tolerations: ."kube-state-metrics".tolerations
  },
  nodeExporter: {
    enabled: ."prometheus-node-exporter".enabled,
    tolerations: ."prometheus-node-exporter".tolerations
  },
  pushgatewayEnabled: ."prometheus-pushgateway".enabled
}' "$PROM"

echo
echo "=========================================="
echo " ALL CONFIGURATIONS COMPLETED"
echo "=========================================="
echo "No Helm deployments or Argo CD syncs performed."
EOF


