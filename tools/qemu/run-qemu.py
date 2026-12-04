#!/usr/bin/env python3
"""Run QEMU and wait until every serial-log expectation matches.

This tool only starts QEMU and watches the serial log; it never creates
disk images. Use mk-disk.sh, mk-payload.sh, and mk-esp.sh for that.
"""

import argparse
import math
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time

QEMU_BINARY = "qemu-system-x86_64"
OVMF_DIRS = (
    "/usr/share/edk2/x64",
    "/usr/share/edk2-ovmf/x64",
    "/usr/share/OVMF",
)
OVMF_PAIRS = (
    ("OVMF_CODE.4m.fd", "OVMF_VARS.4m.fd"),
    ("OVMF_CODE.fd", "OVMF_VARS.fd"),
)
POLL_INTERVAL = 0.2
KILL_GRACE = 2.0


def find_ovmf():
    """Return the first (code, vars) firmware pair, or None."""
    for base in OVMF_DIRS:
        for code_name, vars_name in OVMF_PAIRS:
            code = os.path.join(base, code_name)
            vars_path = os.path.join(base, vars_name)
            if os.path.isfile(code) and os.path.isfile(vars_path):
                return code, vars_path
    return None


def resolve_accel(mode):
    can_kvm = os.access("/dev/kvm", os.W_OK)
    if mode == "auto":
        return "kvm" if can_kvm else "tcg"
    if mode == "kvm":
        if not can_kvm:
            raise RuntimeError("kvm requested but /dev/kvm is not writable")
        return "kvm"
    return "tcg"


def build_command(args, accel, ovmf_code, ovmf_vars):
    command = [
        QEMU_BINARY,
        "-display", "none",
        "-monitor", "none",
        "-no-reboot",
        "-machine", args.machine,
        "-m", str(args.memory),
        "-accel", accel,
        "-serial", "file:" + args.serial,
    ]
    if ovmf_code is not None:
        command.extend([
            "-drive",
            "if=pflash,format=raw,readonly=on,file=" + ovmf_code,
        ])
        command.extend([
            "-drive",
            "if=pflash,format=raw,file=" + ovmf_vars,
        ])
    if args.esp is not None:
        command.extend([
            "-drive", "file=" + args.esp + ",if=virtio,format=raw",
        ])
    for disk in args.disk:
        command.extend([
            "-drive", "file=" + disk + ",if=virtio,format=raw",
        ])
    if args.kernel is not None:
        command.extend(["-kernel", args.kernel])
    if args.initrd is not None:
        command.extend(["-initrd", args.initrd])
    if args.append is not None:
        command.extend(["-append", args.append])
    return command


def read_serial(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError:
        return ""


def all_matched(patterns, text):
    return all(pattern.search(text) for pattern in patterns)


def wait_for_matches(process, serial_path, patterns, timeout):
    deadline = time.monotonic() + timeout
    while True:
        text = read_serial(serial_path)
        if all_matched(patterns, text):
            return 0
        if process.poll() is not None:
            text = read_serial(serial_path)
            return 0 if all_matched(patterns, text) else 1
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            text = read_serial(serial_path)
            return 0 if all_matched(patterns, text) else 124
        time.sleep(min(POLL_INTERVAL, remaining))


def stop_process(process):
    if process.poll() is not None:
        process.wait()
        return
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        process.wait(timeout=KILL_GRACE)
        return
    except subprocess.TimeoutExpired:
        pass
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    try:
        process.wait(timeout=KILL_GRACE)
    except subprocess.TimeoutExpired:
        process.wait()


def handle_sigterm(signum, frame):
    raise KeyboardInterrupt


def build_parser():
    parser = argparse.ArgumentParser(
        description="run QEMU and wait for serial-log expectations",
    )
    parser.add_argument("--serial", required=True, metavar="FILE",
                        help="serial log file (created/truncated)")
    parser.add_argument("--expect", action="append", default=[],
                        metavar="TEXT",
                        help="Python regex that must match the serial log")
    parser.add_argument("--timeout", type=float, default=180.0,
                        metavar="SECONDS", help="boot timeout (default 180)")
    parser.add_argument("--accel", choices=("auto", "kvm", "tcg"),
                        default="auto", help="accelerator (default auto)")
    parser.add_argument("--memory", type=int, default=2048, metavar="MB",
                        help="guest memory in MiB (default 2048)")
    parser.add_argument("--machine", default="q35", metavar="MACHINE",
                        help="QEMU machine type (default q35)")
    parser.add_argument("--disk", action="append", default=[],
                        metavar="FILE",
                        help="raw disk image attached as virtio")
    parser.add_argument("--esp", metavar="FILE",
                        help="vfat ESP image attached as virtio")
    parser.add_argument("--ovmf-code", metavar="FILE",
                        help="OVMF code image (requires --ovmf-vars)")
    parser.add_argument("--ovmf-vars", metavar="FILE",
                        help="OVMF vars template (requires --ovmf-code)")
    parser.add_argument("--kernel", metavar="FILE",
                        help="kernel for a direct boot")
    parser.add_argument("--initrd", metavar="FILE",
                        help="initrd for a direct boot")
    parser.add_argument("--append", metavar="CMDLINE",
                        help="kernel command line for a direct boot")
    parser.add_argument("--dry-run", action="store_true",
                        help="print the QEMU command line and exit")
    return parser


def main(argv=None):
    parser = build_parser()
    args = parser.parse_args(argv)
    if (args.ovmf_code is None) != (args.ovmf_vars is None):
        parser.error("--ovmf-code and --ovmf-vars must be given together")
    if not args.kernel and not args.esp and not args.disk:
        parser.error("at least one of --kernel, --esp, or --disk is required")
    if not args.expect:
        parser.error("at least one --expect is required")
    if not math.isfinite(args.timeout) or args.timeout < 0:
        parser.error("--timeout must be a finite non-negative number")
    if args.memory < 1:
        parser.error("--memory must be positive")
    try:
        patterns = [re.compile(text) for text in args.expect]
    except re.error as exc:
        parser.error(f"invalid --expect regex: {exc}")

    try:
        accel = resolve_accel(args.accel)
    except RuntimeError as exc:
        print(f"run-qemu: {exc}", file=sys.stderr)
        return 1

    ovmf_code = args.ovmf_code
    ovmf_vars = args.ovmf_vars
    # An ESP always needs firmware. A disk-only boot needs it to run the
    # installed boot loader; a direct kernel boot does not.
    needs_ovmf = args.esp is not None or (not args.kernel and bool(args.disk))
    if ovmf_code is None and needs_ovmf:
        found = find_ovmf()
        if found is None:
            print("run-qemu: OVMF not found; use --ovmf-code and --ovmf-vars",
                  file=sys.stderr)
            return 1
        ovmf_code, ovmf_vars = found

    if args.dry_run:
        command = build_command(args, accel, ovmf_code, ovmf_vars)
        print(shlex.join(command))
        return 0

    if shutil.which(QEMU_BINARY) is None:
        print(f"run-qemu: missing tool: {QEMU_BINARY}", file=sys.stderr)
        return 1

    missing = []
    for path in list(args.disk) + [args.esp, args.kernel, args.initrd]:
        if path is not None and not os.path.exists(path):
            missing.append(path)
    for path in (ovmf_code, ovmf_vars):
        if path is not None and not os.path.isfile(path):
            missing.append(path)
    if missing:
        print("run-qemu: missing input: " + ", ".join(missing), file=sys.stderr)
        return 1

    try:
        with open(args.serial, "wb"):
            pass
    except OSError as exc:
        print(f"run-qemu: cannot create serial log {args.serial}: {exc}",
              file=sys.stderr)
        return 1

    vars_copy = None
    if ovmf_vars is not None:
        try:
            handle, vars_copy = tempfile.mkstemp(
                prefix="keel-qemu-vars.", suffix=".fd",
            )
            os.close(handle)
            shutil.copyfile(ovmf_vars, vars_copy)
        except OSError as exc:
            if vars_copy is not None:
                try:
                    os.unlink(vars_copy)
                except OSError:
                    pass
            print(f"run-qemu: cannot copy OVMF vars: {exc}", file=sys.stderr)
            return 1

    command = build_command(args, accel, ovmf_code, vars_copy)
    qemu_log_path = args.serial + ".qemu.log"
    process = None
    previous_sigterm = None
    try:
        try:
            qemu_log = open(qemu_log_path, "wb")
        except OSError as exc:
            print(f"run-qemu: cannot open {qemu_log_path}: {exc}",
                  file=sys.stderr)
            return 1
        with qemu_log:
            previous_sigterm = signal.signal(signal.SIGTERM, handle_sigterm)
            try:
                process = subprocess.Popen(
                    command,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=qemu_log,
                    start_new_session=True,
                )
            except OSError as exc:
                print(f"run-qemu: cannot start {QEMU_BINARY}: {exc}",
                      file=sys.stderr)
                return 1
            try:
                return wait_for_matches(
                    process, args.serial, patterns, args.timeout,
                )
            except KeyboardInterrupt:
                return 130
    finally:
        if process is not None:
            stop_process(process)
        if previous_sigterm is not None:
            signal.signal(signal.SIGTERM, previous_sigterm)
        if vars_copy is not None:
            try:
                os.unlink(vars_copy)
            except OSError:
                pass


if __name__ == "__main__":
    sys.exit(main())
