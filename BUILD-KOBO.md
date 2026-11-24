# Building Plato for Kobo

This branch (`elipsa-2e`) carries the Kobo/Elipsa 2E patches. The binary is built
with Kobo's older glibc, not the host compiler.

## Requirements

- Docker
- The koxtoolchain `nickel` toolchain (x86-64 Linux binaries)
- Network access on the first build, or a copy of `libs/` and `thirdparty/mupdf/`

The build script uses `rust:1.100-bookworm` under `linux/amd64`, because the
Kobo toolchain binaries are Linux x86-64.

### Install the Kobo toolchain

```sh
mkdir -p "$HOME/kobo-toolchains/nickel"
curl -L -o /tmp/nickel.tar.zst \
  https://github.com/koreader/koxtoolchain/releases/download/2026.08/nickel.tar.zst
tar --zstd -xf /tmp/nickel.tar.zst -C "$HOME/kobo-toolchains/nickel"
export KOBO_TC="$HOME/kobo-toolchains/nickel"
```

Expected compiler path:

```text
$KOBO_TC/x-tools/arm-nickel-linux-gnueabihf/bin/arm-nickel-linux-gnueabihf-gcc
```

## Build

```sh
./build-kobo.sh
```

The first run downloads the release `libs/` and MuPDF headers using the
upstream `download.sh` scripts, builds the MuPDF wrapper, compiles Plato, and
strips the result.

Output:

```text
./plato-kobo
```

`libs/`, `thirdparty/mupdf/`, `target-koxtc/`, and `plato-kobo` are ignored by
Git. To build offline, copy `libs/` and `thirdparty/mupdf/` from another build
tree before running the script.

## Install on the device

With the Kobo mounted at `/Volumes/KOBOeReader`:

```sh
cp plato-kobo /Volumes/KOBOeReader/.adds/plato/plato
chmod 755 /Volumes/KOBOeReader/.adds/plato/plato

cp contrib/plato.sh contrib/bt-remote.sh /Volumes/KOBOeReader/.adds/plato/
chmod 755 /Volumes/KOBOeReader/.adds/plato/plato.sh \
          /Volumes/KOBOeReader/.adds/plato/bt-remote.sh

mkdir -p /Volumes/KOBOeReader/.adds/plato/icons
cp icons/lock.svg /Volumes/KOBOeReader/.adds/plato/icons/lock.svg
```

Do not overwrite `Settings.toml`, `.reading-states/`, or the user's books.
Eject before disconnecting:

```sh
diskutil eject /Volumes/KOBOeReader
```

## Updating to a newer Plato

The upstream project is <https://github.com/baskerville/plato>.

```sh
git remote add upstream https://github.com/baskerville/plato.git
git fetch upstream --tags
git switch elipsa-2e
git rebase upstream/<new-tag>
```

Resolve conflicts, then rebuild with `./build-kobo.sh`. Keep the Kobo branch
focused: rebase the feature commits rather than merging unrelated upstream work.

## Feature commits on this branch

- `80c26d8` Bluetooth remote hotplug and page-turn input
- `29064e8` Reader menu commands and Bluetooth helper scripts
- `d480402` One-tap touchscreen lock button in the top bar
- `d379c44` Persistent reader header/footer and daily reading time
- `e511bdf` Reader bar hit-testing and duplicate bar toggles
- `aee4c63` Font & Layout toolbar control
- `b06ba0d` Offset reader content into the visible area
- `f84a736` Repaint reader bars after rotation
- `b4eba4e` Force Justify over book CSS alignment
- `6a133c4` Make the Bluetooth helper executable

The base import is `b6c65a1`.
