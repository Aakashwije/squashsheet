# Build stage. Dependencies are downloaded in their own layer so a source-only
# change does not re-download the module cache.
FROM golang:1.26-alpine AS build

WORKDIR /src

COPY go.mod go.sum ./
RUN go mod download

COPY . .

# CGO is off so the binary is static and can run in a scratch image.
# -trimpath keeps build-machine paths out of the binary.
ARG VERSION=dev
RUN CGO_ENABLED=0 go build \
    -trimpath \
    -ldflags="-s -w -X main.version=${VERSION}" \
    -o /out/api ./cmd/api

# Run the tests inside the image build, so an image that exists is an image
# whose tests passed. Skipped integration tests are still skipped here.
RUN go vet ./... && go test ./...

# Runtime stage. Nothing but the binary and the CA bundle: no shell, no package
# manager, and nothing for an attacker who reaches the container to run.
FROM gcr.io/distroless/static-debian12:nonroot

COPY --from=build /out/api /api

# Distroless "nonroot" is uid 65532. The API needs no writable filesystem, so
# this can run with a read-only root filesystem.
USER nonroot:nonroot

EXPOSE 8080

# The health endpoint is served by the API itself; an orchestrator should probe
# /healthz for liveness and /readyz for readiness. There is no shell here to
# run a HEALTHCHECK command, which is deliberate.
ENTRYPOINT ["/api"]
