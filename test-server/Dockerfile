# Throwaway test server for the launcher POC. Third-party code (Spirit-PTCGO, GPL-3.0).
# Image holds server logic only; card art is bind-mounted at runtime (see compose.yaml).

# ---- stage 1: fetch pinned upstream, strip everything not needed to run ----
FROM python:3.12-slim AS src
ARG SPIRIT_COMMIT=633f5e073b2a89a8c9b4357c59d3cb4a4f36b9be
ADD https://github.com/Bratah123/Spirit-PTCGO/archive/${SPIRIT_COMMIT}.tar.gz /tmp/spirit.tgz
RUN mkdir /srv/spirit \
 && tar -xzf /tmp/spirit.tgz -C /srv/spirit --strip-components=1 \
 && cd /srv/spirit \
 && rm -rf spirit/assets/cards gallery tests tools deploy .github sql README.md run.sh run.bat

# Local patch: behind Docker NAT the client looks "private", so upstream hands back the
# container-internal IP as the login reconnect endpoint. Always return PUBLIC_HOST instead.
# The greps fail the build if upstream changes and the patch no longer applies.
RUN f=/srv/spirit/spirit/packets/handlers/handshake.py \
 && pat='if ipaddress.ip_address(self.client.addr\[0\]).is_private:' \
 && [ "$(grep -c "$pat" "$f")" -eq 1 ] \
 && sed -i "s/$pat/if False:  # patched: see Dockerfile/" "$f" \
 && [ "$(grep -c 'if False:  # patched' "$f")" -eq 1 ] \
 && python -m py_compile "$f"

# ---- stage 2: build Python deps (UnityPy has no aarch64 wheel; needs a compiler) ----
FROM python:3.12-slim AS deps
RUN apt-get update \
 && apt-get install -y --no-install-recommends g++ gcc libc6-dev \
 && rm -rf /var/lib/apt/lists/*
COPY --from=src /srv/spirit/requirements.txt /requirements.txt
RUN python -m venv /opt/venv \
 && /opt/venv/bin/pip install --no-cache-dir -r /requirements.txt

# ---- stage 3: runtime (no compiler) ----
FROM python:3.12-slim
RUN useradd --create-home --shell /usr/sbin/nologin spirit \
 && mkdir -p /srv/spirit-state /srv/spirit-cache /srv/spirit/spirit/assets/cards \
 && chown spirit:spirit /srv/spirit /srv/spirit-state /srv/spirit-cache
COPY --from=deps /opt/venv /opt/venv
COPY --from=src --chown=spirit:spirit /srv/spirit /srv/spirit
COPY --chmod=0755 entrypoint.sh /entrypoint.sh
USER spirit
WORKDIR /srv/spirit
ENV PATH=/opt/venv/bin:$PATH \
    PYTHONPATH=/srv/spirit \
    SPIRIT_BUNDLE_DISK_CACHE_DIR=/srv/spirit-cache
EXPOSE 8000 39389
ENTRYPOINT ["/entrypoint.sh"]
