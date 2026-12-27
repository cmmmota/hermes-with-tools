FROM nousresearch/hermes-agent:v1.1.1@sha256:ddd4943cdf27b97202d3d045490bc4413cddfffd7d91ba7b04f06964b977ec6f

# Install gh (GitHub CLI), jq, openscad and the headless-render stack for
# OpenSCAD PNG export. gh is not in Debian, so its apt source is added; the base
# image already ships curl and ca-certificates, and the key is published dearmored,
# so gnupg is not needed. Xvfb supplies the display OpenSCAD insists on and Mesa
# rasterizes on the CPU, so no GPU is needed: libglx-mesa0 is the GLX vendor and
# libgl1-mesa-dri the software DRI modules, neither of which is in openscad's
# dependency tree; xauth is only a Recommends of xvfb, but xvfb-run needs it.
# The package lists and downloads live in BuildKit cache mounts, which never reach
# the image, so a rebuild after a base image bump downloads nothing it already has.
# docker-clean is removed because it deletes the downloads after every install.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    rm -f /etc/apt/apt.conf.d/docker-clean \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update && apt-get install -y --no-install-recommends \
        gh \
        jq \
        openscad \
        xvfb \
        xauth \
        libglx-mesa0 \
        libgl1-mesa-dri
# Build-time smoke test for the render stack: Xvfb gives OpenSCAD a display and
# Mesa's software rasterizer renders on the CPU, so `openscad --render -o out.png`
# works headless. It runs as uid 10000, the pod's uid, because Xvfb creates its
# lock and socket files fresh there, and `timeout` turns a hung X server or
# renderer into a fast, obvious build failure. OpenSCAD exits 0 even when the
# render fails, so the exit code proves nothing: the gate checks the PNG
# signature, the 800x600 dimensions, and a plausible file size instead.
RUN printf 'cube(10);\n' > /tmp/smoke.scad \
    && HOME=/tmp setpriv --reuid=10000 --regid=10000 --clear-groups \
        timeout 120 xvfb-run -a openscad --render --imgsize=800,600 -o /tmp/smoke.png /tmp/smoke.scad \
    && /usr/bin/python3 -c "import struct; d = open('/tmp/smoke.png', 'rb').read(24); assert d[:8] == b'\x89PNG\r\n\x1a\n' and struct.unpack('>II', d[16:24]) == (800, 600), 'smoke render is not an 800x600 PNG'" \
    && size=$(stat -c%s /tmp/smoke.png) && [ "$size" -gt 1024 ] && echo "smoke.png: $size bytes" \
    && rm -rf /tmp/smoke.scad /tmp/smoke.png /tmp/.config /tmp/.X11-unix /tmp/.X*-lock
# kubectl must stay within one minor of the cluster, so it is the release binary
# pinned here (and tracked by Renovate) rather than a pkgs.k8s.io minor channel.
# renovate: datasource=github-releases depName=kubernetes/kubernetes
ARG KUBECTL_VERSION=v1.38.0
RUN url="https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/$(dpkg --print-architecture)/kubectl" \
    && curl -fsSLo /usr/local/bin/kubectl "$url" \
    && echo "$(curl -fsSL "$url.sha256")  /usr/local/bin/kubectl" | sha256sum -c - \
    && chmod 0755 /usr/local/bin/kubectl \
    && kubectl version --client
# gt (gitea-cli) is Gitea's official CLI, the gh of the self-hosted Gitea; tea is
# archived. It is a static release binary checked against the release's
# checksums.txt. In the pod it authenticates from GITEA_TOKEN plus
# GITEA_INSTANCE_URL and never stores them, and `gt auth git-credential` answers
# git's HTTPS pushes from the same token, so no login state lives on the PVC.
# The update notifier is off: uid 10000 cannot replace /usr/local/bin/gt anyway.
# renovate: datasource=gitea-releases depName=gitea/cli
ARG GT_VERSION=v2.3.0
ENV GITEA_CLI_NO_UPDATE_NOTIFIER=1
RUN version="${GT_VERSION#v}" \
    && asset="gitea-cli-${version}-linux-$(dpkg --print-architecture)" \
    && base="https://gitea.com/gitea/cli/releases/download/${GT_VERSION}" \
    && cd /tmp \
    && curl -fsSLO "$base/$asset" \
    && curl -fsSL "$base/checksums.txt" | grep -E "  ${asset}\$" | sha256sum -c - \
    && install -m 0755 "$asset" /usr/local/bin/gt \
    && rm -f "$asset" \
    && gt version
# Skills run uv and uvx directly, but Hermes keeps its pinned copies in a versioned
# tool store dir that is not on PATH. The glob survives upstream uv bumps, and the
# build fails unless it matches exactly one directory.
RUN set -- /opt/hermes/tools/uv-*/ \
    && [ "$#" -eq 1 ] && [ -d "$1" ] \
    && ln -s "${1}uv" "${1}uvx" /usr/local/bin/ \
    && uv --version \
    && uvx --version
# Pre-install Python libraries in the virtual environment and preserve ownership.
# The pinned packages are baked in because the pod runs as uid 10000, where Hermes'
# boot dependency refresh fails, and v0.22.7 no longer reads /opt/data/lazy-packages.
# Only files uv wrote with another owner are changed: a blanket `chown -R` copies
# every venv file into this layer even when the owner is unchanged.
# uv's cache is a BuildKit cache mount on another filesystem, so it copies instead
# of hardlinking.
# firecrawl-py adds maxAge and storeInCache to every scrape, and a self-hosted
# Firecrawl server rejects both with a 400 (firecrawl/firecrawl#6133), which breaks
# web_extract. The two defaults are deleted from the SDK so the server applies its
# own. The build fails unless both lines are found and the SDK then omits them;
# drop this once #6133 is fixed.
ARG FIRECRAWL_CACHE_DEFAULTS='^[[:space:]]+"(max_age": 14400000,|store_in_cache": True)$'
ARG FIRECRAWL_CACHE_CHECK='from firecrawl.v2.types import ScrapeOptions; from firecrawl.v2.utils.validation import prepare_scrape_options as p; d = p(ScrapeOptions(formats=["markdown"])); assert not {"maxAge", "storeInCache"} & d.keys(), d'
RUN --mount=type=cache,target=/root/.cache/uv \
    owner=$(stat -c '%u:%g' /opt/hermes/.venv) \
    && UV_LINK_MODE=copy uv pip install --python /opt/hermes/.venv/bin/python3 \
        "caldav==3.7.0" \
        "hindsight-client==0.10.1" \
        "firecrawl-py==4.53.2" \
        "edge-tts==7.3.1" \
    && set -- /opt/hermes/.venv/lib/python3*/site-packages/firecrawl/v2/utils/validation.py \
    && [ "$#" -eq 1 ] \
    && [ "$(grep -cE "$FIRECRAWL_CACHE_DEFAULTS" "$1")" -eq 2 ] \
    && sed -i -E "/$FIRECRAWL_CACHE_DEFAULTS/d" "$1" \
    && PYTHONDONTWRITEBYTECODE=1 /opt/hermes/.venv/bin/python3 -c "$FIRECRAWL_CACHE_CHECK" \
    && find /opt/hermes/.venv \( ! -user "${owner%:*}" -o ! -group "${owner#*:}" \) \
        -exec chown -h "$owner" {} +
# The claude CLI backs the claude-subscription-directsdk provider plugin, which
# runs Hermes turns on a Claude Pro/Max login. npm's default global prefix sits in
# Hermes' versioned node dir, which is not on PATH, so install under /usr/local.
# The login lives in $HOME/.claude on the PVC; the image only carries the binary,
# and the auto-updater stays off because uid 10000 cannot write /usr/local.
# Its postinstall fetches the native binary, and this npm blocks install scripts
# unless the package is allowed by name. npm's cache is a BuildKit cache mount.
# renovate: datasource=npm depName=@anthropic-ai/claude-code
ARG CLAUDE_CODE_VERSION=2.1.353
ENV DISABLE_AUTOUPDATER=1
RUN --mount=type=cache,target=/root/.npm \
    npm install -g --prefix /usr/local --allow-scripts=@anthropic-ai/claude-code \
        "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
    && claude --version
# agy (Google Antigravity CLI) has no pinned release channel: the official
# installer resolves the latest build from a per-arch manifest and verifies its
# sha512, and the binary self-updates on run. This mirrors that: fetch the
# manifest, check the tarball against its sha512, and install the single
# `antigravity` binary as /usr/local/bin/agy. The installer's `agy install`
# handoff only edits shell profiles for PATH/aliases, which /usr/local/bin
# already covers, so it is skipped. Auth state lives under $HOME on the PVC;
# the image only carries the binary. `agy --version` prints the build version.
RUN case "$(dpkg --print-architecture)" in \
        amd64) platform=linux_amd64 ;; \
        arm64) platform=linux_arm64 ;; \
        *) echo "unsupported arch: $(dpkg --print-architecture)" >&2; exit 1 ;; \
    esac \
    && manifest="$(curl -fsSL "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/${platform}.json")" \
    && url="$(printf '%s' "$manifest" | jq -r .url)" \
    && expected="$(printf '%s' "$manifest" | jq -r .sha512)" \
    && [ -n "$url" ] && [ -n "$expected" ] && [ "$expected" != "null" ] \
    && curl -fsSLo /tmp/agy.tar.gz "$url" \
    && echo "$expected  /tmp/agy.tar.gz" | sha512sum -c - \
    && tar -xzf /tmp/agy.tar.gz -C /tmp antigravity \
    && install -m 0755 /tmp/antigravity /usr/local/bin/agy \
    && rm -f /tmp/agy.tar.gz /tmp/antigravity \
    && agy --version
# Start in the writable data dir, where the gateway's terminal already runs by
# default. In /opt/hermes, uv finds Hermes' own pyproject.toml and tries to build it.
WORKDIR /opt/data
