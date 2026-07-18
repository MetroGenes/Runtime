# Allowlisted Docker Engine observe API proxy.
# Only GET/HEAD on ping/version/info/containers/events/stats paths.

FROM golang:1.22-alpine AS build
WORKDIR /src
COPY docker/docker-api-proxy/go.mod ./
COPY docker/docker-api-proxy/*.go ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/docker-api-proxy .

FROM alpine:3.22
RUN apk add --no-cache ca-certificates wget
COPY --from=build /out/docker-api-proxy /usr/local/bin/docker-api-proxy
USER nobody
EXPOSE 2375
ENTRYPOINT ["/usr/local/bin/docker-api-proxy"]
