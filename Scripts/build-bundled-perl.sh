#!/usr/bin/env bash
set -euo pipefail

# Reproducible build script for Photomuri's standalone, statically-linked arm64 Perl runtime.
# Produces:
#   - Helpers/photomuri-perl   (single Mach-O arm64 executable, zero external dylibs)
#   - Resources/Perl/lib/      (pruned pure-Perl standard library required by ExifTool)
#
# Licensing: Perl 5 is dual-licensed under the Artistic License 1.0 and GPL.
# Photomuri bundles it under the Artistic License 1.0 (see THIRD_PARTY_NOTICES.md).

PERL_VERSION="5.40.2"
PERL_TARBALL="perl-${PERL_VERSION}.tar.gz"
PERL_URL="https://www.cpan.org/src/5.0/${PERL_TARBALL}"
PERL_SHA256="10d4647cfbb543a7f9ae3e5f6851ec49305232ea7621aed24c7cfbb0bef4b70d"

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_ROOT="${TMPDIR:-/tmp}/PhotomuriPerlBuild"
TARBALL_PATH="${BUILD_ROOT}/${PERL_TARBALL}"
SRC_DIR="${BUILD_ROOT}/perl-${PERL_VERSION}"
STAGE_PREFIX="${BUILD_ROOT}/stage"
OUT_BIN_DIR="${REPO_ROOT}/Helpers"
OUT_LIB_DIR="${REPO_ROOT}/Resources/Perl/lib"

mkdir -p "${BUILD_ROOT}"

if [ ! -f "${TARBALL_PATH}" ]; then
  echo "Downloading ${PERL_URL}..."
  curl -fSL --retry 3 "${PERL_URL}" -o "${TARBALL_PATH}"
fi

ACTUAL_SHA256="$(shasum -a 256 "${TARBALL_PATH}" | awk '{print $1}')"
if [ "${ACTUAL_SHA256}" != "${PERL_SHA256}" ]; then
  echo "ERROR: SHA-256 mismatch for ${TARBALL_PATH}"
  echo "  Expected: ${PERL_SHA256}"
  echo "  Actual:   ${ACTUAL_SHA256}"
  exit 1
fi
echo "Verified ${PERL_TARBALL} SHA-256 OK."

rm -rf "${SRC_DIR}" "${STAGE_PREFIX}"
tar -xzf "${TARBALL_PATH}" -C "${BUILD_ROOT}"

SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
MIN_MACOS="15.0"
CPU_COUNT="$(sysctl -n hw.ncpu)"

STATIC_EXTS="Compress/Raw/Zlib Cwd Digest/MD5 Digest/SHA Encode Fcntl File/Glob IO List/Util POSIX PerlIO/encoding PerlIO/via Storable Time/HiRes Time/Piece mro re"

echo "Configuring Perl ${PERL_VERSION} (arm64, static XS, macOS ${MIN_MACOS}+)..."
cd "${SRC_DIR}"
sh Configure -des \
  -Dprefix="${STAGE_PREFIX}" \
  -Dcc="clang" \
  -Dccflags="-arch arm64 -mmacosx-version-min=${MIN_MACOS} -isysroot ${SDK_PATH} -Os" \
  -Dldflags="-arch arm64 -mmacosx-version-min=${MIN_MACOS} -isysroot ${SDK_PATH}" \
  -Doptimize="-Os" \
  -Duseshrplib=false \
  -Uusedl \
  -Uuseithreads \
  -Duserelocatableinc \
  -Dstatic_ext="${STATIC_EXTS}" \
  -Ddynamic_ext=none \
  -Dnonxs_ext="IO/Compress Compress/Zlib" \
  -Ulocincpth \
  -Uloclibpth \
  -Dlibpth="/usr/lib" \
  -Dman1dir=none \
  -Dman3dir=none \
  -Dhtml1dir=none \
  -Dhtml3dir=none

echo "Building Perl ${PERL_VERSION} with ${CPU_COUNT} jobs..."
make -j"${CPU_COUNT}"

echo "Installing to staging prefix..."
make install.perl

mkdir -p "${OUT_BIN_DIR}"
rm -rf "${OUT_LIB_DIR}"
mkdir -p "${OUT_LIB_DIR}"

cp "${STAGE_PREFIX}/bin/perl" "${OUT_BIN_DIR}/photomuri-perl"
chmod 755 "${OUT_BIN_DIR}/photomuri-perl"
strip -x "${OUT_BIN_DIR}/photomuri-perl"

echo "Checking dynamic library dependencies..."
OTOOL_OUT="$(otool -L "${OUT_BIN_DIR}/photomuri-perl")"
echo "${OTOOL_OUT}"
if echo "${OTOOL_OUT}" | tail -n +2 | grep -qvE "^[[:space:]]*/usr/lib/"; then
  echo "ERROR: photomuri-perl links against a non-system library!"
  exit 1
fi

echo "Copying and pruning pure-Perl standard library..."
if [ -d "${STAGE_PREFIX}/lib/perl5/${PERL_VERSION}" ]; then
  cp -R "${STAGE_PREFIX}/lib/perl5/${PERL_VERSION}/." "${OUT_LIB_DIR}/"
else
  cp -R "${STAGE_PREFIX}/lib/${PERL_VERSION}/." "${OUT_LIB_DIR}/"
fi
# Merge architecture-specific pure-Perl files (Config.pm, Config_heavy.pl, etc.) into top-level lib/
ARCH_LIB_DIR="$(find "${OUT_LIB_DIR}" -maxdepth 1 -type d -name "darwin-*" | head -n 1)"
if [ -n "${ARCH_LIB_DIR}" ]; then
  # Remove compiled headers, static libs, and empty auto dirs before merging
  rm -rf "${ARCH_LIB_DIR}/CORE" "${ARCH_LIB_DIR}/auto"
  cp -R "${ARCH_LIB_DIR}/." "${OUT_LIB_DIR}/"
  rm -rf "${ARCH_LIB_DIR}"
fi

# Prune documentation, build tools, test harnesses, and modules unused by ExifTool
find "${OUT_LIB_DIR}" -type f \( -name "*.pod" -o -name "*.a" -o -name "*.h" -o -name "*.bs" -o -name "*.bundle" -o -name "*.dylib" \) -delete
rm -rf \
  "${OUT_LIB_DIR}/pods" \
  "${OUT_LIB_DIR}/App" \
  "${OUT_LIB_DIR}/Archive" \
  "${OUT_LIB_DIR}/CPAN" \
  "${OUT_LIB_DIR}/CPAN.pm" \
  "${OUT_LIB_DIR}/Devel" \
  "${OUT_LIB_DIR}/ExtUtils" \
  "${OUT_LIB_DIR}/HTTP" \
  "${OUT_LIB_DIR}/I18N" \
  "${OUT_LIB_DIR}/IPC" \
  "${OUT_LIB_DIR}/JSON" \
  "${OUT_LIB_DIR}/Locale" \
  "${OUT_LIB_DIR}/Math" \
  "${OUT_LIB_DIR}/Memoize" \
  "${OUT_LIB_DIR}/Memoize.pm" \
  "${OUT_LIB_DIR}/Module" \
  "${OUT_LIB_DIR}/Net" \
  "${OUT_LIB_DIR}/Pod" \
  "${OUT_LIB_DIR}/Search" \
  "${OUT_LIB_DIR}/TAP" \
  "${OUT_LIB_DIR}/Term" \
  "${OUT_LIB_DIR}/Test" \
  "${OUT_LIB_DIR}/Test.pm" \
  "${OUT_LIB_DIR}/Test2" \
  "${OUT_LIB_DIR}/Test2.pm" \
  "${OUT_LIB_DIR}/Text" \
  "${OUT_LIB_DIR}/Thread" \
  "${OUT_LIB_DIR}/Thread.pm" \
  "${OUT_LIB_DIR}/Unicode/Collate" \
  "${OUT_LIB_DIR}/Unicode/Collate.pm" \
  "${OUT_LIB_DIR}/Unicode/UCD.pm" \
  "${OUT_LIB_DIR}/User" \
  "${OUT_LIB_DIR}/autodie" \
  "${OUT_LIB_DIR}/autodie.pm" \
  "${OUT_LIB_DIR}/bignum.pm" \
  "${OUT_LIB_DIR}/bigint.pm" \
  "${OUT_LIB_DIR}/bigrat.pm" \
  "${OUT_LIB_DIR}/encoding" \
  "${OUT_LIB_DIR}/perl5db.pl" \
  "${OUT_LIB_DIR}/unicore/TestProp.pl" \
  "${OUT_LIB_DIR}/unicore/Name.pm" \
  "${OUT_LIB_DIR}/unicore/Name.pl" \
  "${OUT_LIB_DIR}/unicore/UCD.pl" \
  "${OUT_LIB_DIR}/unicore/Blocks.txt" \
  "${OUT_LIB_DIR}/unicore/NamedSequences.txt" \
  "${OUT_LIB_DIR}/unicore/SpecialCasing.txt" \
  "${OUT_LIB_DIR}/unicore/Decomposition.txt"

# Remove any empty directories left after pruning
find "${OUT_LIB_DIR}" -type d -empty -delete

echo "Verifying standalone execution with ExifTool (isolated @INC, empty PATH)..."
env -i PERL5LIB="${REPO_ROOT}/Resources/ExifTool/lib:${OUT_LIB_DIR}" \
  "${OUT_BIN_DIR}/photomuri-perl" -e '
    use strict; use warnings;
    use Compress::Zlib; use Digest::MD5; use Digest::SHA; use Encode;
    use File::Glob; use File::Basename; use File::Spec; use POSIX;
    use Time::HiRes; use Time::Local; use Time::Piece; use IO::File;
    use FileHandle; use Image::ExifTool;
    print "Perl $^V + ExifTool $Image::ExifTool::VERSION OK\n";
    print "INC: " . join(", ", @INC) . "\n";
  '

env -i PERL5LIB="${REPO_ROOT}/Resources/ExifTool/lib:${OUT_LIB_DIR}" \
  "${OUT_BIN_DIR}/photomuri-perl" "${REPO_ROOT}/Resources/ExifTool/exiftool" -ver

echo "Output sizes:"
du -sh "${OUT_BIN_DIR}/photomuri-perl" "${OUT_LIB_DIR}"
echo "Done!"
