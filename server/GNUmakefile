# make ARLEN=/path/to/Arlen
# Source GNUstep.sh first, and build Arlen there with `make arlen`.
ARLEN ?= $(HOME)/git/Arlen
ROOT := $(abspath ..)
CC = clang
FRAMEWORK = $(ARLEN)/build/lib/libArlenFramework.a
CHECK = $(ROOT)/target/release/libvault_server_check.a
INCLUDES = $(shell find $(ARLEN)/src $(ARLEN)/modules -type d -not -path '*/tests*' -printf '-isystem %p ') -isystem $(shell pg_config --includedir 2>/dev/null || echo /usr/include/postgresql)
FLAGS = $(shell gnustep-config --objc-flags | sed 's/-MMD//;s/-MP//;s/-fobjc-exceptions//') -fobjc-arc -fobjc-arc-exceptions -std=gnu11 -O2 -g -Wall -Wextra -Werror -Icheck/include $(INCLUDES)
# Arlen's provider client is in a module, which its library leaves out.
OBJECTS = $(patsubst src/%.m,build/%.o,$(wildcard src/*.m)) build/ALNAuthModuleOIDC.o

all: build/vaultserver

$(CHECK): FORCE
	cargo build --release -p vault-server-check --manifest-path $(ROOT)/Cargo.toml

build/%.o: src/%.m $(wildcard src/*.h) check/include/vault_check.h
	@mkdir -p build
	@echo "  $<"
	@$(CC) $(FLAGS) -c $< -o $@

build/ALNAuthModuleOIDC.o: $(ARLEN)/modules/auth/Sources/ALNAuthModuleOIDC.m
	@mkdir -p build
	@echo "  ALNAuthModuleOIDC.m"
	@$(CC) $(filter-out -Wall -Wextra -Werror,$(FLAGS)) -c $< -o $@

build/vaultserver: $(OBJECTS) $(CHECK) $(FRAMEWORK)
	@echo "  $@"
	@$(CC) $(OBJECTS) $(FRAMEWORK) $(CHECK) $(shell gnustep-config --base-libs) -lssl -lcrypto -ldispatch -lcurl -ldl -lm -Wl,-rpath,'$$ORIGIN/lib' -o $@

# The page for Send to computer. Needs Rust's wasm32-unknown-unknown.
page:
	$(ROOT)/page/build.sh
	mkdir -p get
	cp $(ROOT)/page/web/* get/

clean:
	rm -rf build get

FORCE:
.PHONY: all clean page FORCE
