TARGET := iphone:clang:16.5:15.0
ARCHS ?= arm64
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = BigTimeFont
BigTimeFont_FILES = Tweak.xm
BigTimeFont_CFLAGS = -fobjc-arc -Wall -Wextra -Werror
BigTimeFont_FRAMEWORKS = UIKit Foundation CoreText
BigTimeFont_LIBRARIES = substrate
BigTimeFont_LDFLAGS = -undefined dynamic_lookup

SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/aggregate.mk
