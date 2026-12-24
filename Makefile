SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c

LINT_VERSION := 2.16.0
LINT_SHA256 := 9bb2f6f4a1d527a30f4dbf185efcb6435e86578f3bef62eb0a476467ca15e758
LINT := bin/golangci-lint-$(LINT_VERSION)

LDFLAGS = -X main.commit=$$(git rev-parse HEAD) -X main.buildTime=$$(date -u +%Y-%m-%dT%H:%M:%SZ)

.PHONY: check fmt vet lint unit build e2e tools

check: fmt vet lint unit

fmt:
	@out=$$(gofmt -l .); if [[ -n "$$out" ]]; then echo "needs gofmt:"; echo "$$out"; exit 1; fi

vet:
	go mod tidy -diff
	go vet -tags e2e ./...

lint: $(LINT)
	$(LINT) run ./...

unit:
	CGO_ENABLED=1 go test -race ./...

build:
	CGO_ENABLED=0 go build -trimpath -ldflags "$(LDFLAGS)" -o bin/minilambda ./cmd/minilambda

e2e: build
	MINILAMBDA_BIN=$(CURDIR)/bin/minilambda go test -tags e2e -count=1 -v ./test/e2e

tools: $(LINT)

# Linux on amd64 only, which covers CI and WSL.
$(LINT):
	@mkdir -p bin
	@tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	name=golangci-lint-$(LINT_VERSION)-linux-amd64; \
	curl -fsSL -o "$$tmp/lint.tar.gz" https://github.com/golangci/golangci-lint/releases/download/v$(LINT_VERSION)/$$name.tar.gz; \
	echo "$(LINT_SHA256)  $$tmp/lint.tar.gz" | sha256sum -c -; \
	tar -xzf "$$tmp/lint.tar.gz" -C "$$tmp" --strip-components=1 $$name/golangci-lint; \
	mv "$$tmp/golangci-lint" $@
