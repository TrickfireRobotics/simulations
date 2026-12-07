.PHONY: hooks format attach container health bridge

ARGS ?=

hooks:
	pre-commit install --hook-type pre-commit --hook-type commit-msg

format:
	ruff format .
	ruff check --fix .
	shfmt -i 4 -s -w .devcontainer/ docker/ scripts/

container:
	./scripts/container.sh $(ARGS)

attach:
	./scripts/container.sh -a

health:
	./.devcontainer/health-check.sh --both

bridge:
	@./.devcontainer/sim-bridge.sh $(ARGS) || [ $$? -ge 10 ]
