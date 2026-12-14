# ponytail: otlpreceiver's gomod version can be v1.x while cmd/builder stays on the contrib train (v0.167.0).
OCB_VERSION ?= v$(shell awk '$$1 == "version:" {print $$2; exit}' manifest.yaml)
GO_IMAGE ?= golang:1.26
IMAGE ?= hud-otelcol:dev
ARCH ?= $(shell docker version --format '{{.Server.Arch}}')

# Builds run in a Go container so the only local requirement is Docker.
GO_RUN = docker run --rm -v $(CURDIR):/src -w /src \
	-v hud-otelcol-gomod:/go/pkg/mod -v hud-otelcol-gocache:/root/.cache/go-build \
	-e CGO_ENABLED=0 -e GOFLAGS=-buildvcs=false -e GOOS=linux -e GOARCH=$(ARCH) $(GO_IMAGE)

.PHONY: build image smoke clean

build:
	$(GO_RUN) sh -c 'go install go.opentelemetry.io/collector/cmd/builder@$(OCB_VERSION) && builder --config manifest.yaml && (cd hud-migrate && go build -trimpath -ldflags="-s -w" -o ../_build/hud-migrate .) && chown -R $(shell id -u):$(shell id -g) _build'

image: build
	mkdir -p _build/linux/$(ARCH) && cp _build/hud-otelcol _build/hud-migrate _build/linux/$(ARCH)/ && cp LICENSE _build/
	docker build --platform linux/$(ARCH) -t $(IMAGE) -f Dockerfile _build

smoke: image
	IMAGE=$(IMAGE) ./test/smoke.sh

clean:
	rm -rf _build dist
