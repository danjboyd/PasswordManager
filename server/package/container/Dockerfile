# The server, from its Debian package, without the database and proxy beside it.
# Build it with build.sh, which puts the package here.
FROM docker.io/library/debian:trixie-slim
COPY vaultserver.deb /tmp/
# What the package needs, but for what the other two containers do.
RUN set -eu; apt-get update -q; \
  dpkg-deb -f /tmp/vaultserver.deb Depends | tr ',' '\n' | sed 's/(.*//; s/ //g' | grep -vxE 'postgresql|caddy' >/tmp/needs; \
  apt-get install -y -q --no-install-recommends ca-certificates $(cat /tmp/needs); \
  dpkg -i --force-depends /tmp/vaultserver.deb; \
  rm -rf /tmp/* /var/lib/apt/lists/*; \
  install -d -o vaultserver -g vaultserver -m 700 /var/lib/vaultserver/backups; \
  install -d -o vaultserver -g vaultserver -m 755 /etc/vault-proxy /etc/vaultserver/own
COPY vaultserver-container /usr/local/bin/vaultserver-container
ENV VAULTSERVER_CONTAINER=1 ARLEN_DATABASE_URL="host=/var/run/postgresql dbname=vaultserver user=vaultserver"
USER vaultserver
WORKDIR /var/lib/vaultserver
VOLUME /var/lib/vaultserver
ENTRYPOINT ["vaultserver-container"]
CMD ["serve"]
