#!/bin/bash
set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

if [ $# -lt 1 ]; then
    echo "Uso: $0 <GITHUB_TOKEN> [DIRETORIO_BASE] [--user-only|--orgs-only]"
    echo ""
    echo "Exemplos:"
    echo "  $0 ghp_seu_token_aqui"
    echo "  $0 ghp_seu_token_aqui /caminho/para/repos"
    echo "  $0 ghp_seu_token_aqui . --user-only    # Apenas repos pessoais"
    echo "  $0 ghp_seu_token_aqui . --orgs-only    # Apenas organizações"
    echo ""
    echo "Como gerar token:"
    echo "  1. Acesse: https://github.com/settings/tokens"
    echo "  2. Clique em 'Generate new token (classic)'"
    echo "  3. Dê permissão: 'repo' (Full control of private repositories)"
    echo "  4. Copie o token gerado"
    exit 1
fi

TOKEN="$1"
BASE_DIR="${2:-./github-repos}"
MODE="${3:-all}"  # all, user-only, orgs-only

API_URL="https://api.github.com"

mkdir -p "$BASE_DIR"
cd "$BASE_DIR"

log_info "Iniciando clone de repositórios do GitHub"
log_info "Diretório: $(pwd)"

# Função para fazer requisições à API com paginação
api_request() {
    local url="$1"
    local page=1
    local per_page=100
    local all_data="[]"
    
    while true; do
        local response=$(curl -s -H "Authorization: token ${TOKEN}" \
                              -H "Accept: application/vnd.github.v3+json" \
                              "${url}?per_page=${per_page}&page=${page}")
        
        # Verificar erro de autenticação
        if echo "$response" | jq -e '.message' >/dev/null 2>&1; then
            local msg=$(echo "$response" | jq -r '.message')
            if [[ "$msg" == *"Bad credentials"* ]]; then
                log_error "Token inválido ou expirado"
                exit 1
            fi
        fi
        
        # Verificar se há dados
        local count=$(echo "$response" | jq '. | length')
        if [ "$count" -eq 0 ]; then
            break
        fi
        
        # Combinar dados
        all_data=$(jq -s '.[0] + .[1]' <(echo "$all_data") <(echo "$response"))
        
        # Se retornou menos que per_page, não há mais páginas
        if [ "$count" -lt "$per_page" ]; then
            break
        fi
        
        page=$((page + 1))
    done
    
    echo "$all_data"
}

TOTAL_REPOS=0
CLONED_SUCCESS=0
CLONED_FAILED=0

# Função para clonar/atualizar repositório
clone_or_update_repo() {
    local REPO_NAME="$1"
    local CLONE_URL="$2"
    local DEFAULT_BRANCH="$3"
    local OWNER="$4"
    
    local REPO_PATH="${OWNER}/${REPO_NAME}"
    
    # Adicionar token na URL
    local AUTH_URL=$(echo "$CLONE_URL" | sed "s|https://|https://${TOKEN}@|")
    
    if [ -d "$REPO_PATH/.git" ]; then
        echo -n "   ↻ Atualizando: $REPO_NAME ... "
        (
            cd "$REPO_PATH"
            git remote set-url origin "$AUTH_URL" 2>/dev/null
            git fetch --all -q 2>/dev/null
            
            if git show-ref --verify --quiet "refs/heads/$DEFAULT_BRANCH"; then
                git checkout "$DEFAULT_BRANCH" -q 2>/dev/null
                git pull origin "$DEFAULT_BRANCH" -q 2>/dev/null
            elif git show-ref --verify --quiet "refs/heads/main"; then
                git checkout main -q 2>/dev/null
                git pull origin main -q 2>/dev/null
            elif git show-ref --verify --quiet "refs/heads/master"; then
                git checkout master -q 2>/dev/null
                git pull origin master -q 2>/dev/null
            fi
            
            CURRENT_BRANCH=$(git branch --show-current)
            echo -e "${GREEN}✓${NC} (branch: $CURRENT_BRANCH)"
        )
    else
        echo -n "   ⬇ Clonando: $REPO_NAME ... "
        
        mkdir -p "$OWNER"
        
        if git clone --quiet "$AUTH_URL" "$REPO_PATH" 2>/tmp/git_error_$$.log; then
            (
                cd "$REPO_PATH"
                if [ "$DEFAULT_BRANCH" != "main" ] && [ "$DEFAULT_BRANCH" != "master" ] && git show-ref --verify --quiet "refs/heads/$DEFAULT_BRANCH"; then
                    git checkout "$DEFAULT_BRANCH" -q 2>/dev/null
                fi
                CURRENT_BRANCH=$(git branch --show-current)
                echo -e "${GREEN}✓${NC} (branch: $CURRENT_BRANCH)"
            )
            CLONED_SUCCESS=$((CLONED_SUCCESS + 1))
        else
            echo -e "${RED}✗ FALHOU${NC}"
            cat /tmp/git_error_$$.log | head -3
            CLONED_FAILED=$((CLONED_FAILED + 1))
        fi
        rm -f /tmp/git_error_$$.log
    fi
    
    TOTAL_REPOS=$((TOTAL_REPOS + 1))
}

# Obter informações do usuário autenticado
log_info "Verificando autenticação..."
USER_INFO=$(curl -s -H "Authorization: token ${TOKEN}" \
                    -H "Accept: application/vnd.github.v3+json" \
                    "${API_URL}/user")

USERNAME=$(echo "$USER_INFO" | jq -r '.login')

if [ "$USERNAME" == "null" ]; then
    log_error "Falha na autenticação. Verifique seu token."
    exit 1
fi

log_info "Autenticado como: ${BLUE}${USERNAME}${NC}"
echo ""

# Clonar repositórios pessoais
if [ "$MODE" != "orgs-only" ]; then
    log_info "📦 Buscando repositórios pessoais..."
    USER_REPOS=$(api_request "${API_URL}/user/repos")
    
    USER_REPO_COUNT=$(echo "$USER_REPOS" | jq '. | length')
    log_info "   Encontrados $USER_REPO_COUNT repositório(s) pessoais"
    
    if [ "$USER_REPO_COUNT" -gt 0 ]; then
        echo "$USER_REPOS" | jq -r '.[] | [.name, .clone_url, .default_branch, .owner.login] | @tsv' | while IFS=$'\t' read -r REPO_NAME CLONE_URL DEFAULT_BRANCH OWNER; do
            clone_or_update_repo "$REPO_NAME" "$CLONE_URL" "$DEFAULT_BRANCH" "$OWNER"
        done
    fi
    echo ""
fi

# Clonar repositórios de organizações
if [ "$MODE" != "user-only" ]; then
    log_info "🏢 Buscando organizações..."
    ORGS=$(api_request "${API_URL}/user/orgs")
    
    ORG_COUNT=$(echo "$ORGS" | jq '. | length')
    
    if [ "$ORG_COUNT" -eq 0 ]; then
        log_info "   Nenhuma organização encontrada"
    else
        log_info "   Encontradas $ORG_COUNT organização(ões)"
        echo ""
        
        echo "$ORGS" | jq -r '.[].login' | while read -r ORG_NAME; do
            log_info "📁 Organização: $ORG_NAME"
            
            ORG_REPOS=$(api_request "${API_URL}/orgs/${ORG_NAME}/repos")
            ORG_REPO_COUNT=$(echo "$ORG_REPOS" | jq '. | length')
            
            log_info "   Encontrados $ORG_REPO_COUNT repositório(s)"
            
            if [ "$ORG_REPO_COUNT" -gt 0 ]; then
                echo "$ORG_REPOS" | jq -r '.[] | [.name, .clone_url, .default_branch, .owner.login] | @tsv' | while IFS=$'\t' read -r REPO_NAME CLONE_URL DEFAULT_BRANCH OWNER; do
                    clone_or_update_repo "$REPO_NAME" "$CLONE_URL" "$DEFAULT_BRANCH" "$OWNER"
                done
            fi
            echo ""
        done
    fi
fi

echo ""
log_info "═══════════════════════════════════════════"
log_info "Processo concluído!"
log_info "Total de repositórios processados: $TOTAL_REPOS"
log_info "Clonados/Atualizados com sucesso: $CLONED_SUCCESS"
if [ $CLONED_FAILED -gt 0 ]; then
    log_error "Falhas: $CLONED_FAILED"
fi
log_info "Localização: $(pwd)"
log_info "═══════════════════════════════════════════"

# Mostrar estrutura criada
echo ""
log_info "Estrutura de diretórios criada:"
find . -maxdepth 2 -type d | grep -v "^\.$" | sort | head -50
