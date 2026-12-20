NVIM ?= nvim
LUALS ?= lua-language-server

.PHONY: test lint typecheck doc

test:
	$(NVIM) --clean --headless -l tests/run.lua

lint:
	stylua --check lua plugin tests scripts

# LuaLS does not expand $VIMRUNTIME in .luarc.json: write a config with the real path.
typecheck:
	$(NVIM) --clean --headless -l scripts/typecheck.lua $(LUALS)

doc:
	$(NVIM) --clean --headless -c 'helptags doc' -c 'quit'
