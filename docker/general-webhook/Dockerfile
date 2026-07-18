# Build General Webhook from the pinned submodule revision and bake
# local/general-webhook.yaml as the active routing config.
# Secrets stay in runtime env / secret files — never in this image.

FROM golang:1.26.5-alpine AS build
WORKDIR /src
COPY components/general-webhook/go.mod components/general-webhook/go.sum ./
RUN go mod download
COPY components/general-webhook/ ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/webhook ./cmd/server

FROM alpine:3.22
ARG WEBHOOK_UID=10001
ARG WEBHOOK_GID=10001
RUN apk add --no-cache ca-certificates tzdata wget \
  && addgroup -S -g "${WEBHOOK_GID}" webhook \
  && adduser -S -D -H -u "${WEBHOOK_UID}" -G webhook webhook
WORKDIR /app
COPY --from=build --chown=webhook:webhook /out/webhook /app/webhook
COPY --from=build --chown=webhook:webhook /src/scripts /opt/general-webhook/scripts
# Host routing YAML only (see .dockerignore whitelist). No secrets inside.
COPY --chown=webhook:webhook local/general-webhook.yaml /app/configs/webhooks.yaml
RUN mkdir -p /app/data \
  && chown -R webhook:webhook /app /opt/general-webhook
ENV GOMEMLIMIT=192MiB \
    GOGC=50
USER webhook
EXPOSE 8080
STOPSIGNAL SIGTERM
ENTRYPOINT ["/app/webhook", "-config", "/app/configs/webhooks.yaml"]
