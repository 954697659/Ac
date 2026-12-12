#!/bin/bash
# 一键编译 AutoClicker.dylib
# 前置条件：完整版 Xcode（App Store 下载），只有 Command Line Tools 不够，因为没有 iOS SDK
set -e

echo "==> 检查环境"
xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1 || {
  echo ""
  echo "找不到 iOS SDK。需要安装完整版 Xcode："
  echo "  1) App Store 搜索 Xcode 安装（约 7~10GB），装完至少打开一次同意协议"
  echo "  2) sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
  echo "  3) sudo xcodebuild -license accept"
  echo ""
  echo "只用 xcode-select --install 安装的 Command Line Tools 里没有 iOS SDK，编不了 iOS dylib。"
  exit 1
}

SDK=$(xcrun --sdk iphoneos --show-sdk-path)
echo "SDK: $SDK"

MIN_IOS=12.0
FRAMEWORKS="-framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics -framework Vision -framework AVFoundation -framework CoreMedia"
# -fvisibility=hidden：不把内部符号导出去，别人 nm 列不出类名/方法名
# 不影响源码可读性和后续加功能，只是让产物更难逆
CFLAGS="-O2 -fobjc-arc -fvisibility=hidden -fvisibility-inlines-hidden -DAC_RELEASE=1 -isysroot $SDK -miphoneos-version-min=$MIN_IOS -I."
LDFLAGS="-Wl,-dead_strip -Wl,-x"

rm -f *.o AutoClicker_*.dylib AutoClicker.dylib Tweak.obf.m

# 标识符混淆 + 字符串加密：编译前把类名 / 函数名 / 全局变量名换掉，
# 同时把 @"..." 文案、NSUserDefaults key、URL、SDK 关键词加密成运行期解码，
# 产物里 strings 抓不到明文。源码本身不动。
# 想全部关掉就把下面这个 1 改成 0；只想关字符串加密：AC_NO_STR=1 ./build.sh
OBFUSCATE=1
SRC="Tweak.m"
if [ "$OBFUSCATE" = "1" ]; then
  echo "==> 混淆标识符"
  if ! python3 obfuscate.py Tweak.m Tweak.obf.m; then
    echo ""
    echo "混淆脚本校验没通过，为免产出有问题的包，本次直接中断。"
    echo "要临时跳过：把 build.sh 里 OBFUSCATE=1 改成 OBFUSCATE=0 再跑。"
    exit 1
  fi
  SRC="Tweak.obf.m"
fi

# 每个架构：先分别编译目标文件，再链接成该架构的 dylib
for ARCH in arm64 arm64e; do
  echo "==> 编译 $ARCH"
  clang -c Matcher.c $CFLAGS -arch $ARCH -o "Matcher_$ARCH.o"
  clang -c "$SRC"    $CFLAGS -arch $ARCH -o "Tweak_$ARCH.o"
  clang -dynamiclib "Matcher_$ARCH.o" "Tweak_$ARCH.o" \
        $CFLAGS $LDFLAGS $FRAMEWORKS -arch $ARCH \
        -install_name @executable_path/AutoClicker.dylib \
        -o "AutoClicker_$ARCH.dylib"
done

echo "==> 合并双架构"
lipo -create AutoClicker_arm64.dylib AutoClicker_arm64e.dylib -output AutoClicker.dylib

rm -f *.o AutoClicker_arm64.dylib AutoClicker_arm64e.dylib Tweak.obf.m

echo "==> 剥离符号"
# 去掉本地符号和调试符号，产物里不再带函数名表
xcrun strip -S -x AutoClicker.dylib || true

echo "==> 自签名"
if command -v ldid >/dev/null 2>&1; then
  ldid -S AutoClicker.dylib
  echo "已用 ldid 签过（没装也不影响，全能签打包时会重新签）"
else
  echo "未找到 ldid，跳过自签名（不影响全能签注入）"
fi

echo "==> 完成"
lipo -info AutoClicker.dylib
ls -lh AutoClicker.dylib
echo ""
echo "产物路径：$(pwd)/AutoClicker.dylib"