# Allowlisted Docker Engine observe API proxy.
# Only GET/HEAD on ping/version/info/containers/events/stats paths.

FROM golang:1.26.5-alpine@sha256:0178a641fbb4858c5f1b48e34bdaabe0350a330a1b1149aabd498d0699ff5fb2 AS build
WORKDIR /src
COPY docker/docker-api-proxy/go.mod ./
COPY docker/docker-api-proxy/*.go ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/docker-api-proxy .

FROM alpine:3.22@sha256:14358309a308569c32bdc37e2e0e9694be33a9d99e68afb0f5ff33cc1f695dce
RUN apk add --no-cache ca-certificates wget
COPY --from=build /out/docker-api-proxy /usr/local/bin/docker-api-proxy
USER nobody
EXPOSE 2375
ENTRYPOINT ["/usr/local/bin/docker-api-proxy"]
