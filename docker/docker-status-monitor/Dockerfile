# Host + container resource/lifecycle monitor.
# Talks to docker-api-proxy over docker-observe; alerts via general-webhook.
# Consumes Docker /events for destroy and other lifecycle signals.

FROM golang:1.22-alpine AS build
WORKDIR /src
COPY docker/docker-status-monitor/go.mod ./
COPY docker/docker-status-monitor/*.go ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/docker-status-monitor .

FROM alpine:3.22
ARG RUNTIME_UID=10002
ARG RUNTIME_GID=10002
RUN apk add --no-cache ca-certificates wget \
  && addgroup -S -g "${RUNTIME_GID}" runtime \
  && adduser -S -D -H -u "${RUNTIME_UID}" -G runtime runtime \
  && mkdir -p /var/lib/runtime-status \
  && chown runtime:runtime /var/lib/runtime-status
COPY --from=build /out/docker-status-monitor /usr/local/bin/docker-status-monitor
USER runtime
EXPOSE 8081
ENTRYPOINT ["/usr/local/bin/docker-status-monitor"]
