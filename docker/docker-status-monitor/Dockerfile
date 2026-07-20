# Host + container resource/lifecycle monitor.
# Talks to docker-api-proxy over docker-observe; alerts via general-webhook.
# Consumes Docker /events for destroy and other lifecycle signals.

FROM golang:1.26.5-alpine@sha256:0178a641fbb4858c5f1b48e34bdaabe0350a330a1b1149aabd498d0699ff5fb2 AS build
WORKDIR /src
COPY docker/docker-status-monitor/go.mod ./
COPY docker/docker-status-monitor/*.go ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/docker-status-monitor .

FROM alpine:3.22@sha256:14358309a308569c32bdc37e2e0e9694be33a9d99e68afb0f5ff33cc1f695dce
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
