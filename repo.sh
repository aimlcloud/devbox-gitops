
#!/bin/bash

set -euo pipefail

REPO="devbox-gitops"

echo "Creating Devbox GitOps structure..."

# Bootstrap
mkdir -p "$REPO/bootstrap"

# Infrastructure applications
for app in \
    gitea \
    postgresql \
    prometheus \
    loki \
    grafana
do
    mkdir -p "$REPO/applications/$app"
done

# Bootstrap file
touch "$REPO/bootstrap/root-app.yaml"

# README
cat > "$REPO/README.md" <<'EOF'
# Devbox GitOps

Infrastructure GitOps repository managed by
the existing manually installed Argo CD.

## Infrastructure Applications

1. PostgreSQL
2. Gitea with integrated Container Registry
3. Prometheus
4. Loki
5. Grafana

## Notes

- Argo CD is already installed manually.
- Harbor is not required.
- Only infrastructure tools are included.
- Developer applications are excluded for now.
EOF

echo
echo "Devbox GitOps structure created successfully!"

if command -v tree >/dev/null 2>&1; then
    tree "$REPO"
else
    find "$REPO" -print | sort
fi

