#!/usr/bin/env bash
# Generate /opt/staticpcs — a SHADOW pkg-config tree that pins every -l<name>
# token on Libs/Libs.private lines to an explicit lib<name>.a path.
#
# Why (probe 9, 2026-11-27): GNU ld resolves -l<name> by searching the -L
# directories IN COMMAND-LINE ORDER and, within a directory, preferring
# lib<name>.so over lib<name>.a. Noble's -dev packages ship BOTH in
# /usr/lib/x86_64-linux-gnu, and each dep's pc puts its own -L in Libs —
# which lands in FFmpeg's EXTRALIBS, i.e. AFTER the generic
# -L/usr/lib/x86_64-linux-gnu that --extra-ldflags puts in LDFLAGS at the
# front of the link line. So -ldav1d / -lharfbuzz / -lx264 / -lsrt / ...
# all hit the distro .so first (even dav1d/harfbuzz, whose .a exists in
# $PREFIX/lib/x86_64-linux-gnu but whose -L is too late in the line) and
# the "static" exe came out with ~50 NEEDED shared libraries. With an
# explicit .a path on the link line there is no search to get wrong.
#
# What it does: for every .pc on $PKG_CONFIG_PATH (same precedence order as
# pkg-config — first match per basename wins, so $PREFIX pcs beat distro
# pcs), write a copy to /opt/staticpcs/ with the -l<name> tokens on the
# Libs: and Libs.private: lines rewritten to the first existing
# lib<name>.a found in:
#   1. the pc's OWN libdir — resolved from its libdir=/exec_prefix=/
#      prefix= variable definitions. CMake pcs say -L${libdir}, a
#      pc-variable that is invisible to the literal -L scan below;
#      without this, probe 13's -lzmq fell through to /usr/lib and pinned
#      APT's libzmq.a (a full PGM+GSSAPI build — its pgm_*/gss_* refs have
#      no static archives on noble) instead of our clean source-built
#      4.3.5 in $PREFIX/lib
#   2. the -L directories on that same line (literal dirs only)
#   3. /usr/lib/x86_64-linux-gnu
#   4. $PREFIX/lib/x86_64-linux-gnu
#   5. $PREFIX/lib
#   6. the gcc private dir (libgomp.a / libatomic.a live there, NOT in
#      /usr/lib — the same dir build_static_libs_late.sh's [4] uses)
# Everything else (full paths — e.g. the compat libcuda.so.1, -L, flags,
# Requires: lines, ${libdir} pc-variables) is copied verbatim.
#
# Keep list — names that STAY -l (dynamic by design, see static-README
# "Linking model": the binary is dynamic ONLY against the glibc/C++ runtime
# family + the NVIDIA driver). m/dl/rt/pthread are NOT pinned to the glibc
# .a's: glibc 2.39's static libm.a is BROKEN in the hybrid (dynamic-libc)
# link — its ifunc resolvers (e_log2.o -> __log2_ifunc) reference the
# glibc INTERNAL _dl_x86_cpu_features, which the dynamic libc.so.6 does not
# export (nm -D: 0) and only static libc.a provides (probe 12, 2026-11-27).
# The stub .so's are the intended dynamic providers, and their NEEDED
# entries (libm.so.6 / libdl.so.2 / libpthread.so.0 / librt.so.1) are
# glibc-family, allowed by build_ffmpeg2.sh's post-link gate.
KEEP="c gcc_s stdc++ supc++ c++ m dl rt pthread"
#
# A -l whose .a is found nowhere is left as -l and reported as a WARNING;
# the real gate is build_ffmpeg2.sh's post-link NEEDED allowlist (it
# FATALs if anything beyond libc/libm/libstdc++/libgcc_s/libcuda ends up
# NEEDED), so a missed archive surfaces at the ffmpeg layer in ~80 s, not
# at release time.
#
# Layer-cache note: own Dockerfile layer (COPY+RUN), AFTER the late layer —
# it must run after [4]'s pc patches so the shadow picks up the patched
# libvmaf/whisper/srt/haisrt/x265 values; iterating on it never invalidates
# the deps/rist/late layers.
set -e

export PREFIX="${PREFIX:-/opt/ffmpeg}"
STATICPCS=/opt/staticpcs
GOMPDIR="$(dirname "$(find /usr/lib/gcc -name libgomp.a 2>/dev/null | head -1)")"
test -n "${GOMPDIR}"
GLOBAL_DIRS="/usr/lib/x86_64-linux-gnu ${PREFIX}/lib/x86_64-linux-gnu ${PREFIX}/lib ${GOMPDIR}"

# pkg-config search path WITHOUT the shadow dir (does not exist on a clean
# build, but be explicit so probe re-runs can't read their own previous
# output). If the env var pointed ONLY at the shadow dir (e.g. an ad-hoc
# probe shell that exported it before running this script), the remainder
# is empty — fall back to pkg-config's built-in default paths instead of
# dying with an empty scan (that produced a silently empty shadow tree:
# the first $PREFIX-only pc, kvazaar, then failed in configure).
PCTS="$(printf '%s' "${PKG_CONFIG_PATH}" | tr ':' '\n' | grep -v "^${STATICPCS}$" | paste -sd: -)"
[ -n "${PCTS}" ] || PCTS="$(pkg-config --variable pc_path pkg-config | tr ':' ' ') ${PREFIX}/lib/pkgconfig ${PREFIX}/lib/x86_64-linux-gnu/pkgconfig"
# pkg-config also searches its BUILT-IN default dirs AFTER $PKG_CONFIG_PATH
# (pkgconf's pc_path: /usr/local/lib*/pkgconfig, /usr/share/pkgconfig, ...)
# — the image ENV var does not list all of them, so a pc living only in a
# default dir would be invisible to this scanner while configure's
# pkg-config still finds it and its -l's would pass through UNPINNED.
# (2026-11-27: those dirs held only X.org protocol pcs — no Libs lines —
# but the guard is two lines and covers future apt installs.)
PCTS="${PCTS}:$(pkg-config --variable pc_path pkg-config)"
test -n "${PCTS}"
export PKG_CONFIG_PATH="${PCTS}"

in_keep() {
    local n="$1" k
    for k in ${KEEP}; do
        [ "${n}" = "${k}" ] && return 0
    done
    return 1
}

# rewrite_line KEY TOKENS — sets REW_LINE; bumps REWRITTEN/KEPT/MISSING.
rewrite_line() {
    local key="$1" rest="$2"
    local ldirs="" tok name found d
    # pass 1: collect this line's own -L dirs (literal dirs only), with
    # the pc's own resolved libdir FIRST (header, search dir 1)
    ldirs="${PCLIBDIR}"
    for tok in ${rest}; do
        case "${tok}" in -L[!$]*) ldirs="${ldirs} ${tok#-L}" ;; esac
    done
    REW_LINE="${key}:"
    for tok in ${rest}; do
        case "${tok}" in
        -l*)
            name="${tok#-l}"
            if [[ "${name}" =~ ^[A-Za-z0-9._-]+$ ]] && ! in_keep "${name}"; then
                found=""
                for d in ${ldirs} ${GLOBAL_DIRS}; do
                    if [ -f "${d}/lib${name}.a" ]; then
                        found="${d}/lib${name}.a"
                        break
                    fi
                done
                if [ -n "${found}" ]; then
                    tok="${found}"
                    REWRITTEN=$((REWRITTEN+1))
                else
                    MISSING="${MISSING} -l${name}"
                    KEPT=$((KEPT+1))
                fi
            else
                KEPT=$((KEPT+1))
            fi
            ;;
        esac
        REW_LINE="${REW_LINE} ${tok}"
    done
}

rm -rf "${STATICPCS}"
mkdir -p "${STATICPCS}"

REWRITTEN=0
KEPT=0
MISSING=""
NFILES=0

# collect pcs, first match per basename wins (pkg-config precedence)
PCFILES=""
declare -A SEEN
for D in ${PCTS//:/ }; do
    [ -d "${D}" ] || continue
    for f in "${D}"/*.pc; do
        [ -f "${f}" ] || continue
        b="$(basename "${f}")"
        [ -n "${SEEN[${b}]}" ] && continue
        SEEN[${b}]=1
        PCFILES="${PCFILES} ${f}"
    done
done
test -n "${PCFILES}"

for pc in ${PCFILES}; do
    b="$(basename "${pc}")"
    # this pc's own libdir, resolved from its variable definitions
    # (libdir -> exec_prefix -> prefix; ${var} and $var forms). It is the
    # FIRST search dir for this pc's -l tokens (rewrite_line): without it
    # a pc that says -L${libdir} is blind to its own dir and the pin can
    # land on a same-named distro .a (probe 13: -lzmq -> apt's
    # PGM+GSSAPI build instead of our clean 4.3.5 in $PREFIX/lib).
    # References a variable the pc does not define are left unresolved
    # and the dir is dropped rather than half-resolved.
    PCLIBDIR="$(sed -n 's/^libdir=//p' "${pc}" | head -1)"
    if [ -n "${PCLIBDIR}" ]; then
        ep="$(sed -n 's/^exec_prefix=//p' "${pc}" | head -1)"
        pf="$(sed -n 's/^prefix=//p' "${pc}" | head -1)"
        # NB: the pattern must sit in a QUOTED variable — the nested form
        # ${PCLIBDIR//\${prefix}/${pf}} is MIS-PARSED by bash (the backslash
        # does not protect the nested braces; the pattern degrades to an
        # empty/garbage match and corrupts values that should not be
        # touched — verified by hand before the probe-13 fix).
        pat='${exec_prefix}'
        [ -n "${ep}" ] && PCLIBDIR="${PCLIBDIR//"${pat}"/${ep}}"
        pat='${prefix}'
        [ -n "${pf}" ] && PCLIBDIR="${PCLIBDIR//"${pat}"/${pf}}"
        pat='$exec_prefix'
        [ -n "${ep}" ] && PCLIBDIR="${PCLIBDIR//"${pat}"/${ep}}"
        pat='$prefix'
        [ -n "${pf}" ] && PCLIBDIR="${PCLIBDIR//"${pat}"/${pf}}"
        [[ "${PCLIBDIR}" == *'${'* || "${PCLIBDIR}" == '$'*'/'* ]] && PCLIBDIR=""
    fi
    while IFS= read -r line || [ -n "${line}" ]; do
        case "${line}" in
        # NB: case-sensitive — and the capital-P variant is real, not
        # paranoia: noble's CMake-generated numa.pc/pciaccess.pc spell it
        # `Libs.Private:`, and pkgconf reads field names case-INsensitively
        # (so its --static closure DOES carry them: numa -> -latomic,
        # pciaccess -> -lz). A lowercase-only match here would leave those
        # -l's bare in the shadow. 2026-11-27: in probe 15 both pcs turned
        # out to be dead ends (neither is reached via Requires.private),
        # but the fix costs nothing and covers the next CMake pc.
        Libs:*|Libs.private:*|Libs.Private:*|libs:*|libs.private:*)
            key="${line%%:*}"
            rest="${line#*:}"
            rest="${rest#"${rest%%[![:space:]]*}"}"
            rewrite_line "${key}" "${rest}"
            printf '%s\n' "${REW_LINE}"
            ;;
        *)
            printf '%s\n' "${line}"
            ;;
        esac
    done < "${pc}" > "${STATICPCS}/${b}"
    NFILES=$((NFILES+1))
done

echo "=== static pcs: ${NFILES} pcs -> ${STATICPCS} (${REWRITTEN} -l's pinned to .a paths, ${KEPT} kept as -l/flag) ==="
if [ -n "${MISSING}" ]; then
    echo "WARNING: no .a found for (left as -l, would link dynamic):${MISSING}"
    echo "         (the NEEDED allowlist in build_ffmpeg2.sh is the real gate)"
fi

# Spot-checks that catch a broken shadow tree immediately:
# dav1d/harfbuzz .a's live OUTSIDE /usr/lib and their -L is too late in the
# link line to win an -l search (probe 9's failure mode) — they MUST be
# pinned to the $PREFIX path:
test -f "${STATICPCS}/dav1d.pc"
grep -q "${PREFIX}/lib/x86_64-linux-gnu/libdav1d.a" "${STATICPCS}/dav1d.pc"
grep -q "${PREFIX}/lib/x86_64-linux-gnu/libharfbuzz.a" "${STATICPCS}/harfbuzz.pc"
# probe 13's regression guard: the shadow libzmq.pc must pin OUR
# source-built 4.3.5 (clean: no PGM, no GSSAPI), NOT apt's
# /usr/lib/x86_64-linux-gnu/libzmq.a — that one is a full PGM+GSSAPI
# build whose pgm_*/gss_* refs have no static archives on noble, so
# configure's zmq test link dies on undefined pgm_init/gss_*:
grep -q "${PREFIX}/lib/libzmq.a" "${STATICPCS}/libzmq.pc"
# a plain apt dep must be pinned to its distro .a:
grep -q "/usr/lib/x86_64-linux-gnu/libx264.a" "${STATICPCS}/x264.pc"
# the libvmaf driver .so patch must survive into the shadow verbatim:
grep -q "/usr/local/cuda/compat/libcuda.so.1" "${STATICPCS}/libvmaf.pc"
echo "=== static pcs verified ==="
