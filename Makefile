SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c

LINT_VERSION := 2.16.0
LINT_SHA256 := 9bb2f6f4a1d527a30f4dbf185efcb6435e86578f3bef62eb0a476467ca15e758
LINT := bin/golangci-lint-$(LINT_VERSION)

SHELLCHECK_VERSION := 0.11.0
SHELLCHECK_SHA256 := 8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198
SHELLCHECK := bin/shellcheck-$(SHELLCHECK_VERSION)

TERRAFORM_VERSION := 1.17.3
TERRAFORM_SHA256 := c020da3e2b9e6ab1484119034bfe4233aa2b1669fc10e2455edded020ccd0510
TERRAFORM := $(CURDIR)/bin/terraform-$(TERRAFORM_VERSION)
STACKS := shared envs/acc envs/prod

E2E_PYTHON := $(CURDIR)/bin/e2e-python/bin/python

LDFLAGS = -X main.commit=$$(git rev-parse HEAD) -X main.buildTime=$$(date -u +%Y-%m-%dT%H:%M:%SZ)

.PHONY: check fmt vet lint unit build e2e e2e-remote deploy-test metadata-test pipeline-test image-test server-image infra-check tools

check: fmt vet lint unit

fmt:
	@out=$$(gofmt -l .); if [[ -n "$$out" ]]; then echo "needs gofmt:"; echo "$$out"; exit 1; fi

vet:
	go mod tidy -diff
	go vet -tags e2e,infra ./...

lint: $(LINT) $(SHELLCHECK)
	$(LINT) run ./...
	$(SHELLCHECK) infra/modules/environment/*.sh test/deploy/*.sh test/pipeline/*.sh scripts/*.sh

unit:
	CGO_ENABLED=1 go test -race ./...

build:
	CGO_ENABLED=0 go build -trimpath -ldflags "$(LDFLAGS)" -o bin/minilambda ./cmd/minilambda

e2e: export MINILAMBDA_BIN := $(CURDIR)/bin/minilambda
e2e: export MINILAMBDA_PYTHON := $(E2E_PYTHON)
e2e: build $(E2E_PYTHON)
	data=$$(mktemp -d); trap 'rm -rf "$$data"' EXIT; \
	MINILAMBDA_DATA_DIR=$$data go test -tags e2e -count=1 -v ./test/e2e

# Tests the server scripts on a copy of our server: its own Docker daemon in a container.
deploy-test metadata-test: server-image
	CGO_ENABLED=0 go build -o bin/fixture ./test/deploy/fixture
	docker run --rm --privileged --label project=mini-lambda-test -v /var/lib/docker \
		-v $(CURDIR):/repo:ro minilambda-test-server \
		with-nested-cgroups bash /repo/test/deploy/$(@:-test=_test.sh)

pipeline-test:
	bash test/pipeline/remote_deploy_test.sh

# Tests a deployed service. Usage: make e2e-remote MINILAMBDA_URL=http://...
# The time limit leaves room for large uploads through the tunnel.
e2e-remote: export MINILAMBDA_PYTHON := $(E2E_PYTHON)
e2e-remote: $(E2E_PYTHON)
	MINILAMBDA_URL=$(MINILAMBDA_URL) go test -tags e2e -count=1 -timeout 20m -v ./test/e2e \
		-run '^(TestHealth|TestVersionReportsCommitAndBuildTime|TestUnknownPathIsNotFound|TestFunctionsWithBoto3|Test.*WithCLI)$$'

image-test: server-image
	bash test/deploy/image_test.sh minilambda-test-server

server-image:
	docker build -q --label project=mini-lambda-test -t minilambda-test-server - <test/deploy/server.Dockerfile

# Creates every stack against a mocked AWS. The dummy credentials and the
# disabled metadata lookup make sure that nothing can reach a real account. The
# separate data folders keep the tests away from the real state after an apply.
infra-check: export AWS_ACCESS_KEY_ID := test
infra-check: export AWS_SECRET_ACCESS_KEY := test
infra-check: export AWS_EC2_METADATA_DISABLED := true
infra-check: export AWS_PROFILE :=
infra-check: export TF_PLUGIN_CACHE_DIR := $(CURDIR)/bin/terraform-plugins
infra-check: $(TERRAFORM)
	$(TERRAFORM) fmt -check -recursive infra
	@mkdir -p bin/infra "$$TF_PLUGIN_CACHE_DIR"
	@for s in $(STACKS); do TF_DATA_DIR=$(CURDIR)/bin/infra/$${s##*/} \
		$(TERRAFORM) -chdir=infra/$$s init -backend=false -input=false >/dev/null; done
	@for s in $(STACKS); do \
		TF_DATA_DIR=$(CURDIR)/bin/infra/$${s##*/} $(TERRAFORM) -chdir=infra/$$s test -json -verbose >bin/infra/$${s##*/}.jsonl & \
	done; wait
	@grep -h '"@level":"error"' bin/infra/*.jsonl || true
	INFRA_RESULTS=$(CURDIR)/bin/infra go test -tags infra -count=1 ./test/infra

# boto3 for the end-to-end tests, pinned by hash.
$(E2E_PYTHON): test/e2e/requirements.txt
	python3 -m venv --clear --copies bin/e2e-python
	$@ -m pip install -q --disable-pip-version-check --require-hashes -r $<
	@touch $@

tools: $(LINT) $(SHELLCHECK) $(TERRAFORM)

$(SHELLCHECK):
	@mkdir -p bin
	@curl -fsSL -o bin/shellcheck.tar.xz https://github.com/koalaman/shellcheck/releases/download/v$(SHELLCHECK_VERSION)/shellcheck-v$(SHELLCHECK_VERSION).linux.x86_64.tar.xz
	@echo "$(SHELLCHECK_SHA256)  bin/shellcheck.tar.xz" | sha256sum -c -
	@tar -xJf bin/shellcheck.tar.xz -C bin --strip-components=1 shellcheck-v$(SHELLCHECK_VERSION)/shellcheck
	@mv bin/shellcheck $@

$(TERRAFORM):
	@mkdir -p bin
	@curl -fsSL -o bin/terraform.zip https://releases.hashicorp.com/terraform/$(TERRAFORM_VERSION)/terraform_$(TERRAFORM_VERSION)_linux_amd64.zip
	@echo "$(TERRAFORM_SHA256)  bin/terraform.zip" | sha256sum -c -
	@unzip -q -o bin/terraform.zip terraform -d bin
	@mv bin/terraform $@

# Linux on amd64 only, which covers CI and WSL.
$(LINT):
	@mkdir -p bin
	@tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	name=golangci-lint-$(LINT_VERSION)-linux-amd64; \
	curl -fsSL -o "$$tmp/lint.tar.gz" https://github.com/golangci/golangci-lint/releases/download/v$(LINT_VERSION)/$$name.tar.gz; \
	echo "$(LINT_SHA256)  $$tmp/lint.tar.gz" | sha256sum -c -; \
	tar -xzf "$$tmp/lint.tar.gz" -C "$$tmp" --strip-components=1 $$name/golangci-lint; \
	mv "$$tmp/golangci-lint" $@
