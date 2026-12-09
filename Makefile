# Theos 工程（可选）：习惯用 Theos 的话用这个
#
# 用法：
#   export THEOS=/opt/theos
#   make clean && make
# 产物：.theos/obj/debug/AutoClicker.dylib
# 直接把该 .dylib 丢进全能签「注入第三方库」即可，无需打成 deb。

TARGET = iphone:clang:latest:12.0
ARCHS = arm64 arm64e
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = AutoClicker
AutoClicker_FILES = Tweak.m Matcher.c
AutoClicker_CFLAGS = -fobjc-arc -O2
AutoClicker_FRAMEWORKS = UIKit Foundation QuartzCore
AutoClicker_LIBRARIES =

include $(THEOS_MAKE_PATH)/library.mk