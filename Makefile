.PHONY: alerts venv test lint fmt fmt-tf validate-tf build up down logs render bootstrap-tf plan apply k8s-bootstrap deploy evidence teardown

TF_PROD = terraform -chdir=infra/envs/prod

venv:
	python3.12 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt

test:
	.venv/bin/pytest -q

lint:
	.venv/bin/ruff check . && .venv/bin/ruff format --check .

fmt:
	.venv/bin/ruff format . && .venv/bin/ruff check --fix .

fmt-tf:            ## run before every commit that touches infra/
	terraform fmt -recursive infra

validate-tf:
	for d in infra/bootstrap infra/envs/prod; do terraform -chdir=$$d init -backend=false -input=false >/dev/null && terraform -chdir=$$d validate; done

build:
	docker build -t canteen-menu:dev .

up:                ## local run with MySQL (variant engine)
	docker compose --profile mysql up --build -d

down:
	docker compose --profile mysql down

logs:
	docker compose logs -f app

render:            ## show rendered Kubernetes manifests
	./scripts/render-k8s.sh k8s

bootstrap-tf:
	terraform -chdir=infra/bootstrap init && terraform -chdir=infra/bootstrap apply

plan:
	$(TF_PROD) init -backend-config=backend.hcl && $(TF_PROD) plan

apply:             ## timed, for the reproducibility evidence
	$(TF_PROD) init -backend-config=backend.hcl && { time $(TF_PROD) apply -auto-approve ; } 2>&1 | tee docs/evidence/terraform-apply.txt

alerts:            ## phase 2: PromQL alerts, after the app is deployed and metrics flow (~10 min after deploy)
	$(TF_PROD) apply -auto-approve -var metric_alerts_enabled=true

k8s-bootstrap:
	./scripts/k8s-bootstrap.sh

deploy:            ## make deploy TAG=<git-sha>
	./scripts/deploy.sh $(TAG)

evidence:
	./scripts/collect-evidence.sh

teardown:
	./scripts/teardown.sh
