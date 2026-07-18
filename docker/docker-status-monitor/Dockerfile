# P1 skeleton for docker-status-monitor.
# P3 implements CPU/MEM, lifecycle, health/OOM via docker-api-proxy.

FROM alpine:3.22
ARG RUNTIME_UID=10002
ARG RUNTIME_GID=10002
RUN addgroup -S -g "${RUNTIME_GID}" runtime \
  && adduser -S -D -H -u "${RUNTIME_UID}" -G runtime runtime \
  && mkdir -p /var/lib/runtime-status \
  && chown runtime:runtime /var/lib/runtime-status
COPY docker/docker-status-monitor/entrypoint.sh /entrypoint.sh
RUN chmod 0555 /entrypoint.sh
USER runtime
ENTRYPOINT ["/entrypoint.sh"]
