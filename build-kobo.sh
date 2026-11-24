#!/bin/sh
set -eu

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$repo_dir"

KOBO_TC=${KOBO_TC:-"$HOME/kobo-toolchains/nickel"}
prefix="$KOBO_TC/x-tools/arm-nickel-linux-gnueabihf"
cc="$prefix/bin/arm-nickel-linux-gnueabihf-gcc"
ar="$prefix/bin/arm-nickel-linux-gnueabihf-ar"
strip_tool="$prefix/bin/arm-nickel-linux-gnueabihf-strip"

if [ ! -x "$cc" ] || [ ! -x "$ar" ] || [ ! -x "$strip_tool" ]; then
    echo "Kobo toolchain not found at: $prefix" >&2
    echo "Set KOBO_TC to a koxtoolchain 'nickel' tree; see BUILD-KOBO.md." >&2
    exit 1
fi

if ! command -v docker >/dev/null 2>&1; then
    echo "docker is required to run the x86-64 Kobo toolchain." >&2
    exit 1
fi

if [ ! -d libs ]; then
    echo "Downloading Plato runtime libraries..."
    ./download.sh 'libs/*'
fi

if [ ! -d thirdparty/mupdf ]; then
    echo "Downloading MuPDF headers..."
    (cd thirdparty && ./download.sh mupdf)
fi

for spec in \
    libz.so.1:libz.so \
    libbz2.so.1.0:libbz2.so \
    libpng16.so.16:libpng16.so \
    libjpeg.so.9:libjpeg.so \
    libopenjp2.so.7:libopenjp2.so \
    libjbig2dec.so.0:libjbig2dec.so \
    libfreetype.so.6:libfreetype.so \
    libharfbuzz.so.0:libharfbuzz.so \
    libgumbo.so.2:libgumbo.so \
    libdjvulibre.so.21:libdjvulibre.so
do
    src=${spec%%:*}
    dst=${spec#*:}
    if [ ! -e "libs/$dst" ] && [ ! -L "libs/$dst" ]; then
        ln -s "$src" "libs/$dst"
    fi
done

echo "Building MuPDF wrapper and Plato with the Kobo toolchain..."
docker run --rm --platform linux/amd64 \
    -v "$repo_dir":/work \
    -v "$KOBO_TC":/tc \
    -w /work \
    -e CARGO_TARGET_DIR=/work/target-koxtc \
    -e CARGO_TARGET_ARM_UNKNOWN_LINUX_GNUEABIHF_LINKER=/tc/x-tools/arm-nickel-linux-gnueabihf/bin/arm-nickel-linux-gnueabihf-gcc \
    rust:1.100-bookworm \
    bash -c '
        set -eu
        export PATH=/usr/local/cargo/bin:$PATH
        rustup target add arm-unknown-linux-gnueabihf >/dev/null 2>&1
        cd /work/mupdf_wrapper
        TARGET_OS=Kobo \
            CC=/tc/x-tools/arm-nickel-linux-gnueabihf/bin/arm-nickel-linux-gnueabihf-gcc \
            AR=/tc/x-tools/arm-nickel-linux-gnueabihf/bin/arm-nickel-linux-gnueabihf-ar \
            ./build.sh
        cd /work
        cargo build --release --locked --target=arm-unknown-linux-gnueabihf -p plato
        /tc/x-tools/arm-nickel-linux-gnueabihf/bin/arm-nickel-linux-gnueabihf-strip \
            -o /work/plato-kobo \
            /work/target-koxtc/arm-unknown-linux-gnueabihf/release/plato
    '

chmod 755 plato-kobo
echo "Built: $repo_dir/plato-kobo"
