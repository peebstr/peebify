#!/usr/bin/env bash
# build.sh                 builds peebify-osu.ndp, which releases include as it is
# build.sh --check [file]  builds it and compares it to that file, or to the one here
set -euo pipefail

file=${2:-$(dirname "$0")/peebify-osu.ndp}
file=$(cd "$(dirname "$file")" && pwd)/$(basename "$file")
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

get() {
    echo "Downloading $2"
    curl -sSfL --retry 3 "$2" -o "$work/$1.tar.gz"
    echo "$3  $work/$1.tar.gz" | shasum -a 256 -c - > /dev/null
    mkdir "$work/$1"
    tar -xzf "$work/$1.tar.gz" -C "$work/$1" --strip-components 1
    rm "$work/$1.tar.gz"
}
go=https://go.dev/dl/go1.27.5
tinygo=https://github.com/tinygo-org/tinygo/releases/download/v0.45.0/tinygo0.45.0
binaryen=https://github.com/WebAssembly/binaryen/releases/download/version_134.a/binaryen-version_134.a
# Another version of a tool gives another file.
case "$(uname -sm)" in
"Darwin arm64")
    get go $go.darwin-arm64.tar.gz fc3e42ad253316ca380b8c79650e5949a2070035240bcba14020400eef19d2b0
    get tinygo $tinygo.darwin-arm64.tar.gz 3feb25a3f5c0a9f95351724bd587611ff80fba29a6e26100d777ff8fe5c513a7
    get binaryen $binaryen-arm64-macos.tar.gz 59b85a599916ea2956cf2cd83d7daf26911b3aa695c2102bb1daf39b818d732c ;;
"Linux x86_64")
    get go $go.linux-amd64.tar.gz 174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91
    get tinygo $tinygo.linux-amd64.tar.gz a8557e525b8b125b02ca52b6ece5ec3bd9bda8e6d9a04321a3b3a9c5c82bc8a8
    get binaryen $binaryen-x86_64-linux.tar.gz 1d36402f83ccef82f7d53ed5cc4a1f55b73b4e9e141e469397cdcdc33d46f6dd ;;
*) echo "This needs a Mac with Apple silicon, or Linux on x86-64." >&2; exit 1 ;;
esac
export PATH="$work/go/bin:$work/tinygo/bin:$work/binaryen/bin:$PATH" WASMOPT="$work/binaryen/bin/wasm-opt"
export GOROOT="$work/go" GOPATH="$work/gopath" GOCACHE="$work/cache" GOTOOLCHAIN=local GOFLAGS=-modcacherw

go test ./...
mkdir "$work/new"
tinygo build -o "$work/new/plugin.wasm" -target wasip1 -buildmode=c-shared -opt=z -no-debug .
cp manifest.json "$work/new"

if [ "${1:-}" = --check ]; then
    # The zip itself can differ between systems, so this compares what's in it.
    mkdir "$work/old"
    unzip -q "$file" -d "$work/old"
    if ! diff -r "$work/old" "$work/new"; then
        echo "$file does not match the source." >&2
        exit 1
    fi
    echo "$file matches the source."
else
    rm -f peebify-osu.ndp
    (cd "$work/new" && touch -t 202601010000 manifest.json plugin.wasm && zip -qX9 "$file" manifest.json plugin.wasm)
fi
