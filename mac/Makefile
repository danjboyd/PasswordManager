# Vault for the Mac, with Apple's command line tools. `make` gives
# build/Vault.app, signed for this Mac only. `make pictures` drives it and
# leaves pictures of its screens in build/pictures.
ROOT := ..
RUST := $(ROOT)/target/release
KIT := $(addprefix $(ROOT)/VaultKit/,VKVault.m VKServer.m VKWords.m VKSync.m)
APP := VMApp.m VMMain.m VMCard.m VMFirst.m VMSettings.m VMLook.m
FLAGS := -fobjc-arc -Wall -Wextra -Werror -O2 -g -mmacosx-version-min=26.0 -I. -I$(ROOT)/VaultKit \
  -I$(ROOT)/core/ffi/include
LIBS := $(RUST)/libvault_ffi.a -framework AppKit -framework Security -framework UniformTypeIdentifiers -liconv
OUT := build/Vault.app/Contents

export MACOSX_DEPLOYMENT_TARGET := 26.0

all: build/Vault.app

rust:
	cd $(ROOT) && cargo build --locked --release -p vault-ffi -p vault

build/Vault.app: rust $(APP) main.m $(KIT) $(wildcard *.h $(ROOT)/VaultKit/*.h) Info.plist
	rm -rf $@
	mkdir -p $(OUT)/MacOS $(OUT)/Helpers $(OUT)/Resources/Fonts
	clang $(FLAGS) main.m $(APP) $(KIT) $(LIBS) -o $(OUT)/MacOS/Vault
	cp Info.plist $(OUT)/
	cp $(RUST)/vault $(OUT)/Helpers/
	cp $(ROOT)/apple/Fonts/* $(OUT)/Resources/Fonts/
	codesign -s - -f -o runtime --entitlements Helper.entitlements $(OUT)/Helpers/vault
	codesign -s - -f -o runtime --entitlements Vault.entitlements $@
	codesign --verify --strict --deep $@

build/pictures-test: rust Tests/pictures.m $(APP) $(KIT)
	mkdir -p build
	clang $(FLAGS) Tests/pictures.m $(APP) $(KIT) $(LIBS) -o $@

pictures: build/pictures-test
	rm -rf build/pictures && mkdir -p build/pictures
	./build/pictures-test $(RUST)/vault $(ROOT)/apple/Fonts build/pictures

clean:
	rm -rf build

.PHONY: all rust pictures clean
