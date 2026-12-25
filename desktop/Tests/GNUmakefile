# The watcher alone: make -C desktop/Tests, then desktop/Tests/watch.py
include $(GNUSTEP_MAKEFILES)/common.make
TOOL_NAME = watch
watch_OBJC_FILES = watch.m ../VTWatch.m ../VTBus.m
ADDITIONAL_OBJCFLAGS = -fobjc-arc -Wall -Wextra -Werror -I..
include $(GNUSTEP_MAKEFILES)/tool.make
