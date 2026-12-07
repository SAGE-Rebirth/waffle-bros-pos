# Waffle Bros POS.  Run `make` to list the commands.
#
#   web  nginx serving the screens on http://localhost:4000, forwarding /api to ...
#   api  the FastAPI backend, with the SQLite database in the pos-data volume.

SHELL := /bin/bash
.DEFAULT_GOAL := help

COMPOSE     := docker compose
DEV_COMPOSE := docker compose -p waffle-bros-dev -f compose.yaml -f compose.dev.yaml
BACKUPS     ?= backups

# Run inside the api container: copy the live database safely and print it to stdout.
BACKUP_PY := import sqlite3, sys, tempfile; \
  t = tempfile.NamedTemporaryFile(suffix='.db'); \
  s = sqlite3.connect('/data/waffle-bros.db'); d = sqlite3.connect(t.name); \
  s.backup(d); d.close(); s.close(); \
  sys.stdout.buffer.write(open(t.name, 'rb').read())

PIN_RESET_PY := import sqlite3; c = sqlite3.connect('/data/waffle-bros.db'); \
  n = c.execute(\"DELETE FROM settings WHERE key = 'module:admin'\").rowcount; c.commit(); \
  print('PIN reset to 1234' if n else 'PIN was already the default')

.PHONY: help up down logs dev check backup pin-reset clean reset

help: ## List the commands
	@awk 'BEGIN {FS = ":.*##"; printf "\nWaffle Bros POS\n\n"} /^[a-z-]+:.*##/ { printf "  \033[1mmake %-10s\033[0m %s\n", $$1, $$2 }' $(MAKEFILE_LIST)
	@echo

up: ## Build and start the POS on http://localhost:4000 (runs check first if .venv or node_modules is missing)
	@if [ -d .venv ] && [ -d frontend/node_modules ]; then :; \
	  elif command -v uv >/dev/null && command -v npm >/dev/null; then \
	    echo "Dependencies are missing: running make check first"; $(MAKE) check; \
	  else echo "Skipping make check: it needs uv and npm. The POS itself only needs Docker."; fi
	$(COMPOSE) up -d --build --wait
	@echo "POS is running on http://localhost:4000"

down: ## Stop the POS (your data stays in the pos-data volume)
	$(COMPOSE) down

logs: ## Follow the logs of both services
	$(COMPOSE) logs -f --tail=100

dev: ## Live-reload copy: screens :5173, API docs :8000/docs, own test data. Ctrl+C stops
	$(DEV_COMPOSE) up --build

check: ## What CI checks: lint, types, tests, OpenAPI drift, screens tests + build (needs uv + npm)
	uv run ruff check
	uv run ruff format --check
	uv run mypy
	uv run pytest
	uv run python -m waffle_pos.openapi --check
	cd frontend && { [ package-lock.json -ot node_modules/.package-lock.json ] || npm ci; } && npm test && npm run build

backup: ## Save a copy of the live database to backups/ (safe while the POS is running)
	@mkdir -p $(BACKUPS)
	@f="$(BACKUPS)/waffle-bros-$$(date +%Y%m%d-%H%M%S).db"; \
	  if $(COMPOSE) exec -T api python -c "$(BACKUP_PY)" > "$$f"; then echo "Saved $$f"; \
	  else rm -f -- "$$f"; echo "Backup failed. Is the POS running? (make up)"; exit 1; fi

pin-reset: ## Forget the admin PIN (it goes back to 1234). Restarts the api briefly
	$(COMPOSE) stop api
	@$(COMPOSE) run --rm --no-deps api python -c "$(PIN_RESET_PY)"
	$(COMPOSE) up -d --wait api

# Leaves shop data alone: never add data/, data-demo/ or backups/ here.
clean: ## Delete caches, builds, .venv and node_modules (your data and the running POS stay)
	rm -rf .venv .mypy_cache .ruff_cache .pytest_cache .coverage .coverage.* htmlcov build
	rm -rf frontend/dist frontend/node_modules
	find src tests -type d \( -name __pycache__ -o -name '*.egg-info' \) -prune -exec rm -rf {} +

reset: ## clean, then remove containers, images AND ALL SALES DATA in the volumes. Asks first
	@echo "This deletes every bill, the menu, expenses and settings in the Docker volumes (POS and dev)."
	@echo "Files in backups/ stay. To save a copy first, stop here and run: make backup"
	@read -r -p "Type 'reset' to go ahead: " answer; \
	  [ "$$answer" = reset ] || { echo "Cancelled, nothing was deleted."; exit 1; }
	$(MAKE) clean
	$(COMPOSE) down --rmi all --volumes
	$(DEV_COMPOSE) down --rmi all --volumes
