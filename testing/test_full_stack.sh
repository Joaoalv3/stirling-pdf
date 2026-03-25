#!/usr/bin/env bash
set -Eeuo pipefail

# Teste completo do Stirling-PDF:
# - conectividade/saúde
# - estabilidade básica (health repeated + latência)
# - segurança/acesso
# - smoke tests + regressão profunda (usa test_remote.sh se existir)
# - concorrência/carga
# - OCR extra (opcional)
#
# Uso:
#   ./testing/test_full_stack.sh [BASE_URL]
#
# Exemplos:
#   ./testing/test_full_stack.sh
#   ./testing/test_full_stack.sh http://192.168.2.197:8080
#   TEST_BASE_URL=http://192.168.2.197:8080 ./testing/test_full_stack.sh
#
# Variáveis úteis:
#   TEST_BASE_URL                URL base do servidor (padrão: http://localhost:8080)
#   TEST_API_KEY                 API key (padrão: 123456789)
#   STABILITY_REQUESTS           Qtde de health checks (padrão: 30)
#   STABILITY_INTERVAL_SECONDS   Intervalo entre checks (padrão: 2)
#   CONCURRENCY_USERS            Usuários virtuais do teste concorrente (padrão: 5)
#   CONCURRENCY_ROUNDS           Rodadas do teste concorrente (padrão: 3)
#   ENABLE_HEAVY_OCR             1 para rodar OCR pesado no teste concorrente (padrão: 0)
#   RUN_REMOTE_SUITE             1 para rodar test_remote.sh completo (padrão: 1)
#   RUN_CUCUMBER_ONLY            1 para rodar somente behave dentro de testing/cucumber (padrão: 0)
#   RUN_OCR_EXTRA                1 para rodar verificações extras de OCR (padrão: 1)

ROOT_DIR=""
if [[ -f "build.gradle" ]]; then
  ROOT_DIR="$PWD"
else
  dir="$PWD"
  while [[ "$dir" != "/" ]]; do
    if [[ -f "$dir/build.gradle" ]]; then
      ROOT_DIR="$dir"
      break
    fi
    dir="$(dirname "$dir")"
  done
fi

if [[ -z "$ROOT_DIR" ]]; then
  echo "Erro: build.gradle não encontrado a partir de $PWD" >&2
  exit 1
fi

BASE_URL="${1:-${TEST_BASE_URL:-http://localhost:8080}}"
API_KEY="${TEST_API_KEY:-123456789}"
STABILITY_REQUESTS="${STABILITY_REQUESTS:-30}"
STABILITY_INTERVAL_SECONDS="${STABILITY_INTERVAL_SECONDS:-2}"
CONCURRENCY_USERS="${CONCURRENCY_USERS:-5}"
CONCURRENCY_ROUNDS="${CONCURRENCY_ROUNDS:-3}"
ENABLE_HEAVY_OCR="${ENABLE_HEAVY_OCR:-0}"
RUN_REMOTE_SUITE="${RUN_REMOTE_SUITE:-1}"
RUN_CUCUMBER_ONLY="${RUN_CUCUMBER_ONLY:-0}"
RUN_OCR_EXTRA="${RUN_OCR_EXTRA:-1}"

REPORT_DIR="${ROOT_DIR}/testing/reports/full_stack_$(date +%Y%m%d_%H%M%S)"
mkdir -p "$REPORT_DIR"

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m'

TOTAL_PHASES=0
PASSED_PHASES=0
FAILED_PHASES=0

phase_ok() {
  local name="$1"
  PASSED_PHASES=$((PASSED_PHASES + 1))
  TOTAL_PHASES=$((TOTAL_PHASES + 1))
  echo -e "${GREEN}[OK]${NC} ${name}"
}

phase_fail() {
  local name="$1"
  FAILED_PHASES=$((FAILED_PHASES + 1))
  TOTAL_PHASES=$((TOTAL_PHASES + 1))
  echo -e "${RED}[FAIL]${NC} ${name}"
}

run_phase() {
  local name="$1"
  shift
  local logfile="$REPORT_DIR/${name// /_}.log"

  echo -e "\n${BLUE}==> ${name}${NC}"
  set +e
  "$@" >"$logfile" 2>&1
  local status=$?
  set -e

  if [[ $status -eq 0 ]]; then
    phase_ok "$name"
  else
    phase_fail "$name"
    echo -e "${YELLOW}Trecho final do log (${logfile}):${NC}"
    tail -n 40 "$logfile" || true
  fi
  return $status
}

health_check() {
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' -H "X-API-KEY: $API_KEY" "${BASE_URL}/api/v1/info/status" || true)"
  [[ "$code" =~ ^2[0-9][0-9]$ ]]
}

phase_health_bootstrap() {
  if ! health_check; then
    echo "Servidor não respondeu 2xx em ${BASE_URL}/api/v1/info/status"
    return 1
  fi
  echo "Servidor respondeu corretamente ao health check."
}

phase_stability_loop() {
  local ok=0
  local fail=0
  local total_ms=0
  local max_ms=0
  local csv="${REPORT_DIR}/stability.csv"

  echo "iter,status,http_code,time_ms" > "$csv"

  for i in $(seq 1 "$STABILITY_REQUESTS"); do
    local tmp="${REPORT_DIR}/health_${i}.out"
    local res elapsed code
    res="$(curl -s -o "$tmp" -w '%{http_code};%{time_total}' -H "X-API-KEY: $API_KEY" "${BASE_URL}/api/v1/info/status" || true)"
    code="${res%%;*}"
    elapsed="${res#*;}"
    local ms
    ms="$(python3 - <<PY
t = float("${elapsed:-0}")
print(int(round(t * 1000)))
PY
)"
    total_ms=$((total_ms + ms))
    if [[ "$ms" -gt "$max_ms" ]]; then
      max_ms="$ms"
    fi

    if [[ "$code" =~ ^2[0-9][0-9]$ ]]; then
      ok=$((ok + 1))
      echo "${i},OK,${code},${ms}" >> "$csv"
    else
      fail=$((fail + 1))
      echo "${i},FAIL,${code:-000},${ms}" >> "$csv"
    fi
    sleep "$STABILITY_INTERVAL_SECONDS"
  done

  local avg=0
  if [[ "$STABILITY_REQUESTS" -gt 0 ]]; then
    avg=$((total_ms / STABILITY_REQUESTS))
  fi

  echo "Health checks OK: ${ok}/${STABILITY_REQUESTS}"
  echo "Health checks FAIL: ${fail}/${STABILITY_REQUESTS}"
  echo "Latência média: ${avg} ms"
  echo "Latência máxima: ${max_ms} ms"

  [[ "$fail" -eq 0 ]]
}

phase_access() {
  if [[ -f "${ROOT_DIR}/testing/test-acesso.js" ]]; then
    (cd "${ROOT_DIR}/testing" && node test-acesso.js)
  else
    echo "Arquivo testing/test-acesso.js não encontrado."
    return 1
  fi
}

phase_remote_suite() {
  if [[ -f "${ROOT_DIR}/testing/test_remote.sh" ]]; then
    (cd "${ROOT_DIR}/testing" && TEST_BASE_URL="${BASE_URL}" TEST_API_KEY="${API_KEY}" bash ./test_remote.sh "${BASE_URL}")
  else
    echo "Arquivo testing/test_remote.sh não encontrado."
    return 1
  fi
}

phase_cucumber_only() {
  if [[ -d "${ROOT_DIR}/testing/cucumber" ]]; then
    (
      cd "${ROOT_DIR}/testing/cucumber"
      export TEST_BASE_URL="${BASE_URL}"
      export TEST_API_KEY="${API_KEY}"
      behave
    )
  else
    echo "Pasta testing/cucumber não encontrada."
    return 1
  fi
}

phase_concurrency() {
  if [[ -f "${ROOT_DIR}/testing/test_concorrencia_stirling.sh" ]]; then
    (
      cd "${ROOT_DIR}/testing"
      TEST_BASE_URL="${BASE_URL}" \
      TEST_API_KEY="${API_KEY}" \
      CONCURRENCY_USERS="${CONCURRENCY_USERS}" \
      CONCURRENCY_ROUNDS="${CONCURRENCY_ROUNDS}" \
      ENABLE_OCR="${ENABLE_HEAVY_OCR}" \
      bash ./test_concorrencia_stirling.sh "${BASE_URL}" "${CONCURRENCY_USERS}" "${CONCURRENCY_ROUNDS}"
    )
  else
    echo "Arquivo testing/test_concorrencia_stirling.sh não encontrado."
    return 1
  fi
}

phase_ocr_extra() {
  local workdir="${REPORT_DIR}/ocr_extra"
  mkdir -p "$workdir"

  cat > "${workdir}/ocr_texto.html" <<'EOF'
<!doctype html>
<html>
<head><meta charset="utf-8"><title>OCR</title></head>
<body>
  <h1>Teste OCR</h1>
  <p>Texto com acentuação: João, ação, informação.</p>
  <p>English line: The quick brown fox jumps over the lazy dog.</p>
</body>
</html>
EOF

  # Gera PDF base
  local html_pdf_code
  html_pdf_code="$(curl -s -o "${workdir}/base.pdf" -w '%{http_code}' -X POST "${BASE_URL}/api/v1/convert/html/pdf" \
    -H "X-API-KEY: ${API_KEY}" \
    -F "fileInput=@${workdir}/ocr_texto.html")"

  if [[ "$html_pdf_code" != "200" || ! -s "${workdir}/base.pdf" ]]; then
    echo "Falha ao gerar PDF base para OCR extra (HTTP ${html_pdf_code})"
    return 1
  fi

  # OCR em PDF com texto - aqui aceitamos 200 OU falha conhecida por texto pré-existente.
  local ocr_code
  ocr_code="$(curl -s -o "${workdir}/ocr_text_pdf.out" -w '%{http_code}' -X POST "${BASE_URL}/api/v1/misc/ocr-pdf" \
    -H "X-API-KEY: ${API_KEY}" \
    -F "fileInput=@${workdir}/base.pdf" \
    -F "languages=eng" \
    -F "ocrType=Normal" \
    -F "sidecar=false" \
    -F "deskew=true" \
    -F "clean=true" \
    -F "cleanFinal=true" \
    -F "removeImagesAfter=false")"

  if [[ "$ocr_code" == "200" ]]; then
    echo "OCR em PDF com texto: OK"
  else
    echo "OCR em PDF com texto retornou HTTP ${ocr_code} (isso pode indicar o caso conhecido de texto pré-existente)."
  fi

  # OCR em imagem só é executado se imagem tiver DPI; criamos PNG com ImageMagick se disponível.
  if command -v magick >/dev/null 2>&1; then
    magick -background white -fill black -font DejaVu-Sans -size 1400x500 \
      -units PixelsPerInch -density 300 \
      caption:"Teste OCR em PNG 300 DPI\nJoão 123 ABC" \
      "${workdir}/ocr_300dpi.png"

    local img_code
    img_code="$(curl -s -o "${workdir}/ocr_image.out" -w '%{http_code}' -X POST "${BASE_URL}/api/v1/misc/ocr-pdf" \
      -H "X-API-KEY: ${API_KEY}" \
      -F "fileInput=@${workdir}/ocr_300dpi.png" \
      -F "languages=por" \
      -F "ocrType=Force" \
      -F "sidecar=false" \
      -F "deskew=true" \
      -F "clean=true" \
      -F "cleanFinal=true" \
      -F "removeImagesAfter=false")"

    if [[ "$img_code" != "200" ]]; then
      echo "OCR em PNG 300 DPI falhou com HTTP ${img_code}"
      return 1
    fi
    echo "OCR em imagem 300 DPI: OK"
  else
    echo "ImageMagick não disponível localmente; pulando OCR extra em imagem."
  fi
}

phase_summary() {
  echo
  echo "========================================"
  echo "Resumo final"
  echo "URL: ${BASE_URL}"
  echo "Relatórios: ${REPORT_DIR}"
  echo "Fases totais: ${TOTAL_PHASES}"
  echo "Fases OK: ${PASSED_PHASES}"
  echo "Fases FAIL: ${FAILED_PHASES}"
  echo "========================================"

  if [[ "$FAILED_PHASES" -gt 0 ]]; then
    return 1
  fi
  return 0
}

echo -e "${BLUE}Projeto:${NC} ${ROOT_DIR}"
echo -e "${BLUE}Servidor:${NC} ${BASE_URL}"
echo -e "${BLUE}Relatórios:${NC} ${REPORT_DIR}"

run_phase "01_health_bootstrap" phase_health_bootstrap || true
run_phase "02_stability_loop" phase_stability_loop || true
run_phase "03_access_control" phase_access || true

if [[ "$RUN_CUCUMBER_ONLY" == "1" ]]; then
  run_phase "04_cucumber_only" phase_cucumber_only || true
else
  if [[ "$RUN_REMOTE_SUITE" == "1" ]]; then
    run_phase "04_remote_suite_smoke_plus_behave" phase_remote_suite || true
  else
    run_phase "04_cucumber_only" phase_cucumber_only || true
  fi
fi

run_phase "05_concurrency" phase_concurrency || true

if [[ "$RUN_OCR_EXTRA" == "1" ]]; then
  run_phase "06_ocr_extra" phase_ocr_extra || true
fi

phase_summary
