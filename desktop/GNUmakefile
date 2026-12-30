# The desktop app, under GNUstep with the Cromatica theme.
#
#   cargo build -p vault-ffi -p vault --features vault-ffi/tpm
#   make TRELLIS=/path/to/gnustep-trellis
#
# TRELLIS is a built checkout at the commit named in DECISIONS.md.
# For a release: cargo build --release ..., then make TARGET=../target/release
include $(GNUSTEP_MAKEFILES)/common.make

ifneq ($(findstring mingw,$(GNUSTEP_TARGET_OS))$(findstring windows,$(GNUSTEP_TARGET_OS)),)
WATCH = VTWatchWindows.m VTFilesWindows.m VTPrintWindows.m
EXE = .exe
Vault_WINDRES_FILES = package/windows/vault.rc
# What Rust and the watcher take from Windows.
SYSTEM = -lpowrprof -lwtsapi32 -lws2_32 -luserenv -lntdll -lbcrypt -lcrypt32 -lsecur32 -lncrypt -lwer -lcomdlg32 -lwinspool -lshell32 -lole32 -loleaut32 -lgdi32 -luser32 -ladvapi32
else
WATCH = VTWatch.m VTBus.m VTFiles.m
SYSTEM = -lX11
endif

TARGET ?= ../target/debug
TRELLIS ?= $(HOME)/git/gnustep-trellis
# A checkout of gnustep-packager, for an app that can update itself. Without
# it, that part is left out.
UPDATER = $(if $(PACKAGER),$(PACKAGER)/updater/objc)

APP_NAME = Vault
Vault_OBJC_FILES = main.m VTAlone.m VTDraw.m VTPaste.m VTWindow.m VTStockFile.m VTFirst.m VTMain.m VTPanels.m VTPeople.m VTCompany.m VTCodes.m VTSquares.m VTUpdate.m $(WATCH) ../VaultKit/VKVault.m ../VaultKit/VKServer.m ../VaultKit/VKWords.m ../VaultKit/VKSync.m
Vault_C_FILES = VTWipe.c
Vault_INCLUDE_DIRS = -I../VaultKit -I../core/ffi/include \
  -I$(TRELLIS)/Source/View -I$(TRELLIS)/Source/Engine
Vault_OBJCFLAGS = -fobjc-arc -Wall -Wextra -Wno-unused-parameter -Werror -g
# The same files from any folder: debug information and the build ID name none.
Vault_OBJCFLAGS += -ffile-prefix-map=$(abspath $(CURDIR)/..)=/vault
Vault_CFLAGS += -ffile-prefix-map=$(abspath $(CURDIR)/..)=/vault
# The TPM's libraries, for a core that was built with --features vault-ffi/tpm.
TSS := $(shell nm -C $(TARGET)/libvault_ffi.a 2>/dev/null | grep -qm1 'U Esys_Unseal' && \
  pkg-config --libs tss2-esys tss2-tctildr tss2-mu)
Vault_GUI_LIBS = -L$(TRELLIS)/obj -lTrellis -lTrellisEngine $(TARGET)/libvault_ffi.a $(TSS) $(SYSTEM) -lm
ifneq ($(PACKAGER),)
Vault_OBJCFLAGS += -DVT_UPDATES
Vault_INCLUDE_DIRS += -I$(UPDATER)/GPUpdaterCore/Headers
Vault_GUI_LIBS += $(UPDATER)/GPUpdaterCore/libGPUpdaterCore.a
ifneq ($(EXE),)
Vault_GUI_LIBS += -lwinhttp
endif
endif
Vault_RESOURCE_FILES = Screens $(wildcard Images/*.tiff)

include $(GNUSTEP_MAKEFILES)/application.make

# Link again when the core changed, or is another one than last time.
ifneq ($(GNUSTEP_INSTANCE),)
$(APP_FILE): $(TARGET)/libvault_ffi.a obj/core-used
obj/core-used: FORCE
	@mkdir -p obj; echo '$(TARGET)' | cmp -s - $@ || echo '$(TARGET)' > $@
FORCE:
endif

# The command holds what's copied, so it goes along. make's own copying leaves
# out screens that changed.
after-all::
	cp -r Screens Vault.app/Resources/
	cp $(TARGET)/vault$(EXE) Vault.app/Resources/vault$(EXE)

ifneq ($(PACKAGER),)
before-all::
	$(MAKE) -C $(UPDATER)/GPUpdaterCore
	$(MAKE) -C $(UPDATER)/gp-update-helper TARGET=gp-update-helper
after-all::
	cp $(UPDATER)/gp-update-helper/gp-update-helper$(EXE) Vault.app/gp-update-helper$(EXE)
endif

after-clean::
	rm -rf Vault.app
