# Multi-stage build for the Sitzplatz-App.
# Works with podman build and docker build (Containerfile == Dockerfile).
#
# Cross-Build für Lab-VMs (Hetzner cx33 = x86_64):
#   podman build --platform=linux/amd64 -t sitzplatz:0.1 .
#
# Lokal (Apple Silicon arm64):
#   podman build -t sitzplatz:0.1 .

FROM docker.io/library/golang:1.22-alpine AS build
WORKDIR /src
COPY go.mod ./
COPY main.go ./
COPY static/ ./static/
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/sitzplatz .

FROM docker.io/library/alpine:3.19
RUN adduser -D -u 1000 sitzplatz \
    && mkdir -p /data \
    && chown sitzplatz:sitzplatz /data
COPY --from=build /out/sitzplatz /usr/local/bin/sitzplatz
USER sitzplatz
EXPOSE 8080
VOLUME ["/data"]
ENTRYPOINT ["/usr/local/bin/sitzplatz"]
