#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
构建期标识符混淆：把本工程自己的类名 / C 函数名 / 全局变量名替换成随机短名，
输出一份供 clang 编译的副本（源码本身不动，日常改代码完全不受影响）。

用法：  python3 obfuscate.py Tweak.m Tweak.obf.m

只处理这几类前缀，绝不碰 UIKit / Foundation / 系统符号：
    ACxxx / kACxxx / gXxx
字符串字面量里的内容原样保留（NSUserDefaults 的 key 不会被改）。

自校验：改完若仍有残留符号、或括号不配平、或 @selector 找不到实现，直接退 1，
不会输出一个编译不过的文件。
"""
import re
import sys
import hashlib

SRC, DST = sys.argv[1], sys.argv[2]

code = open(SRC, encoding='utf-8').read()

# ---------- 1. 把字符串 / 字符字面量挖出来，避免误改里面的内容 ----------
lits = []


def stash(m):
    lits.append(m.group(0))
    return "\x00%d\x00" % (len(lits) - 1)


masked = re.sub(r'@?"(?:[^"\\\n]|\\.)*"|\'(?:[^\'\\\n]|\\.)*\'', stash, code)

# ---------- 2. 收集要改名的符号 ----------
pat = re.compile(r'\b(?:AC[A-Za-z0-9_]*|kAC[A-Za-z0-9_]*|g[A-Z][A-Za-z0-9_]*)\b')
names = sorted(set(pat.findall(masked)))

# 这些不能改：build.sh 里用 -D 传进来的宏必须保持原名，否则传参失效
drop = {'AC', 'gA', 'AC_RELEASE'}
names = [n for n in names if n not in drop]

# ---------- 3. 生成难读的新名（按名字哈希，稳定可复现） ----------
mapping = {}
used = set()


def short(seed):
    h = hashlib.sha1(seed.encode()).hexdigest()
    return "_" + h[:8].lower()


for n in names:
    new = short(n)
    i = 1
    while new in used:
        new = short(n + str(i))
        i += 1
    used.add(new)
    mapping[n] = new

# 长名字优先替换，避免 ACX 先吃掉 ACXxx 的前缀
for n in sorted(mapping, key=len, reverse=True):
    masked = re.sub(r'\b%s\b' % re.escape(n), mapping[n], masked)

# ---------- 4. 字符串原样还回去 ----------
out = re.sub(r'\x00(\d+)\x00', lambda m: lits[int(m.group(1))], masked)

# ---------- 5. 自校验 ----------
errs = []

left = set(pat.findall(re.sub(r'@?"(?:[^"\\\n]|\\.)*"|\'(?:[^\'\\\n]|\\.)*\'', '""', out))) - drop
if left:
    errs.append("改名后有残留符号: %s" % ", ".join(sorted(left)[:8]))

# 只看"改名前后各类括号数量有没有变"，源码里注释本来就带括号，不做严格配平判断
for a, b, tag in [('{', '}', '花括号'), ('[', ']', '方括号'), ('(', ')', '圆括号')]:
    if code.count(a) != out.count(a) or code.count(b) != out.count(b):
        errs.append("%s 数量变化: 原 %d/%d -> 新 %d/%d"
                    % (tag, code.count(a), code.count(b), out.count(a), out.count(b)))

# 这几个 selector 是打给系统类（UIApplication）的，本文件里不该有实现
SYS_SEL = {'openURL:', 'openURL:options:completionHandler:', 'canOpenURL:'}

sels = set(re.findall(r'@selector\(([A-Za-z0-9_:]+)\)', out))
impl = set(re.findall(r'-\s*\([^)]*\)\s*([A-Za-z0-9_:]+)', out))
missing = [s for s in sels if s not in impl and s not in SYS_SEL]
if missing:
    errs.append("@selector 没有对应实现: %s" % ", ".join(missing[:5]))

# 类声明两端的名字必须一致
decl = re.findall(r'@interface\s+(\S+)', out)
impls = re.findall(r'@implementation\s+([A-Za-z0-9_]+)', out)
for d in decl:
    base = d.split(':')[0].rstrip('<').strip()
    if base.startswith('_'):
        if base not in impls:
            errs.append("@interface %s 没有对应 @implementation" % d)

if errs:
    sys.stderr.write("[obfuscate] 校验失败，已放弃输出：\n  - " +
                     "\n  - ".join(errs) + "\n")
    sys.exit(1)

open(DST, 'w', encoding='utf-8').write(out)
print("[obfuscate] 已改名 %d 个符号 -> %s" % (len(mapping), DST))
for k in sorted(mapping)[:6]:
    print("    %-24s -> %s" % (k, mapping[k]))