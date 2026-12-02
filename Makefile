PREFIX  ?= /usr/local
LUAVER  ?= 5.5
LUA     ?= lua$(LUAVER)
CARGO   ?= cargo
VERSION ?= $(shell sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)

LUADIR  = $(DESTDIR)$(PREFIX)/share/lua/$(LUAVER)
CLIBDIR = $(DESTDIR)$(PREFIX)/lib/lua/$(LUAVER)

.PHONY: all build test rust-test fmt fmt-check check install install-user install-lua uninstall dist clean

all: build

build:
	$(CARGO) build --release
	mkdir -p build/legendaryos
	cp target/release/liblegendaryos_core.so build/legendaryos/core.so

# Testy Lua (wymagają zbudowanego rdzenia). Jeden plik: make test ONLY=pool
test: build
	LUA_PATH="lua/?.lua;lua/?/init.lua;tests/?.lua;;" LUA_CPATH="build/?.so;;" $(LUA) tests/run.lua $(ONLY)

# Testy jednostkowe Rusta (z wbudowaną Lua; nie potrzebują interpretera w systemie)
rust-test:
	$(CARGO) test --no-default-features --features vendored

fmt:
	$(CARGO) fmt

fmt-check:
	$(CARGO) fmt --check

# Wszystko, co robi CI
check: fmt-check rust-test test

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

# Instalator w Lua: pobiera gotowy rdzeń z GitHub Releases (bez Rusta). Opcje: make install-lua ARGS="--user"
install-lua:
	$(LUA) install.lua $(ARGS)

uninstall:
	rm -rf $(LUADIR)/legendaryos $(CLIBDIR)/legendaryos

# Archiwum źródeł wydania: dist/std-legendaryos-<wersja>.tar.gz
dist:
	mkdir -p dist
	tar --exclude=target --exclude=build --exclude=dist --exclude=.git \
	    --transform 's,^\./,std-legendaryos-$(VERSION)/,' -czf dist/std-legendaryos-$(VERSION).tar.gz .
	@echo "dist/std-legendaryos-$(VERSION).tar.gz"

clean:
	$(CARGO) clean
	rm -rf build dist
