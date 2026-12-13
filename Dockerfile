FROM --platform=$BUILDPLATFORM debian:trixie-slim AS build

ARG SANDOPOLIS_GIT_BRANCH=unknown
ARG SANDOPOLIS_GIT_HASH=unknown
ARG SANDOPOLIS_BUILD_TIME=unknown

WORKDIR /src

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    xz-utils \
    jq \
    && rm -rf /var/lib/apt/lists/*

COPY build.zig.zon ./

RUN set -eux; \
    zig_version="$(sed -n 's/.*\.minimum_zig_version = "\(.*\)".*/\1/p' build.zig.zon)"; \
    if [ -z "${zig_version}" ]; then \
        echo "Failed to read minimum_zig_version from build.zig.zon" >&2; \
        exit 1; \
    fi; \
    case "$(uname -m)" in \
        x86_64|amd64) zig_arch="x86_64" ;; \
        aarch64|arm64) zig_arch="aarch64" ;; \
        *) echo "Unsupported build architecture: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    curl -fL "https://ziglang.org/download/index.json" -o /tmp/zig-index.json; \
    tarball_url="$(jq -r --arg v "${zig_version}" --arg k "${zig_arch}-linux" '.[$v][$k].tarball' /tmp/zig-index.json)"; \
    expected_sha="$(jq -r --arg v "${zig_version}" --arg k "${zig_arch}-linux" '.[$v][$k].shasum' /tmp/zig-index.json)"; \
    if [ -z "${tarball_url}" ] || [ "${tarball_url}" = "null" ] || [ -z "${expected_sha}" ] || [ "${expected_sha}" = "null" ]; then \
        echo "Could not find tarball/SHA256 for ${zig_arch}-linux Zig ${zig_version} in index" >&2; \
        exit 1; \
    fi; \
    curl -fL "${tarball_url}" -o /tmp/zig.tar.xz; \
    echo "${expected_sha}  /tmp/zig.tar.xz" | sha256sum -c -; \
    mkdir -p /opt/zig; \
    tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1; \
    rm -f /tmp/zig.tar.xz /tmp/zig-index.json; \
    ln -s /opt/zig/zig /usr/local/bin/zig

COPY build.zig ./
COPY src/ src/
COPY docs/assets/licenses/THIRD-PARTY-LICENSES.txt docs/assets/licenses/
RUN --mount=type=cache,target=/root/.cache/zig \
    zig build wasm \
    -Dgit-branch="${SANDOPOLIS_GIT_BRANCH}" \
    -Dgit-hash="${SANDOPOLIS_GIT_HASH}" \
    -Dbuild-time="${SANDOPOLIS_BUILD_TIME}"

COPY docs/assets/overlays/crt/ /tmp/overlays/crt/
COPY docs/assets/overlays/genesis/ /tmp/overlays/genesis/
RUN set -eux; \
    mkdir -p /out/img; \
    for f in /tmp/overlays/crt/*.png /tmp/overlays/genesis/*.png; do \
        target="/out/img/$(basename "$f")"; \
        if [ -e "$target" ]; then \
            echo "Overlay name collision: $f and existing $target" >&2; \
            exit 1; \
        fi; \
        cp "$f" "$target"; \
    done

# Pinned to a specific minor for reproducibility; bump deliberately when needed.
# A SHA digest pin (FROM nginx:1.27-alpine@sha256:...) would be even tighter.
FROM nginx:1.27-alpine

RUN mkdir -p /usr/share/nginx/html/fonts /usr/share/nginx/html/img
COPY web/*.html web/*.js /usr/share/nginx/html/
COPY src/frontend/fonts/ttf/JetBrainsMono-*.ttf /usr/share/nginx/html/fonts/
COPY --from=build /out/img/ /usr/share/nginx/html/img/
COPY --from=build /src/zig-out/web/sandopolis.wasm /src/zig-out/web/THIRD-PARTY-LICENSES.txt /usr/share/nginx/html/

# Pre-compress static assets so nginx can serve them via gzip_static. Keeps the
# original alongside (-k) so clients without gzip support still work.
RUN find /usr/share/nginx/html -type f \( \
        -name "*.wasm" -o -name "*.js" -o -name "*.html" -o -name "*.ttf" \
    \) -exec gzip -9 -k -f {} \;

# Minimal nginx site config with gzip_static enabled. Replaces the default.
RUN printf '%s\n' \
    'server {' \
    '    listen 80;' \
    '    server_name _;' \
    '    root /usr/share/nginx/html;' \
    '    index index.html;' \
    '    gzip_static on;' \
    '    gzip_vary on;' \
    '    location / { try_files $uri $uri/ =404; }' \
    '}' > /etc/nginx/conf.d/default.conf

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD wget --spider -q http://127.0.0.1/ || exit 1

EXPOSE 80

CMD ["nginx", "-g", "daemon off;"]
