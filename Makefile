.PHONY: test check serve

PYTHON ?= python3
PORT ?= 8050

test check:
	$(PYTHON) tests/test_project.py

serve:
	$(PYTHON) -m http.server $(PORT) --directory www
