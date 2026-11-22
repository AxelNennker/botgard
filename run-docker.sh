#!/usr/bin/env bash
# ==============================================================================
# BotGard Docker Runner
# Builds and runs BotGard with automated migrations, demo data, and admin user.
# ==============================================================================
set -euo pipefail

# Ensure execution from script repository directory
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${PROJECT_DIR}"

# Color codes (only when attached to a terminal)
if [[ -t 1 ]]; then
  GREEN='\033[0;32m'
  YELLOW='\033[1;33m'
  RED='\033[0;31m'
  CYAN='\033[0;36m'
  BOLD='\033[1m'
  NC='\033[0m'
else
  GREEN=''
  YELLOW=''
  RED=''
  CYAN=''
  BOLD=''
  NC=''
fi

log_info()    { echo -e "${CYAN}==>${NC} ${BOLD}$*${NC}"; }
log_success() { echo -e "${GREEN}==>${NC} ${BOLD}$*${NC}"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $*" >&2; }
log_error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }
fatal()       { log_error "$*"; exit 1; }

# Default configuration
IMAGE_NAME="${IMAGE_NAME:-botgard-dev}"
CONTAINER_NAME="${CONTAINER_NAME:-botgard-app}"
HOST_PORT="${HOST_PORT:-8000}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-admin12345}"
ADMIN_EMAIL="${ADMIN_EMAIL:-admin@example.com}"
LOAD_DEMO_DATA="${LOAD_DEMO_DATA:-1}"
DETACH=0
FORCE_BUILD=0
RESET_CONTAINER=0
OPEN_BROWSER=0
ACTION="run"

usage() {
  cat <<EOF
Usage: ./run-docker.sh [OPTIONS]

Runs the BotGard sample application inside Docker with automated database
migrations, demo data loading, and superuser creation.

Options:
  -p, --port <PORT>        Host port to bind (default: 8000)
  -u, --user <USERNAME>    Django admin username (default: admin)
  -w, --password <PASS>    Django admin password (default: admin12345)
  -e, --email <EMAIL>      Django admin email (default: admin@example.com)
  -d, --detach             Run container in background and exit once healthy
  -b, --build              Force rebuild of the Docker image
  -r, --reset              Remove existing container and initialize database afresh
      --no-demo            Skip loading demo/sample data
      --open               Open browser at http://localhost:<port>/admin/ once ready
      --stop               Stop and remove the running BotGard container
      --status             Show container status and access details
      --logs               Tail and follow container logs
  -h, --help               Display this help message and exit

Environment Variables:
  HOST_PORT, IMAGE_NAME, CONTAINER_NAME, ADMIN_USER, ADMIN_PASSWORD,
  ADMIN_EMAIL, LOAD_DEMO_DATA
EOF
  exit 0
}

# Parse command-line arguments
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--port)
      [[ $# -ge 2 ]] || fatal "Option $1 requires a port argument."
      HOST_PORT="$2"
      shift 2
      ;;
    -u|--user)
      [[ $# -ge 2 ]] || fatal "Option $1 requires a username argument."
      ADMIN_USER="$2"
      shift 2
      ;;
    -w|--password)
      [[ $# -ge 2 ]] || fatal "Option $1 requires a password argument."
      ADMIN_PASSWORD="$2"
      shift 2
      ;;
    -e|--email)
      [[ $# -ge 2 ]] || fatal "Option $1 requires an email argument."
      ADMIN_EMAIL="$2"
      shift 2
      ;;
    -d|--detach)
      DETACH=1
      shift
      ;;
    -b|--build)
      FORCE_BUILD=1
      shift
      ;;
    -r|--reset)
      RESET_CONTAINER=1
      shift
      ;;
    --no-demo)
      LOAD_DEMO_DATA=0
      shift
      ;;
    --open)
      OPEN_BROWSER=1
      shift
      ;;
    --stop)
      ACTION="stop"
      shift
      ;;
    --status)
      ACTION="status"
      shift
      ;;
    --logs)
      ACTION="logs"
      shift
      ;;
    -h|--help)
      usage
      ;;
    *)
      fatal "Unknown option: $1 (run './run-docker.sh --help' for usage)"
      ;;
  esac
done

# Validate port format
if ! [[ "${HOST_PORT}" =~ ^[0-9]+$ ]] || [ "${HOST_PORT}" -lt 1 ] || [ "${HOST_PORT}" -gt 65535 ]; then
  fatal "Invalid port '${HOST_PORT}'. Must be an integer between 1 and 65535."
fi

# ------------------------------------------------------------------------------
# Prerequisite checks
# ------------------------------------------------------------------------------
check_docker() {
  if ! command -v docker >/dev/null 2>&1; then
    fatal "Docker command not found in PATH.\nPlease install Docker Desktop (or OrbStack): https://docs.docker.com/desktop/"
  fi

  if ! docker info >/dev/null 2>&1; then
    log_error "Cannot connect to Docker daemon."
    echo "Please ensure Docker Desktop (or OrbStack) is running, then retry:" >&2
    echo "  ./run-docker.sh" >&2
    exit 1
  fi
}

check_docker

# ------------------------------------------------------------------------------
# Actions: --stop, --status, --logs
# ------------------------------------------------------------------------------
if [[ "${ACTION}" == "stop" ]]; then
  if docker inspect "${CONTAINER_NAME}" >/dev/null 2>&1; then
    log_info "Stopping and removing container '${CONTAINER_NAME}'..."
    docker rm -f "${CONTAINER_NAME}" >/dev/null
    log_success "Container '${CONTAINER_NAME}' stopped."
  else
    log_info "Container '${CONTAINER_NAME}' is not running."
  fi
  exit 0
fi

if [[ "${ACTION}" == "logs" ]]; then
  if docker inspect "${CONTAINER_NAME}" >/dev/null 2>&1; then
    exec docker logs -f "${CONTAINER_NAME}"
  else
    fatal "Container '${CONTAINER_NAME}' does not exist. Run './run-docker.sh' first."
  fi
fi

if [[ "${ACTION}" == "status" ]]; then
  if docker inspect "${CONTAINER_NAME}" >/dev/null 2>&1; then
    STATUS=$(docker inspect -f '{{.State.Status}}' "${CONTAINER_NAME}")
    echo -e "Container:   ${BOLD}${CONTAINER_NAME}${NC}"
    echo -e "Status:      ${BOLD}${STATUS}${NC}"
    if [[ "${STATUS}" == "running" ]]; then
      PORTS=$(docker port "${CONTAINER_NAME}" 2>/dev/null || echo "Unknown")
      echo -e "Port Mappings: ${PORTS}"
      echo -e "URL:         ${GREEN}http://localhost:${HOST_PORT}/admin/${NC}"
    fi
  else
    echo "Container '${CONTAINER_NAME}' does not exist."
  fi
  exit 0
fi

# ------------------------------------------------------------------------------
# Port collision check
# ------------------------------------------------------------------------------
is_port_in_use() {
  local port="$1"
  if command -v lsof >/dev/null 2>&1; then
    lsof -iTCP:"${port}" -sTCP:LISTEN -P -n >/dev/null 2>&1
  elif command -v nc >/dev/null 2>&1; then
    nc -z 127.0.0.1 "${port}" >/dev/null 2>&1
  else
    python3 -c "import socket; s = socket.socket(); s.settimeout(0.5); exit(0 if s.connect_ex(('127.0.0.1', ${port})) == 0 else 1)" 2>/dev/null
  fi
}

# ------------------------------------------------------------------------------
# Container State Inspection
# ------------------------------------------------------------------------------
CONTAINER_EXISTS=0
CONTAINER_IS_RUNNING=0

if docker inspect "${CONTAINER_NAME}" >/dev/null 2>&1; then
  CONTAINER_EXISTS=1
  CONTAINER_STATE=$(docker inspect -f '{{.State.Status}}' "${CONTAINER_NAME}")
  if [[ "${CONTAINER_STATE}" == "running" ]]; then
    CONTAINER_IS_RUNNING=1
  fi
fi

if [[ ${RESET_CONTAINER} -eq 1 ]]; then
  if [[ ${CONTAINER_EXISTS} -eq 1 ]]; then
    log_info "Removing existing container '${CONTAINER_NAME}' for fresh start..."
    docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
    CONTAINER_EXISTS=0
    CONTAINER_IS_RUNNING=0
  fi
elif [[ ${CONTAINER_EXISTS} -eq 1 ]]; then
  EXISTING_PORT=$(docker inspect -f '{{with index .HostConfig.PortBindings "8000/tcp"}}{{with index . 0}}{{.HostPort}}{{end}}{{end}}' "${CONTAINER_NAME}" 2>/dev/null || echo "")
  if [[ -n "${EXISTING_PORT}" && "${EXISTING_PORT}" != "${HOST_PORT}" ]]; then
    log_info "Container '${CONTAINER_NAME}' is bound to port ${EXISTING_PORT}, but port ${HOST_PORT} was requested. Recreating container..."
    docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
    CONTAINER_EXISTS=0
    CONTAINER_IS_RUNNING=0
  fi
fi

if [[ ${CONTAINER_IS_RUNNING} -eq 0 ]]; then
  if is_port_in_use "${HOST_PORT}"; then
    fatal "Port ${HOST_PORT} is already in use by another application.\nSpecify a different port using: ./run-docker.sh -p <port>"
  fi
fi

# ------------------------------------------------------------------------------
# Build Docker image if needed
# ------------------------------------------------------------------------------
IMAGE_EXISTS=0
if docker image inspect "${IMAGE_NAME}" >/dev/null 2>&1; then
  IMAGE_EXISTS=1
fi

if [[ ${IMAGE_EXISTS} -eq 0 || ${FORCE_BUILD} -eq 1 ]]; then
  log_info "Building Docker image '${IMAGE_NAME}' (this may take a few minutes on first build)..."
  if [[ ${CONTAINER_EXISTS} -eq 1 && ${FORCE_BUILD} -eq 1 ]]; then
    docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
    CONTAINER_EXISTS=0
    CONTAINER_IS_RUNNING=0
  fi
  docker build -t "${IMAGE_NAME}" .
  log_success "Image '${IMAGE_NAME}' built successfully."
fi

# ------------------------------------------------------------------------------
# Start or Create Container
# ------------------------------------------------------------------------------
READY=0
if [[ ${CONTAINER_IS_RUNNING} -eq 1 ]]; then
  log_info "Container '${CONTAINER_NAME}' is already running."
  HTTP_CODE=$(curl -s -m 2 -o /dev/null -w "%{http_code}" "http://127.0.0.1:${HOST_PORT}/" 2>/dev/null || echo "000")
  if [[ "${HTTP_CODE}" =~ ^(200|301|302|404)$ ]]; then
    READY=1
  fi
elif [[ ${CONTAINER_EXISTS} -eq 1 ]]; then
  log_info "Starting existing container '${CONTAINER_NAME}'..."
  docker start "${CONTAINER_NAME}" >/dev/null
else
  log_info "Launching BotGard container '${CONTAINER_NAME}' on port ${HOST_PORT}..."
  docker run -d \
    --name "${CONTAINER_NAME}" \
    -p "${HOST_PORT}:8000" \
    -e GUNICORN_BIND="0.0.0.0:8000" \
    -e BOTGARD_LOAD_DEMO_DATA="${LOAD_DEMO_DATA}" \
    -e DJANGO_SUPERUSER_USERNAME="${ADMIN_USER}" \
    -e DJANGO_SUPERUSER_PASSWORD="${ADMIN_PASSWORD}" \
    -e DJANGO_SUPERUSER_EMAIL="${ADMIN_EMAIL}" \
    "${IMAGE_NAME}" >/dev/null
fi

# ------------------------------------------------------------------------------
# Health check polling
# ------------------------------------------------------------------------------
if [[ ${READY} -eq 1 ]]; then
  log_success "BotGard is responsive on http://localhost:${HOST_PORT}/"
else
  log_info "Waiting for BotGard to initialize..."

  MAX_ATTEMPTS=240

  for ((i=1; i<=MAX_ATTEMPTS; i++)); do
    # Check if container died prematurely
    CURRENT_STATE=$(docker inspect -f '{{.State.Status}}' "${CONTAINER_NAME}" 2>/dev/null || echo "not_found")
    if [[ "${CURRENT_STATE}" != "running" ]]; then
      echo ""
      log_error "Container '${CONTAINER_NAME}' exited unexpectedly with status '${CURRENT_STATE}'."
      echo -e "${YELLOW}--- Container Logs ---${NC}"
      docker logs --tail 40 "${CONTAINER_NAME}"
      fatal "Application failed to start. See logs above."
    fi

    # Check if HTTP endpoint is responding
    HTTP_CODE=$(curl -s -m 2 -o /dev/null -w "%{http_code}" "http://127.0.0.1:${HOST_PORT}/" 2>/dev/null || echo "000")
    if [[ "${HTTP_CODE}" =~ ^(200|301|302|404)$ ]]; then
      READY=1
      break
    fi

    echo -n "."
    sleep 1
  done
  echo ""

  if [[ ${READY} -ne 1 ]]; then
    log_error "Timed out waiting for BotGard to respond at http://localhost:${HOST_PORT}/"
    echo -e "${YELLOW}--- Container Logs ---${NC}"
    docker logs --tail 40 "${CONTAINER_NAME}"
    echo ""
    log_warn "The container is still running and may just need a bit more time to finish initialization on slower disks."
    log_warn "You can monitor progress with: docker logs -f ${CONTAINER_NAME}"
    fatal "Startup timed out after ${MAX_ATTEMPTS} seconds."
  fi
fi

# ------------------------------------------------------------------------------
# Success Banner
# ------------------------------------------------------------------------------
APP_URL="http://localhost:${HOST_PORT}/admin/"

echo ""
echo -e "${GREEN}=================================================================${NC}"
echo -e "${BOLD}${GREEN}  BotGard is up and running!${NC}"
echo -e "${GREEN}=================================================================${NC}"
echo -e "  ${BOLD}Admin Panel:${NC}    ${CYAN}${APP_URL}${NC}"
echo -e "  ${BOLD}Username:${NC}       ${YELLOW}${ADMIN_USER}${NC}"
echo -e "  ${BOLD}Password:${NC}       ${YELLOW}${ADMIN_PASSWORD}${NC}"
echo -e "${GREEN}=================================================================${NC}"
echo -e "  ${BOLD}Useful Commands:${NC}"
echo -e "    View live logs:   ${BOLD}./run-docker.sh --logs${NC}   (or docker logs -f ${CONTAINER_NAME})"
echo -e "    Container status: ${BOLD}./run-docker.sh --status${NC}"
echo -e "    Stop container:   ${BOLD}./run-docker.sh --stop${NC}"
echo -e "    Rebuild image:    ${BOLD}./run-docker.sh --build${NC}"
echo -e "    Reset database:   ${BOLD}./run-docker.sh --reset${NC}"
echo -e "${GREEN}=================================================================${NC}"
echo ""

if [[ ${OPEN_BROWSER} -eq 1 ]]; then
  if command -v open >/dev/null 2>&1; then
    open "${APP_URL}"
  elif command -v xdg-open >/dev/null 2>&1; then
    xdg-open "${APP_URL}" >/dev/null 2>&1 || true
  fi
fi

# ------------------------------------------------------------------------------
# Detach or Stream Logs
# ------------------------------------------------------------------------------
if [[ ${DETACH} -eq 1 ]]; then
  log_success "Running in background (detached mode)."
  exit 0
fi

echo -e "${CYAN}Streaming container logs (Press Ctrl+C to stop container)...${NC}"

# Graceful cleanup on Ctrl+C: stop the container
cleanup_on_interrupt() {
  echo ""
  log_info "Stopping container '${CONTAINER_NAME}'..."
  docker stop -t 3 "${CONTAINER_NAME}" >/dev/null 2>&1 || true
  log_success "Container '${CONTAINER_NAME}' stopped."
  exit 0
}

trap cleanup_on_interrupt SIGINT SIGTERM

exec docker logs -f "${CONTAINER_NAME}"
