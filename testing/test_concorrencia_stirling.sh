#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
  cat <<'EOF'
Uso:
  ./test_concorrencia_stirling.sh [BASE_URL] [USUARIOS] [RODADAS]

Exemplos:
  ./test_concorrencia_stirling.sh
  ./test_concorrencia_stirling.sh http://localhost:8080 5 3
  TEST_BASE_URL=http://192.168.0.10:8080 TEST_API_KEY=123456789 ./test_concorrencia_stirling.sh

Variáveis opcionais:
  TEST_BASE_URL          URL base do servidor (padrão: http://localhost:8080)
  TEST_API_KEY           API key, se a sua instância exigir (padrão: 123456789)
  CONCURRENCY_USERS      número de usuários virtuais
  CONCURRENCY_ROUNDS     quantas rodadas cada usuário executa
  CONCURRENCY_TIMEOUT    timeout por requisição curl em segundos (padrão: 180)
  ENABLE_OCR             1 para incluir OCR pesado, 0 para pular (padrão: 0)
EOF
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
  echo "Erro: build.gradle não encontrado a partir de $PWD" >&2
  exit 1
}

PROJECT_ROOT="$(find_root)"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

BASE_URL="${1:-${TEST_BASE_URL:-http://localhost:8080}}"
USERS="${2:-${CONCURRENCY_USERS:-5}}"
ROUNDS="${3:-${CONCURRENCY_ROUNDS:-3}}"
API_KEY="${TEST_API_KEY:-123456789}"
TIMEOUT="${CONCURRENCY_TIMEOUT:-180}"
ENABLE_OCR="${ENABLE_OCR:-0}"

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

TMP_ROOT="$(mktemp -d /tmp/stirling-concurrency.XXXXXX)"
WORK_DIR="$TMP_ROOT/work"
LOG_DIR="$TMP_ROOT/logs"
mkdir -p "$WORK_DIR" "$LOG_DIR"

cleanup() {
  rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

curl_common_args() {
  local method="$1"
  shift
  local args=(-sS --connect-timeout 10 --max-time "$TIMEOUT" -X "$method")
  if [[ -n "${API_KEY:-}" ]]; then
    args+=(-H "X-API-KEY: $API_KEY")
  fi
  printf '%s\0' "${args[@]}" "$@"
}

check_remote_health() {
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' -H "X-API-KEY: $API_KEY" "$BASE_URL/api/v1/info/status" || true)"
  if [[ "$code" -lt 200 || "$code" -ge 300 ]]; then
    echo -e "${RED}Servidor não respondeu saudável em $BASE_URL/api/v1/info/status (HTTP ${code:-000})${NC}" >&2
    exit 1
  fi
}

prepare_base_files() {
  cat > "$WORK_DIR/teste.html" <<'EOF'
<!doctype html>
<html lang="pt-br">
<head>
  <meta charset="utf-8">
  <title>Teste de Concorrência Stirling-PDF</title>
  <style>
    body { font-family: Arial, sans-serif; margin: 32px; }
    h1 { color: #1a4; }
    p { line-height: 1.4; }
  </style>
</head>
<body>
  <h1>Teste de concorrência</h1>
  <p>Este arquivo é usado para gerar PDFs durante o teste.</p>
  <p>O objetivo é simular múltiplos usuários enviando requisições ao mesmo tempo.</p>
  <p>Hora de geração local: __TIMESTAMP__</p>
</body>
</html>
EOF
  sed -i "s/__TIMESTAMP__/$(date '+%F %T')/" "$WORK_DIR/teste.html"

  cat > "$WORK_DIR/invalido.txt" <<'EOF'
Este não é um PDF válido.
EOF

  # Gera um PDF base que será reutilizado pelos usuários.
  local output="$WORK_DIR/base.pdf"
  local code
  code="$(
    curl -sS --connect-timeout 10 --max-time "$TIMEOUT" \
      -o "$output" \
      -w '%{http_code}' \
      -X POST "$BASE_URL/api/v1/convert/html/pdf" \
      -H "X-API-KEY: $API_KEY" \
      -F "fileInput=@$WORK_DIR/teste.html"
  )"
  if [[ "$code" != "200" || ! -s "$output" ]]; then
    echo -e "${RED}Falha ao gerar PDF base (HTTP $code).${NC}" >&2
    exit 1
  fi
}

perform_request() {
  local worker_id="$1"
  local round_id="$2"
  local name="$3"
  local method="$4"
  local url="$5"
  local expected="$6"
  local output_file="$7"
  shift 7
  local curl_args=("$@")

  local header_file="$LOG_DIR/w${worker_id}_r${round_id}_${name}.headers"
  local body_file="$output_file"
  local metrics_file="$LOG_DIR/w${worker_id}_metrics.csv"

  local start_ns end_ns elapsed_ms code
  start_ns="$(date +%s%3N)"
  set +e
  code="$(
    curl -sS --connect-timeout 10 --max-time "$TIMEOUT" \
      -D "$header_file" \
      -o "$body_file" \
      -w '%{http_code}' \
      -X "$method" "$url" \
      -H "X-API-KEY: $API_KEY" \
      "${curl_args[@]}"
  )"
  local curl_exit=$?
  set -e
  end_ns="$(date +%s%3N)"
  elapsed_ms=$((end_ns - start_ns))

  local result="PASS"
  if [[ $curl_exit -ne 0 ]]; then
    result="CURL_ERROR"
  elif [[ "$expected" == "2xx" ]]; then
    if [[ "$code" -lt 200 || "$code" -ge 300 ]]; then
      result="FAIL"
    fi
  elif [[ "$expected" == "4xx+" ]]; then
    if [[ "$code" -lt 400 ]]; then
      result="FAIL"
    fi
  elif [[ "$expected" != "$code" ]]; then
    result="FAIL"
  fi

  local size=0
  if [[ -f "$body_file" ]]; then
    size="$(wc -c < "$body_file" | tr -d ' ')"
  fi

  printf '%s,%s,%s,%s,%s,%s,%s\n' \
    "$worker_id" "$round_id" "$name" "$code" "$elapsed_ms" "$size" "$result" >> "$metrics_file"

  if [[ "$result" != "PASS" ]]; then
    {
      echo "---- FALHA ----"
      echo "worker=$worker_id rodada=$round_id etapa=$name"
      echo "url=$url"
      echo "http_code=$code curl_exit=$curl_exit elapsed_ms=$elapsed_ms"
      echo "body_preview:"
      head -c 800 "$body_file" 2>/dev/null || true
      echo
    } >> "$LOG_DIR/failures.log"
    return 1
  fi

  return 0
}

run_user_flow() {
  local worker_id="$1"
  local rounds="$2"
  local worker_dir="$WORK_DIR/user_$worker_id"
  mkdir -p "$worker_dir"

  local local_html="$worker_dir/teste_${worker_id}.html"
  cp "$WORK_DIR/teste.html" "$local_html"
  printf '\n<p>Usuário virtual %s</p>\n' "$worker_id" >> "$local_html"

  for round_id in $(seq 1 "$rounds"); do
    local round_dir="$worker_dir/round_$round_id"
    mkdir -p "$round_dir"

    # 1) Simula usuário abrindo a aplicação e checando status
    perform_request "$worker_id" "$round_id" "home" "GET" "$BASE_URL/" "2xx" "$round_dir/home.html"
    perform_request "$worker_id" "$round_id" "status" "GET" "$BASE_URL/api/v1/info/status" "2xx" "$round_dir/status.json"

    # 2) Gera um PDF próprio a partir de HTML
    perform_request "$worker_id" "$round_id" "html2pdf" "POST" "$BASE_URL/api/v1/convert/html/pdf" "2xx" "$round_dir/original.pdf" \
      -F "fileInput=@$local_html"

    # Se algo falhou e não gerou o PDF, usa o base.pdf para os demais passos
    local base_pdf="$round_dir/original.pdf"
    if [[ ! -s "$base_pdf" ]]; then
      base_pdf="$WORK_DIR/base.pdf"
    fi

    # 3) Compressão
    perform_request "$worker_id" "$round_id" "compress" "POST" "$BASE_URL/api/v1/misc/compress-pdf" "2xx" "$round_dir/compressed.pdf" \
      -F "fileInput=@$base_pdf" \
      -F "optimizeLevel=1"

    # 4) Merge
    perform_request "$worker_id" "$round_id" "merge" "POST" "$BASE_URL/api/v1/general/merge-pdfs" "2xx" "$round_dir/merged.pdf" \
      -F "fileInput=@$base_pdf" \
      -F "fileInput=@$WORK_DIR/base.pdf"

    # 5) PDF -> imagem
    perform_request "$worker_id" "$round_id" "pdf2img" "POST" "$BASE_URL/api/v1/convert/pdf/img" "2xx" "$round_dir/images.zip" \
      -F "fileInput=@$base_pdf;type=application/pdf" \
      -F "imageFormat=png" \
      -F "dpi=200"

    # 6) OCR opcional
    if [[ "$ENABLE_OCR" == "1" ]]; then
      perform_request "$worker_id" "$round_id" "ocr" "POST" "$BASE_URL/api/v1/misc/ocr-pdf" "2xx" "$round_dir/ocr.pdf" \
        -F "fileInput=@$base_pdf" \
        -F "languages=eng" \
        -F "ocrType=Normal" \
        -F "sidecar=false" \
        -F "deskew=true" \
        -F "clean=true" \
        -F "cleanFinal=true" \
        -F "removeImagesAfter=false" || true
    fi

    # 7) Resiliência: arquivo inválido deve dar erro e não derrubar o serviço
    perform_request "$worker_id" "$round_id" "invalid_file" "POST" "$BASE_URL/api/v1/misc/compress-pdf" "4xx+" "$round_dir/invalid.out" \
      -F "fileInput=@$WORK_DIR/invalido.txt" || true
  done
}

summarize_results() {
  local all_csv="$LOG_DIR/all_metrics.csv"
  cat "$LOG_DIR"/w*_metrics.csv 2>/dev/null > "$all_csv" || true

  if [[ ! -s "$all_csv" ]]; then
    echo -e "${RED}Nenhuma métrica foi coletada.${NC}"
    exit 1
  fi

  local total pass fail curl_error avg_ms p95_ms max_ms
  total="$(awk -F, 'END{print NR+0}' "$all_csv")"
  pass="$(awk -F, '$7=="PASS"{c++} END{print c+0}' "$all_csv")"
  fail="$(awk -F, '$7=="FAIL"{c++} END{print c+0}' "$all_csv")"
  curl_error="$(awk -F, '$7=="CURL_ERROR"{c++} END{print c+0}' "$all_csv")"
  avg_ms="$(awk -F, '{s+=$5} END{if(NR>0) printf "%.1f", s/NR; else print 0}' "$all_csv")"
  max_ms="$(awk -F, 'BEGIN{m=0} {if($5>m)m=$5} END{print m+0}' "$all_csv")"
  p95_ms="$(awk -F, '{print $5}' "$all_csv" | sort -n | awk '{
      a[NR]=$1
    }
    END{
      if (NR==0) { print 0; exit }
      idx=int((NR*95+99)/100)
      if (idx<1) idx=1
      if (idx>NR) idx=NR
      print a[idx]
    }')"

  echo
  echo -e "${BLUE}===== RESUMO DO TESTE DE CONCORRÊNCIA =====${NC}"
  echo "URL base:            $BASE_URL"
  echo "Usuários virtuais:   $USERS"
  echo "Rodadas por usuário: $ROUNDS"
  echo "OCR pesado:          $ENABLE_OCR"
  echo "Requisições totais:  $total"
  echo -e "PASS:                ${GREEN}$pass${NC}"
  echo -e "FAIL:                ${RED}$fail${NC}"
  echo -e "CURL_ERROR:          ${RED}$curl_error${NC}"
  echo "Tempo médio:         ${avg_ms} ms"
  echo "P95:                 ${p95_ms} ms"
  echo "Máximo:              ${max_ms} ms"
  echo

  echo "Top 10 endpoints mais lentos:"
  awk -F, '{print $5 " ms | worker=" $1 " rodada=" $2 " etapa=" $3 " http=" $4 " resultado=" $7}' "$all_csv" | sort -nr | head -10

  echo
  echo "Falhas por etapa:"
  awk -F, '$7!="PASS"{c[$3]++} END{for (k in c) print k ": " c[k]}' "$all_csv" | sort || true

  echo
  echo "Logs temporários: $TMP_ROOT"
  if [[ -s "$LOG_DIR/failures.log" ]]; then
    echo -e "${YELLOW}Há falhas detalhadas em: $LOG_DIR/failures.log${NC}"
  fi

  if [[ "$fail" -gt 0 || "$curl_error" -gt 0 ]]; then
    return 1
  fi
  return 0
}

main() {
  echo -e "${BLUE}Projeto:${NC} $PROJECT_ROOT"
  echo -e "${BLUE}Servidor:${NC} $BASE_URL"
  echo -e "${BLUE}Usuários:${NC} $USERS | ${BLUE}Rodadas:${NC} $ROUNDS | ${BLUE}OCR:${NC} $ENABLE_OCR"

  check_remote_health
  prepare_base_files

  local started_at
  started_at="$(date +%s)"

  echo -e "${YELLOW}Iniciando usuários virtuais em paralelo...${NC}"
  for worker_id in $(seq 1 "$USERS"); do
    run_user_flow "$worker_id" "$ROUNDS" &
  done

  local failed_jobs=0
  for _ in $(seq 1 "$USERS"); do
    if ! wait -n; then
      failed_jobs=$((failed_jobs + 1))
    fi
  done

  local ended_at elapsed
  ended_at="$(date +%s)"
  elapsed=$((ended_at - started_at))

  echo -e "${YELLOW}Execução paralela concluída em ${elapsed}s.${NC}"
  if [[ "$failed_jobs" -gt 0 ]]; then
    echo -e "${RED}$failed_jobs fluxo(s) de usuário encerraram com erro.${NC}"
  fi

  summarize_results
}

main "$@"
