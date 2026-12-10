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
FRAMEWORKS="-framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics -framework Vision"
CFLAGS="-O2 -fobjc-arc -isysroot $SDK -miphoneos-version-min=$MIN_IOS -I."

rm -f *.o AutoClicker_*.dylib AutoClicker.dylib

# 每个架构：先分别编译目标文件，再链接成该架构的 dylib
for ARCH in arm64 arm64e; do
  echo "==> 编译 $ARCH"
  clang -c Matcher.c $CFLAGS -arch $ARCH -o "Matcher_$ARCH.o"
  clang -c Tweak.m   $CFLAGS -arch $ARCH -o "Tweak_$ARCH.o"
  clang -dynamiclib "Matcher_$ARCH.o" "Tweak_$ARCH.o" \
        $CFLAGS $FRAMEWORKS -arch $ARCH \
        -install_name @executable_path/AutoClicker.dylib \
        -o "AutoClicker_$ARCH.dylib"
done

echo "==> 合并双架构"
lipo -create AutoClicker_arm64.dylib AutoClicker_arm64e.dylib -output AutoClicker.dylib

rm -f *.o AutoClicker_arm64.dylib AutoClicker_arm64e.dylib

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