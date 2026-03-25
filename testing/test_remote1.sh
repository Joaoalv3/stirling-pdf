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
            echo "Servidor remoto disponível (HTTP $last_code)."
            return 0
        fi

        echo "  Aguardando disponibilidade HTTP, status atual: $last_code"
        sleep "$interval"
    done

    echo "Servidor remoto não ficou disponível dentro de ${timeout}s. Último status: $last_code"
    return 1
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

    cd "$PROJECT_ROOT/testing/cucumber" || exit 1

    export TEST_BASE_URL="$BASE_URL"
    export TEST_API_KEY="$API_KEY"

    echo "Executando behave contra $TEST_BASE_URL ..."
    python3 -m behave
    local behave_status=$?

    echo "Testes finalizados em $SECONDS segundos."

    if [ $behave_status -ne 0 ]; then
        echo "Alguns testes falharam."
        exit $behave_status
    fi

    echo "Todos os testes passaram com sucesso."
    exit 0
}

main "$@"