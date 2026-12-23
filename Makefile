# Default to the read only token - the read/write token will be present on GitHub Actions.
# It's set as a secure environment variable in the build.yml file
GITHUB_ORG="pactflow"
PACTICIPANT := "pactflow-example-consumer-golang"
GITHUB_WEBHOOK_UUID := ""
PACT_CHANGED_WEBHOOK_UUID := ""
PACT_CLI="docker run --rm -v ${PWD}:${PWD} -e PACT_BROKER_BASE_URL -e PACT_BROKER_TOKEN pactfoundation/pact-cli:latest"
export PATH := $(PWD)/pact/bin:$(PATH)
# Install the pact-go CLI at the same version as the pact-go library in go.mod,
# so `pact-go install` downloads the FFI library version that library expects.
PACT_GO_VERSION=$(shell go list -m -f '{{.Version}}' github.com/pact-foundation/pact-go/v2)
# Install the FFI library to a user-owned directory, not a world-writable one
# like /tmp, because test binaries load it from here at run time.
PACT_DOWNLOAD_DIR=$(HOME)/.pact/lib
ifeq ($(OS),Windows_NT)
	PACT_DOWNLOAD_DIR=$$TMP
else
# pact-go v2.9.1+ only searches /usr/local/lib and /opt/pact/lib for the FFI
# library, so tell cgo where `make install` puts it. Set CGO_LDFLAGS yourself
# if you installed the library somewhere else.
export CGO_LDFLAGS ?= -L$(PACT_DOWNLOAD_DIR) -Wl,-rpath,$(PACT_DOWNLOAD_DIR)
endif
# Only deploy from master
ifeq ($(GIT_BRANCH),master)
	DEPLOY_TARGET=deploy
else
	DEPLOY_TARGET=no_deploy
endif

all: test

## ====================
## CI tasks
## ====================

ci: test publish_pacts can_i_deploy $(DEPLOY_TARGET)

# Run the ci target from a developer machine with the environment variables
# set as if it was on GitHub Actions.
# Use this for quick feedback when playing around with your workflows.
fake_ci: .env
	CI=true \
	GIT_COMMIT=`git rev-parse --short HEAD`+`date +%s` \
	GIT_BRANCH=`git rev-parse --abbrev-ref HEAD` \
	make ci

publish_pacts: .env
	@"${PACT_CLI}" publish ${PWD}/pacts --consumer-app-version ${GIT_COMMIT} --branch ${GIT_BRANCH}

## =====================
## Build/test tasks
## =====================

test: .env
	go test -v .

## =====================
## Deploy tasks
## =====================

deploy: deploy_app record_deployment

no_deploy:
	@echo "Not deploying as not on master branch"

can_i_deploy: .env install_cli
	@echo "can_i_deploy"
	@"${PACT_CLI}" broker can-i-deploy \
	  --pacticipant ${PACTICIPANT} \
	  --version ${GIT_COMMIT} \
	  --to-environment production \
	  --retry-while-unknown 5 \
	  --retry-interval 10

deploy_app:
	@echo "Deploying to prod"

record_deployment: .env install_cli
	@"${PACT_CLI}" broker record-deployment --pacticipant ${PACTICIPANT} --version ${GIT_COMMIT} --environment production

## =====================
## PactFlow set up tasks
## =====================

# This should be called once before creating the webhook
# with the environment variable GITHUB_TOKEN set
create_github_token_secret:
	@curl -v -X POST ${PACT_BROKER_BASE_URL}/secrets \
	-H "Authorization: Bearer ${PACT_BROKER_TOKEN}" \
	-H "Content-Type: application/json" \
	-H "Accept: application/hal+json" \
	-d  "{\"name\":\"githubCommitStatusToken\",\"description\":\"Github token for updating commit statuses\",\"value\":\"${GITHUB_TOKEN}\"}"

# This webhook will update the Github commit status for this commit
# so that any PRs will get a status that shows what the status of
# the pact is.
create_or_update_github_webhook:
	@"${PACT_CLI}" \
	  broker create-or-update-webhook \
	  'https://api.github.com/repos/pactflow/example-consumer-golang/statuses/$${pactbroker.consumerVersionNumber}' \
	  --header 'Content-Type: application/json' 'Accept: application/vnd.github.v3+json' 'Authorization: token $${user.githubCommitStatusToken}' \
	  --request POST \
	  --data @${PWD}/pactflow/github-commit-status-webhook.json \
	  --uuid ${GITHUB_WEBHOOK_UUID} \
	  --consumer ${PACTICIPANT} \
	  --contract-published \
	  --provider-verification-published \
	  --description "Github commit status webhook for ${PACTICIPANT}"

test_github_webhook:
	@curl -v -X POST ${PACT_BROKER_BASE_URL}/webhooks/${GITHUB_WEBHOOK_UUID}/execute -H "Authorization: Bearer ${PACT_BROKER_TOKEN}"

## ======================
## Misc
## ======================

.env:
	touch .env

install:
	go install github.com/pact-foundation/pact-go/v2@$(PACT_GO_VERSION)
	mkdir -p "$(PACT_DOWNLOAD_DIR)"
	pact-go -l DEBUG install --libDir $(PACT_DOWNLOAD_DIR);

install_cli:
	@if [ ! -d pact/bin ]; then\
		@echo "--- 🐿 Installing Pact CLI dependencies"; \
		curl -fsSL https://raw.githubusercontent.com/pact-foundation/pact-ruby-standalone/master/install.sh | bash -x; \
  fi
