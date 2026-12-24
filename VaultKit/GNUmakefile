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
vaultkit-test_TOOL_LIBS = $(TARGET)/libvault_ffi.a $(TSS) -lm

include $(GNUSTEP_MAKEFILES)/tool.make

check:: all
	./obj/vaultkit-test $(abspath $(TARGET))/vault
