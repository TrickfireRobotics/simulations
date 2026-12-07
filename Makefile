.PHONY: hooks format attach container health bridge

# extra flags for ./scripts/container.sh, e.g. `make container ARGS=-n`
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

# sim-bridge.sh reports the bridge's state in its exit code (see its header), which
# make would otherwise call a failed target. Real failures (< 10) still surface.
bridge:
	@./.devcontainer/sim-bridge.sh $(ARGS) || [ $$? -ge 10 ]
