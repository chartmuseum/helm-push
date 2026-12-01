#!/bin/sh
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/tools" "$work/assets"
version=$(sed -n 's/^version: "\([^"]*\)"$/\1/p' "$repo/plugin.yaml")
for arch in amd64 arm64; do
    printf '#!/bin/sh\necho hardened-%s\n' "$arch" > "$work/assets/helm-cm-push-linux-$arch"
done
(cd "$work/assets" && sha256sum helm-cm-push-linux-* > checksums.txt)
cat > "$work/tools/curl" <<'MOCK'
#!/bin/sh
set -eu
while [ "$#" -gt 0 ]; do
    case "$1" in
        --retry) shift 2 ;;
        -o) output=$2; shift 2 ;;
        https://*) url=$1; shift ;;
        *) shift ;;
    esac
done
case "$url" in
    "https://github.com/aoksys-platform-engineering/helm-push/releases/download/v$TEST_VERSION/"*) ;;
    *) echo "Unexpected release URL: $url" >&2; exit 1 ;;
esac
cp "$TEST_ASSETS/${url##*/}" "$output"
MOCK
cat > "$work/tools/uname" <<'MOCK'
#!/bin/sh
case "$1" in
    -s) echo Linux ;;
    -m) echo "$TEST_ARCH" ;;
    *) exit 1 ;;
esac
MOCK
cat > "$work/tools/helm" <<'MOCK'
#!/bin/sh
echo "v$TEST_MAJOR.0.0"
MOCK
chmod +x "$work/tools/"*
export PATH="$work/tools:$PATH" TEST_VERSION="$version" TEST_ASSETS="$work/assets"
export HELM_BIN="$work/tools/helm"
unset HELM_PUSH_PLUGIN_NO_INSTALL_HOOK HELM_MAJOR_VERSION
for major in 3 4; do
    for arch in amd64 arm64; do
        export TEST_MAJOR="$major" TEST_ARCH="$arch"
        export HELM_PLUGIN_DIR="$work/plugin-$major-$arch"
        mkdir -p "$HELM_PLUGIN_DIR"
        cp "$repo/plugin.yaml" "$HELM_PLUGIN_DIR/"
        cp -R "$repo/testdata" "$HELM_PLUGIN_DIR/"
        sh "$repo/scripts/install_plugin.sh"
        test "$("$HELM_PLUGIN_DIR/bin/helm-cm-push")" = "hardened-$arch"
        grep -Fx "version: \"$version\"" "$HELM_PLUGIN_DIR/plugin.yaml"
        if [ "$major" = 4 ]; then
            grep -Fx 'type: cli/v1' "$HELM_PLUGIN_DIR/plugin.yaml"
        else
            grep -Fx 'downloaders:' "$HELM_PLUGIN_DIR/plugin.yaml"
        fi
    done
done
# A mismatching checksum must not result in an installed executable.
printf 'tampered\n' > "$work/assets/helm-cm-push-linux-amd64"
export TEST_MAJOR=4 TEST_ARCH=amd64 HELM_PLUGIN_DIR="$work/bad"
mkdir -p "$HELM_PLUGIN_DIR"
cp "$repo/plugin.yaml" "$HELM_PLUGIN_DIR/"
cp -R "$repo/testdata" "$HELM_PLUGIN_DIR/"
if sh "$repo/scripts/install_plugin.sh"; then
    echo 'Checksum mismatch unexpectedly accepted' >&2
    exit 1
fi
test ! -e "$HELM_PLUGIN_DIR/bin/helm-cm-push"
echo 'Downstream installer tests passed.'
