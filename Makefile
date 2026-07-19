.PHONY: test check serve package

PYTHON ?= python3
PORT ?= 8050

test check:
	$(PYTHON) tests/test_project.py

serve:
	$(PYTHON) -m http.server $(PORT) --directory www

package: test
	bash tools/build_sd_installer.sh
