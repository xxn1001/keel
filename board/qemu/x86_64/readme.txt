keel2 W-0 QEMU x86_64 image
============================

Build:
  tools/bootstrap-buildroot.sh
  # Optional: keep the Buildroot version string free of the outer git suffix.
  export GIT_CEILING_DIRECTORIES="$PWD/vendor"
  make -C vendor/buildroot BR2_EXTERNAL="$PWD" O="$PWD/out" keel_qemu_x86_64_defconfig
  make -C out

Run:
  sh tools/qemu/run-uki-smoke.sh

Login: root, empty password. This is a test-only image; do not use it on real hardware.
Outputs: out/images/bzImage, out/payload/ (10 deliverable files),
         out/releases/<id>/ (hardlinked snapshot; pass to keel-install --source).
