# The desktop app, under GNUstep with the Cromatica theme.
#
#   cargo build -p vault-ffi -p vault
#   make TRELLIS=/path/to/gnustep-trellis
#
# TRELLIS is a built checkout at the commit named in DECISIONS.md.
# For a release: cargo build --release ..., then make TARGET=../target/release
include $(GNUSTEP_MAKEFILES)/common.make

TARGET ?= ../target/debug
TRELLIS ?= $(HOME)/git/gnustep-trellis

APP_NAME = Vault
Vault_OBJC_FILES = main.m VTWindow.m VTFirst.m VTMain.m VTPanels.m VTPeople.m VTWatch.m ../VaultKit/VKVault.m ../VaultKit/VKServer.m ../VaultKit/VKWords.m ../VaultKit/VKSync.m
Vault_INCLUDE_DIRS = -I../VaultKit -I../core/ffi/include \
  -I$(TRELLIS)/Source/View -I$(TRELLIS)/Source/Engine
Vault_OBJCFLAGS = -fobjc-arc -Wall -Wextra -Wno-unused-parameter -Werror -g
Vault_GUI_LIBS = -L$(TRELLIS)/obj -lTrellis -lTrellisEngine $(TARGET)/libvault_ffi.a -lm
Vault_RESOURCE_FILES = Screens $(wildcard Images/*.tiff)

include $(GNUSTEP_MAKEFILES)/application.make

# The command holds what's copied, so it goes along.
after-all::
	cp $(TARGET)/vault Vault.app/Resources/vault

after-clean::
	rm -rf Vault.app
