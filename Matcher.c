//
//  Matcher.c
//  灰度模板匹配（找图）
//
//  两阶段策略：
//    1) 粗定位：原图上按 stepPos 跳格滑动，模板内部按 stepPix 抽样做
//       绝对差之和（SAD），带提前剪枝。不对图像降采样，避免高频纹理
//       出现相位混叠导致漏检。
//    2) 精修：在粗定位点 ±stepPos 范围内做全分辨率 NCC（归一化互相关），
//       对整体亮度/对比度变化不敏感。
//

#include "Matcher.h"
#include <stdlib.h>
#include <limits.h>
#include <math.h>

/* 带抽样和提前剪枝的绝对差之和 */
static long sad_sampled(const uint8_t *a, int astride,
                        const uint8_t *b, int bstride,
                        int w, int h, int step, long limit)
{
    long sum = 0;
    int y, x;
    for (y = 0; y < h; y += step) {
        const uint8_t *ra = a + (size_t)y * astride;
        const uint8_t *rb = b + (size_t)y * bstride;
        for (x = 0; x < w; x += step) {
            int d = (int)ra[x] - (int)rb[x];
            sum += (d < 0) ? -d : d;
        }
        if (sum > limit) return sum;   /* 已比当前最优差，直接放弃 */
    }
    return sum;
}

/* 归一化互相关 NCC ∈ [-1, 1] */
static double ncc_at(const uint8_t *S, int sstride, int ox, int oy,
                     const uint8_t *T, int tstride, int tw, int th)
{
    double sumS = 0, sumT = 0, sumSS = 0, sumTT = 0, sumST = 0;
    int y, x;
    for (y = 0; y < th; y++) {
        const uint8_t *rs = S + (size_t)(oy + y) * sstride + ox;
        const uint8_t *rt = T + (size_t)y * tstride;
        for (x = 0; x < tw; x++) {
            double a = (double)rs[x];
            double b = (double)rt[x];
            sumS  += a;
            sumT  += b;
            sumSS += a * a;
            sumTT += b * b;
            sumST += a * b;
        }
    }
    {
        double n = (double)tw * (double)th;
        double num = n * sumST - sumS * sumT;
        double d1 = n * sumSS - sumS * sumS;
        double d2 = n * sumTT - sumT * sumT;
        if (d1 <= 1e-6 || d2 <= 1e-6) return 0.0;
        return num / sqrt(d1 * d2);
    }
}

static void try_pos(const uint8_t *S, int sw,
                    const uint8_t *T, int tw, int th, int stepPix,
                    int x, int y,
                    long *bestS, int *bx, int *by)
{
    long s = sad_sampled(S + (size_t)y * sw + x, sw, T, tw, tw, th, stepPix, *bestS);
    if (s < *bestS) {
        *bestS = s;
        *bx = x;
        *by = y;
    }
}

int MatchTemplateGray(const uint8_t *screen, int sw, int sh,
                      const uint8_t *tmpl, int tw, int th,
                      double threshold, MatchHit *hits, int maxHits)
{
    int longest, stepPos, stepPix, mx, my, x, y;
    long bestS = LONG_MAX;
    int bx = -1, by = -1;
    int cx, cy, rad, x0, x1, y0, y1, fx, fy;
    double bestScore = -2.0;

    if (!screen || !tmpl || !hits || maxHits <= 0) return 0;
    if (tw < 4 || th < 4) return 0;
    if (tw > sw || th > sh) return 0;
    if (threshold <= 0.0) threshold = 0.85;

    longest = (tw > th) ? tw : th;

    /* 粗定位跳格步长：模板越大跳得越开 */
    stepPos = longest / 8;
    if (stepPos < 1) stepPos = 1;
    if (stepPos > 8) stepPos = 8;

    /* 模板内部抽样：模板太大时抽稀，控制单点开销 */
    stepPix = 1;
    if ((long)tw * th > 4000) stepPix = 2;
    if ((long)tw * th > 16000) stepPix = 3;

    mx = sw - tw;
    my = sh - th;

    /* ---- 阶段 1：粗定位（原图跳格 SAD）---- */
    for (y = 0; y <= my; y += stepPos) {
        for (x = 0; x <= mx; x += stepPos) {
            try_pos(screen, sw, tmpl, tw, th, stepPix, x, y, &bestS, &bx, &by);
        }
        /* 补上最右一列，避免网格跳过右边界附近的目标 */
        try_pos(screen, sw, tmpl, tw, th, stepPix, mx, y, &bestS, &bx, &by);
    }
    /* 补上最下一行 */
    for (x = 0; x <= mx; x += stepPos) {
        try_pos(screen, sw, tmpl, tw, th, stepPix, x, my, &bestS, &bx, &by);
    }
    try_pos(screen, sw, tmpl, tw, th, stepPix, mx, my, &bestS, &bx, &by);

    if (bx < 0) return 0;

    /* ---- 阶段 2：精修（全分辨率 NCC）---- */
    cx = bx;
    cy = by;
    rad = stepPos + 2;

    x0 = cx - rad;
    y0 = cy - rad;
    x1 = cx + rad;
    y1 = cy + rad;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > mx) x1 = mx;
    if (y1 > my) y1 = my;

    fx = cx;
    fy = cy;
    for (y = y0; y <= y1; y++) {
        for (x = x0; x <= x1; x++) {
            double s = ncc_at(screen, sw, x, y, tmpl, tw, tw, th);
            if (s > bestScore) {
                bestScore = s;
                fx = x;
                fy = y;
            }
        }
    }

    if (bestScore < threshold) return 0;

    hits[0].x = fx;
    hits[0].y = fy;
    hits[0].score = bestScore;
    return 1;
}