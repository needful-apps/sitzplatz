#!/usr/bin/env bash
# release.sh — Sitzplatz-Image bauen und nach ghcr.io pushen
#
# Verwendung:
#   ./release.sh                    # nur lokal bauen (Tag: dev)
#   ./release.sh 0.1.0              # bauen + tags 0.1.0 + latest + push
#   ./release.sh 0.1.0 --no-latest  # bauen + nur Tag 0.1.0 pushen
#   ./release.sh 0.1.0 --dry-run    # nichts ausführen, nur anzeigen
#
# Voraussetzungen:
#   - podman                                  (Cross-Build linux/amd64)
#   - gh CLI mit Account 'na-backoffice' eingeloggt (Org-Service-User):
#       gh auth login --hostname github.com --scopes 'write:packages,repo'
#       (im Browser-Flow den na-backoffice-Account auswählen)
#
#   Pushen geht NUR als na-backoffice (= Service-User der needful-apps Org).
#   Ein anderer User kann per Env überschrieben werden:  PUSH_USER=foo ./release.sh
#
# Hinweis:
#   Die Lab-VMs (Hetzner cx33) sind x86_64. Auf Apple Silicon (arm64) wird
#   deshalb immer mit --platform=linux/amd64 cross-gebaut.
#
# Image-Ziel:
#   ghcr.io/needful-apps/sitzplatz:<tag>
# =============================================================================

set -euo pipefail

# === Konfiguration ===========================================================
REGISTRY="ghcr.io"
OWNER="needful-apps"             # GitHub-Org / -User, der das Image-Repo besitzt
IMAGE="sitzplatz"
PLATFORM="linux/amd64"
PUSH_USER="${PUSH_USER:-na-backoffice}"   # GitHub-Account, mit dem gepusht wird
                                          # (muss via 'gh auth login' eingeloggt sein,
                                          # mit Scope 'write:packages')
SCRIPT_DIR="$(cd "$(dirname "$(realpath "$0")")" && pwd)"

# === Farben & Helpers ========================================================
RED=$'\033[0;31m'; GRN=$'\033[0;32m'; YLW=$'\033[1;33m'
CYN=$'\033[0;36m'; BLD=$'\033[1m';   NC=$'\033[0m'
info() { echo -e "${CYN}[INFO]${NC}  $*"; }
ok()   { echo -e "${GRN}[OK]${NC}    $*"; }
warn() { echo -e "${YLW}[WARN]${NC}  $*"; }
err()  { echo -e "${RED}[ERR]${NC}   $*" >&2; }
step() { echo -e "\n${BLD}${CYN}▶ $*${NC}"; }

# === Args ====================================================================
VERSION=""
PUSH=0
PUSH_LATEST=1
DRY=0

usage() {
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)   usage 0 ;;
    --dry-run)   DRY=1 ;;
    --no-latest) PUSH_LATEST=0 ;;
    --no-push)   PUSH=0 ;;
    --push)      PUSH=1 ;;
    -*)          err "Unbekannte Option: $1"; usage 2 ;;
    *)           VERSION="$1"; PUSH=1 ;;
  esac
  shift
done

# Default-Version aus git describe, sonst "dev"
if [[ -z "$VERSION" ]]; then
  if cd "$SCRIPT_DIR" 2>/dev/null && git rev-parse --is-inside-work-tree &>/dev/null; then
    VERSION=$(git describe --tags --dirty 2>/dev/null \
              || git rev-parse --short HEAD 2>/dev/null \
              || echo "dev")
  else
    VERSION="dev"
  fi
fi

FULL_IMG="${REGISTRY}/${OWNER}/${IMAGE}"
TAG_VER="${FULL_IMG}:${VERSION}"
TAG_LAT="${FULL_IMG}:latest"

run() {
  if (( DRY )); then
    echo -e "  ${YLW}[dry]${NC} $*"
  else
    eval "$*"
  fi
}

# === Pre-flight ==============================================================
step "Pre-flight"
command -v podman >/dev/null || { err "podman fehlt"; exit 1; }
ok "podman: $(podman --version)"

[[ -f "$SCRIPT_DIR/Containerfile" ]] || { err "Containerfile nicht gefunden in $SCRIPT_DIR"; exit 1; }

if (( PUSH )); then
  command -v gh >/dev/null || { err "gh fehlt — brauchen wir für ghcr.io-Login"; exit 1; }
  gh auth status &>/dev/null || { err "gh gar nicht eingeloggt: 'gh auth login'"; exit 1; }

  # Check ob der PUSH_USER bei gh eingeloggt ist
  if ! gh auth status 2>&1 | grep -q "account ${PUSH_USER}"; then
    err "GitHub-Account '${PUSH_USER}' ist nicht via gh eingeloggt."
    err "Fix:"
    err "  gh auth login --hostname github.com --scopes 'write:packages,repo'"
    err "  (im Browser-Flow mit dem ${PUSH_USER}-Account einloggen)"
    err "Existierende Logins:"
    gh auth status 2>&1 | sed 's/^/    /' >&2
    exit 1
  fi
  ok "gh: ${PUSH_USER} ist eingeloggt"

  # Token des PUSH_USER holen
  PUSH_TOKEN=$(gh auth token --user "${PUSH_USER}" 2>/dev/null || true)
  [[ -n "$PUSH_TOKEN" ]] || { err "Konnte Token für '${PUSH_USER}' nicht abrufen"; exit 1; }

  # Scope-Check für den PUSH_USER (best-effort)
  SCOPES=$(curl -sI -H "Authorization: token ${PUSH_TOKEN}" https://api.github.com/user \
            | awk -F': ' '/^[Xx]-[Oo][Aa]uth-[Ss]copes:/ {print $2}' | tr -d '\r')
  if [[ -n "$SCOPES" && "$SCOPES" != *"write:packages"* ]]; then
    warn "Token-Scopes für ${PUSH_USER}: $SCOPES"
    warn "Es fehlt 'write:packages'. Push wird fehlschlagen."
    warn "Fix:"
    warn "  gh auth refresh --user ${PUSH_USER} --scopes 'write:packages,repo'"
  fi
fi

cd "$SCRIPT_DIR"

# === Build ===================================================================
step "Build  ${BLD}${TAG_VER}${NC}  (Platform: ${PLATFORM})"
BUILD_ARGS=(podman build --platform="${PLATFORM}" --tag "${TAG_VER}")
if (( PUSH_LATEST )); then
  BUILD_ARGS+=(--tag "${TAG_LAT}")
fi
BUILD_ARGS+=(-f Containerfile .)
run "${BUILD_ARGS[@]}"
ok "Image gebaut"

# === Push ====================================================================
if (( PUSH == 0 )); then
  echo
  info "Kein Push (keine Version oder --no-push)."
  info "Lokaler Tag:  ${BLD}${TAG_VER}${NC}"
  exit 0
fi

step "Login zu ${REGISTRY} als ${PUSH_USER}"
if (( DRY )); then
  echo -e "  ${YLW}[dry]${NC} gh auth token --user ${PUSH_USER} | podman login ${REGISTRY} -u ${PUSH_USER} --password-stdin"
else
  # Alte podman-Creds für die Registry wegwerfen, damit kein gecachter Token genommen wird
  podman logout "${REGISTRY}" >/dev/null 2>&1 || true
  echo "${PUSH_TOKEN}" | podman login "${REGISTRY}" -u "${PUSH_USER}" --password-stdin >/dev/null
  ok "Eingeloggt als ${PUSH_USER}"
fi

step "Push  ${TAG_VER}"
run "podman push '${TAG_VER}'"

if (( PUSH_LATEST )); then
  step "Push  ${TAG_LAT}"
  run "podman push '${TAG_LAT}'"
fi

# === Fertig ==================================================================
echo
ok "${BLD}Release fertig:${NC}"
echo "    ${CYN}${TAG_VER}${NC}"
(( PUSH_LATEST )) && echo "    ${CYN}${TAG_LAT}${NC}"
echo
info "Im Kubernetes-Manifest referenzieren:"
echo -e "    ${BLD}image: ${TAG_VER}${NC}"
echo
info "Paket auf GitHub:"
echo "    https://github.com/${OWNER}/${IMAGE}/pkgs/container/${IMAGE}"
echo
if (( ! DRY )); then
  warn "Beim ersten Push ist das Paket auf GitHub als 'private' angelegt."
  warn "Damit k3s es ohne ImagePullSecret pullen kann:"
  warn "  → https://github.com/${OWNER}/${IMAGE}/pkgs/container/${IMAGE} → Package settings → Change visibility → Public"
fi
