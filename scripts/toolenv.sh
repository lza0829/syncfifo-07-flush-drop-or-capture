#!/bin/sh
# Shared toolchain PATH fallback for the gate scripts.
#
# In the canonical evaluation image (Dockerfile.api: Debian + iverilog + yosys
# installed system-wide) this is a no-op because `command -v` already finds the
# tools. In an unprivileged development shell where iverilog/yosys were unpacked
# into a user-local prefix, add that prefix (and its multiarch library dir) to
# PATH/LD_LIBRARY_PATH. The prefix's iverilog driver also needs the
# `usr/x86_64-linux-gnu/ivl` symlink shim that lives inside that prefix.
toolenv_init() {
    if command -v iverilog >/dev/null 2>&1 && command -v vvp >/dev/null 2>&1 \
       && command -v yosys >/dev/null 2>&1; then
        return 0
    fi
    for root in "${HOME:-}" "$HOME/eda-root" /home/node/eda-root /root/eda-root; do
        [ -n "$root" ] || continue
        if [ ! -x "$root/usr/bin/iverilog" ] && [ ! -x "$root/usr/bin/yosys" ]; then
            continue
        fi
        case ":$PATH:" in
            *":$root/usr/bin:"*) ;;
            *) PATH="$root/usr/bin:$PATH" ;;
        esac
        for libdir in "$root/usr/lib/x86_64-linux-gnu" "$root/usr/lib"; do
            if [ -d "$libdir" ]; then
                case ":${LD_LIBRARY_PATH:-}:" in
                    *":$libdir:"*) ;;
                    *) LD_LIBRARY_PATH="$libdir${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
                esac
            fi
        done
        export PATH LD_LIBRARY_PATH
    done
}

toolenv_init
