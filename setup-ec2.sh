#!/usr/bin/env bash
set -euo pipefail

# ============================================================================
# EC2 Setup Script
# Installs: git, curl, wget, unzip, MySQL client, psql v14, NVM, Node.js,
#           pyenv, Python, Docker
# Supports: Amazon Linux 2, Amazon Linux 2023, Ubuntu
# ============================================================================

# --- Colors & Symbols ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

SYM_OK="${GREEN}✓${NC}"
SYM_SKIP="${YELLOW}⦿${NC}"
SYM_FAIL="${RED}✗${NC}"
SYM_ARROW="${CYAN}→${NC}"

# --- State ---
DISTRO=""          # amzn2 | al2023 | ubuntu
PKG_MGR=""         # yum | dnf | apt
SUDO="sudo"       # empty if already root
GLIBC_VERSION=""
NODE_VERSION=""
PYTHON_VERSION=""
AUTO_MODE=false

declare -A RESULTS  # tool -> "installed" | "skipped" | "failed: reason"

# --- Helpers ---
log_info()    { echo -e "${SYM_ARROW} $1"; }
log_ok()      { echo -e "${SYM_OK} $1"; }
log_skip()    { echo -e "${SYM_SKIP} $1"; }
log_fail()    { echo -e "${SYM_FAIL} $1"; }
log_header()  { echo -e "\n${BOLD}── $1 ──${NC}"; }

cleanup() {
    local exit_code=$?
    if [[ $exit_code -ne 0 ]]; then
        echo -e "\n${RED}Script exited unexpectedly (code $exit_code). Partial installs may exist.${NC}"
    fi
}
trap cleanup EXIT

run_install() {
    local name="$1"
    shift
    if "$@"; then
        return 0
    else
        RESULTS["$name"]="failed: install command returned non-zero"
        log_fail "${name} installation failed"
        return 1
    fi
}

pkg_install() {
    case "$PKG_MGR" in
        yum) $SUDO yum install -y "$@" ;;
        dnf) $SUDO dnf install -y "$@" ;;
        apt) $SUDO apt-get install -y "$@" ;;
    esac
}

# --- Banner ---
print_banner() {
    echo -e "${BOLD}"
    echo "╔══════════════════════════════════════╗"
    echo "║        EC2 Setup Script              ║"
    echo "║  MySQL · psql · NVM · Node · pyenv   ║"
    echo "║  Python · Docker · Common Tools      ║"
    echo "╚══════════════════════════════════════╝"
    echo -e "${NC}"
}

# --- Parse Args ---
parse_args() {
    for arg in "$@"; do
        case "$arg" in
            --auto) AUTO_MODE=true ;;
            *) echo "Unknown argument: $arg"; exit 1 ;;
        esac
    done
}

# --- Pre-flight ---
check_sudo() {
    if [[ $EUID -eq 0 ]]; then
        SUDO=""
        return 0
    fi
    if sudo -n true 2>/dev/null; then
        return 0
    fi
    log_info "This script requires sudo access. You may be prompted for your password."
    if ! sudo true; then
        log_fail "Cannot obtain sudo. Exiting."
        exit 1
    fi
}

check_internet() {
    log_info "Checking internet connectivity..."
    if command -v curl &>/dev/null; then
        if curl -s --connect-timeout 5 http://google.com > /dev/null 2>&1; then
            log_ok "Internet connectivity OK"
            return 0
        fi
    elif command -v wget &>/dev/null; then
        if wget -q --timeout=5 --spider http://google.com 2>/dev/null; then
            log_ok "Internet connectivity OK"
            return 0
        fi
    else
        # No curl/wget yet — try bash /dev/tcp
        if (echo > /dev/tcp/google.com/80) 2>/dev/null; then
            log_ok "Internet connectivity OK"
            return 0
        fi
    fi
    log_fail "No internet connectivity. Exiting."
    exit 1
}

detect_os() {
    log_info "Detecting OS..."
    if [[ ! -f /etc/os-release ]]; then
        log_fail "Cannot detect OS (/etc/os-release not found). Exiting."
        exit 1
    fi

    source /etc/os-release

    if [[ "${ID:-}" == "amzn" ]]; then
        if [[ "${VERSION_ID:-}" == "2" ]]; then
            DISTRO="amzn2"
            PKG_MGR="yum"
            log_ok "Detected: Amazon Linux 2"
        elif [[ "${VERSION_ID:-}" == "2023" ]]; then
            DISTRO="al2023"
            PKG_MGR="dnf"
            log_ok "Detected: Amazon Linux 2023"
        else
            log_fail "Unsupported Amazon Linux version: ${VERSION_ID:-unknown}"
            exit 1
        fi
    elif [[ "${ID:-}" == "ubuntu" ]]; then
        DISTRO="ubuntu"
        PKG_MGR="apt"
        log_ok "Detected: Ubuntu ${VERSION_ID:-}"
    else
        log_fail "Unsupported OS: ${ID:-unknown}. Supported: Amazon Linux 2, Amazon Linux 2023, Ubuntu"
        exit 1
    fi
}

detect_glibc() {
    GLIBC_VERSION=$(ldd --version 2>&1 | head -1 | awk '{print $NF}') || GLIBC_VERSION="unknown"
    log_info "glibc version: ${GLIBC_VERSION}"
}

version_lt() {
    # returns 0 (true) if $1 < $2
    [[ "$(printf '%s\n%s' "$1" "$2" | sort -V | head -1)" == "$1" ]] && [[ "$1" != "$2" ]]
}

# --- Interactive Prompts ---
ask_node_version() {
    local default="20"
    local glibc_warning=""

    if [[ "$GLIBC_VERSION" != "unknown" ]] && version_lt "$GLIBC_VERSION" "2.28"; then
        default="16"
        glibc_warning="${YELLOW}  ⚠  glibc ${GLIBC_VERSION} detected — Node 18+ may not work. Recommending Node 16.${NC}"
    fi

    if $AUTO_MODE; then
        NODE_VERSION="$default"
        log_info "Auto mode: Node.js v${NODE_VERSION}"
        return
    fi

    echo ""
    echo -e "${BOLD}Which Node.js version to install?${NC} (16 / 18 / 20 / 22)"
    if [[ -n "$glibc_warning" ]]; then
        echo -e "$glibc_warning"
    fi
    read -r -p "  Enter version [${default}]: " choice
    choice="${choice:-$default}"

    case "$choice" in
        16|18|20|22) NODE_VERSION="$choice" ;;
        *)
            echo -e "${YELLOW}Invalid choice '${choice}', using default: ${default}${NC}"
            NODE_VERSION="$default"
            ;;
    esac

    if [[ "$NODE_VERSION" != "16" ]] && [[ "$GLIBC_VERSION" != "unknown" ]] && version_lt "$GLIBC_VERSION" "2.28"; then
        echo -e "${YELLOW}  ⚠  Node ${NODE_VERSION} on glibc ${GLIBC_VERSION} may fail. Proceeding at your risk.${NC}"
    fi
}

ask_python_version() {
    local default="3.11"

    if $AUTO_MODE; then
        PYTHON_VERSION="$default"
        log_info "Auto mode: Python ${PYTHON_VERSION}"
        return
    fi

    echo ""
    echo -e "${BOLD}Which Python version to install?${NC} (3.9 / 3.10 / 3.11 / 3.12)"
    read -r -p "  Enter version [${default}]: " choice
    choice="${choice:-$default}"

    case "$choice" in
        3.9|3.10|3.11|3.12) PYTHON_VERSION="$choice" ;;
        *)
            echo -e "${YELLOW}Invalid choice '${choice}', using default: ${default}${NC}"
            PYTHON_VERSION="$default"
            ;;
    esac
}

# --- Install Functions ---

install_common_tools() {
    log_header "Common Tools (git, curl, wget, unzip, tar, gzip)"

    local tools=(git curl wget unzip tar gzip)
    local to_install=()

    for tool in "${tools[@]}"; do
        if command -v "$tool" &>/dev/null; then
            log_skip "${tool} already installed ($(command -v "$tool"))"
        else
            to_install+=("$tool")
        fi
    done

    if [[ ${#to_install[@]} -eq 0 ]]; then
        RESULTS["common_tools"]="skipped"
        return 0
    fi

    log_info "Installing: ${to_install[*]}"
    if [[ "$PKG_MGR" == "apt" ]]; then
        $SUDO apt-get update -y
    fi

    if pkg_install "${to_install[@]}"; then
        log_ok "Installed: ${to_install[*]}"
        RESULTS["common_tools"]="installed (${to_install[*]})"
    else
        RESULTS["common_tools"]="failed"
        log_fail "Failed to install common tools"
    fi
}

install_mysql_client() {
    log_header "MySQL Client"

    if command -v mysql &>/dev/null; then
        local ver
        ver=$(mysql --version 2>/dev/null || echo "unknown")
        log_skip "MySQL client already installed — ${ver}"
        RESULTS["mysql_client"]="skipped"
        return 0
    fi

    log_info "Installing MySQL client..."
    local ok=false

    case "$DISTRO" in
        amzn2)
            if $SUDO yum install -y mysql; then ok=true; fi
            ;;
        al2023)
            if $SUDO dnf install -y mariadb105; then ok=true; fi
            ;;
        ubuntu)
            $SUDO apt-get update -y
            if $SUDO apt-get install -y mysql-client; then ok=true; fi
            ;;
    esac

    if $ok && command -v mysql &>/dev/null; then
        log_ok "MySQL client installed"
        RESULTS["mysql_client"]="installed"
    else
        log_fail "MySQL client installation failed"
        RESULTS["mysql_client"]="failed"
    fi
}

install_psql14_client() {
    log_header "PostgreSQL Client (v14)"

    if command -v psql &>/dev/null; then
        local ver
        ver=$(psql --version 2>/dev/null || echo "unknown")
        log_skip "psql already installed — ${ver}"
        RESULTS["psql_client"]="skipped"
        return 0
    fi

    log_info "Installing PostgreSQL 14 client..."
    local ok=false

    case "$DISTRO" in
        amzn2)
            # Try amazon-linux-extras first (most reliable on AL2)
            local old_path="$PATH"
            export PATH=$(echo "$PATH" | sed "s|$HOME/.pyenv/[^:]*:||g; s|$HOME/.nvm/[^:]*:||g")
            if $SUDO amazon-linux-extras install -y postgresql14 2>/dev/null; then
                $SUDO yum install -y postgresql 2>/dev/null && ok=true
            fi
            export PATH="$old_path"
            # Fallback: PGDG repo
            if ! $ok; then
                $SUDO yum install -y https://download.postgresql.org/pub/repos/yum/reporpms/EL-7-x86_64/pgdg-redhat-repo-latest.noarch.rpm 2>/dev/null || true
                if $SUDO yum install -y postgresql14; then ok=true; fi
            fi
            ;;
        al2023)
            # AL2023: try postgresql15 from default repos (14 not always available)
            if $SUDO dnf install -y postgresql15; then
                ok=true
            elif $SUDO dnf install -y postgresql14; then
                ok=true
            fi
            ;;
        ubuntu)
            # Add PGDG repo for Ubuntu
            $SUDO apt-get install -y gnupg2 lsb-release
            echo "deb http://apt.postgresql.org/pub/repos/apt $(lsb_release -cs)-pgdg main" | \
                $SUDO tee /etc/apt/sources.list.d/pgdg.list
            curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc | \
                $SUDO gpg --dearmor -o /etc/apt/trusted.gpg.d/postgresql.gpg 2>/dev/null || \
                (curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc | $SUDO apt-key add -)
            $SUDO apt-get update -y
            if $SUDO apt-get install -y postgresql-client-14; then ok=true; fi
            ;;
    esac

    if $ok && command -v psql &>/dev/null; then
        log_ok "PostgreSQL client installed — $(psql --version)"
        RESULTS["psql_client"]="installed"
    else
        log_fail "PostgreSQL client installation failed"
        RESULTS["psql_client"]="failed"
    fi
}

install_pyenv() {
    log_header "pyenv"

    if command -v pyenv &>/dev/null || [[ -d "$HOME/.pyenv" ]]; then
        log_skip "pyenv already installed"
        RESULTS["pyenv"]="skipped"
        return 0
    fi

    log_info "Installing pyenv build dependencies..."
    case "$DISTRO" in
        amzn2)
            $SUDO yum groupinstall -y "Development Tools"
            $SUDO yum install -y gcc make zlib-devel bzip2-devel readline-devel \
                sqlite-devel openssl11-devel libffi-devel xz-devel
            ;;
        al2023)
            $SUDO dnf groupinstall -y "Development Tools"
            $SUDO dnf install -y gcc make zlib-devel bzip2-devel readline-devel \
                sqlite-devel openssl-devel libffi-devel xz-devel
            ;;
        ubuntu)
            $SUDO apt-get update -y
            $SUDO apt-get install -y build-essential libssl-dev zlib1g-dev \
                libbz2-dev libreadline-dev libsqlite3-dev libffi-dev \
                liblzma-dev libncursesw5-dev xz-utils tk-dev
            ;;
    esac

    log_info "Installing pyenv..."
    if curl -fsSL https://pyenv.run | bash; then
        # Add to shell config
        local shell_rc="$HOME/.bashrc"
        if ! grep -q 'PYENV_ROOT' "$shell_rc" 2>/dev/null; then
            {
                echo ''
                echo '# pyenv'
                echo 'export PYENV_ROOT="$HOME/.pyenv"'
                echo 'export PATH="$PYENV_ROOT/bin:$PATH"'
                echo 'eval "$(pyenv init -)"'
            } >> "$shell_rc"
        fi

        # Source for current session
        export PYENV_ROOT="$HOME/.pyenv"
        export PATH="$PYENV_ROOT/bin:$PATH"
        eval "$(pyenv init -)"

        log_ok "pyenv installed"
        RESULTS["pyenv"]="installed"
    else
        log_fail "pyenv installation failed"
        RESULTS["pyenv"]="failed"
    fi
}

install_python() {
    log_header "Python ${PYTHON_VERSION} (via pyenv)"

    # Need pyenv
    if ! command -v pyenv &>/dev/null; then
        if [[ -d "$HOME/.pyenv" ]]; then
            export PYENV_ROOT="$HOME/.pyenv"
            export PATH="$PYENV_ROOT/bin:$PATH"
            eval "$(pyenv init -)"
        else
            log_fail "pyenv not available — cannot install Python"
            RESULTS["python"]="failed: pyenv not available"
            return 1
        fi
    fi

    # Check if this version already installed via pyenv
    if pyenv versions --bare 2>/dev/null | grep -q "^${PYTHON_VERSION}"; then
        log_skip "Python ${PYTHON_VERSION} already installed via pyenv"
        pyenv global "$PYTHON_VERSION"
        RESULTS["python"]="skipped"
        return 0
    fi

    log_info "Installing Python ${PYTHON_VERSION} (this may take a few minutes)..."

    # AL2 openssl11 workaround
    local env_vars=""
    if [[ "$DISTRO" == "amzn2" ]] && [[ -d /usr/include/openssl11 ]]; then
        env_vars="CFLAGS=-I/usr/include/openssl11 LDFLAGS=-L/usr/lib64/openssl11"
    fi

    if eval "$env_vars" pyenv install "$PYTHON_VERSION"; then
        pyenv global "$PYTHON_VERSION"
        log_ok "Python ${PYTHON_VERSION} installed and set as global"
        RESULTS["python"]="installed (${PYTHON_VERSION})"
    else
        log_fail "Python ${PYTHON_VERSION} installation failed"
        RESULTS["python"]="failed"
    fi
}

install_nvm() {
    log_header "NVM (Node Version Manager)"

    export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"

    if [[ -s "$NVM_DIR/nvm.sh" ]]; then
        log_skip "NVM already installed at ${NVM_DIR}"
        RESULTS["nvm"]="skipped"
        # Source it for current session
        source "$NVM_DIR/nvm.sh"
        return 0
    fi

    # Ensure .bashrc exists (NVM installer needs a profile file)
    touch "$HOME/.bashrc"

    log_info "Installing NVM..."
    if curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.1/install.sh | bash; then
        # Source for current session
        export NVM_DIR="$HOME/.nvm"
        source "$NVM_DIR/nvm.sh"
        log_ok "NVM installed"
        RESULTS["nvm"]="installed"
    else
        log_fail "NVM installation failed"
        RESULTS["nvm"]="failed"
    fi
}

install_node() {
    log_header "Node.js v${NODE_VERSION} (via NVM)"

    export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
    if [[ -s "$NVM_DIR/nvm.sh" ]]; then
        source "$NVM_DIR/nvm.sh"
    else
        log_fail "NVM not available — cannot install Node.js"
        RESULTS["node"]="failed: NVM not available"
        return 1
    fi

    # Check if version already installed
    if nvm ls "$NODE_VERSION" &>/dev/null 2>&1 && nvm which "$NODE_VERSION" &>/dev/null 2>&1; then
        log_skip "Node.js v${NODE_VERSION} already installed via NVM"
        nvm alias default "$NODE_VERSION"
        RESULTS["node"]="skipped"
        return 0
    fi

    log_info "Installing Node.js v${NODE_VERSION}..."

    if nvm install "$NODE_VERSION"; then
        nvm alias default "$NODE_VERSION"
        nvm use "$NODE_VERSION"
        log_ok "Node.js $(node --version) installed and set as default"
        RESULTS["node"]="installed ($(node --version))"
    else
        if [[ "$GLIBC_VERSION" != "unknown" ]] && version_lt "$GLIBC_VERSION" "2.28" && [[ "$NODE_VERSION" != "16" ]]; then
            log_fail "Node.js v${NODE_VERSION} failed — likely glibc ${GLIBC_VERSION} incompatibility"
            echo -e "${YELLOW}  Tip: Try running the script again and pick Node 16${NC}"
            RESULTS["node"]="failed: glibc ${GLIBC_VERSION} incompatible with Node ${NODE_VERSION}"
        else
            log_fail "Node.js v${NODE_VERSION} installation failed"
            RESULTS["node"]="failed"
        fi
    fi
}

install_docker() {
    log_header "Docker"

    if command -v docker &>/dev/null; then
        local ver
        ver=$(docker --version 2>/dev/null || echo "unknown")
        log_skip "Docker already installed — ${ver}"
        RESULTS["docker"]="skipped"
        return 0
    fi

    log_info "Installing Docker..."
    local ok=false

    case "$DISTRO" in
        amzn2)
            # Temporarily use system python (amazon-linux-extras needs it)
            local old_path="$PATH"
            export PATH=$(echo "$PATH" | sed "s|$HOME/.pyenv/[^:]*:||g; s|$HOME/.nvm/[^:]*:||g")
            if $SUDO amazon-linux-extras install -y docker; then ok=true; fi
            export PATH="$old_path"
            ;;
        al2023)
            if $SUDO dnf install -y docker; then ok=true; fi
            ;;
        ubuntu)
            # Docker official repo
            $SUDO apt-get update -y
            $SUDO apt-get install -y ca-certificates curl gnupg
            $SUDO install -m 0755 -d /etc/apt/keyrings
            curl -fsSL https://download.docker.com/linux/ubuntu/gpg | \
                $SUDO gpg --dearmor -o /etc/apt/keyrings/docker.gpg 2>/dev/null || true
            $SUDO chmod a+r /etc/apt/keyrings/docker.gpg
            echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
                https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" | \
                $SUDO tee /etc/apt/sources.list.d/docker.list > /dev/null
            $SUDO apt-get update -y
            if $SUDO apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; then
                ok=true
            fi
            ;;
    esac

    if $ok && command -v docker &>/dev/null; then
        $SUDO systemctl enable docker 2>/dev/null || true
        $SUDO systemctl start docker 2>/dev/null || true

        # Add current user to docker group
        if [[ -n "${SUDO_USER:-}" ]]; then
            $SUDO usermod -aG docker "$SUDO_USER" 2>/dev/null || true
        else
            $SUDO usermod -aG docker "$(whoami)" 2>/dev/null || true
        fi

        log_ok "Docker installed — $(docker --version)"
        echo -e "${YELLOW}  Note: Log out and back in for docker group to take effect${NC}"
        RESULTS["docker"]="installed"
    else
        log_fail "Docker installation failed"
        RESULTS["docker"]="failed"
    fi
}

# --- Summary ---
print_summary() {
    echo ""
    echo -e "${BOLD}╔══════════════════════════════════════╗${NC}"
    echo -e "${BOLD}║           Installation Summary       ║${NC}"
    echo -e "${BOLD}╠══════════════════════════════════════╣${NC}"

    local installed=0 skipped=0 failed=0

    for tool in common_tools mysql_client psql_client pyenv python nvm node docker; do
        local status="${RESULTS[$tool]:-not run}"
        local label=""
        local symbol=""

        case "$tool" in
            common_tools) label="Common Tools" ;;
            mysql_client) label="MySQL Client" ;;
            psql_client)  label="psql Client " ;;
            pyenv)        label="pyenv       " ;;
            python)       label="Python      " ;;
            nvm)          label="NVM         " ;;
            node)         label="Node.js     " ;;
            docker)       label="Docker      " ;;
        esac

        if [[ "$status" == *"installed"* ]]; then
            symbol="$SYM_OK"
            ((installed++)) || true
        elif [[ "$status" == "skipped" ]]; then
            symbol="$SYM_SKIP"
            ((skipped++)) || true
        elif [[ "$status" == *"failed"* ]]; then
            symbol="$SYM_FAIL"
            ((failed++)) || true
        else
            symbol="${CYAN}-${NC}"
        fi

        printf "  %b  %-14s %s\n" "$symbol" "$label" "$status"
    done

    echo -e "${BOLD}╚══════════════════════════════════════╝${NC}"
    echo ""
    echo -e "  ${GREEN}Installed: ${installed}${NC}  ${YELLOW}Skipped: ${skipped}${NC}  ${RED}Failed: ${failed}${NC}"

    if [[ $failed -gt 0 ]]; then
        echo -e "\n  ${RED}Some installations failed. Check the output above for details.${NC}"
    fi

    echo ""
    echo -e "${CYAN}Tip: Run 'source ~/.bashrc' or start a new shell to pick up PATH changes.${NC}"
    echo ""
}

# --- Main ---
main() {
    print_banner
    parse_args "$@"

    if $AUTO_MODE; then
        echo -e "${CYAN}Running in auto mode (no prompts)${NC}"
    fi

    check_sudo
    detect_os
    detect_glibc
    check_internet

    ask_node_version
    ask_python_version

    echo ""
    echo -e "${BOLD}Starting installation...${NC}"
    echo -e "  Node.js: v${NODE_VERSION}  |  Python: ${PYTHON_VERSION}"
    echo ""

    # Run each install — failures are captured, not fatal
    install_common_tools  || true
    install_mysql_client  || true
    install_psql14_client || true
    install_pyenv         || true
    install_python        || true
    install_nvm           || true
    install_node          || true
    install_docker        || true

    print_summary
}

main "$@"
