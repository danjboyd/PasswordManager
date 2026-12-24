# Draws screens that aren't built yet, with the app's own layout and theme.
# See draw.sh.
include $(GNUSTEP_MAKEFILES)/common.make
TRELLIS ?= $(HOME)/git/gnustep-trellis
APP_NAME = Mockup
Mockup_OBJC_FILES = show.m
Mockup_INCLUDE_DIRS = -I$(TRELLIS)/Source/View -I$(TRELLIS)/Source/Engine
Mockup_OBJCFLAGS = -fobjc-arc -Wall -Wextra -Wno-unused-parameter -Werror
Mockup_GUI_LIBS = -L$(TRELLIS)/obj -lTrellis -lTrellisEngine
Mockup_RESOURCE_FILES = $(wildcard ../Images/*.tiff)
include $(GNUSTEP_MAKEFILES)/application.make
