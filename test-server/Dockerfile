# Throwaway test server for the launcher POC. Third-party code (Spirit-PTCGO, GPL-3.0).
# Image holds server logic only; card art is bind-mounted at runtime (see compose.yaml).

# ---- stage 1: fetch pinned upstream, strip everything not needed to run ----
FROM python:3.12-slim AS src
ARG SPIRIT_COMMIT=633f5e073b2a89a8c9b4357c59d3cb4a4f36b9be
ADD https://github.com/Bratah123/Spirit-PTCGO/archive/${SPIRIT_COMMIT}.tar.gz /tmp/spirit.tgz
RUN mkdir /srv/spirit \
 && tar -xzf /tmp/spirit.tgz -C /srv/spirit --strip-components=1 \
 && cd /srv/spirit \
 && rm -rf spirit/assets/cards gallery tests tools re_tools deploy .github sql README.md run.sh run.bat

# ---- stage 2: runtime ----
FROM python:3.12-slim
RUN useradd --create-home --shell /usr/sbin/nologin spirit \
 && mkdir -p /srv/spirit-state /srv/spirit-cache /srv/spirit/spirit/assets/cards \
 && chown spirit:spirit /srv/spirit-state /srv/spirit-cache
COPY --from=src --chown=spirit:spirit /srv/spirit /srv/spirit
RUN pip install --no-cache-dir -r /srv/spirit/requirements.txt
COPY --chmod=0755 entrypoint.sh /entrypoint.sh
USER spirit
WORKDIR /srv/spirit
ENV PYTHONPATH=/srv/spirit \
    SPIRIT_BUNDLE_DISK_CACHE_DIR=/srv/spirit-cache
EXPOSE 8000 39389
ENTRYPOINT ["/entrypoint.sh"]
