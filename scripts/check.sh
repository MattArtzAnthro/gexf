#!/usr/bin/env bash
# Checks the GEXF schemas.
#
#   1. drift:    the .rng and .xsd files are exactly what trang generates from the .rnc sources.
#   2. verdicts: the three forms of each schema (.rnc and .rng with jing, .xsd with xmllint) give
#                the expected verdict on every test file and on every complete primer example.
#
# See tests/README.md for the rules. Usage: scripts/check.sh [-v]   (-v prints every verdict)
# Needs: trang, jing, xmllint, perl.

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

VERSIONS="1.1draft 1.2draft 1.3"
KNOWN=tests/known-issues.txt
VERBOSE=0
[ "${1:-}" = "-v" ] && VERBOSE=1

for tool in trang jing xmllint perl; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "FAIL: $tool is not installed" >&2
    exit 1
  fi
done

tmp=$(mktemp -d)
# Anything that ends the run before its last line is a failure, whatever exit status it left.
finished=0
# shellcheck disable=SC2329  # called by the EXIT trap
cleanup() {
  rm -rf "$tmp"
  [ "$finished" = 1 ] || exit 1
}
trap cleanup EXIT

checked=0
failures=0
untestable=0
seen_known="$tmp/seen-known"
results="$tmp/results"
: >"$seen_known"
: >"$results"

fail() {
  failures=$((failures + 1))
  echo "  FAIL $*"
}

# ---------------------------------------------------------------------------------------------
# Stage 1: drift

# drift SPECS_DIR VERSION: prints one line per difference; returns 1 if there is any.
drift() {
  local specs=$1 v=$2 out="$tmp/gen/$2" found=0 f name
  rm -rf "$out"
  mkdir -p "$out"
  if ! trang -I rnc -O xsd "$specs/$v/gexf.rnc" "$out/gexf.xsd" 2>"$tmp/trang.err" ||
     ! trang -I rnc -O rng "$specs/$v/gexf.rnc" "$out/gexf.rng" 2>>"$tmp/trang.err"; then
    echo "  $v: trang failed: $(head -1 "$tmp/trang.err")"
    return 1
  fi
  for f in "$out"/*; do
    name=$(basename "$f")
    if [ ! -f "$specs/$v/$name" ]; then
      echo "  $v/$name: generated but not committed"
      found=1
    elif ! diff -q "$f" "$specs/$v/$name" >/dev/null; then
      echo "  $v/$name: differs from what trang generates"
      found=1
    fi
  done
  for f in "$specs/$v"/*.xsd "$specs/$v"/*.rng; do
    name=$(basename "$f")
    if [ ! -f "$out/$name" ]; then
      echo "  $v/$name: committed but not generated from gexf.rnc"
      found=1
    fi
  done
  return $found
}

# ---------------------------------------------------------------------------------------------
# Stage 2: verdicts

# verdict FORM VERSION FILE: prints "accept" or "reject"; the validator's output is in $tmp/out.
verdict() {
  local form=$1 v=$2 file=$3 ok
  case $form in
    rnc) jing -c "specs/$v/gexf.rnc" "$file" >"$tmp/out" 2>&1 && ok=1 || ok=0 ;;
    rng) jing "specs/$v/gexf.rng" "$file" >"$tmp/out" 2>&1 && ok=1 || ok=0 ;;
    xsd) xmllint --noout --schema "specs/$v/gexf.xsd" "$file" >"$tmp/out" 2>&1 && ok=1 || ok=0 ;;
  esac
  if [ "$ok" = 1 ]; then echo accept; else echo reject; fi
}

# listed KNOWN_FILE FORM CASE_ID: true when the known-issues file has that exact line.
listed() {
  awk -v f="$2" -v i="$3" '$1 == f && $2 == i { found = 1 } END { exit !found }' "$1"
}

# result FORM CASE_ID: the verdict recorded for an earlier case.
result() {
  awk -v f="$1" -v i="$2" '$1 == f && $2 == i { print $3 }' "$results"
}

# expect CASE_ID VERSION FILE DEFAULT [TWIN_ID]: checks all three forms against DEFAULT (accept
# or reject), flipped for each form listed for CASE_ID in the known-issues file. With TWIN_ID, a
# form that rejected the twin cannot test this case, so its verdict is not counted.
expect() {
  local id=$1 v=$2 file=$3 default=$4 twin=${5:-} form want got
  for form in rnc rng xsd; do
    got=$(verdict "$form" "$v" "$file")
    echo "$form $id $got" >>"$results"
    want=$default
    if listed "$KNOWN" "$form" "$id"; then
      echo "$form $id" >>"$seen_known"
      if [ "$default" = accept ]; then want=reject; else want=accept; fi
    fi
    if [ -n "$twin" ] && [ "$(result "$form" "$twin")" != accept ]; then
      untestable=$((untestable + 1))
      if [ "$want" != "$default" ]; then
        fail "$form $id: listed in $KNOWN, but its twin $twin is rejected by $form, so it tests nothing; remove the line"
      elif [ "$VERBOSE" = 1 ]; then
        echo "  --   $form $id: not testable, twin rejected by $form"
      fi
      continue
    fi
    checked=$((checked + 1))
    if [ "$got" != "$want" ]; then
      if [ "$want" != "$default" ]; then
        fail "$form $id: listed in $KNOWN but now gives $got; remove the line"
      else
        fail "$form $id: expected $want, got $got"
        sed 's/^/       /' "$tmp/out" | head -3
      fi
    elif [ "$VERBOSE" = 1 ]; then
      echo "  ok   $form $id: $got"
    fi
  done
}

# wellformed CASE_ID FILE: every checked file must be well-formed XML, valid or not.
wellformed() {
  if ! xmllint --noout "$2" >"$tmp/out" 2>&1; then
    fail "$1: not well-formed XML"
    sed 's/^/       /' "$tmp/out" | head -2
    return 1
  fi
}

# twin_of FILE: the twin named on the comment line of an invalid case.
twin_of() {
  sed -n '2s/^<!-- twin: \([A-Za-z0-9_.-]*\.gexf\)\..*/\1/p' "$1"
}

# single_edit A B: true when B differs from A (comment line aside) in one or two hunks.
single_edit() {
  local hunks
  hunks=$(diff -U0 <(sed 2d "$1") <(sed 2d "$2") | grep -c '^@@')
  [ "$hunks" -ge 1 ] && [ "$hunks" -le 2 ]
}

# check_twinned VERSION FILE DEFAULT: a case that names a twin. The twin must be a valid file with
# no twin of its own, and the case must differ from it by a single edit. Required for every
# invalid case and for each valid case listed in the known-issues file.
check_twinned() {
  local v=$1 f=$2 default=$3 twin twin_path
  wellformed "$f" "$f" || return
  twin=$(twin_of "$f")
  twin_path="tests/corpus/$v/valid/$twin"
  if [ -z "$twin" ] || [ ! -f "$twin_path" ] || [ -n "$(twin_of "$twin_path")" ]; then
    fail "$f: line 2 must name a twin (<!-- twin: NAME.gexf. ... -->), a file in valid/ without a twin"
    return
  fi
  if ! single_edit "$twin_path" "$f"; then
    fail "$f: must differ from its twin $twin_path by a single edit"
    return
  fi
  expect "$f" "$v" "$f" "$default" "$twin_path"
}

# primer_examples VERSION: writes each complete example in the primer, as published, to
# $tmp/primer/VERSION/LABEL.gexf, and prints the .tex path. A listing is complete when it holds a
# gexf root element and no "..." elision; each must have a unique label.
primer_examples() {
  local v=$1 tex
  tex=$(ls primer/"$v"/gexf-*primer.tex)
  mkdir -p "$tmp/primer/$v"
  awk -v out="$tmp/primer/$v" -v tex="$tex" '
    /\\begin\{lstlisting\}/ {
      inb = 1; buf = ""; label = ""; line = NR
      if (match($0, /label=[^],]+/)) label = substr($0, RSTART + 6, RLENGTH - 6)
      next
    }
    /\\end\{lstlisting\}/ {
      inb = 0
      if (buf ~ /<gexf[ \n>]/ && buf ~ /<\/gexf>/ && buf !~ /\n[ \t]*\.\.\.[ \t]*\n/) {
        sub(/^[ \t\n]+/, "", buf)
        gsub(/[^A-Za-z0-9_-]/, "_", label)
        if (label == "") { print "ERROR " tex ":" line ": complete example without a label"; next }
        if (label in seen) { print "ERROR " tex ":" line ": duplicate label " label; next }
        seen[label] = 1
        f = out "/" label ".gexf"; printf "%s", buf > f; close(f)
      }
      next
    }
    inb { buf = buf $0 "\n" }
  ' "$tex" >"$tmp/extract.err"
  echo "$tex"
}

# normalize VERSION IN OUT: removes xsi:schemaLocation and, for 1.1draft, maps the primer's
# namespace and its datefrom and dateto attributes to the schema's. Each of those differences has
# its own case in tests/corpus, so the rest of each example is still checked.
normalize() {
  local rules='s/\s+xsi:schemaLocation="[^"]*"//g;'
  if [ "$1" = 1.1draft ]; then
    rules="$rules"' s#http://www\.gephi\.org/gexf/1\.1draft#http://www.gexf.net/1.1draft#g;'
    rules="$rules"' s/\bdatefrom=/start=/g; s/\bdateto=/end=/g;'
  fi
  perl -0pe "$rules" "$2" >"$3"
}

# unseen_known KNOWN_FILE SEEN_FILE: prints each issue line that names no checked verdict,
# and returns how many there were.
unseen_known() {
  local form id rest n=0
  while read -r form id rest; do
    case $form in "" | \#*) continue ;; esac
    if ! grep -qxF "$form $id" "$2"; then
      echo "  FAIL $1: '$form $id' names no checked verdict"
      n=$((n + 1))
    fi
  done <"$1"
  return $n
}

# ---------------------------------------------------------------------------------------------
# Self-test: each check must be able to fail.

selftest() {
  local ok=1 saved_failures=$failures saved_checked=$checked saved_known=$KNOWN
  mkdir -p "$tmp/tampered"
  cp -R specs/1.3 "$tmp/tampered/1.3"
  echo '<!-- tampered -->' >>"$tmp/tampered/1.3/gexf.xsd"
  if drift "$tmp/tampered" 1.3 >/dev/null; then
    echo "  FAIL self-test: drift did not notice an edited gexf.xsd"
    ok=0
  fi
  cat >"$tmp/selftest.gexf" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<gexf xmlns="http://gexf.net/1.3" version="1.3">
  <graph>
    <nodes><node id="a"/></nodes>
    <edges/>
  </graph>
</gexf>
EOF
  KNOWN="$tmp/selftest-known"
  echo "rnc selftest-flip" >"$KNOWN"
  expect selftest-wrong 1.3 "$tmp/selftest.gexf" reject >/dev/null
  if [ "$failures" -ne $((saved_failures + 3)) ]; then
    echo "  FAIL self-test: a valid file expected to be rejected was not reported"
    ok=0
  fi
  failures=$saved_failures
  expect selftest-flip 1.3 "$tmp/selftest.gexf" accept >/dev/null
  if [ "$failures" -ne $((saved_failures + 1)) ]; then
    echo "  FAIL self-test: a known issue that no longer occurs was not reported"
    ok=0
  fi
  failures=$saved_failures
  echo "rnc nowhere" >>"$KNOWN"
  echo "rnc selftest-flip" >"$tmp/selftest-seen"
  if unseen_known "$KNOWN" "$tmp/selftest-seen" >/dev/null; then
    echo "  FAIL self-test: a known issue naming no checked verdict was not reported"
    ok=0
  fi
  echo '<gexf>' >"$tmp/selftest-bad.gexf"
  if wellformed selftest-bad "$tmp/selftest-bad.gexf" >/dev/null; then
    echo "  FAIL self-test: a malformed file was not reported"
    ok=0
  fi
  KNOWN=$saved_known
  failures=$saved_failures
  checked=$saved_checked
  : >"$results"
  [ "$ok" = 1 ]
}

# ---------------------------------------------------------------------------------------------

status=0

echo "self-test"
if selftest; then echo "  ok"; else status=1; fi

echo "drift"
for v in $VERSIONS; do
  if drift specs "$v"; then
    [ "$VERBOSE" = 1 ] && echo "  ok   $v"
  else
    status=1
  fi
done

echo "verdicts"
for v in $VERSIONS; do
  twinned=()
  for f in tests/corpus/"$v"/valid/*.gexf; do
    [ -e "$f" ] || continue
    if [ -n "$(twin_of "$f")" ]; then
      twinned+=("$f")
    else
      wellformed "$f" "$f" && expect "$f" "$v" "$f" accept
    fi
  done
  for f in ${twinned[@]+"${twinned[@]}"}; do
    check_twinned "$v" "$f" accept
  done
  for f in tests/corpus/"$v"/invalid/*.gexf; do
    [ -e "$f" ] || continue
    check_twinned "$v" "$f" reject
  done

  examples=("primer/$v/simple.gexf")
  tex=$(primer_examples "$v")
  while read -r line; do fail "${line#ERROR }"; done <"$tmp/extract.err"
  n=0
  for f in "$tmp/primer/$v"/*.gexf; do
    [ -e "$f" ] || continue
    examples+=("$f")
    n=$((n + 1))
  done
  [ "$n" -gt 0 ] || fail "$tex: no complete examples found"
  for f in "${examples[@]}"; do
    case $f in
      "$tmp"/*) id="$tex#$(basename "$f" .gexf)" ;;
      *) id=$f ;;
    esac
    wellformed "$id" "$f" || continue
    normalize "$v" "$f" "$tmp/normalized.gexf"
    expect "$id" "$v" "$tmp/normalized.gexf" accept
  done
done

unseen_known "$KNOWN" "$seen_known"
failures=$((failures + $?))

known=$(grep -cE '^(rnc|rng|xsd)[[:space:]]' "$KNOWN")
echo "  $checked verdicts checked, $failures failed, $known known issues," \
  "$untestable not testable (twin rejected by that form)"
[ "$failures" -eq 0 ] || status=1
[ "$checked" -gt 0 ] || { echo "  FAIL no verdicts checked"; status=1; }

if [ "$status" = 0 ]; then echo "PASS"; else echo "FAIL"; fi
finished=1
exit $status
