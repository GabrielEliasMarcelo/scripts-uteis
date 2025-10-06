#!/bin/bash
set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

if [ $# -lt 2 ]; then
    echo "Uso: $0 <TOKEN> <ORGANIZATION> [DIRETORIO_BASE]"
    exit 1
fi

TOKEN="$1"
ORGANIZATION="$2"
BASE_DIR="${3:-./azure-repos}"
API_VERSION="7.0"
BASE_URL="https://dev.azure.com/${ORGANIZATION}"

mkdir -p "$BASE_DIR"
cd "$BASE_DIR"

log_info "Iniciando clone de repositórios da organização: $ORGANIZATION"
log_info "Diretório: $(pwd)"

# Buscar projetos
log_info "Buscando projetos..."
PROJECTS_URL="${BASE_URL}/_apis/projects?api-version=${API_VERSION}"
PROJECTS=$(curl -s -u ":${TOKEN}" "$PROJECTS_URL")

if echo "$PROJECTS" | grep -q "unauthorized\|authentication"; then
    log_error "Falha na autenticação. Verifique seu token."
    exit 1
fi

# Salvar projetos em arquivo
echo "$PROJECTS" > /tmp/azure_projects.json

# Contar projetos
PROJECT_COUNT=$(jq -r '.count // 0' /tmp/azure_projects.json)
if [ "$PROJECT_COUNT" -eq 0 ]; then
    log_error "Nenhum projeto encontrado."
    exit 1
fi

log_info "Encontrados $PROJECT_COUNT projeto(s)"
echo ""

TOTAL_REPOS=0
CLONED_SUCCESS=0
CLONED_FAILED=0

# Extrair nomes e IDs dos projetos
jq -r '.value[] | [.name, .id] | @tsv' /tmp/azure_projects.json | while IFS=$'\t' read -r PROJECT_NAME PROJECT_ID; do
    log_info "📁 Projeto: $PROJECT_NAME"
    
    # Criar diretório do projeto
    mkdir -p "$PROJECT_NAME"
    
    # Buscar repositórios do projeto (codificar URL corretamente)
    PROJECT_NAME_URL=$(printf %s "$PROJECT_NAME" | jq -sRr @uri)
    REPOS_URL="${BASE_URL}/${PROJECT_NAME_URL}/_apis/git/repositories?api-version=${API_VERSION}"
    
    curl -s -u ":${TOKEN}" "$REPOS_URL" > "/tmp/azure_repos_${PROJECT_ID}.json"
    
    REPO_COUNT=$(jq -r '.count // 0' "/tmp/azure_repos_${PROJECT_ID}.json")
    
    if [ "$REPO_COUNT" -eq 0 ]; then
        log_warn "   Nenhum repositório encontrado"
        echo ""
        rm -f "/tmp/azure_repos_${PROJECT_ID}.json"
        continue
    fi
    
    log_info "   Encontrados $REPO_COUNT repositório(s)"
    
    # Processar cada repositório
    jq -r '.value[] | [.name, .remoteUrl, (.defaultBranch // "refs/heads/main")] | @tsv' "/tmp/azure_repos_${PROJECT_ID}.json" | while IFS=$'\t' read -r REPO_NAME REPO_URL DEFAULT_BRANCH; do
        
        # Limpar nome da branch
        DEFAULT_BRANCH=$(echo "$DEFAULT_BRANCH" | sed 's|refs/heads/||')
        
        REPO_PATH="$PROJECT_NAME/$REPO_NAME"
        
        # Construir URL com autenticação - REMOVER qualquer auth existente e adicionar token
        # Formato: https://qualquercoisa:TOKEN@dev.azure.com/...
        CLONE_URL=$(echo "$REPO_URL" | sed -E 's|https://([^@]*@)?|https://:'"${TOKEN}"'@|')
        
        if [ -d "$REPO_PATH/.git" ]; then
            log_info "   ↻ Atualizando: $REPO_NAME"
            (
                cd "$REPO_PATH"
                git remote set-url origin "$CLONE_URL" 2>/dev/null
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
                echo -e "      ${GREEN}✓${NC} Atualizado (branch: $CURRENT_BRANCH)"
            )
        else
            echo -n "   ⬇ Clonando: $REPO_NAME ... "
            
            if git clone --quiet "$CLONE_URL" "$REPO_PATH" 2>/tmp/git_error_$$.log; then
                (
                    cd "$REPO_PATH"
                    if [ "$DEFAULT_BRANCH" != "main" ] && git show-ref --verify --quiet "refs/heads/$DEFAULT_BRANCH"; then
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
    done
    
    rm -f "/tmp/azure_repos_${PROJECT_ID}.json"
    echo ""
done

rm -f /tmp/azure_projects.json

echo ""
log_info "═══════════════════════════════════════════"
log_info "Processo concluído!"
log_info "Total de repositórios processados: $TOTAL_REPOS"
log_info "Clonados com sucesso: $CLONED_SUCCESS"
if [ $CLONED_FAILED -gt 0 ]; then
    log_error "Falhas: $CLONED_FAILED"
fi
log_info "Localização: $(pwd)"
log_info "═══════════════════════════════════════════"

# Mostrar estrutura criada
echo ""
log_info "Estrutura de diretórios criada:"
find . -maxdepth 2 -type d | grep -v "^\.$" | sort | head -50
