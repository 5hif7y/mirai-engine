#!/usr/bin/env bash
set -eo pipefail
RUNNER_TEMP=${RUNNER_TEMP:-/tmp}
ODIN_RELEASE=dev-2026-12
case "${RUNNER_OS:-Linux}" in
  Windows)
    name="odin-windows-amd64-$ODIN_RELEASE.zip"
    sha256=d2eb99e47200927217e45a7be8de807178bf635111ff43041795290fa2ddaea8 ;;
  Linux)
    name="odin-linux-amd64-$ODIN_RELEASE.tar.gz"
    sha256=ba6a84b22abf05827792352b859a573ddca5c25c7fd1743ca9194609b11fec01 ;;
  macOS)
    name="odin-macos-arm64-$ODIN_RELEASE.tar.gz"
    sha256=bb143e9cfcab34212fe431d40d8b728d75e6d1fd6491d7c0fa91cf97e07ec1fe ;;
  *) exit 1 ;;
esac
archive="$RUNNER_TEMP/$name"
curl -fsSL -o "$archive" "https://github.com/odin-lang/Odin/releases/download/$ODIN_RELEASE/$name"
sum=$(command -v sha256sum || echo "shasum -a 256")
(cd "$RUNNER_TEMP" && echo "$sha256  $name" | $sum -c -)
mkdir -p "$RUNNER_TEMP/odin" .deps/odin
if [ "${RUNNER_OS:-Linux}" = Windows ]; then
  7z x -bd -o"$RUNNER_TEMP/odin" "$archive" > /dev/null
else
  tar -xzf "$archive" -C "$RUNNER_TEMP/odin"
fi
compiler=$(find "$RUNNER_TEMP/odin" -maxdepth 3 -type f \( -name odin -o -name odin.exe \) | head -n 1)
mv "$(dirname "$compiler")" .deps/odin/dist
.deps/odin/dist/odin version
