#!/bin/bash
# install.sh — Installation complète VM management PXE Deploy
# Usage : curl -fsSL https://raw.githubusercontent.com/TON_COMPTE/pxe-deploy/main/install.sh | bash

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

ok()   { echo -e "${GREEN}[OK]${NC} $1"; }
info() { echo -e "${BLUE}[→]${NC}  $1"; }
warn() { echo -e "${YELLOW}[!]${NC}  $1"; }
err()  { echo -e "${RED}[✗]${NC}  $1"; exit 1; }

echo -e "${BLUE}"
echo "╔══════════════════════════════════════════════╗"
echo "║     PXE Deploy — Installation complète       ║"
echo "║     VM Management                            ║"
echo "╚══════════════════════════════════════════════╝"
echo -e "${NC}"

# ── Vérifier qu'on est root ──────────────────────
[[ $EUID -ne 0 ]] && err "Lance ce script en root : sudo bash install.sh"

# ── 1. SSH ───────────────────────────────────────
info "Installation SSH..."
apt-get update -qq
apt-get install -y -qq openssh-server
systemctl enable --now ssh
ok "SSH installé et démarré"

# ── 2. Paquets système ───────────────────────────
info "Installation des paquets système..."
apt-get install -y -qq \
    curl wget git vim \
    python3 python3-pip \
    net-tools iproute2 \
    arp-scan \
    ca-certificates gnupg lsb-release
ok "Paquets système installés"

# ── 3. Docker ────────────────────────────────────
info "Installation Docker..."
if command -v docker &>/dev/null; then
    warn "Docker déjà installé"
else
    curl -fsSL https://get.docker.com | sh
    systemctl enable --now docker
fi
ok "Docker installé"

# ── 4. Docker Compose ────────────────────────────
info "Installation Docker Compose..."
apt-get install -y -qq docker-compose-plugin 2>/dev/null || \
apt-get install -y -qq docker-compose 2>/dev/null || \
pip3 install docker-compose --break-system-packages -q
ok "Docker Compose installé"

# ── 5. Python deps ───────────────────────────────
info "Installation dépendances Python..."
pip3 install -q --break-system-packages \
    pynetbox \
    proxmoxer \
    requests \
    fastapi \
    uvicorn \
    ansible \
    jinja2 \
    paramiko
ok "Dépendances Python installées"

# ── 6. Ansible collections ───────────────────────
info "Installation collections Ansible..."
ansible-galaxy collection install netbox.netbox ansible.utils -q 2>/dev/null || true
ok "Collections Ansible installées"

# ── 7. iVentoy ───────────────────────────────────
info "Installation iVentoy..."
IVENTOY_DIR="/opt/iventoy"
if [ -d "$IVENTOY_DIR" ]; then
    warn "iVentoy déjà installé"
else
    IVENTOY_VER="1.0.03"
    cd /tmp
    wget -q "https://github.com/ventoy/iVentoy/releases/download/v${IVENTOY_VER}/iventoy-${IVENTOY_VER}-linux-free.tar.gz"
    tar -xzf iventoy-*.tar.gz
    mv iventoy-* "$IVENTOY_DIR"
    chmod +x "$IVENTOY_DIR/iventoy.sh"
    rm -f /tmp/iventoy-*.tar.gz
fi
ok "iVentoy installé dans $IVENTOY_DIR"

# ── 8. Télécharger ISO Debian ────────────────────
info "Téléchargement ISO Debian 12..."
ISO_DIR="$IVENTOY_DIR/data/iso"
mkdir -p "$ISO_DIR"
ISO_FILE="$ISO_DIR/debian-12.9.0-amd64-netinst.iso"
if [ -f "$ISO_FILE" ]; then
    warn "ISO déjà présente"
else
    wget -q --show-progress \
        "https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/debian-12.9.0-amd64-netinst.iso" \
        -O "$ISO_FILE"
fi
ok "ISO Debian 12 prête"

# ── 9. Cloner le projet pxe-deploy ───────────────
info "Clonage du projet pxe-deploy..."
PROJECT_DIR="/opt/pxe-deploy"
if [ -d "$PROJECT_DIR" ]; then
    warn "Projet déjà présent, mise à jour..."
    cd "$PROJECT_DIR" && git pull -q
else
    git clone -q https://github.com/TON_COMPTE/pxe-deploy.git "$PROJECT_DIR"
fi
ok "Projet cloné dans $PROJECT_DIR"

# ── 10. Configurer .env ──────────────────────────
info "Configuration .env..."
if [ ! -f "$PROJECT_DIR/.env" ] && [ -f "$PROJECT_DIR/.env.exemple" ]; then
    cp "$PROJECT_DIR/.env.exemple" "$PROJECT_DIR/.env"
    SECRET=$(python3 -c "import secrets; print(secrets.token_hex(32))")
    sed -i "s/changeme-very-long-random-string-here/$SECRET/" "$PROJECT_DIR/.env"
    ok ".env créé"
else
    warn ".env déjà existant"
fi

# ── 11. Générer clé SSH Ansible ──────────────────
info "Génération clé SSH Ansible..."
SSH_KEY="/root/.ssh/ansible_ed25519"
if [ -f "$SSH_KEY" ]; then
    warn "Clé SSH déjà existante"
else
    mkdir -p /root/.ssh
    ssh-keygen -t ed25519 -f "$SSH_KEY" -N "" -C "ansible@management" -q
fi
ok "Clé SSH générée"

# ── 12. Service iVentoy ──────────────────────────
info "Création service iVentoy..."
cat > /etc/systemd/system/iventoy.service << 'SVCEOF'
[Unit]
Description=iVentoy PXE Server
After=network.target

[Service]
Type=forking
ExecStart=/opt/iventoy/iventoy.sh start
ExecStop=/opt/iventoy/iventoy.sh stop
Restart=on-failure
WorkingDirectory=/opt/iventoy

[Install]
WantedBy=multi-user.target
SVCEOF
systemctl daemon-reload
systemctl enable iventoy
ok "Service iVentoy créé"

# ── 13. Service Dashboard ────────────────────────
info "Création service Dashboard..."
cat > /etc/systemd/system/pxe-dashboard.service << DASHEOF
[Unit]
Description=PXE Deploy Dashboard
After=network.target docker.service

[Service]
Type=simple
WorkingDirectory=$PROJECT_DIR/dashboard
Environment=NETBOX_URL=http://localhost:8000
Environment=FASTAPI_URL=http://localhost:8080
Environment=IVENTOY_URL=http://localhost:26000
ExecStart=/usr/bin/uvicorn dashboard_api:app --host 0.0.0.0 --port 9000
Restart=on-failure

[Install]
WantedBy=multi-user.target
DASHEOF
systemctl daemon-reload
ok "Service Dashboard créé"

# ── 14. Lancer NetBox + FastAPI ──────────────────
info "Démarrage NetBox + FastAPI (Docker)..."
cd "$PROJECT_DIR"
docker compose up -d 2>/dev/null || docker-compose up -d
ok "NetBox + FastAPI démarrés"

# ── Récap ─────────────────────────────────────────
IP=$(ip addr show | grep 'inet ' | grep -v 127 | awk '{print $2}' | cut -d/ -f1 | head -1)
PUBKEY=$(cat "$SSH_KEY.pub")

echo ""
echo -e "${GREEN}╔══════════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║            Installation terminée avec succès !            ║${NC}"
echo -e "${GREEN}╠══════════════════════════════════════════════════════════╣${NC}"
echo -e "${GREEN}║${NC}                                                          ${GREEN}║${NC}"
echo -e "${GREEN}║${NC}  IP du serveur : ${BLUE}$IP${NC}"
echo -e "${GREEN}║${NC}                                                          ${GREEN}║${NC}"
echo -e "${GREEN}║${NC}  SSH         → ${BLUE}ssh root@$IP${NC}"
echo -e "${GREEN}║${NC}  NetBox      → ${BLUE}http://$IP:8000${NC}  (admin/admin1234)"
echo -e "${GREEN}║${NC}  FastAPI     → ${BLUE}http://$IP:8080/docs${NC}"
echo -e "${GREEN}║${NC}  iVentoy     → ${BLUE}http://$IP:26000${NC}"
echo -e "${GREEN}║${NC}  Dashboard   → ${BLUE}http://$IP:9000${NC}"
echo -e "${GREEN}║${NC}                                                          ${GREEN}║${NC}"
echo -e "${GREEN}║${NC}  Prochaines étapes :                                      ${GREEN}║${NC}"
echo -e "${GREEN}║${NC}  1. Ouvre NetBox → crée un token API                     ${GREEN}║${NC}"
echo -e "${GREEN}║${NC}  2. nano $PROJECT_DIR/.env → mets le token          ${GREEN}║${NC}"
echo -e "${GREEN}║${NC}  3. docker compose restart fastapi                       ${GREEN}║${NC}"
echo -e "${GREEN}║${NC}  4. systemctl start iventoy                              ${GREEN}║${NC}"
echo -e "${GREEN}║${NC}  5. python3 scripts/import_netbox.py serveurs.csv        ${GREEN}║${NC}"
echo -e "${GREEN}║${NC}                                                          ${GREEN}║${NC}"
echo -e "${GREEN}║${NC}  Clé SSH Ansible (à mettre dans NetBox) :                ${GREEN}║${NC}"
echo -e "${GREEN}║${NC}  ${BLUE}$PUBKEY${NC}"
echo -e "${GREEN}║${NC}                                                          ${GREEN}║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════════════════════╝${NC}"
