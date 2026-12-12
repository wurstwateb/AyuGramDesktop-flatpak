#!/usr/bin/env bash
set -euo pipefail

jobs="${JOBS:-2}"
parallelism="${BUILDKIT_MAX_PARALLELISM:-2}"
builder_name="${BUILDKIT_BUILDER_NAME:-tdesktop-ci-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-$$}"
config_path="$(mktemp)"
dockerfile_path="$(mktemp)"
patched_dockerfile_path="$(mktemp)"
git_retry_snippet_path="$(mktemp)"

cleanup() {
	docker buildx rm "$builder_name" >/dev/null 2>&1 || true
	rm -f "$config_path" "$dockerfile_path" "$patched_dockerfile_path" "$git_retry_snippet_path"
}

trap cleanup EXIT

cat > "$config_path" <<EOF
[worker.oci]
  max-parallelism = $parallelism
EOF

cd Telegram/build/docker/centos_env
bash ../../../../.github/scripts/ci-retry.sh poetry install
docker buildx rm "$builder_name" >/dev/null 2>&1 || true
docker buildx create \
	--name "$builder_name" \
	--driver docker-container \
	--driver-opt network=host \
	--config "$config_path" \
	--use
docker buildx inspect --bootstrap
DEBUG="${DEBUG-}" LTO="${LTO-}" JOBS="$jobs" poetry run gen_dockerfile > "$dockerfile_path"
perl -0pi -e 's{\bgit clone\b}{git-retry clone}g; s{\bgit fetch\b}{git-retry fetch}g; s{curl -sSL}{curl --retry 5 --retry-delay 10 --connect-timeout 30 -fL -sS}g' "$dockerfile_path"
sed -i 's/^git submodule update /git-retry submodule update /' "$dockerfile_path"
if grep -q '^FROM rockylinux:8 AS builder$' "$dockerfile_path"; then
	python3 - "$dockerfile_path" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text()
options = ["dnf", "-y", "--refresh", "--nobest"]
for repo in ("BaseOS", "AppStream", "PowerTools"):
    key = repo.lower()
    options.extend([
        f"--setopt={key}.mirrorlist=",
        f"--setopt={key}.baseurl=https://dl.rockylinux.org/pub/rocky/8/{repo}/$(uname -m)/os/",
    ])
command = " ".join(options) + " install "
if "dnf -y install cmake " not in source:
    sys.exit("Rocky Linux dependency install step changed")
path.write_text(source.replace("dnf -y install ", command))
PY
fi
if [[ "$(uname -m)" == aarch64 ]] && grep -q '^FROM .* AS tlottie$' "$dockerfile_path"; then
	sed -i '/^FROM .* AS tlottie$/,/^EOF$/s/x86_64-unknown-linux-gnu/aarch64-unknown-linux-gnu/g' "$dockerfile_path"
	grep -Fq -- '--target aarch64-unknown-linux-gnu' "$dockerfile_path"
	grep -Fq 'target/aarch64-unknown-linux-gnu/release/libtlottie.a' "$dockerfile_path"
fi
rnnoise_fix='sed -i -e "s|os_support[.]h|common.h|g" -e "s|OPUS_CLEAR|RNN_CLEAR|g" src/vec_neon.h && grep -q "RNN_CLEAR(" src/vec_neon.h && grep -q "define RNN_CLEAR" src/common.h'
RNNOISE_FIX="$rnnoise_fix" perl -0pi -e '
    s{^cd rnnoise$}{cd rnnoise\n$ENV{RNNOISE_FIX}}m
        or s{&& cd rnnoise &&}{&& cd rnnoise && $ENV{RNNOISE_FIX} &&}
        or die "Cannot locate RNNoise build step\n";
' "$dockerfile_path"
cat > "$git_retry_snippet_path" <<'EOF'
RUN cat <<'SCRIPT' > /usr/local/bin/git-retry && chmod +x /usr/local/bin/git-retry
#!/usr/bin/env bash
set -uo pipefail
attempts="${GIT_RETRY_ATTEMPTS:-4}"
delay="${GIT_RETRY_DELAY_SECONDS:-20}"
attempt=1
status=0
while [ "$attempt" -le "$attempts" ]; do
	git "$@"
	status=$?
	if [ "$status" -eq 0 ]; then
		exit 0
	fi
	if [ "$attempt" -eq "$attempts" ]; then
		exit "$status"
	fi
	sleep $((delay * attempt))
	attempt=$((attempt + 1))
done
exit "$status"
SCRIPT
RUN git config --global advice.detachedHead false \
	&& git config --global fetch.parallel 1 \
	&& git config --global submodule.fetchJobs 1 \
	&& git config --global http.version HTTP/1.1 \
	&& git config --global http.lowSpeedLimit 1000 \
	&& git config --global http.lowSpeedTime 60
EOF
awk -v snippet="$git_retry_snippet_path" '
	{ print }
	$0 == "ENV SOURCE_DATE_EPOCH=1" || $0 == "RUN adduser user" {
		if (installed++) next
		while ((getline line < snippet) > 0) {
			print line
		}
		close(snippet)
	}
	END { if (!installed) exit 1 }
' "$dockerfile_path" > "$patched_dockerfile_path"
mv "$patched_dockerfile_path" "$dockerfile_path"
awk '/^RUN cat .*git-retry/ { ready=1 } /^git-retry / && !ready { exit 1 } END { if (!ready) exit 1 }' "$dockerfile_path"
python3 - "$dockerfile_path" <<'PY'
import pathlib
import re
import subprocess
import sys

dockerfile = pathlib.Path(sys.argv[1]).read_text()
blocks = re.findall(r"^RUN [^\n]*<<EOF\n(.*?)^EOF$", dockerfile, re.M | re.S)
for number, block in enumerate(blocks, 1):
    result = subprocess.run(["bash", "-n"], input=block, text=True)
    if result.returncode:
        sys.exit(f"Invalid Dockerfile RUN block {number}: {block.splitlines()[0]}")
print(f"Checked {len(blocks)} Dockerfile RUN blocks")
PY
docker buildx build \
	--builder "$builder_name" \
	--load \
	--progress=plain \
	-t tdesktop:centos_env - < "$dockerfile_path"
