#!/bin/sh

set -eu

tla_version=1.7.4
tla_sha256=936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88
tla_url="https://github.com/tlaplus/tlaplus/releases/download/v${tla_version}/tla2tools.jar"
alloy_version=6.2.0
alloy_sha256=6b8c1cb5bc93bedfc7c61435c4e1ab6e688a242dc702a394628d9a9801edb78d
alloy_url="https://github.com/AlloyTools/org.alloytools.alloy/releases/download/v${alloy_version}/org.alloytools.alloy.dist.jar"
lean_allowed_axioms="propext Classical.choice Quot.sound"
elan_install_command="curl https://elan.lean-lang.org/elan-init.sh -sSf | sh"

usage() {
  printf 'usage: sh formal/verify.sh [name-filter]\n' >&2
}

filter=
case "$#" in
  0) ;;
  1)
    case "$1" in
      -h | --help)
        usage
        exit 0
        ;;
    esac
    filter=$1
    ;;
  *)
    usage
    exit 2
    ;;
esac

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
project_root=$(CDPATH= cd -- "${script_dir}/.." && pwd -P)
manifest_file="${script_dir}/checks"
manifest_label="${script_dir#"${project_root}"/}/checks"
tools_dir=${FORMAL_TOOLS_DIR:-"${XDG_CACHE_HOME:-${HOME:?HOME is not set}/.cache}/formal-verification"}
tla_jar="${tools_dir}/tla2tools-${tla_version}.jar"
alloy_jar="${tools_dir}/alloy-${alloy_version}.jar"

cd "${project_root}"

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/formal-verification.XXXXXX")
trap 'rm -rf "${work_dir:?}"' EXIT
trap 'exit 130' INT
trap 'exit 143' HUP TERM

detail="${work_dir}/detail"
entries="${work_dir}/entries"
selected="${work_dir}/selected"
: >"${entries}"

manifest_errors=0
line_number=0

manifest_error() {
  printf '%s:%s: %s\n' "${manifest_label}" "${line_number}" "$1" >&2
  manifest_errors=$((manifest_errors + 1))
}

if [ ! -f "${manifest_file}" ]; then
  printf '%s: manifest not found\n' "${manifest_label}" >&2
  exit 2
fi

set -f
while IFS= read -r manifest_line || [ -n "${manifest_line}" ]; do
  line_number=$((line_number + 1))
  set -- ${manifest_line}
  if [ "$#" -eq 0 ]; then
    continue
  fi
  if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
    manifest_error 'expected <tool> <path> <expect> [config]'
    continue
  fi
  entry_tool=$1
  entry_path=$2
  entry_expect=$3
  entry_config=${4:-}
  case "${entry_tool}" in
    tla | alloy | lean) ;;
    *)
      manifest_error "unknown tool: ${entry_tool} (use tla, alloy, or lean)"
      continue
      ;;
  esac
  case "${entry_expect}" in
    pass | violation) ;;
    *)
      manifest_error 'expect must be pass or violation'
      continue
      ;;
  esac
  if [ -n "${entry_config}" ] && [ "${entry_tool}" != tla ]; then
    manifest_error 'only tla checks take a config'
    continue
  fi
  case "${entry_tool}" in
    tla)
      case "${entry_path}" in
        *.tla) ;;
        *)
          manifest_error "tla path must end in .tla: ${entry_path}"
          continue
          ;;
      esac
      if [ ! -f "${entry_path}" ]; then
        manifest_error "file not found: ${entry_path}"
        continue
      fi
      if [ -z "${entry_config}" ]; then
        entry_config="${entry_path%.tla}.cfg"
        if [ ! -f "${entry_config}" ]; then
          manifest_error "file not found: ${entry_config}"
          continue
        fi
      elif [ ! -f "${entry_config}" ]; then
        manifest_error "config not found: ${entry_config}"
        continue
      fi
      ;;
    alloy)
      if [ ! -f "${entry_path}" ]; then
        manifest_error "file not found: ${entry_path}"
        continue
      fi
      entry_config=-
      ;;
    lean)
      if [ ! -f "${entry_path}/lakefile.toml" ] && [ ! -f "${entry_path}/lakefile.lean" ]; then
        manifest_error "not a Lake project (no lakefile.toml or lakefile.lean): ${entry_path}"
        continue
      fi
      entry_config=-
      ;;
  esac
  printf '%s %s %s %s\n' "${entry_tool}" "${entry_path}" "${entry_expect}" "${entry_config}" >>"${entries}"
done <"${manifest_file}"
set +f

if [ "${manifest_errors}" -gt 0 ]; then
  exit 2
fi

if [ ! -s "${entries}" ]; then
  printf '%s: no checks in the manifest\n' "${manifest_label}" >&2
  exit 2
fi

awk -v filter="${filter}" 'filter == "" || index($2, filter) > 0' "${entries}" >"${selected}"

if [ ! -s "${selected}" ]; then
  printf 'no checks match: %s\n' "${filter}" >&2
  exit 2
fi

note() {
  printf '%s\n' "$*" >>"${detail}"
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d ' ' -f 1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d ' ' -f 1
  else
    return 1
  fi
}

java_checked=
java_problem=

require_java() {
  if [ -z "${java_checked}" ]; then
    java_checked=1
    java_version_log="${work_dir}/java-version"
    if ! command -v java >/dev/null 2>&1 || ! java -version >"${java_version_log}" 2>&1 </dev/null; then
      java_problem='java not found on PATH or not runnable; java 17 or newer is required (Temurin 21 recommended)'
    else
      java_full_version=$(sed -n '1s/^[^"]*"\([^"]*\)".*/\1/p' "${java_version_log}")
      java_major=${java_full_version%%.*}
      if [ "${java_major}" = 1 ]; then
        java_rest=${java_full_version#*.}
        java_major=${java_rest%%.*}
      fi
      java_major=${java_major%%[!0-9]*}
      if [ -z "${java_major}" ]; then
        java_problem='could not read the java version; java 17 or newer is required'
      elif [ "${java_major}" -lt 17 ]; then
        java_problem="java ${java_major} is too old; java 17 or newer is required"
      fi
    fi
  fi
  if [ -n "${java_problem}" ]; then
    note "${java_problem}"
    return 1
  fi
}

ensure_jar() {
  jar_path=$1
  jar_url=$2
  jar_sha256=$3
  if [ -f "${jar_path}" ]; then
    if ! jar_actual=$(sha256_of "${jar_path}"); then
      note 'no sha256sum or shasum found to verify the cached jar'
      return 1
    fi
    if [ "${jar_actual}" = "${jar_sha256}" ]; then
      return 0
    fi
    note "cached ${jar_path} does not match the pinned SHA-256 (got ${jar_actual}); deleting it and downloading again"
    if ! rm -f "${jar_path}"; then
      note "could not delete ${jar_path}"
      return 1
    fi
  fi
  mkdir -p "${tools_dir}"
  jar_part=$(mktemp "${tools_dir}/.download.XXXXXX")
  if ! curl -fsSL --retry 3 -o "${jar_part}" "${jar_url}" 2>"${work_dir}/curl.err" </dev/null; then
    rm -f "${jar_part}"
    note "download failed: ${jar_url}"
    tail -n 5 "${work_dir}/curl.err" >>"${detail}"
    return 1
  fi
  jar_actual=$(sha256_of "${jar_part}" || true)
  if [ "${jar_actual}" != "${jar_sha256}" ]; then
    rm -f "${jar_part}"
    note "checksum mismatch for ${jar_url}"
    note "expected ${jar_sha256}"
    note "got      ${jar_actual:-nothing (no sha256sum or shasum found)}"
    return 1
  fi
  chmod 644 "${jar_part}"
  if ! mv -f "${jar_part}" "${jar_path}"; then
    rm -f "${jar_part}"
    note "could not install ${jar_path}"
    return 1
  fi
}

check_tla() {
  spec=$1
  expect=$2
  config=$3
  if ! require_java || ! ensure_jar "${tla_jar}" "${tla_url}" "${tla_sha256}"; then
    status=ERROR
    return 0
  fi
  sany_log="${work_dir}/sany.log"
  sany_status=0
  java -cp "${tla_jar}" tla2sany.SANY "${spec}" >"${sany_log}" 2>&1 </dev/null || sany_status=$?
  if [ "${sany_status}" -ne 0 ] ||
    grep -Eq '^\*\*\* Errors:|^\*\*\*Parse Error\*\*\*|Fatal errors while parsing|Abort messages' "${sany_log}"; then
    status=ERROR
    note "SANY rejected ${spec} (exit ${sany_status})"
    grep -Ev '^(Parsing file|Semantic processing|\*+ SANY2 Version)' "${sany_log}" | head -n 40 >>"${detail}" || true
    return 0
  fi
  meta_dir=$(mktemp -d "${work_dir}/meta.XXXXXX")
  tlc_log="${work_dir}/tlc.log"
  tlc_status=0
  java -XX:+UseParallelGC -cp "${tla_jar}" tlc2.TLC -workers auto -cleanup -metadir "${meta_dir}" \
    -config "${config}" "${spec}" >"${tlc_log}" 2>&1 </dev/null || tlc_status=$?
  tlc_want=
  tlc_outcome=violation
  case "${tlc_status}" in
    0) tlc_outcome=clean ;;
    10) tlc_want=assumption ;;
    11) tlc_want=deadlock ;;
    12) tlc_want=safety ;;
    13) tlc_want=liveness ;;
    14) tlc_want=assert ;;
    *) tlc_outcome=error ;;
  esac
  if [ "${tlc_outcome}" = error ]; then
    status=ERROR
    note "TLC exited with ${tlc_status}, which is not a property violation (10 assumption, 11 deadlock, 12 invariant, 13 temporal or action property, 14 assert)"
    sed -n '/^Error:/,$p' "${tlc_log}" | head -n 40 >>"${detail}" || true
    return 0
  fi
  if [ "${tlc_outcome}" = violation ]; then
    tlc_message=$(awk -v want="${tlc_want}" '
      /^Error: / {
        message = substr($0, 8)
        if (message ~ /^Invariant .* is violated( by the initial state:|\.)$/) kind = "safety"
        else if (message ~ /^Action property .* is violated\.$/) kind = "liveness"
        else if (message ~ /^Property .* is violated by the initial state:$/) kind = "liveness"
        else if (message == "Temporal properties were violated.") kind = "liveness"
        else if (message == "The first argument of Assert evaluated to FALSE; the second argument was:") kind = "assert"
        else if (message ~ /^Assumption .* is false\.$/) kind = "assumption"
        else if (message == "Deadlock reached.") kind = "deadlock"
        else if (message == "The behavior up to this point is:") kind = "context"
        else if (message == "The following behavior constitutes a counter-example:") kind = "context"
        else if (message == "The error occurred when TLC was evaluating the nested") kind = "context"
        else { other = 1; next }
        if (kind == want) { matched = 1 }
      }
      END { print (other ? "other" : (matched ? "match" : "none")) }
    ' "${tlc_log}")
    if [ "${tlc_message}" != match ]; then
      status=ERROR
      if [ "${tlc_message}" = other ]; then
        note "TLC exited with ${tlc_status} but printed an error that is not a property violation (an evaluation error), so it cannot count as one"
      else
        note "TLC exited with ${tlc_status} but printed no ${tlc_want} violation message, so it cannot count as one"
      fi
      sed -n '/^Error:/,$p' "${tlc_log}" | head -n 40 >>"${detail}" || true
      return 0
    fi
  fi
  if [ "${tlc_outcome}" = clean ]; then
    if [ "${expect}" = pass ]; then
      status=PASS
    else
      status=FAIL
      note 'TLC found no violation (exit 0) but the check expects one'
    fi
    return 0
  fi
  if [ "${expect}" = pass ]; then
    status=FAIL
    note "TLC reported a violation (exit ${tlc_status})"
    if [ "${tlc_want}" = deadlock ]; then
      note 'if the model terminates by design, add CHECK_DEADLOCK FALSE to the config'
    fi
    sed -n '/^Error:/,$p' "${tlc_log}" | head -n 40 >>"${detail}" || true
    return 0
  fi
  case "${tlc_want}" in
    safety | liveness | assert)
      status=PASS
      ;;
    assumption)
      status=FAIL
      note 'TLC exited with 10: an assumption failure is not the expected property violation; fix the ASSUME or the constants so the model is checked'
      sed -n '/^Error:/,$p' "${tlc_log}" | head -n 40 >>"${detail}" || true
      ;;
    deadlock)
      status=FAIL
      note 'TLC exited with 11: a deadlock is not the expected property violation, so the goal was never reached; if the model terminates by design, add CHECK_DEADLOCK FALSE to this config so TLC checks the goal invariant instead of stopping at the end'
      sed -n '/^Error:/,$p' "${tlc_log}" | head -n 40 >>"${detail}" || true
      ;;
  esac
}

check_alloy() {
  model=$1
  expect=$2
  expects_file="${work_dir}/alloy-expects"
  awk '
    function strip(line,    n, i, j, c, two, out) {
      n = length(line)
      out = ""
      i = 1
      while (i <= n) {
        two = substr(line, i, 2)
        if (inblock) {
          if (two == "*/") { inblock = 0; i += 2; out = out " " } else { i++ }
          continue
        }
        c = substr(line, i, 1)
        if (c == "\"") {
          j = i + 1
          while (j <= n && substr(line, j, 1) != "\"") { j += (substr(line, j, 1) == "\\") ? 2 : 1 }
          out = out "\"\""
          i = j + 1
          continue
        }
        if (two == "/*") { inblock = 1; i += 2; out = out " "; continue }
        if (two == "//" || two == "--") { break }
        out = out substr(line, i, 1)
        i++
      }
      return out
    }
    function emit(text,    value) {
      sub(/^[[:space:]]+/, "", text)
      sub(/[[:space:]]+$/, "", text)
      kind = (text ~ /^run/) ? "run" : "check"
      if (match(text, /(^|[^A-Za-z0-9_])expect[[:space:]]+[0-9]+/)) {
        value = substr(text, RSTART, RLENGTH)
        sub(/.*expect[[:space:]]+/, "", value)
        print value "\t" kind "\t" text
      } else {
        print "missing\t" kind "\t" text
      }
    }
    {
      code = strip($0)
      gsub(/\t/, " ", code)
      count = 0
      rest = code
      offset = 0
      while (match(rest, /[A-Za-z0-9_]+/)) {
        word = substr(rest, RSTART, RLENGTH)
        if (word == "run" || word == "check") { count++; starts[count] = offset + RSTART }
        offset += RSTART + RLENGTH - 1
        rest = substr(rest, RSTART + RLENGTH)
      }
      for (k = 1; k <= count; k++) {
        stop = (k < count) ? starts[k + 1] - 1 : length(code)
        emit(substr(code, starts[k], stop - starts[k] + 1))
      }
    }
  ' "${model}" >"${expects_file}"
  if [ ! -s "${expects_file}" ]; then
    status=FAIL
    note "no run or check commands found in ${model}"
    return 0
  fi
  alloy_problem=0
  while IFS="$(printf '\t')" read -r expect_value command_kind command_text <&3; do
    case "${expect_value}" in
      0 | 1)
        if [ "${command_kind}" = check ] && [ "${expect_value}" != 0 ]; then
          note "check must expect 0, not ${expect_value}: ${command_text}"
          alloy_problem=1
        elif [ "${command_kind}" = run ] && [ "${expect_value}" != 1 ]; then
          note "run must expect 1, not ${expect_value}: ${command_text}"
          alloy_problem=1
        fi
        ;;
      missing)
        note "command without expect: ${command_text}"
        alloy_problem=1
        ;;
      *)
        note "expect must be 0 or 1: ${command_text}"
        alloy_problem=1
        ;;
    esac
  done 3<"${expects_file}"
  if [ "${alloy_problem}" -ne 0 ]; then
    status=FAIL
    note 'put expect 0 on every check and expect 1 on every run, on the same line as the command'
    return 0
  fi
  if ! require_java || ! ensure_jar "${alloy_jar}" "${alloy_url}" "${alloy_sha256}"; then
    status=ERROR
    return 0
  fi
  alloy_log="${work_dir}/alloy.log"
  alloy_status=0
  java -jar "${alloy_jar}" exec -f -o "${work_dir}/alloy-out" "${model}" >"${alloy_log}" 2>&1 </dev/null || alloy_status=$?
  alloy_clean_log="${work_dir}/alloy-clean.log"
  grep -Ev '^[[:space:]]+at |^\[main\] ERROR alloy' "${alloy_log}" >"${alloy_clean_log}" || true
  if grep -Eq 'could not be solved|failed to save receipt|Exception in thread' "${alloy_clean_log}"; then
    status=ERROR
    note "alloy reported a solver or receipt error (exit ${alloy_status}), which no expectation can excuse"
    grep -E 'could not be solved|failed to save receipt|Exception in thread' "${alloy_clean_log}" | head -n 5 >>"${detail}" || true
    return 0
  fi
  results_file="${work_dir}/alloy-results"
  awk '
    $1 ~ /^[0-9]+\.$/ && ($2 == "run" || $2 == "check") {
      verdict = "ERR"
      printed = "-"
      if (index($0, "!") == 0) {
        last = $NF
        if (last ~ /^expects=[0-9]+$/) { printed = substr(last, 9); last = $(NF - 1) }
        if (last == "SAT" || last == "UNSAT") { verdict = last }
      }
      print verdict "\t" $3 "\t" $2 "\t" printed
    }
  ' "${alloy_clean_log}" >"${results_file}"
  alloy_verdict=$(awk -F '\t' '
    BEGIN { n = 0; m = 0 }
    FNR == NR { want[FNR] = $1; wantkind[FNR] = $2; text[FNR] = $3; n = FNR; next }
    { got[FNR] = $1; name[FNR] = $2; gotkind[FNR] = $3; printed[FNR] = $4; m = FNR }
    END {
      for (i = 1; i <= m; i++) {
        if (got[i] != "SAT" && got[i] != "UNSAT") { print "ERR " name[i]; exit }
      }
      if (n != m) { print "COUNT " m " " n; exit }
      for (i = 1; i <= n; i++) {
        if (gotkind[i] != wantkind[i]) { print "KIND " i " " gotkind[i] " " name[i] " " wantkind[i]; exit }
      }
      for (i = 1; i <= n; i++) {
        if (printed[i] != "-" && printed[i] != want[i]) { print "EXPECTS " printed[i] " " name[i] " " want[i]; exit }
      }
      for (i = 1; i <= n; i++) {
        if ((want[i] == 1 && got[i] != "SAT") || (want[i] == 0 && got[i] != "UNSAT")) {
          print "MISS " text[i]
        }
      }
    }
  ' "${expects_file}" "${results_file}")
  case "${alloy_verdict}" in
    ERR*)
      status=ERROR
      note "alloy gave command ${alloy_verdict#ERR } no SAT or UNSAT result (exit ${alloy_status})"
      head -n 40 "${alloy_clean_log}" >>"${detail}"
      return 0
      ;;
    COUNT*)
      status=ERROR
      alloy_counts=${alloy_verdict#COUNT }
      note "alloy reported ${alloy_counts%% *} results for ${alloy_counts##* } commands in the file (exit ${alloy_status})"
      head -n 40 "${alloy_clean_log}" >>"${detail}"
      return 0
      ;;
    KIND*)
      status=ERROR
      set -- ${alloy_verdict#KIND }
      note "alloy result $1 is a $2 (${3}) but command $1 in the file is a $4: the results do not line up with the commands in the file (exit ${alloy_status})"
      head -n 40 "${alloy_clean_log}" >>"${detail}"
      return 0
      ;;
    EXPECTS*)
      status=ERROR
      set -- ${alloy_verdict#EXPECTS }
      note "alloy printed expects=$1 for ${2} but the file says expect $3, so the expectation was not read the way alloy read it (exit ${alloy_status})"
      head -n 40 "${alloy_clean_log}" >>"${detail}"
      return 0
      ;;
  esac
  alloy_misses=0
  if [ -n "${alloy_verdict}" ]; then
    alloy_misses=$(printf '%s\n' "${alloy_verdict}" | wc -l | tr -d ' ')
  fi
  if { [ "${alloy_misses}" -gt 0 ] && [ "${alloy_status}" -eq 0 ]; } ||
    { [ "${alloy_misses}" -eq 0 ] && [ "${alloy_status}" -ne 0 ]; }; then
    status=ERROR
    note "alloy exit status ${alloy_status} disagrees with its reported results (${alloy_misses} contradicted commands)"
    head -n 40 "${alloy_clean_log}" >>"${detail}"
    return 0
  fi
  if [ "${expect}" = pass ] && [ "${alloy_misses}" -eq 0 ]; then
    status=PASS
  elif [ "${expect}" = violation ] && [ "${alloy_misses}" -gt 0 ]; then
    status=PASS
  elif [ "${expect}" = pass ]; then
    status=FAIL
    note "${alloy_misses} command(s) contradict their expect"
    head -n 40 "${alloy_clean_log}" >>"${detail}"
  else
    status=FAIL
    note 'every command met its expect but the check expects a contradiction'
  fi
}

find_lake() {
  if command -v lake >/dev/null 2>&1; then
    return 0
  fi
  elan_bin="${ELAN_HOME:-${HOME:-}/.elan}/bin"
  if [ -x "${elan_bin}/lake" ]; then
    PATH="${elan_bin}:${PATH}"
    return 0
  fi
  return 1
}

scan_lean_sources() {
  find "$1" -name .lake -prune -o -type f -name '*.lean' -exec awk '
    function strip(line,    n, i, c, two, out, k, rest) {
      n = length(line)
      out = ""
      i = 1
      while (i <= n) {
        c = substr(line, i, 1)
        two = substr(line, i, 2)
        if (instr) {
          if (c == "\\") { i += 2; continue }
          if (c == "\"") { instr = 0 }
          i++
          continue
        }
        if (depth > 0) {
          if (two == "/-") { depth++; i += 2 }
          else if (two == "-/") { depth--; i += 2 }
          else { i++ }
          continue
        }
        if (two == "--") { break }
        if (two == "/-") { depth = 1; i += 2; out = out " "; continue }
        if (c == "\"") { instr = 1; i++; out = out " "; continue }
        if (c == "\047" && (i == 1 || index(idchars, substr(line, i - 1, 1)) == 0)) {
          if (substr(line, i + 1, 1) == "\\") {
            rest = substr(line, i + 3)
            k = index(rest, "\047")
            if (k > 0) { i = i + 3 + k; out = out " "; continue }
          } else if (substr(line, i + 2, 1) == "\047") {
            i += 3
            out = out " "
            continue
          }
        }
        out = out c
        i++
      }
      return out
    }
    function lineof(position,    head) {
      head = substr(text, 1, position)
      return 1 + gsub(/\n/, "\n", head)
    }
    function nametoken(from,    j, c, len) {
      len = length(text)
      j = from
      while (j <= len && substr(text, j, 1) ~ /[[:space:]]/) { j++ }
      from = j
      while (j <= len) {
        c = substr(text, j, 1)
        if (c ~ /[[:space:]]/ || index("(){}[]:,", c) > 0) { break }
        j++
      }
      return substr(text, from, j - from)
    }
    function linetoken(from,    j, len) {
      len = length(text)
      j = from
      while (j <= len && (substr(text, j, 1) == " " || substr(text, j, 1) == "\t")) { j++ }
      from = j
      while (j <= len && substr(text, j, 1) !~ /[[:space:]]/) { j++ }
      return substr(text, from, j - from)
    }
    function qualified(name,    k, prefix) {
      if (index(name, "_root_.") == 1) { return substr(name, 8) }
      prefix = ""
      for (k = 1; k <= scopes; k++) {
        if (scope[k] != "") { prefix = (prefix == "") ? scope[k] : prefix "." scope[k] }
      }
      return (prefix == "") ? name : prefix "." name
    }
    function flush(    k, rest, base, token, name, keyword, position) {
      for (k = 1; k <= count; k++) {
        rest = text
        base = 0
        while (match(rest, "(^|[^A-Za-z0-9_.\047])" pats[k] "($|[^A-Za-z0-9_\047!?])")) {
          print "B " current ":" lineof(base + RSTART) ": " labels[k]
          base += RSTART + RLENGTH - 2
          rest = substr(rest, RSTART + RLENGTH - 1)
        }
      }
      rest = text
      base = 0
      scopes = 0
      while (match(rest, "(^|[^A-Za-z0-9_.\047])(namespace|section|mutual|end|theorem|lemma|#print[[:space:]]+axioms)[[:space:]]")) {
        keyword = substr(rest, RSTART, RLENGTH)
        sub(/^[^a-z#]/, "", keyword)
        sub(/[[:space:]]$/, "", keyword)
        position = base + RSTART + RLENGTH
        if (keyword == "theorem" || keyword == "lemma") {
          name = nametoken(position)
          if (name != "") { print "T " qualified(name) " " current ":" lineof(base + RSTART) }
        } else if (keyword ~ /^#print/) {
          name = nametoken(position)
          if (name != "") {
            print "P " qualified(name)
            if (index(name, "_root_.") != 1) { print "P " name }
          }
        } else if (keyword == "namespace") {
          scopes++
          scope[scopes] = linetoken(position)
        } else if (keyword == "section" || keyword == "mutual") {
          scopes++
          scope[scopes] = ""
        } else if (scopes > 0) {
          scopes--
        }
        base += RSTART + RLENGTH - 2
        rest = substr(rest, RSTART + RLENGTH - 1)
      }
    }
    BEGIN {
      idchars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_\047!?"
      labels[1] = "axiom"; pats[1] = "axiom"
      labels[2] = "sorry"; pats[2] = "sorry"
      labels[3] = "native_decide"; pats[3] = "native_decide"
      labels[4] = "implemented_by"; pats[4] = "implemented_by"
      labels[5] = "extern"; pats[5] = "extern"
      labels[6] = "decide +native"; pats[6] = "decide[[:space:]]*[+]native"
      count = 6
    }
    FNR == 1 {
      if (NR > 1) { flush() }
      depth = 0
      instr = 0
      text = ""
      current = FILENAME
    }
    { text = text strip($0) "\n" }
    END { if (NR > 0) { flush() } }
  ' {} +
}

check_lean() {
  project=$1
  expect=$2
  if ! command -v find >/dev/null 2>&1; then
    status=ERROR
    note 'find not found on PATH; the Lean check needs it to scan and audit the sources'
    return 0
  fi
  if ! find_lake; then
    status=ERROR
    note "lake not found on PATH; install elan, which provides lake and the toolchain pinned in lean-toolchain: ${elan_install_command}"
    return 0
  fi
  lean_log="${work_dir}/lean.log"
  lean_status=0
  (cd "${project}" && lake build --wfail) >"${work_dir}/lean-raw.log" 2>&1 </dev/null || lean_status=$?
  grep -v '^trace:' "${work_dir}/lean-raw.log" >"${lean_log}" || true
  lean_unclassified="${work_dir}/lean-unclassified.log"
  lean_counts=$(awk -v unclassified="${lean_unclassified}" '
    BEGIN { proof = 0; other = 0; sorry = 0; warning = 0; infra = 0; printf "" >unclassified }
    match($0, /^(error|warning): [^ ]*\.lean:[0-9]+:[0-9]+: /) {
      message = substr($0, RLENGTH + 1)
      if ($0 ~ /^warning:/) {
        if (message ~ /^declaration uses .?sorry/) { sorry++ } else { warning++ }
      } else if (message ~ /^(unsolved goals|[Tt]ype mismatch|[Tt]actic `[^`]*` (failed|proved)|[Tt]he [a-z_]+ tactic failed|[a-z_]+ could not prove|[a-z_]+ made no progress|[Nn]ot a definitional equality|failed to (prove|find a contradiction)|[a-z_]+ failed( |:|$))/) {
        proof++
      } else {
        other++
        print >>unclassified
      }
      next
    }
    /^error: / && $0 != "error: build failed" {
      infra++
      print >>unclassified
    }
    END { print proof, other, sorry, warning, infra }
  ' "${lean_log}")
  set -- ${lean_counts}
  lean_proof_errors=$1
  lean_other_errors=$2
  lean_sorries=$3
  lean_warnings=$4
  lean_infra_errors=$5
  lean_diagnostics=$((lean_proof_errors + lean_other_errors + lean_sorries + lean_warnings))
  lean_joined="${work_dir}/lean-joined.log"
  tr '\n' ' ' <"${lean_log}" >"${lean_joined}"
  lean_reports=$(grep -Eo 'depends on axioms:|does not depend on any axioms' "${lean_joined}" | wc -l | tr -d ' ')
  lean_axioms=$(grep -Eo 'depends on axioms: \[[^]]*\]' "${lean_joined}" |
    sed 's/^depends on axioms: \[//; s/\]$//' | tr ',' '\n' |
    sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | sort -u || true)
  lean_bad_axioms=
  for lean_axiom in ${lean_axioms}; do
    case " ${lean_allowed_axioms} " in
      *" ${lean_axiom} "*) ;;
      *) lean_bad_axioms="${lean_bad_axioms} ${lean_axiom}" ;;
    esac
  done
  if [ "${lean_other_errors}" -gt 0 ] || [ "${lean_infra_errors}" -gt 0 ]; then
    status=ERROR
    note 'lake build --wfail reported an error that is not a proof failure (a syntax or elaboration error, a missing name, or a build problem), so it cannot count as an expected violation; only unsolved goals, type mismatches, failed tactics, sorry, and disallowed axioms do'
    head -n 20 "${lean_unclassified}" >>"${detail}"
    return 0
  fi
  if [ "${lean_status}" -ne 0 ] && [ "${lean_diagnostics}" -eq 0 ]; then
    status=ERROR
    note "lake build --wfail exited with ${lean_status} without a Lean diagnostic"
    head -n 40 "${lean_log}" >>"${detail}"
    return 0
  fi
  if [ "${lean_status}" -eq 0 ]; then
    lean_unbuilt="${work_dir}/lean-unbuilt.log"
    : >"${lean_unbuilt}"
    find "${project}" -name .lake -prune -o -type f -name '*.lean' -print >"${work_dir}/lean-sources"
    while IFS= read -r lean_source; do
      lean_relative=${lean_source#"${project}"/}
      [ "${lean_relative}" != lakefile.lean ] || continue
      lean_module=${lean_relative%.lean}
      lean_built="${project}/.lake/build/lib/lean"
      if [ ! -f "${lean_built}/${lean_module}.olean" ] && [ ! -f "${lean_built}/${lean_module#*/}.olean" ]; then
        printf '%s\n' "${lean_relative}" >>"${lean_unbuilt}"
      fi
    done <"${work_dir}/lean-sources"
    if [ -s "${lean_unbuilt}" ]; then
      status=ERROR
      note 'lake build did not build these Lean sources, so nothing in them was checked; import them from a built module or add them to a default target:'
      head -n 20 "${lean_unbuilt}" >>"${detail}"
      return 0
    fi
  fi
  lean_scan_raw="${work_dir}/lean-scan-raw.log"
  scan_lean_sources "${project}" | sort -u >"${lean_scan_raw}"
  lean_scan="${work_dir}/lean-scan.log"
  sed -n 's/^B //p' "${lean_scan_raw}" >"${lean_scan}"
  lean_unaudited="${work_dir}/lean-unaudited.log"
  {
    grep -E '^[TP] ' "${lean_scan_raw}" || true
    awk '
      {
        rest = $0
        while (match(rest, /\047[^ ]+\047 (depends on axioms|does not depend on any axioms)/)) {
          reported = substr(rest, RSTART + 1, RLENGTH - 1)
          sub(/\047 (depends on axioms|does not depend on any axioms)$/, "", reported)
          print "R " reported
          rest = substr(rest, RSTART + RLENGTH)
        }
      }
    ' "${lean_joined}" | sort -u
  } | awk '
    function names(reported, full,    suffix) {
      if (reported == full) { return 1 }
      suffix = ".0." full
      return index(reported, "_private.") == 1 && length(reported) > length(suffix) &&
        substr(reported, length(reported) - length(suffix) + 1) == suffix
    }
    $1 == "T" { declared++; dname[declared] = $2; dloc[declared] = substr($0, length($2) + 4) }
    $1 == "P" { printed[$2] = 1 }
    $1 == "R" { reports++; rname[reports] = $2 }
    END {
      for (d = 1; d <= declared; d++) {
        audited = 0
        if (!(dname[d] in printed)) {
          print "theorem " dname[d] " (" dloc[d] ")"
          continue
        }
        for (r = 1; r <= reports && !audited; r++) {
          if (!used[r] && names(rname[r], dname[d])) { used[r] = 1; audited = 1 }
        }
        if (!audited) { print "theorem " dname[d] " (" dloc[d] ")" }
      }
    }
  ' >"${lean_unaudited}"
  lean_violation=0
  if [ "${lean_proof_errors}" -gt 0 ]; then
    lean_violation=1
    note "lake build --wfail reported ${lean_proof_errors} proof failure(s)"
  fi
  if [ "${lean_sorries}" -gt 0 ]; then
    lean_violation=1
    note "lake build --wfail reported ${lean_sorries} use(s) of sorry"
  fi
  if [ -n "${lean_bad_axioms}" ]; then
    lean_violation=1
    note "disallowed axioms:${lean_bad_axioms} (allowed: ${lean_allowed_axioms})"
  fi
  if [ -s "${lean_scan}" ]; then
    lean_violation=1
    note 'the Lean sources use a construct that bypasses the proof checker (axiom, sorry, native_decide, decide +native, implemented_by, extern):'
    head -n 20 "${lean_scan}" >>"${detail}"
  fi
  if [ "${lean_violation}" -eq 0 ] && [ "${lean_warnings}" -gt 0 ]; then
    status=FAIL
    note "lake build --wfail failed on ${lean_warnings} warning(s) that are not a proof failure, sorry, or disallowed axiom"
    head -n 40 "${lean_log}" >>"${detail}"
    return 0
  fi
  if [ -s "${lean_unaudited}" ]; then
    note 'every theorem needs its own #print axioms with a report in the build log; these have none (add #print axioms <name> after each theorem, and make sure its module is built):'
    head -n 20 "${lean_unaudited}" >>"${detail}"
  fi
  if [ "${lean_violation}" -eq 0 ] && [ "${lean_reports}" -eq 0 ]; then
    status=FAIL
    note 'no axiom report in the build log: add #print axioms for each theorem the model relies on'
    head -n 40 "${lean_log}" >>"${detail}"
    return 0
  fi
  if [ "${lean_violation}" -eq 0 ] && [ -s "${lean_unaudited}" ]; then
    status=FAIL
    return 0
  fi
  if [ "${expect}" = pass ] && [ "${lean_violation}" -eq 0 ]; then
    status=PASS
  elif [ "${expect}" = violation ] && [ "${lean_violation}" -eq 1 ]; then
    status=PASS
  elif [ "${expect}" = pass ]; then
    status=FAIL
    head -n 40 "${lean_log}" >>"${detail}"
  else
    status=FAIL
    note 'the build is clean with only allowed axioms but the check expects a violation'
  fi
}

passed=0
failed=0
errors=0

while read -r tool path expect config <&3; do
  : >"${detail}"
  status=ERROR
  started=$(date +%s)
  case "${tool}" in
    tla) check_tla "${path}" "${expect}" "${config}" ;;
    alloy) check_alloy "${path}" "${expect}" ;;
    lean) check_lean "${path}" "${expect}" ;;
  esac
  finished=$(date +%s)
  config_label=
  if [ "${tool}" = tla ] && [ "${config}" != "${path%.tla}.cfg" ]; then
    config_label=" config=${config}"
  fi
  printf '%-5s %-5s %s expect=%s%s %ss\n' "${status}" "${tool}" "${path}" "${expect}" "${config_label}" "$((finished - started))"
  if [ "${status}" != PASS ] && [ -s "${detail}" ]; then
    head -n 60 "${detail}" | sed 's/^/    | /'
  fi
  case "${status}" in
    PASS) passed=$((passed + 1)) ;;
    FAIL) failed=$((failed + 1)) ;;
    *) errors=$((errors + 1)) ;;
  esac
done 3<"${selected}"

printf 'Summary: %s passed, %s failed, %s errors\n' "${passed}" "${failed}" "${errors}"

if [ "${failed}" -ne 0 ] || [ "${errors}" -ne 0 ]; then
  exit 1
fi
