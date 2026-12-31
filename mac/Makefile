# Vault for the Mac, with Apple's command line tools. `make` gives
# build/Vault.app, signed for this Mac only. `make pictures` drives it and
# leaves pictures of its screens in build/pictures.
#   make SIGN="Apple Development: …"   signs with a registered developer's
# name. Only then may the app use Touch ID and fill passwords in elsewhere.
SIGN := -
ROOT := ..
RUST := $(ROOT)/target/release
KIT := $(addprefix $(ROOT)/VaultKit/,VKVault.m VKServer.m VKWords.m VKSync.m)
APP := VMApp.m VMMain.m VMCard.m VMFirst.m VMSettings.m VMLook.m VMKeeper.m VMChoose.m VMPage.m VMServers.m VMVaults.m VMCodes.m $(ROOT)/desktop/VTSquares.m
FILL := Fill/VFController.m VMChoose.m VMKeeper.m VMLook.m
FLAGS := -fobjc-arc -Wall -Wextra -Werror -O2 -g -mmacosx-version-min=26.0 -I. -I$(ROOT)/VaultKit -I$(ROOT)/desktop \
  -I$(ROOT)/core/ffi/include
LIBS := $(RUST)/libvault_ffi.a -framework AppKit -framework Security -framework UniformTypeIdentifiers \
  -framework CoreImage -framework AuthenticationServices -framework LocalAuthentication -liconv
OUT := build/Vault.app/Contents
EXT := $(OUT)/PlugIns/VaultFill.appex
# macOS ends a program that claims these without a registered developer.
KIND := $(if $(filter -,$(SIGN)),,Signed)

export MACOSX_DEPLOYMENT_TARGET := 26.0

all: build/Vault.app

rust:
	cd $(ROOT) && cargo build --locked --release -p vault-ffi -p vault

build/Vault.app: rust $(APP) $(FILL) main.m $(KIT) $(wildcard *.h $(ROOT)/VaultKit/*.h) Info.plist Vault.icns $(wildcard Fill/* *.entitlements)
	rm -rf $@
	mkdir -p $(OUT)/MacOS $(OUT)/Helpers $(OUT)/Resources/Fonts $(EXT)/Contents/MacOS $(EXT)/Contents/Resources
	clang $(FLAGS) main.m $(APP) $(KIT) $(LIBS) -o $(OUT)/MacOS/Vault
	clang $(FLAGS) -fapplication-extension $(FILL) $(KIT) $(LIBS) -e _NSExtensionMain -o $(EXT)/Contents/MacOS/VaultFill
	cp Fill/Info.plist $(EXT)/Contents/
	cp -R $(ROOT)/apple/Fonts $(EXT)/Contents/Resources/
	cp Info.plist $(OUT)/
	cp Vault.icns $(OUT)/Resources/
	cp $(RUST)/vault $(OUT)/Helpers/
	cp $(ROOT)/apple/Fonts/* $(OUT)/Resources/Fonts/
	sh $(ROOT)/apple/licenses.sh aarch64-apple-darwin $(CURDIR)/$(OUT)/Resources/Licences.txt
	codesign -s "$(SIGN)" -f -o runtime --entitlements Helper.entitlements $(OUT)/Helpers/vault
	codesign -s "$(SIGN)" -f -o runtime --entitlements Fill/Fill$(KIND).entitlements $(EXT)
	codesign -s "$(SIGN)" -f -o runtime --entitlements Vault$(KIND).entitlements $@
	codesign --verify --strict --deep $@

build/pictures-test: rust Tests/pictures.m $(APP) $(KIT)
	mkdir -p build
	clang $(FLAGS) -DVAULT_TESTS Tests/pictures.m $(APP) $(KIT) $(LIBS) -o $@

pictures: build/pictures-test
	rm -rf build/pictures && mkdir -p build/pictures
	cd $(ROOT) && cargo build --locked --release --example small-server -p vault-sync
	$(RUST)/examples/small-server 17771 & one=$$!; $(RUST)/examples/small-server 17772 17774 & two=$$!; \
	  trap "kill $$one $$two" EXIT; \
	  ./build/pictures-test $(RUST)/vault $(ROOT)/apple/Fonts build/pictures

# VaultKit's own tests, with Apple's Foundation, which differs from GNUstep's.
# They stop at the first read or write outside what belongs to them.
kit: rust
	mkdir -p build
	clang $(FLAGS) -Wno-unused-parameter -fsanitize=address,undefined -fno-sanitize-recover=undefined $(ROOT)/VaultKit/Tests/test.m $(KIT) $(LIBS) -o build/kit-test
	./build/kit-test $(abspath $(RUST))/vault

build/leftovers-test: rust Tests/leftovers.m $(APP) $(KIT)
	mkdir -p build
	clang $(FLAGS) -DVAULT_TESTS Tests/leftovers.m $(APP) $(KIT) $(LIBS) -o $@

# What stays in memory and in files after locking.
leftovers: build/leftovers-test
	cd $(ROOT) && cargo build --locked --release --example small-server -p vault-sync
	$(RUST)/examples/small-server 17771 & one=$$!; trap "kill $$one" EXIT; sleep 1; \
	  Tests/leftovers.sh build/leftovers-test $(RUST)/vault $(ROOT)/apple/Fonts

build/many-test: rust Tests/many.m $(APP) $(KIT)
	mkdir -p build
	clang $(FLAGS) -DVAULT_TESTS Tests/many.m $(APP) $(KIT) $(LIBS) -o $@

# How fast it is with 5,000 entries, and how much memory filling needs.
many: build/many-test
	Tests/many.sh build/many-test $(RUST)/vault

clean:
	rm -rf build

.PHONY: all rust kit pictures leftovers many clean
