FROM debian:bookworm-slim AS builder

ENV PGPOOL_VER=4_7_3
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl build-essential bison flex libssl-dev libpq-dev \
        autoconf automake libtool \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL "https://github.com/pgpool/pgpool2/archive/refs/tags/V${PGPOOL_VER}.tar.gz" -o /tmp/pgpool.tar.gz \
    && mkdir -p /usr/src/pgpool \
    && tar -xzf /tmp/pgpool.tar.gz -C /usr/src/pgpool --strip-components=1 \
    && cd /usr/src/pgpool \
    && autoreconf -fi \
    && ./configure --prefix=/opt/pgpool-II --with-openssl \
    && make -j"$(nproc)" \
    && make install \
    && rm -rf /usr/src/pgpool /tmp/pgpool.tar.gz

FROM debian:bookworm-slim

ENV PGPOOL_INSTALL_DIR=/opt/pgpool-II
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl libpq5 libssl3 postgresql-client bash openssl procps \
    && curl -fsSL "https://download.docker.com/linux/static/stable/x86_64/docker-27.5.1.tgz" -o /tmp/docker.tgz \
    && tar -xzf /tmp/docker.tgz --strip-components=1 -C /tmp docker/docker \
    && mv /tmp/docker /usr/local/bin/docker-static \
    && chmod 755 /usr/local/bin/docker-static \
    && rm -rf /tmp/docker.tgz /var/lib/apt/lists/* \
    && mkdir -p /var/run/pgpool /var/log/pgpool /opt/pgpool-II/etc

COPY --from=builder /opt/pgpool-II /opt/pgpool-II
COPY entrypoint.sh /opt/pgpool-II/bin/entrypoint.sh
RUN chmod +x /opt/pgpool-II/bin/entrypoint.sh

ENV PATH="/opt/pgpool-II/bin:${PATH}"
ENTRYPOINT ["/opt/pgpool-II/bin/entrypoint.sh"]
