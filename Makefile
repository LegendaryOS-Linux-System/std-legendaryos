PREFIX  ?= /usr/local
LUAVER  ?= 5.5
LUA     ?= lua$(LUAVER)
CARGO   ?= cargo

LUADIR  = $(DESTDIR)$(PREFIX)/share/lua/$(LUAVER)
CLIBDIR = $(DESTDIR)$(PREFIX)/lib/lua/$(LUAVER)

.PHONY: all build test install install-user uninstall clean

all: build

build:
	$(CARGO) build --release
	mkdir -p build/legendaryos
	cp target/release/liblegendaryos_core.so build/legendaryos/core.so

test: build
	LUA_PATH="lua/?.lua;lua/?/init.lua;tests/?.lua;;" LUA_CPATH="build/?.so;;" $(LUA) tests/run.lua

# Systemowo (domyślnie /usr/local — to są domyślne ścieżki Lua, nic nie trzeba konfigurować):
#   sudo make install
install: build
	install -d $(LUADIR)/legendaryos $(CLIBDIR)/legendaryos
	install -m 644 lua/legendaryos/*.lua $(LUADIR)/legendaryos/
	install -m 755 build/legendaryos/core.so $(CLIBDIR)/legendaryos/core.so
	@echo "Zainstalowano w $(PREFIX). Test: $(LUA) -e 'print(require(\"legendaryos\")._VERSION)'"

# Tylko dla Ciebie (bez sudo) — wymaga dopisania LUA_PATH/LUA_CPATH do ~/.bashrc
install-user:
	$(MAKE) install PREFIX=$(HOME)/.local
	@echo
	@echo 'Dopisz do ~/.bashrc (lub ~/.zshrc):'
	@echo '  export LUA_PATH="$$HOME/.local/share/lua/$(LUAVER)/?.lua;$$HOME/.local/share/lua/$(LUAVER)/?/init.lua;;"'
	@echo '  export LUA_CPATH="$$HOME/.local/lib/lua/$(LUAVER)/?.so;;"'

uninstall:
	rm -rf $(LUADIR)/legendaryos $(CLIBDIR)/legendaryos

clean:
	$(CARGO) clean
	rm -rf build
