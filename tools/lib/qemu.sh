#!/bin/sh
# shellcheck disable=SC2034
# QEMU_OVMF_CODE and QEMU_OVMF_VARS are outputs read by the sourcing script.
# QEMU environment helpers for keel tools. Source this file.
#
# qemu_find_ovmf sets QEMU_OVMF_CODE and QEMU_OVMF_VARS. KEEL_OVMF_CODE and
# KEEL_OVMF_VARS override the search and must be set together.
# qemu_accel prints the accelerator selected for the requested mode.

qemu_find_ovmf() {
    _qemu_ovmf_code=${KEEL_OVMF_CODE:-}
    _qemu_ovmf_vars=${KEEL_OVMF_VARS:-}
    if [ -n "$_qemu_ovmf_code" ] || [ -n "$_qemu_ovmf_vars" ]; then
        if [ -z "$_qemu_ovmf_code" ] || [ -z "$_qemu_ovmf_vars" ]; then
            return 2
        fi
        QEMU_OVMF_CODE=$_qemu_ovmf_code
        QEMU_OVMF_VARS=$_qemu_ovmf_vars
        return 0
    fi

    for _qemu_ovmf_base in \
        /usr/share/edk2/x64 /usr/share/edk2-ovmf/x64 /usr/share/OVMF; do
        if [ -f "$_qemu_ovmf_base/OVMF_CODE.4m.fd" ] && \
            [ -f "$_qemu_ovmf_base/OVMF_VARS.4m.fd" ]; then
            QEMU_OVMF_CODE="$_qemu_ovmf_base/OVMF_CODE.4m.fd"
            QEMU_OVMF_VARS="$_qemu_ovmf_base/OVMF_VARS.4m.fd"
            return 0
        fi
        if [ -f "$_qemu_ovmf_base/OVMF_CODE.fd" ] && \
            [ -f "$_qemu_ovmf_base/OVMF_VARS.fd" ]; then
            QEMU_OVMF_CODE="$_qemu_ovmf_base/OVMF_CODE.fd"
            QEMU_OVMF_VARS="$_qemu_ovmf_base/OVMF_VARS.fd"
            return 0
        fi
    done

    return 1
}

qemu_accel() {
    case "${1:-}" in
        auto)
            if [ -w /dev/kvm ]; then
                printf 'kvm\n'
            else
                printf 'tcg\n'
            fi
            ;;
        kvm)
            if [ ! -w /dev/kvm ]; then
                return 1
            fi
            printf 'kvm\n'
            ;;
        tcg)
            printf 'tcg\n'
            ;;
        *)
            return 2
            ;;
    esac
}
