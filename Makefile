TARGET := iphone:clang:latest:15.0
# 与 CI 保持一致: 只出 arm64 (App Store 版 TT 是 arm64 进程)
ARCHS = arm64
INSTALL_TARGET_PROCESSES = TT

# 版本号: 有 vX.Y.Z tag 时用 tag, 否则用 layout/DEBIAN/control 里的 Version
CONTROL_VERSION := $(shell sed -n 's/^Version: *//p' layout/DEBIAN/control)
GIT_TAG_VERSION := $(shell git describe --tags --exact-match --match 'v*' 2>/dev/null | sed 's/^v//')
ifneq ($(GIT_TAG_VERSION),)
PACKAGE_VERSION = $(GIT_TAG_VERSION)
TTMOD_VER = $(GIT_TAG_VERSION)
else
TTMOD_VER = $(CONTROL_VERSION)
endif

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TTMod
TTMod_FILES = $(wildcard Sources/*.m)
TTMod_FRAMEWORKS = UIKit Foundation QuartzCore
TTMod_CFLAGS = -fobjc-arc -Wall -Wno-deprecated-declarations -Wno-unused-function -DTTMOD_VERSION=\"$(TTMOD_VER)\"
ifneq ($(FINALPACKAGE),1)
TTMod_CFLAGS += -DTTMOD_VERBOSE=1
endif

include $(THEOS_MAKE_PATH)/tweak.mk

after-install::
	install.exec "killall -9 TT 2>/dev/null || true"
