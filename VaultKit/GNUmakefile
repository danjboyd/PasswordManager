# VaultKit's tests under GNUstep. The apps compile VaultKit's source files
# themselves. Build the core first: cargo build -p vault-ffi -p vault
include $(GNUSTEP_MAKEFILES)/common.make

TARGET ?= ../target/debug

TOOL_NAME = vaultkit-test
vaultkit-test_OBJC_FILES = VKVault.m VKServer.m VKWords.m VKSync.m Tests/test.m
vaultkit-test_INCLUDE_DIRS = -I../core/ffi/include
vaultkit-test_OBJCFLAGS = -fobjc-arc -Wall -Wextra -Werror -g -fno-omit-frame-pointer
# The TPM's libraries, for a core that was built with --features vault-ffi/tpm.
TSS := $(shell nm -C $(TARGET)/libvault_ffi.a 2>/dev/null | grep -qm1 'U Esys_Unseal' && \
  pkg-config --libs tss2-esys tss2-tctildr tss2-mu)
ifneq ($(findstring mingw,$(GNUSTEP_TARGET_OS))$(findstring windows,$(GNUSTEP_TARGET_OS)),)
# What Rust takes from Windows.
SYSTEM = -lws2_32 -luserenv -lntdll -lbcrypt -lcrypt32 -lsecur32 -lncrypt -lwer -lole32 -loleaut32 -lgdi32 -luser32 -ladvapi32
EXE = .exe
endif
vaultkit-test_TOOL_LIBS = $(TARGET)/libvault_ffi.a $(TSS) $(SYSTEM) -lm

include $(GNUSTEP_MAKEFILES)/tool.make

# Link again when the core changed, or is another one than last time.
ifneq ($(GNUSTEP_INSTANCE),)
$(GNUSTEP_OBJ_DIR)/$(GNUSTEP_INSTANCE)$(EXEEXT): $(TARGET)/libvault_ffi.a obj/core-used
obj/core-used: FORCE
	@mkdir -p obj; echo '$(TARGET)' | cmp -s - $@ || echo '$(TARGET)' > $@
FORCE:
endif

check:: all
	./obj/vaultkit-test $(abspath $(TARGET))/vault$(EXE)
