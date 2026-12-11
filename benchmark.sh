#!/usr/bin/env bash
# Codexion rubric test suite: Preliminaries + Easy + Less easy + Medium.
# Run from the project root: ./benchmark.sh
# Optional: RUNS=5 TIMEOUT_SECONDS=60 BIN=./codexion ./benchmark.sh
#
# Excludes the live FIFO -> LIFO recode step.

set -u

BIN="${BIN:-./codexion}"
RUNS="${RUNS:-3}"
TIMEOUT_SECONDS="${TIMEOUT_SECONDS:-60}"
STAMP="$(date +%Y%m%d_%H%M%S)"
OUT="reports/codexion_rubric_${STAMP}"
mkdir -p "$OUT"

PASS=0
FAIL=0
REVIEW=0

say() { printf '%s\n' "$*" | tee -a "$OUT/summary.txt"; }

count_event() {
    awk -v event="$1" 'NF >= 4 && $3=="is" && $4==event {n++} END {print n+0}' "$2"
}

count_burnouts() {
    awk 'NF >= 4 && $3=="burned" && $4=="out" {n++} END {print n+0}' "$1"
}

check_log_format() {
    awk '
      NF < 3 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ {
        printf "Linha %d fora do formato: %s\n", NR, $0; bad=1
      }
      END {exit bad}
    ' "$1"
}

check_acquisition_sequences() {
    awk '
      NF >= 4 && $3=="has" && $4=="taken" {
        takes[$2]++
      }
      NF >= 4 && $3=="is" && $4=="compiling" {
        if (takes[$2] < 2) {
          printf "Coder %s iniciou compilacao sem 2 aquisicoes visiveis (linha %d)\n", $2, NR
          bad=1
        }
        takes[$2]=0
      }
      END {exit bad}
    ' "$1"
}

check_burnout() {
    local log="$1" expected="$2" tolerance="$3"
    local n last ts delta
    n="$(count_burnouts "$log")"
    last="$(awk 'NF {line=$0} END {print line}' "$log")"
    ts="$(awk 'NF>=4 && $3=="burned" && $4=="out" {print $1; exit}' "$log")"
    [ "$n" -eq 1 ] || { echo "Esperado 1 burnout; encontrado $n"; return 1; }
    [[ "$last" == *" burned out" ]] || { echo "Burnout nao foi a ultima linha"; return 1; }
    [ -n "$ts" ] || { echo "Timestamp de burnout ausente"; return 1; }
    delta=$((ts - expected))
    [ "$delta" -ge "-$tolerance" ] && [ "$delta" -le "$tolerance" ] || {
      echo "Burnout em ${ts}ms; esperado ${expected}ms +/- ${tolerance}ms"; return 1;
    }
}

check_completion() {
    local log="$1" coders="$2" required="$3" id n
    [ "$(count_burnouts "$log")" -eq 0 ] || { echo "Burnout inesperado"; return 1; }
    for ((id=1; id<=coders; id++)); do
      n="$(awk -v id="$id" 'NF>=4 && $2==id && $3=="is" && $4=="compiling" {n++} END {print n+0}' "$log")"
      [ "$n" -ge "$required" ] || { echo "Coder $id compilou $n/$required"; return 1; }
    done
}

phase_report() {
    awk '
      NF>=4 && $3=="is" {
        id=$2; t=$1
        if ($4=="compiling") {
          if (phase[id]=="compile") print "Coder " id ": compilacao anterior sem debug/refactor visiveis"
          phase[id]="compile"; start[id]=t
        } else if ($4=="debugging") {
          if (phase[id]!="compile") print "Coder " id ": debugging fora da sequencia"
          else print "Coder " id ": compile->debug = " t-start[id] "ms"
          phase[id]="debug"; start[id]=t
        } else if ($4=="refactoring") {
          if (phase[id]!="debug") print "Coder " id ": refactoring fora da sequencia"
          else print "Coder " id ": debug->refactor = " t-start[id] "ms"
          phase[id]="refactor"; start[id]=t
        }
      }
    ' "$1"
}

run_case() {
    local label="$1" kind="$2" expected="$3" coders="$4" required="$5"
    shift 5
    local log="$OUT/${label}.log" status=0 result="FAIL" details=""
    printf '\n== %s ==\n' "$label"
    printf 'Comando:'; printf ' %q' "$@"; printf '\n'
    timeout "${TIMEOUT_SECONDS}s" "$@" >"$log" 2>&1 || status=$?

    if [ "$status" -eq 124 ]; then details="Timeout (${TIMEOUT_SECONDS}s)"
    elif [ "$status" -ne 0 ]; then details="Exit code $status"
    elif ! check_log_format "$log" >"$OUT/${label}_format.txt" 2>&1; then details="Formato de log invalido"
    elif ! check_acquisition_sequences "$log" >"$OUT/${label}_acquire.txt" 2>&1; then details="$(cat "$OUT/${label}_acquire.txt")"
    elif [ "$kind" = "burnout" ]; then
      if check_burnout "$log" "$expected" 10 >"$OUT/${label}_check.txt" 2>&1; then result="PASS"
      else details="$(cat "$OUT/${label}_check.txt")"; fi
    else
      if check_completion "$log" "$coders" "$required" >"$OUT/${label}_check.txt" 2>&1; then result="PASS"
      else details="$(cat "$OUT/${label}_check.txt")"; fi
    fi

    if [ "$result" = "PASS" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fi
    say "$result | $label | exit=$status | compile=$(count_event compiling "$log") | debug=$(count_event debugging "$log") | refactor=$(count_event refactoring "$log") | burnout=$(count_burnouts "$log")"
    [ -n "$details" ] && say "  Motivo: $details"
    phase_report "$log" >"$OUT/${label}_phases.txt"
}

say "CODEXION — TESTE DA REGUA (PRELIMINARES + EASY + LESS EASY + MEDIUM)"
say "Data: $(date)"
say "Binario: $BIN | repeticoes: $RUNS | timeout: ${TIMEOUT_SECONDS}s"
say "Relatorios: $OUT"

if [ ! -f Makefile ]; then say "ERRO: execute na raiz do projeto."; exit 2; fi
if ! make re >"$OUT/build.log" 2>&1; then
  cat "$OUT/build.log"; say "FAIL | make re"; exit 1
fi
[ -x "$BIN" ] || { say "ERRO: binario nao encontrado: $BIN"; exit 2; }
say "PASS | make re"

if command -v norminette >/dev/null 2>&1; then
  if norminette *.c *.h >"$OUT/norminette.log" 2>&1; then
    say "PASS | norminette"; PASS=$((PASS+1))
  else
    say "FAIL | norminette (ver norminette.log)"; FAIL=$((FAIL+1))
  fi
fi

say ""
say "== Validacao de argumentos obrigatorios =="
for args in \
  "0 2000 200 200 200 1 0 fifo" \
  "-5 2000 200 200 200 1 0 fifo" \
  "5 2000 200 200 200 0 0 fifo" \
  "5 2000 200 200 200 1 0 invalid" \
  "5 2000 200 200 200 1 0"; do
  # shellcheck disable=SC2086
  if timeout 3s "$BIN" $args >"$OUT/invalid_args_$(echo "$args" | tr ' ' '_').log" 2>&1; then
    say "FAIL | argumento invalido aceito: $args"; FAIL=$((FAIL+1))
  else
    say "PASS | argumento invalido rejeitado: $args"; PASS=$((PASS+1))
  fi
done

for ((r=1; r<=RUNS; r++)); do
  # EASY
  run_case "easy_single_burnout_${r}" burnout 800 1 0 "$BIN" 1 800 200 200 200 100 0 fifo
  run_case "easy_fifo_complete_${r}" complete 0 5 10 "$BIN" 5 2000 200 200 200 10 0 fifo
  run_case "easy_edf_complete_${r}" complete 0 5 7 "$BIN" 5 2000 200 200 200 7 0 edf

  # LESS EASY
  run_case "edge_burnout_500_${r}" burnout 500 5 0 "$BIN" 5 500 200 200 200 10 0 fifo

  # MEDIUM
  run_case "medium_cooldown400_fifo_${r}" complete 0 5 10 "$BIN" 5 3000 200 200 200 10 400 fifo
  run_case "medium_cooldown800_fifo_${r}" complete 0 5 10 "$BIN" 5 3000 200 200 200 10 800 fifo
  run_case "medium_cooldown800_edf_${r}" complete 0 5 10 "$BIN" 5 3000 200 200 200 10 800 edf
done

say ""
say "== Auditoria estatica de cooldown e exclusividade =="
if grep -rq 'cooldown_until' ./*.c ./**/*.c 2>/dev/null &&
   grep -rq 'held' ./*.c ./**/*.c 2>/dev/null; then
  say "REVIEW | Campos cooldown_until e held localizados no codigo."
  REVIEW=$((REVIEW+1))
else
  say "FAIL | Nao foi possivel localizar cooldown_until/held nos fontes."
  FAIL=$((FAIL+1))
fi

say ""
say "== Ferramentas de concorrencia e memoria =="
if command -v valgrind >/dev/null 2>&1; then
  if timeout "${TIMEOUT_SECONDS}s" valgrind --leak-check=full --show-leak-kinds=all --error-exitcode=1 "$BIN" 5 2000 200 200 200 2 0 fifo >"$OUT/valgrind.log" 2>&1; then
    say "PASS | Valgrind memoria"; PASS=$((PASS+1))
  else
    say "FAIL | Valgrind memoria (consultar $OUT/valgrind.log)"; FAIL=$((FAIL+1))
  fi
  for tool in helgrind drd; do
    if timeout "${TIMEOUT_SECONDS}s" valgrind --tool="$tool" --error-exitcode=1 "$BIN" 5 2000 200 200 200 2 0 fifo >"$OUT/${tool}.log" 2>&1; then
      say "PASS | $tool"; PASS=$((PASS+1))
    else
      say "FAIL | $tool (consultar $OUT/${tool}.log)"; FAIL=$((FAIL+1))
    fi
  done
else
  say "SKIP | Valgrind/Helgrind/DRD nao instalados"
fi

say ""
say "Resultado: PASS=$PASS FAIL=$FAIL REVIEW=$REVIEW"
say "Arquivos: $OUT"
[ "$FAIL" -eq 0 ]