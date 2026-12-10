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
import os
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

# ---------- 4.5 字符串加密（构建期自动做，源码不用改） ----------
# 目的：让 strings / hopper 里看不到中文文案、NSUserDefaults key、URL、SDK 名字
# 做法：把 @"..." 换成 zzd((const unsigned char[]){密文}, 长度, key)，运行期异或还原
# 主动跳过的几类：
#   · 文件作用域（静态初始化必须是常量表达式，另行用 constructor 兜）
#   · @selector("...")
#   · # 开头的预处理行
#   · 纯小写标识符（关联对象 key 要求指针稳定，不能每次新建）
#   · 带 \x \u 八进制转义的（解码容易出错，不冒险）
SELECTOR_TAIL = re.compile(r'@selector\s*\(\s*$')
IDENT_ONLY = re.compile(r'[a-z][A-Za-z0-9_]{0,15}')
GLOBAL_STR = re.compile(
    r'^[ \t]*static[ \t]+NSString[ \t]*\*[ \t]*(\w+)[ \t]*=[ \t]*@"((?:[^"\\\n]|\\.)*)"[ \t]*;[ \t]*$',
    re.M)
_glob_init = []


def _unescape(raw):
    out = []
    i = 0
    while i < len(raw):
        c = raw[i]
        if c == '\\' and i + 1 < len(raw):
            e = raw[i + 1]
            if e == 'n':
                out.append('\n')
            elif e == 't':
                out.append('\t')
            elif e == 'r':
                out.append('\r')
            elif e == '"':
                out.append('"')
            elif e == "'":
                out.append("'")
            elif e == '\\':
                out.append('\\')
            else:
                out.append(e)
            i += 2
        else:
            out.append(c)
            i += 1
    return ''.join(out)


def _cipher(text):
    data = text.encode('utf-8')
    key = (int(hashlib.sha1(data).hexdigest()[:2], 16) + 0x1d) & 0xff
    enc = bytes((b ^ ((key + 7 * i) & 0xff)) for i, b in enumerate(data))
    body = ",".join("0x%02x" % b for b in enc)
    return "zzd((const unsigned char[]){%s}, %d, 0x%02x)" % (body, len(data), key)


def _encrypt_literals(src):
    res = []
    i = 0
    n = len(src)
    depth = 0
    done = 0

    def parse_at(pos):
        j = pos + 2
        body = []
        while j < n:
            c = src[j]
            if c == '\\':
                body.append(src[j:j + 2])
                j += 2
                continue
            if c == '"':
                return ''.join(body), j + 1, True
            if c == '\n':
                return '', j, False
            body.append(c)
            j += 1
        return '', j, False

    while i < n:
        ch = src[i]
        if ch == '/' and i + 1 < n and src[i + 1] == '/':
            j = src.find('\n', i)
            if j < 0:
                j = n
            res.append(src[i:j])
            i = j
            continue
        if ch == '/' and i + 1 < n and src[i + 1] == '*':
            j = src.find('*/', i + 2)
            j = n if j < 0 else j + 2
            res.append(src[i:j])
            i = j
            continue
        if ch == '{':
            depth += 1
            res.append(ch)
            i += 1
            continue
        if ch == '}':
            depth -= 1
            res.append(ch)
            i += 1
            continue
        if ch == '@' and i + 1 < n and src[i + 1] == '"':
            start = i
            raw, j, ok = parse_at(i)
            if not ok:
                res.append(ch)
                i += 1
                continue

            # 编译期相邻字符串拼接（@"a" @"b" 跨行写的那种）必须合并成一条，
            # 否则会变成 zzd(...) zzd(...) 两个表达式挨在一起，编不过
            while True:
                k = j
                while k < n and src[k] in ' \t\r\n':
                    k += 1
                if k + 1 < n and src[k] == '@' and src[k + 1] == '"':
                    nxt, j2, ok2 = parse_at(k)
                    if not ok2:
                        break
                    raw += nxt
                    j = j2
                    continue
                break
            i = j

            line_start = src.rfind('\n', 0, start) + 1
            head = src[line_start:start]

            if (depth <= 0 or raw == '' or
                    head.lstrip().startswith('#') or
                    SELECTOR_TAIL.search(src[max(0, start - 40):start]) or
                    IDENT_ONLY.fullmatch(raw) or
                    '\\x' in raw or '\\u' in raw or
                    ('static' in head and '=' in head)):
                res.append(src[start:i])
                continue

            res.append(_cipher(_unescape(raw)))
            done += 1
            continue
        res.append(ch)
        i += 1

    return ''.join(res), done


def _hoist_globals(src):
    def repl(m):
        name = m.group(1)
        body = m.group(2)
        _glob_init.append("%s = %s;" % (name, _cipher(_unescape(body))))
        return "static NSString *%s = nil;" % name

    return GLOBAL_STR.sub(repl, src)


BOOT = (
    '#import <Foundation/Foundation.h>\n'
    '#include <stdlib.h>\n'
    '/* ---- 字符串运行期解码（构建期自动生成） ---- */\n'
    'static NSString *zzd(const unsigned char *p, unsigned long n, unsigned char k)\n'
    '{\n'
    '    char *b;\n'
    '    unsigned long i;\n'
    '    NSString *r;\n'
    '\n'
    '    if (!p || n == 0) return @"";\n'
    '    b = (char *)malloc(n + 1);\n'
    '    if (!b) return @"";\n'
    '    for (i = 0; i < n; i++) {\n'
    '        b[i] = (char)(unsigned char)(p[i] ^ (unsigned char)(k + (unsigned char)(i * 7UL)));\n'
    '    }\n'
    '    b[n] = 0;\n'
    '    r = [[NSString alloc] initWithBytes:b length:n encoding:NSUTF8StringEncoding];\n'
    '    free(b);\n'
    '    return r ? r : @"";\n'
    '}\n'
    '\n')

n_str = 0
chk = out
if os.environ.get('AC_NO_STR') != '1':
    pre = dict((c, out.count(c)) for c in '{}[]()')
    out = _hoist_globals(out)
    out, n_str = _encrypt_literals(out)
    for a, b in [('{', '}'), ('[', ']'), ('(', ')')]:
        if (out.count(a) - pre[a]) != (out.count(b) - pre[b]):
            sys.stderr.write("[obfuscate] 加密后括号数量变了 %s%s（%d/%d -> %d/%d）\n"
                             % (a, b, pre[a], pre[b], out.count(a), out.count(b)))
            sys.exit(1)
    out = BOOT + out
    if _glob_init:
        out += ("\n__attribute__((constructor)) static void zzi(void)\n{\n    "
                + "\n    ".join(_glob_init) + "\n}\n")

# ---------- 5. 自校验 ----------
errs = []

left = set(pat.findall(re.sub(r'@?"(?:[^"\\\n]|\\.)*"|\'(?:[^\'\\\n]|\\.)*\'', '""', chk))) - drop
if left:
    errs.append("改名后有残留符号: %s" % ", ".join(sorted(left)[:8]))

# 只看"改名前后各类括号数量有没有变"，源码里注释本来就带括号，不做严格配平判断
for a, b, tag in [('{', '}', '花括号'), ('[', ']', '方括号'), ('(', ')', '圆括号')]:
    if code.count(a) != chk.count(a) or code.count(b) != chk.count(b):
        errs.append("%s 数量变化: 原 %d/%d -> 新 %d/%d"
                    % (tag, code.count(a), code.count(b), chk.count(a), chk.count(b)))

# 这几个 selector 是打给系统类（UIApplication）的，本文件里不该有实现
SYS_SEL = {'openURL:', 'openURL:options:completionHandler:', 'canOpenURL:'}

sels = set(re.findall(r'@selector\(([A-Za-z0-9_:]+)\)', chk))
impl = set(re.findall(r'-\s*\([^)]*\)\s*([A-Za-z0-9_:]+)', chk))
missing = [s for s in sels if s not in impl and s not in SYS_SEL]
if missing:
    errs.append("@selector 没有对应实现: %s" % ", ".join(missing[:5]))

# 类声明两端的名字必须一致
decl = re.findall(r'@interface\s+(\S+)', chk)
impls = re.findall(r'@implementation\s+([A-Za-z0-9_]+)', chk)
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
print("[obfuscate] 已改名 %d 个符号，加密 %d 条字符串 -> %s"
      % (len(mapping), n_str, DST))
for k in sorted(mapping)[:6]:
    print("    %-24s -> %s" % (k, mapping[k]))