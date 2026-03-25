#!/bin/bash

set -u

usage() {
    echo "Uso: $0 [BASE_URL]"
    echo ""
    echo "Exemplos:"
    echo "  $0"
    echo "  $0 http://192.168.2.197:8080"
    echo "  TEST_BASE_URL=http://192.168.2.197:8080 $0"
    exit 0
}

find_root() {
    local dir="$PWD"
    while [[ "$dir" != "/" ]]; do
        if [[ -f "$dir/build.gradle" ]]; then
            echo "$dir"
            return 0
        fi
        dir="$(dirname "$dir")"
    done
    echo "Erro: build.gradle não encontrado" >&2
    exit 1
}

PROJECT_ROOT=$(find_root)

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
fi

BASE_URL="${1:-${TEST_BASE_URL:-http://localhost:8080}}"
API_KEY="${TEST_API_KEY:-123456789}"

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[0;33m'
NC='\033[0m'

print_fail_response() {
    local file="$1"
    if [[ -f "$file" && -s "$file" ]]; then
        echo "Resposta do servidor (primeiros 1200 bytes):"
        head -c 1200 "$file" 2>/dev/null
        echo
    fi
}

check_remote_health() {
    local base_url="$1"
    local timeout=80
    local interval=3
    local end=$((SECONDS + timeout))
    local last_code="000"

    echo "Verificando servidor remoto em ${base_url}/api/v1/info/status (timeout ${timeout}s)..."

    while [ $SECONDS -lt $end ]; do
        last_code=$(curl -s -o /dev/null -w '%{http_code}' -H "X-API-KEY: $API_KEY" "${base_url}/api/v1/info/status") || last_code="000"

        if [ "$last_code" -ge 200 ] && [ "$last_code" -lt 300 ]; then
            echo -e "${GREEN}Servidor remoto disponível (HTTP $last_code).${NC}"
            return 0
        fi

        echo "  Aguardando disponibilidade HTTP, status atual: $last_code"
        sleep "$interval"
    done

    echo -e "${RED}Servidor remoto não ficou disponível dentro de ${timeout}s. Último status: $last_code${NC}"
    return 1
}

run_smoke_tests() {
    echo -e "\n${YELLOW}--- INICIANDO SMOKE TESTS DA API (Validação de Produção) ---${NC}"

    echo "<h1>Stirling PDF Smoke Test</h1><p>Testando geracao de PDF.</p>" > /tmp/smoke_test.html
    echo "Isto nao e um PDF valido" > /tmp/smoke_invalid.txt

    # 1. Conversão (HTML -> PDF)
    echo -n "1. Testando Conversão (HTML -> PDF)... "
    HTTP_CODE=$(curl -s -w "%{http_code}" -o /tmp/smoke_base.pdf -X POST "$BASE_URL/api/v1/convert/html/pdf" \
        -H "X-API-KEY: $API_KEY" \
        -F "fileInput=@/tmp/smoke_test.html")
    if [ "$HTTP_CODE" -eq 200 ] && [ -s /tmp/smoke_base.pdf ]; then
        echo -e "${GREEN}[PASS]${NC}"
    else
        echo -e "${RED}[FAIL] HTTP $HTTP_CODE${NC}"
        print_fail_response /tmp/smoke_base.pdf
        return 1
    fi

    # 2. Compressão
    echo -n "2. Testando Compressão de PDF... "
    HTTP_CODE=$(curl -s -w "%{http_code}" -o /tmp/smoke_compressed.pdf -X POST "$BASE_URL/api/v1/misc/compress-pdf" \
        -H "X-API-KEY: $API_KEY" \
        -F "fileInput=@/tmp/smoke_base.pdf" \
        -F "optimizeLevel=1")
    if [ "$HTTP_CODE" -eq 200 ] && [ -s /tmp/smoke_compressed.pdf ]; then
        echo -e "${GREEN}[PASS]${NC}"
    else
        echo -e "${RED}[FAIL] HTTP $HTTP_CODE${NC}"
        print_fail_response /tmp/smoke_compressed.pdf
    fi

    # 3. OCR
    echo -n "3. Testando Motor OCR... "
    HTTP_CODE=$(curl -s -w "%{http_code}" -o /tmp/smoke_ocr.pdf -X POST "$BASE_URL/api/v1/misc/ocr-pdf" \
        -H "X-API-KEY: $API_KEY" \
        -F "fileInput=@/tmp/smoke_base.pdf" \
        -F "languages=eng" \
        -F "ocrType=Normal" \
        -F "sidecar=false" \
        -F "deskew=true" \
        -F "clean=true" \
        -F "cleanFinal=true" \
        -F "removeImagesAfter=false")
    if [ "$HTTP_CODE" -eq 200 ] && [ -s /tmp/smoke_ocr.pdf ]; then
        echo -e "${GREEN}[PASS]${NC}"
    else
        echo -e "${RED}[FAIL] HTTP $HTTP_CODE${NC}"
        print_fail_response /tmp/smoke_ocr.pdf
    fi

    # 4. Merge (Mesclar PDFs)
    echo -n "4. Testando Mesclagem (Merge)... "
    HTTP_CODE=$(curl -s -w "%{http_code}" -o /tmp/smoke_merged.pdf -X POST "$BASE_URL/api/v1/general/merge-pdfs" \
        -H "X-API-KEY: $API_KEY" \
        -F "fileInput=@/tmp/smoke_base.pdf" \
        -F "fileInput=@/tmp/smoke_base.pdf")
    if [ "$HTTP_CODE" -eq 200 ] && [ -s /tmp/smoke_merged.pdf ]; then
        echo -e "${GREEN}[PASS]${NC}"
    else
        echo -e "${RED}[FAIL] HTTP $HTTP_CODE${NC}"
        print_fail_response /tmp/smoke_merged.pdf
    fi

    # 5. Exportação (PDF -> Imagem)
    echo -n "5. Testando Exportação (PDF -> Imagem)... "
    HTTP_CODE=$(curl -s -w "%{http_code}" -o /tmp/smoke_images.zip -X POST "$BASE_URL/api/v1/convert/pdf/img" \
        -H "X-API-KEY: $API_KEY" \
        -F "fileInput=@/tmp/smoke_base.pdf;type=application/pdf" \
        -F "imageFormat=png" \
        -F "dpi=300")
    if [ "$HTTP_CODE" -eq 200 ] && [ -s /tmp/smoke_images.zip ]; then
        echo -e "${GREEN}[PASS]${NC}"
    else
        echo -e "${RED}[FAIL] HTTP $HTTP_CODE${NC}"
        print_fail_response /tmp/smoke_images.zip
    fi

    # 6. Teste de Resiliência (Arquivo Inválido)
    echo -n "6. Testando Resiliência (Arquivo Inválido em rota PDF)... "
    HTTP_CODE=$(curl -s -w "%{http_code}" -o /tmp/smoke_invalid_response.out -X POST "$BASE_URL/api/v1/misc/compress-pdf" \
        -H "X-API-KEY: $API_KEY" \
        -F "fileInput=@/tmp/smoke_invalid.txt")

    if [ "$HTTP_CODE" -ge 400 ]; then
        HEALTH_CODE=$(curl -s -o /dev/null -w '%{http_code}' -H "X-API-KEY: $API_KEY" "${BASE_URL}/api/v1/info/status")
        if [ "$HEALTH_CODE" -eq 200 ]; then
            echo -e "${GREEN}[PASS] Servidor rejeitou o arquivo adequadamente (HTTP $HTTP_CODE) e sobreviveu.${NC}"
        else
            echo -e "${RED}[CRITICAL FAIL] Arquivo inválido derrubou o servidor!${NC}"
            return 1
        fi
    else
        echo -e "${RED}[FAIL] Servidor retornou $HTTP_CODE inesperadamente para arquivo corrompido.${NC}"
        print_fail_response /tmp/smoke_invalid_response.out
    fi

    rm -f /tmp/smoke_*
    echo -e "${YELLOW}--- FIM DOS SMOKE TESTS ---${NC}\n"
}

main() {
    SECONDS=0
    cd "$PROJECT_ROOT" || exit 1

    echo "Projeto: $PROJECT_ROOT"
    echo "BASE_URL: $BASE_URL"

    if ! check_remote_health "$BASE_URL"; then
        echo "Falha no health check do servidor remoto."
        exit 1
    fi

    if ! run_smoke_tests; then
        echo -e "${RED}Falha crítica durante os Smoke Tests. Abortando deploy público.${NC}"
        exit 1
    fi

    echo "Iniciando bateria de testes profundos (Cucumber)..."
    cd "$PROJECT_ROOT/testing/cucumber" || exit 1

    export TEST_BASE_URL="$BASE_URL"
    export TEST_API_KEY="$API_KEY"

    behave
}

main "$@"