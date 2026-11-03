#!/bin/bash

# Deploy script for NBA Player Similarity to RMI NAS (Synology)
# Git-based deployment: pull on NAS from GitHub, rebuild Docker containers

set -euo pipefail

# ============================================================================
# CONFIGURATION
# ============================================================================
SSH_HOST="nas"  # SSH config host entry (~/.ssh/config)
REMOTE_DIR="/volume1/docker/nba-player-similarity"
DOCKER="/usr/local/bin/docker"
DEPLOY_BRANCH="main"

# SSH multiplexing — reuse a single connection to avoid repeated warnings & speed up calls
SSH_CTRL_PATH="/tmp/ssh-deploy-${SSH_HOST}-$$"
SSH_OPTS=(-o "ControlMaster=auto" -o "ControlPath=${SSH_CTRL_PATH}" -o "ControlPersist=60")
trap 'ssh -o "ControlPath=${SSH_CTRL_PATH}" -O exit "${SSH_HOST}" 2>/dev/null' EXIT

# Auto-install gum if missing (https://github.com/charmbracelet/gum)
if ! command -v gum &>/dev/null; then
    echo "gum not found — installing via brew..."
    brew install gum
fi

# Flags
DRY_RUN=false
SKIP_BUILD=false
DO_INGEST=false
ALLOW_DIRTY=false
HEALTH_CHECK_TIMEOUT=60  # seconds to wait for services to be ready

# ============================================================================
# USAGE & LOGGING
# ============================================================================

usage() {
    cat << 'EOF'

  NBA Player Similarity — NAS Deploy Script

  USAGE
    ./deploy.sh [OPTIONS]

  OPTIONS
    -h, --help          Show this help message
    -n, --dry-run       Show what would happen without making changes
    -b, --branch NAME   Deploy a specific branch (default: main)
    --skip-build        Pull code only, skip Docker rebuild
    --ingest            Re-ingest data after deploy (needed when vector size changes)
    --wait SECONDS      Health check timeout in seconds (default: 60)
    --allow-dirty       Deploy origin/BRANCH even if local has uncommitted work

  EXAMPLES
    ./deploy.sh                          Deploy main branch (pull + rebuild)
    ./deploy.sh -b feature/new-ui        Deploy a feature branch
    ./deploy.sh --ingest                 Deploy and re-ingest all player data
    ./deploy.sh --skip-build             Pull latest code, don't rebuild containers
    ./deploy.sh --wait 120               Deploy with 120s health check timeout
    ./deploy.sh -n                       Dry run — preview without changes
  WORKFLOW
    1. Commit and push your changes to GitHub
    2. Run ./deploy.sh (or ./deploy.sh --ingest if embeddings changed)
    3. Script pulls on NAS, rebuilds containers, verifies health

  FIRST TIME SETUP
    1. Install Git Server package on Synology NAS
    2. Add "Host nas" entry to ~/.ssh/config (HostName + User)
    3. SSH into NAS: git clone https://github.com/ValmeI/nba-player-similarity.git /volume1/docker/nba-player-similarity
    4. Set up passwordless sudo for Docker on NAS (see README)
    5. Run: ./deploy.sh --ingest         (first deploy with data ingestion)

EOF
    exit 0
}

_ts() { date '+%Y-%m-%d %H:%M:%S'; }
log()         { echo "$(_ts)  $*"; }
log_success() { gum style --foreground 2 "$(_ts) $*"; }
log_error()   { gum style --foreground 1 "$(_ts) $*" 1>&2; }
log_warning() { gum style --foreground 3 "$(_ts) $*"; }
log_section() { echo ""; gum style --foreground 8 "── $* ──"; }

# ============================================================================
# REMOTE EXECUTION
# ============================================================================

remote() {
    local cmd="$1"
    local msg="${2:-}"

    if [[ "$DRY_RUN" == true ]]; then
        [[ -n "$msg" ]] && log "$msg"
        echo "[DRY RUN] Would execute: $cmd"
        return 0
    fi

    if [[ -n "$msg" ]]; then
        gum spin --spinner dot --show-output --title "$msg" -- \
            ssh "${SSH_OPTS[@]}" "${SSH_HOST}" "$cmd"
    else
        ssh "${SSH_OPTS[@]}" "${SSH_HOST}" "$cmd"
    fi
}

remote_sudo() {
    local cmd="$1"
    local msg="${2:-}"

    if [[ "$DRY_RUN" == true ]]; then
        [[ -n "$msg" ]] && log "$msg"
        echo "[DRY RUN] Would execute (sudo): sudo $cmd"
        return 0
    fi

    if [[ -n "$msg" ]]; then
        gum spin --spinner dot --show-output --title "$msg" -- \
            ssh "${SSH_OPTS[@]}" "${SSH_HOST}" "sudo $cmd"
    else
        ssh "${SSH_OPTS[@]}" "${SSH_HOST}" "sudo $cmd"
    fi
}


# ============================================================================
# PRE-FLIGHT CHECKS
# ============================================================================

preflight() {
    log_section "Pre-flight Checks"

    # SSH connectivity
    if ! ssh "${SSH_OPTS[@]}" -o ConnectTimeout=5 -o BatchMode=yes "${SSH_HOST}" "echo ok" > /dev/null 2>&1; then
        log_error "Cannot SSH to ${SSH_HOST}"
        exit 1
    fi
    log_success "SSH connectivity OK"

    # Git repo on NAS
    if ! remote "cd $REMOTE_DIR && git rev-parse --git-dir" > /dev/null 2>&1; then
        log_error "No git repo at $REMOTE_DIR on NAS"
        log "Run: ssh ${SSH_HOST} 'cd /volume1/docker && git clone https://github.com/ValmeI/nba-player-similarity.git'"
        exit 1
    fi
    log_success "Git repository OK"

    # Docker available
    if ! remote "sudo $DOCKER info" > /dev/null 2>&1; then
        log_error "Docker not accessible — ensure passwordless sudo is configured for docker"
        exit 1
    fi
    log_success "Docker OK"

    # Check disk space
    if [[ "$DRY_RUN" == false ]]; then
        local free_kb
        free_kb=$(remote "df -k $REMOTE_DIR | tail -1 | awk '{print \$4}'")
        if [[ $free_kb -lt 1048576 ]]; then
            log_warning "Low disk space: $(( free_kb / 1024 )) MB free"
        else
            log_success "Disk space OK: $(( free_kb / 1024 )) MB free"
        fi
    fi

    log_success "All pre-flight checks passed"
}

# ============================================================================
# ENV FILE SYNC
# ============================================================================

_inject_key() {
    local key_name="$1"
    local placeholder="xxxxxxxxxxxxxxxxxxxxx"
    local current_value
    current_value=$(remote "grep '^${key_name}' $REMOTE_DIR/.env_docker | cut -d= -f2- | tr -d ' \"'")

    if [[ "$current_value" == "$placeholder" ]]; then
        local real_value
        real_value=$(grep "^${key_name}" .env | cut -d= -f2- | tr -d ' "')
        if [[ -n "$real_value" && "$real_value" != "$placeholder" ]]; then
            remote "sed -i 's|^${key_name}.*|${key_name}=${real_value}|' $REMOTE_DIR/.env_docker"
            log_success "${key_name} injected from local .env"
        else
            log_warning "No real ${key_name} in local .env — set on NAS manually"
        fi
    else
        log_success "${key_name} already set"
    fi
}

sync_env_docker() {
    log_section "Sync .env_docker"

    # Always copy .env_docker to NAS so new vars are never missed
    local env_source=".env_docker"
    if [[ ! -f "$env_source" ]]; then
        env_source=".env_EXAMPLE"
    fi
    ssh "${SSH_OPTS[@]}" "${SSH_HOST}" "cat > ${REMOTE_DIR}/.env_docker && chmod 600 ${REMOTE_DIR}/.env_docker" < "$env_source"
    log_success "Copied $env_source to NAS as .env_docker"

    # Inject real API keys from local .env
    if [[ -f ".env" ]]; then
        _inject_key "LLM_API_KEY"
    else
        log_warning "No local .env file — set API keys on NAS manually"
    fi
}

# ============================================================================
# GIT OPERATIONS
# ============================================================================

check_local() {
    log_section "Local Check"

    local branch
    branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
    if [[ "$branch" != "$DEPLOY_BRANCH" ]]; then
        log_warning "On local branch '$branch' but deploying '$DEPLOY_BRANCH'"
    fi

    git fetch origin "$DEPLOY_BRANCH" --quiet 2>/dev/null \
        || log_warning "Could not fetch origin — sync state below may be stale"

    local dirty ahead
    dirty=$(git status --porcelain)
    ahead=$(git rev-list --count "origin/$DEPLOY_BRANCH..HEAD" 2>/dev/null || echo "0")

    if [[ -z "$dirty" && "$ahead" -eq 0 ]]; then
        log_success "Local matches origin/$DEPLOY_BRANCH — what you see is what deploys"
        return 0
    fi

    log_error "Local does NOT match origin/$DEPLOY_BRANCH. The NAS deploys by pulling from"
    log_error "GitHub, so anything below is NOT part of this deploy:"

    if [[ -n "$dirty" ]]; then
        log_error "  uncommitted changes:"
        echo "$dirty" | sed 's/^/      /'
    fi
    if [[ "$ahead" -gt 0 ]]; then
        log_error "  $ahead local commit(s) not on origin/$DEPLOY_BRANCH"
    fi

    if [[ "$ALLOW_DIRTY" == true ]]; then
        log_warning "Continuing anyway (--allow-dirty): deploying whatever origin/$DEPLOY_BRANCH holds"
        return 0
    fi

    log_error "Aborting before any change to the NAS."
    log_error "Commit and push, then re-run — or use --allow-dirty to deploy origin as-is."
    exit 1
}

pull_on_nas() {
    log_section "Pull on NAS"

    local current_commit
    current_commit=$(remote "cd $REMOTE_DIR && git rev-parse --short HEAD")
    log "Current NAS commit: $current_commit"

    # Checkout correct branch
    remote "cd $REMOTE_DIR && git fetch origin" "Fetching from GitHub..."
    remote "cd $REMOTE_DIR && (git checkout $DEPLOY_BRANCH 2>/dev/null || git checkout -b $DEPLOY_BRANCH origin/$DEPLOY_BRANCH 2>/dev/null || true)" \
        "Checking out $DEPLOY_BRANCH..."
    # Reset .env_docker before pull — deploy script copies it fresh after pull
    remote "cd $REMOTE_DIR && git checkout -- .env_docker 2>/dev/null || true"
    remote "cd $REMOTE_DIR && git pull origin $DEPLOY_BRANCH" "Pulling latest..."

    local new_commit
    new_commit=$(remote "cd $REMOTE_DIR && git rev-parse --short HEAD")
    if [[ "$current_commit" == "$new_commit" ]]; then
        log_success "Already up to date ($new_commit)"
    else
        log_success "Updated: $current_commit -> $new_commit"
    fi
}

# ============================================================================
# DOCKER OPERATIONS
# ============================================================================

docker_rebuild() {
    log_section "Docker Rebuild"

    # No `down` first: `up --build -d` recreates only changed services, unchanged stay up (zero downtime).
    remote_sudo "sh -c 'cd $REMOTE_DIR && $DOCKER compose up --build -d --remove-orphans'" "Building and starting containers..."

    # Wait for containers to stabilize (services need time to initialize)
    log "Waiting for services to initialize (10s)..."
    sleep 10

    log_success "Docker containers rebuilt"
}

data_ingest() {
    log_section "Data Ingestion"

    local container
    container=$(remote "sudo $DOCKER ps -qf 'name=nba-app'" | tr -d '[:space:]')

    if [[ -z "$container" ]]; then
        log_error "nba-app container not running — cannot ingest"
        return 1
    fi

    log "This may take a few minutes..."
    remote_sudo "$DOCKER exec $container python -m tasks.data_ingesting.ingest_data_main" \
        "Ingesting data into Qdrant (27D vectors)..."

    log_success "Data ingestion complete"
}

# ============================================================================
# HEALTH CHECKS
# ============================================================================

health_check() {
    local service="$1"
    local endpoint="$2"
    local max_wait="$3"
    local elapsed=0
    local interval=2

    while [[ $elapsed -lt $max_wait ]]; do
        local http_code
        http_code=$(remote "curl -s -o /dev/null -w '%{http_code}' $endpoint" 2>/dev/null || echo "000")
        
        if [[ "$http_code" == "200" ]]; then
            log_success "$service responding at $endpoint"
            return 0
        fi
        
        elapsed=$((elapsed + interval))
        if [[ $elapsed -lt $max_wait ]]; then
            log_warning "$service not ready yet (${elapsed}s/${max_wait}s)..."
            sleep $interval
        fi
    done

    log_warning "$service timeout — may take longer to stabilize"
    return 1
}

# ============================================================================
# VERIFICATION
# ============================================================================

verify() {
    log_section "Verification"

    # Check containers
    local containers
    containers=$(remote "sudo $DOCKER compose -f $REMOTE_DIR/docker-compose.yml ps --format '{{.Name}} {{.Status}}'" 2>/dev/null || \
                 remote "sudo $DOCKER ps --filter 'name=nba-player' --format '{{.Names}} {{.Status}}'")

    if echo "$containers" | grep -qi "nba-app.*up\|nba-app.*running"; then
        log_success "nba-app container is running"
    else
        log_error "nba-app container is NOT running"
    fi

    if echo "$containers" | grep -qi "streamlit.*up\|streamlit.*running"; then
        log_success "streamlit-app container is running"
    else
        log_error "streamlit-app container is NOT running"
    fi

    if echo "$containers" | grep -qi "qdrant.*up\|qdrant.*running"; then
        log_success "qdrant container is running"
    else
        log_error "qdrant container is NOT running"
    fi

    # Health checks with retry
    log_section "Health Checks (waiting up to ${HEALTH_CHECK_TIMEOUT}s)"
    
    health_check "FastAPI" "http://localhost:8000/docs" "$HEALTH_CHECK_TIMEOUT"
    health_check "Streamlit UI" "http://localhost:8501" "$HEALTH_CHECK_TIMEOUT"

    # Show NAS commit
    local commit
    commit=$(remote "cd $REMOTE_DIR && git log -1 --oneline")
    log "Deployed commit: $commit"
}

# ============================================================================
# CLI ARGUMENT PARSING
# ============================================================================

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)       usage ;;
        -n|--dry-run)    DRY_RUN=true; log_warning "DRY RUN MODE"; shift ;;
        -b|--branch)     DEPLOY_BRANCH="$2"; shift 2 ;;
        --skip-build)    SKIP_BUILD=true; shift ;;
        --ingest)        DO_INGEST=true; shift ;;
        --wait)          HEALTH_CHECK_TIMEOUT="$2"; shift 2 ;;
        --allow-dirty)   ALLOW_DIRTY=true; shift ;;
        *)               log_error "Unknown option: $1"; usage ;;
    esac
done

# ============================================================================
# MAIN
# ============================================================================

main() {
    gum style \
        --border-foreground 8 \
        --border normal --align center \
        --width 50 --padding "1 4" \
        "NBA Player Similarity Deploy" "" \
        "Target: ${SSH_HOST}" \
        "Branch: ${DEPLOY_BRANCH}"

    preflight
    check_local
    pull_on_nas
    sync_env_docker

    if [[ "$SKIP_BUILD" == false ]]; then
        docker_rebuild
    else
        log_warning "Skipping Docker rebuild (--skip-build)"
    fi

    if [[ "$DO_INGEST" == true ]]; then
        data_ingest
    fi

    verify

    echo ""
    log_success "Deployment complete!"
    echo ""
    local nas_ip
    nas_ip=$(ssh "${SSH_OPTS[@]}" -G "$SSH_HOST" | awk '/^hostname / {print $2}')
    log "Streamlit UI: http://${nas_ip}:8501"
    log "FastAPI docs: http://${nas_ip}:8000/docs"
}

main
