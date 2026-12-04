#!/bin/sh
# Logging helpers for keel tools. Source this file and call log_init once.
#
# Format is always "NAME: message". log_info writes to stdout, log_warn to
# stderr, and log_die to stderr followed by exit 1.

_keel_log_name=keel

log_init() {
    _keel_log_name=${1:-keel}
}

log_info() {
    printf '%s: %s\n' "${_keel_log_name:-keel}" "$*"
}

log_warn() {
    printf '%s: %s\n' "${_keel_log_name:-keel}" "$*" >&2
}

log_die() {
    log_warn "$@"
    exit 1
}
