TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e
INSTALL_TARGET_PROCESSES = TT

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TTMod
TTMod_FILES = Tweak.x
TTMod_FRAMEWORKS = UIKit Foundation CoreGraphics CoreImage
TTMod_CFLAGS = -fno-objc-arc -Wno-deprecated-declarations

include $(THEOS_MAKE_PATH)/tweak.mk

after-install::
	install.exec "killall -9 TT 2>/dev/null || true"
