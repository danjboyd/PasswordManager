# VaultKit's tests under GNUstep. The apps compile VaultKit's source files
# themselves. Build the core first: cargo build -p vault-ffi -p vault
include $(GNUSTEP_MAKEFILES)/common.make

TARGET ?= ../target/debug

TOOL_NAME = vaultkit-test
vaultkit-test_OBJC_FILES = VKVault.m VKServer.m VKWords.m VKSync.m Tests/test.m
vaultkit-test_INCLUDE_DIRS = -I../core/ffi/include
vaultkit-test_OBJCFLAGS = -fobjc-arc -Wall -Wextra -Werror -g -fno-omit-frame-pointer
vaultkit-test_TOOL_LIBS = $(TARGET)/libvault_ffi.a -lm

include $(GNUSTEP_MAKEFILES)/tool.make

check:: all
	./obj/vaultkit-test $(abspath $(TARGET))/vault
