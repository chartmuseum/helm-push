#!/bin/sh
set -eu

# Local development and acceptance tests provide their own binary and manifest.
if [ -n "${HELM_PUSH_PLUGIN_NO_INSTALL_HOOK:-}" ]; then
    echo "Development mode: not downloading versioned release."
    exit 0
fi

cd "${HELM_PLUGIN_DIR:-$(pwd)}"
version=$(sed -n 's/^version: "\([^"]*\)"$/\1/p' plugin.yaml)
if ! printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+-aoksys\.[1-9][0-9]*$'; then
    echo "Expected a pinned downstream release version in plugin.yaml, got: $version" >&2
    exit 1
fi

major=${HELM_MAJOR_VERSION:-}
if [ -z "$major" ]; then
    major=$("${HELM_BIN:-helm}" version --short | sed -n 's/^v\([0-9][0-9]*\).*/\1/p')
fi
case "$major" in
    3|4) ;;
    *) echo "Unsupported Helm major version: $major" >&2; exit 1 ;;
esac

# Our hardened releases currently publish Linux amd64 and arm64 only.
if [ "$(uname -s)" != Linux ]; then
    echo "Downstream release $version supports Linux only." >&2
    exit 1
fi
case "$(uname -m)" in
    x86_64|amd64) arch=amd64 ;;
    aarch64|arm64) arch=arm64 ;;
    *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

base="https://github.com/aoksys-platform-engineering/helm-push/releases/download/v$version"
binary="helm-cm-push-linux-$arch"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

echo "Installing hardened helm-push $version for Helm $major (linux/$arch)"
download() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 "$1" -o "$2"
    else
        wget -q -O "$2" "$1"
    fi
}
download "$base/$binary" "$work/$binary"
download "$base/checksums.txt" "$work/checksums.txt"
# Require exactly one checksum for the requested binary; fail closed.
awk -v n="$binary" '$2 == n || $2 == "*" n { print; count++ } END { if (count != 1) exit 1 }' \
    "$work/checksums.txt" > "$work/selected"
(cd "$work" && sha256sum -c selected)

sed "s/^version: .*/version: \"$version\"/" "testdata/plugin-helm$major.yaml" > "$work/plugin.yaml"
mkdir -p bin
install -m 0755 "$work/$binary" bin/helm-cm-push
install -m 0644 "$work/plugin.yaml" plugin.yaml
