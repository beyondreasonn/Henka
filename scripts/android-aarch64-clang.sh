#!/bin/sh
# Cross-compiler/linker wrapper: this host is aarch64 Linux, while NDK r28 ships
# x86_64 host binaries, so we use the host's multi-target clang 18 with the NDK sysroot
# and NDK clang-19 builtins/runtime (symlinked into clang 18's resource directory).
exec clang --target=aarch64-linux-android26 --sysroot=/root/.toolchains/android-sdk/ndk/28.2.13676358/toolchains/llvm/prebuilt/linux-x86_64/sysroot -fuse-ld=lld -rtlib=compiler-rt -L/root/.toolchains/android-sdk/ndk/28.2.13676358/toolchains/llvm/prebuilt/linux-x86_64/lib/clang/19/lib/linux/aarch64 -Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384 "$@"
