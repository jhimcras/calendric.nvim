MINI_DIR = tests/deps/mini.nvim

.PHONY: test deps

deps:
	@test -d $(MINI_DIR) || git clone --depth 1 https://github.com/echasnovski/mini.nvim $(MINI_DIR)

test: deps
	nvim --headless -u tests/minimal_init.lua -c "lua MiniTest.run()"
