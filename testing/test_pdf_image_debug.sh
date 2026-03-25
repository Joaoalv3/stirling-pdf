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

TMP_DIR="/tmp/stirling_pdf_image_debug"
mkdir -p "$TMP_DIR"

check_remote_health() {
    local base_url="$1"
    local timeout=80
    local interval=3
    local end=$((SECONDS + timeout))
    local last_code="000"

    echo "Verificando servidor em ${base_url}/api/v1/info/status (timeout ${timeout}s)..."

    while [ $SECONDS -lt $end ]; do
        last_code=$(curl -s -o /dev/null -w '%{http_code}' \
            -H "X-API-KEY: $API_KEY" \
            "${base_url}/api/v1/info/status") || last_code="000"

        if [ "$last_code" -ge 200 ] && [ "$last_code" -lt 300 ]; then
            echo -e "${GREEN}Servidor disponível (HTTP $last_code).${NC}"
            return 0
        fi

        echo "  Aguardando disponibilidade HTTP, status atual: $last_code"
        sleep "$interval"
    done

    echo -e "${RED}Servidor não ficou disponível dentro de ${timeout}s. Último status: $last_code${NC}"
    return 1
}

prepare_test_files() {
    echo -e "${YELLOW}Preparando arquivos de teste PDF -> Imagem...${NC}"

    # PDF com texto
    cat > "${TMP_DIR}/text_source.html" <<'EOF'
<h1>PDF Image Debug</h1>
<p>Este PDF contem texto real para testar conversão PDF -> imagem.</p>
<p>Hello world 123</p>
EOF

    HTTP_CODE=$(curl -s -w '%{http_code}' \
        -o "${TMP_DIR}/text_pdf.pdf" \
        -X POST "${BASE_URL}/api/v1/convert/html/pdf" \
        -H "X-API-KEY: $API_KEY" \
        -F "fileInput=@${TMP_DIR}/text_source.html")

    if [ "$HTTP_CODE" -ne 200 ] || [ ! -s "${TMP_DIR}/text_pdf.pdf" ]; then
        echo -e "${RED}Falha ao gerar PDF com texto (HTTP $HTTP_CODE).${NC}"
        exit 1
    fi

    # PDF com imagem
    IMAGE_PDF="${PROJECT_ROOT}/testing/cucumber/exampleFiles/images.pdf"
    if [ ! -f "$IMAGE_PDF" ]; then
        echo -e "${RED}Arquivo base não encontrado: $IMAGE_PDF${NC}"
        exit 1
    fi

    cp "$IMAGE_PDF" "${TMP_DIR}/image_pdf.pdf"

    echo -e "${GREEN}Arquivos preparados com sucesso.${NC}"
}

run_pdf_image_case() {
    local label="$1"
    local input_file="$2"
    local image_format="$3"
    local dpi="$4"

    local slug
    slug=$(echo "$label" | tr '[:upper:] ' '[:lower:]_' | tr -cd '[:alnum:]_')

    local headers_file="${TMP_DIR}/${slug}_headers.out"
    local output_file="${TMP_DIR}/${slug}_response.bin"

    echo -e "\n${YELLOW}--- ${label} ---${NC}"
    echo "Arquivo: $input_file"
    echo "imageFormat: $image_format"
    echo "dpi: $dpi"

    HTTP_CODE=$(curl -s -w '%{http_code}' \
        -D "$headers_file" \
        -o "$output_file" \
        -X POST "${BASE_URL}/api/v1/convert/pdf/img" \
        -H "X-API-KEY: $API_KEY" \
        -F "fileInput=@${input_file};type=application/pdf" \
        -F "dpi=${dpi}" \
        -F "imageFormat=${image_format}")

    CONTENT_TYPE=$(grep -i '^Content-Type:' "$headers_file" | tail -1 | awk '{print $2}' | tr -d '\r')
    CONTENT_DISPOSITION=$(grep -i '^Content-Disposition:' "$headers_file" | tail -1 | sed 's/\r//')

    echo "HTTP_CODE=$HTTP_CODE"
    echo "CONTENT_TYPE=${CONTENT_TYPE:-desconhecido}"
    echo "CONTENT_DISPOSITION=${CONTENT_DISPOSITION:-desconhecido}"

    if [ "$HTTP_CODE" -eq 200 ]; then
        echo -e "${GREEN}[PASS]${NC} Endpoint respondeu 200."

        if file "$output_file" 2>/dev/null | grep -qi zip; then
            echo "Resposta parece ser ZIP."
            unzip -l "$output_file" 2>/dev/null || true
        else
            echo "Tipo do arquivo retornado:"
            file "$output_file" 2>/dev/null || true
        fi
    else
        echo -e "${RED}[FAIL]${NC} Endpoint respondeu HTTP $HTTP_CODE"
        echo "Primeiras linhas da resposta:"
        head -c 2000 "$output_file" 2>/dev/null
        echo
    fi
}

main() {
    SECONDS=0
    cd "$PROJECT_ROOT" || exit 1

    echo "Projeto: $PROJECT_ROOT"
    echo "BASE_URL: $BASE_URL"

    if ! check_remote_health "$BASE_URL"; then
        echo "Falha no health check."
        exit 1
    fi

    prepare_test_files

    for format in png jpg webp gif; do
        run_pdf_image_case "PDF com texto - ${format}"  "${TMP_DIR}/text_pdf.pdf"  "$format" "300"
    done

    for format in png jpg webp gif; do
        run_pdf_image_case "PDF com imagem - ${format}" "${TMP_DIR}/image_pdf.pdf" "$format" "300"
    done

    echo -e "\n${YELLOW}Arquivos salvos em: ${TMP_DIR}${NC}"
    echo "Tempo total: ${SECONDS}s"
}

main "$@"
