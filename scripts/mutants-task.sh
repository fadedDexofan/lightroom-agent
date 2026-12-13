check_scope() {
    while (( $# )); do
        case "$1" in
            --file|--re|--in-diff) ;;
            *) echo "Unsupported mutation filter: $1" >&2; exit 2 ;;
        esac
        if [[ -z $2 || $2 == -* ]]; then
            echo "Missing value for $1" >&2
            exit 2
        fi
        shift 2
    done
}

check_scope "$@"
unset CARGO_MUTANTS_JOBS
lock="${TMPDIR:-/tmp}/lightroom-agent-test.lock"
lockf -kst 0 "$lock" true
if [[ $? == 75 ]]; then
    echo "Waiting for the shared test lock $lock (do not wrap this task in lockf)" >&2
fi
exec lockf -k "$lock" bash -ec '
    version=27.1.0
    if ! actual=$(cargo mutants --version) || [[ $actual != "cargo-mutants $version" ]]; then
        echo "Expected cargo-mutants $version. Run cargo install --locked cargo-mutants@$version" >&2
        exit 1
    fi

    inventory=$(cargo mutants --list "$@")
    if [[ ! $inventory =~ [^[:space:]] ]]; then
        echo "No mutants matched the requested scope" >&2
        exit 1
    fi

    CARGO_MUTANTS_OUTPUT=$(mktemp -d)
    export CARGO_MUTANTS_OUTPUT
    echo "Results in $CARGO_MUTANTS_OUTPUT/mutants.out"
    exec cargo mutants --in-place --no-shuffle --timeout-multiplier 2 --minimum-test-timeout 1 "$@"
' "$0" "$@"
