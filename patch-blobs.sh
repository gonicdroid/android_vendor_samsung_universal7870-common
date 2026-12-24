#!/bin/bash
# Patch Exynos 7870 proprietary blobs for Treble / strict VNDK / Android 12

set -e

TOP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
COMM_LIB="${TOP_DIR}/vendor/samsung/universal7870-common/proprietary/vendor/lib"

# 1. libcamera_client: redirect libgui to vendor variant
if [ -f "${COMM_LIB}/libcamera_client.so" ]; then
    patchelf --replace-needed libgui.so libgui_vendor.so "${COMM_LIB}/libcamera_client.so"
fi

# 2. camera.universal7870: drop unused libgui dependency
if [ -f "${COMM_LIB}/hw/camera.universal7870.so" ]; then
    patchelf --remove-needed libgui.so "${COMM_LIB}/hw/camera.universal7870.so"
fi

# 3. Device-specific camera blobs
for dev in j7xelte j7velte on7xelte; do
    dev_lib="${TOP_DIR}/vendor/samsung/${dev}/proprietary/vendor/lib"
    if [ -f "${dev_lib}/libexynoscamera.so" ]; then
        patchelf --replace-needed libgui.so libgui_vendor.so "${dev_lib}/libexynoscamera.so"
    fi
    if [ -f "${dev_lib}/libexynoscamera3.so" ]; then
        patchelf --remove-needed libgui.so "${dev_lib}/libexynoscamera3.so"
    fi
done

# 4. libkeymaster_portable: patch KeymasterEnforcement::AuthorizeUpdateOrFinish
# In Android 12 Keystore2, timeout-bound keys (such as synthetic password keys)
# only pass auth tokens during begin(). Update/finish do not include an auth token.
# Samsung's Android 10 libkeymaster_portable unconditionally enforces auth tokens
# in AuthorizeUpdateOrFinish, failing with KM_ERROR_KEY_USER_NOT_AUTHENTICATED (-26).
# We patch AuthorizeUpdateOrFinish to return KM_ERROR_OK (0) immediately (movs r0, #0; bx lr).
if [ -f "${COMM_LIB}/libkeymaster_portable.so" ]; then
    python3 - <<EOF
import os, subprocess, sys

so_path = "${COMM_LIB}/libkeymaster_portable.so"
sym = "_ZN9keymaster20KeymasterEnforcement23AuthorizeUpdateOrFinish"
offset = 0x19634

try:
    out = subprocess.check_output(["readelf", "-s", "-W", so_path], text=True)
    for line in out.splitlines():
        if sym in line:
            offset = int(line.strip().split()[1], 16) & ~1
            break
except Exception:
    pass

with open(so_path, "r+b") as f:
    f.seek(offset)
    data = f.read(4)
    if data == b"\x00\x20\x70\x47":
        print(f"libkeymaster_portable.so: already patched at 0x{offset:x}")
    elif data == b"\x2d\xe9\xf0\x4f":
        f.seek(offset)
        f.write(b"\x00\x20\x70\x47")
        print(f"libkeymaster_portable.so: patched AuthorizeUpdateOrFinish at 0x{offset:x}")
    else:
        print(f"libkeymaster_portable.so: warning, unexpected bytes at 0x{offset:x}: {data.hex()}", file=sys.stderr)
EOF
fi

# 5. Keymaster 3.0 blobs: redirect libcrypto.so to libcrypto-v33.so
# Android 16 BoringSSL changed HMAC_CTX size, causing stack corruption in
# Samsung's Android 10 keymaster 3.0 blobs (ComputeHmac SIGABRT).
for km_so in \
    "${COMM_LIB}/libkeymaster2_mdfpp.so" \
    "${COMM_LIB}/libkeymaster3device.so" \
    "${COMM_LIB}/libkeymaster_helper_vendor.so" \
    "${COMM_LIB}/libkeymaster_portable.so" \
    "${COMM_LIB}/libpuresoftkeymasterdevice.so" \
    "${COMM_LIB}/libskeymaster3device.so" \
    "${COMM_LIB}/libsoftkeymasterdevice.so" \
    "${COMM_LIB}/hw/android.hardware.keymaster@3.0-impl.so"; do
    if [ -f "${km_so}" ]; then
        patchelf --replace-needed libcrypto.so libcrypto-v33.so "${km_so}"
    fi
done
