# P1 skeleton: listen on 2375 and forward allowlisted Docker observe APIs
# to the mounted docker.sock. Full allowlist enforcement lands in P3.
#
# Until P3 lands, this image refuses to start so a skeleton deploy cannot
# accidentally expose an unrestricted Docker API.

FROM alpine:3.22
RUN apk add --no-cache ca-certificates
COPY docker/docker-api-proxy/entrypoint.sh /entrypoint.sh
RUN chmod 0555 /entrypoint.sh
EXPOSE 2375
USER nobody
ENTRYPOINT ["/entrypoint.sh"]
