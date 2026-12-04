#!/bin/sh
# Polling helper for keel tools. Source this file.
#
# wait_for TIMEOUT CMD... runs CMD every 0.2 s until it succeeds. The
# timeout is a non-negative integer number of seconds.

wait_for() {
    case "${1:-}" in
        ''|*[!0-9]*)
            return 2
            ;;
    esac
    _wait_timeout=$1
    shift
    if [ "$#" -eq 0 ]; then
        return 2
    fi

    _wait_attempts=$((_wait_timeout * 5))
    _wait_count=0
    while :; do
        if "$@"; then
            return 0
        fi
        if [ "$_wait_count" -ge "$_wait_attempts" ]; then
            return 124
        fi
        sleep 0.2
        _wait_count=$((_wait_count + 1))
    done
}
