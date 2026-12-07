STYLUA ?= stylua

.PHONY: test check demo gifs

test:
	nvim --headless -u NONE -S tests/run.lua

check: test
	@printf 'stylua: '
	@if command -v $(STYLUA) >/dev/null 2>&1; then $(STYLUA) --check lua tests && echo ok; else echo 'skipped, stylua not on PATH'; fi

demo:
	./demo/record.sh
	@$(MAKE) --no-print-directory gifs

gifs:
	@for f in demo/*.cast; do \
		printf 'gif      %s\n' "$${f%.cast}.gif"; \
		agg --font-size 15 "$$f" "$${f%.cast}.gif"; \
	done
