#!/bin/sh
set -eu

# Use TLC 1.8.0 on PATH or set TLA2TOOLS_JAR. Optional arguments select modules.
case ${TLA2TOOLS_JAR:-} in
    ''|/*) ;;
    *) TLA2TOOLS_JAR=$PWD/$TLA2TOOLS_JAR ;;
esac
case ${TLC_OUTPUT_DIR:-} in
    ''|/*) ;;
    *) TLC_OUTPUT_DIR=$PWD/$TLC_OUTPUT_DIR ;;
esac
jobs=${TLC_JOBS:-3}
case $jobs in ''|*[!0-9]*) jobs=0 ;; esac
if [ "$jobs" -lt 1 ] || [ "$jobs" -gt 16 ]; then
    printf '%s\n' 'TLC_JOBS must be between 1 and 16.' >&2
    exit 2
fi
if [ -n "${TLA2TOOLS_JAR:-}" ]; then
    test -r "$TLA2TOOLS_JAR" || { printf 'Cannot read %s\n' "$TLA2TOOLS_JAR" >&2; exit 2; }
else
    command -v tlc >/dev/null 2>&1 || { printf '%s\n' 'Install TLC or set TLA2TOOLS_JAR.' >&2; exit 2; }
fi

cd "$(dirname "$0")"
if [ "$#" -eq 0 ]; then
    set -- ./*.cases
else
    for module do
        case $module in ''|*[!a-zA-Z0-9_]*) printf 'Invalid module: %s\n' "$module" >&2; exit 2 ;; esac
        test -f "$module.cases" || { printf 'No cases for %s\n' "$module" >&2; exit 2; }
    done
    modules=$*
    set --
    for module in $modules; do set -- "$@" "./$module.cases"; done
fi
if [ -n "${TLC_OUTPUT_DIR:-}" ]; then
    mkdir -p "$TLC_OUTPUT_DIR"
fi
artifacts=$(mktemp -d "${TLC_OUTPUT_DIR:-${TMPDIR:-/tmp}}/folio-tlc.XXXXXX")
printf 'TLC logs and counterexamples: %s\n' "$artifacts"

run_tlc() {
    if [ -n "${TLA2TOOLS_JAR:-}" ]; then
        java -XX:+UseParallelGC -Xmx768m -cp "$TLA2TOOLS_JAR" tlc2.TLC "$@"
    else
        tlc "$@"
    fi
}

check() (
    module=$1 kind=$2 cfg=$3 label=$4 expected=$5
    case $kind in
        base) name=$cfg ;;
        fault|reach) name=$label ;;
        *) printf 'Invalid case kind: %s\n' "$kind" >&2; exit 2 ;;
    esac
    for value in "$cfg" "$name" "${expected:-none}"; do
        case $value in ''|*[!a-zA-Z0-9_-]*) printf 'Invalid case name: %s\n' "$value" >&2; exit 2 ;; esac
    done
    dir="$artifacts/$module/$name"
    mkdir "$dir"
    trap 'if [ "$?" -ne 0 ]; then
        if [ -f "$dir/tlc.log" ]; then cat "$dir/tlc.log" >&2; fi
        printf "FAIL %s/%s\n" "$module" "$name" >&2
    fi' EXIT
    case $kind in
        fault)
            [ -n "$expected" ] || exit 2
            awk -v fault="$label" '
                /^[[:space:]]*Fault[[:space:]]*=[[:space:]]*"none"[[:space:]]*$/ {
                    print "    Fault = \"" fault "\""; count++; next
                }
                { print }
                END { if (count != 1) exit 1 }
            ' "$cfg.cfg" >"$dir/case.cfg"
            ;;
        reach)
            [ -z "$expected" ] || exit 2
            expected=$label
            { cat "$cfg.cfg"; printf '\nPROPERTY %s\n' "$expected"; } >"$dir/case.cfg"
            ;;
        base)
            [ -z "$label$expected" ] || exit 2
            cp "$cfg.cfg" "$dir/case.cfg"
            ;;
    esac
    status=0
    run_tlc -workers 1 -noGenerateSpecTE -metadir "$dir/states" \
        -config "$dir/case.cfg" "$module.tla" >"$dir/tlc.log" 2>&1 || status=$?
    if [ -z "$expected" ]; then
        if [ "$status" -eq 0 ] && grep -Fq 'No error has been found.' "$dir/tlc.log" &&
           summary=$(grep -E '^[0-9,]+ states generated, [0-9,]+ distinct states found, 0 states left on queue\.$' "$dir/tlc.log"); then
            printf 'PASS %s/%s: %s\n' "$module" "$name" "$summary"
            return
        fi
    elif [ "$status" -ne 0 ] &&
         grep -Eq "^Error: (Invariant|Action property) $expected is violated\.$" "$dir/tlc.log" &&
         grep -q '^State 1:' "$dir/tlc.log"; then
        result=counterexample
        [ "$kind" != reach ] || result=witness
        printf 'PASS %s/%s: %s (%s)\n' "$module" "$name" "$result" "$expected"
        return
    fi
    if [ "$status" -eq 0 ]; then
        printf 'Unexpected successful TLC exit for %s/%s\n' "$module" "$name" >&2
        exit 1
    fi
    exit "$status"
)

status=0
pids=
count=0
join() {
    for pid in $pids; do wait "$pid" || status=1; done
    pids=
    count=0
}

for manifest do
    module=${manifest#./}
    module=${module%.cases}
    mkdir "$artifacts/$module"
    while read -r kind cfg label expected rest; do
        case $kind in ''|'#'*) continue ;; esac
        if [ -n "$rest" ] || [ -z "$cfg" ]; then
            printf 'Invalid entry: %s: %s %s %s %s %s\n' "$manifest" "$kind" "$cfg" "$label" "$expected" "$rest" >&2
            status=1
            continue
        fi
        check "$module" "$kind" "$cfg" "$label" "$expected" &
        pids="$pids $!"
        count=$((count + 1))
        if [ "$count" -eq "$jobs" ]; then join; fi
    done <"$manifest"
done
join
exit "$status"
