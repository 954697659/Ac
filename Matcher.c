//
//  Matcher.c
//  灰度模板匹配（找图）
//
//  三级策略（速度与命中率兼顾）：
//    1) 分层：屏幕和模板都按 2×2 平均法降到半分辨率（平均法而不是跳采样，
//       避免高频纹理相位混叠导致漏检），小模板自动退回全分辨率。
//    2) 粗定位：半分辨率上跳格 SAD，带提前剪枝，保留最好的 K 个候选点，
//       而不是只留一个 —— 单点 SAD 最小往往落在边缘/重复纹理上，
//       真目标往往排第二第三，只精修一个点就是漏检的主要原因。
//    3) 精修：每个候选映射回全分辨率，在 ±(2f+2) 窗口内做 NCC，
//       取分数最高的那个；不够阈值就换模板尺度（0.92 / 1.08）整轮重来，
//       解决 UI 缩放、分辨率不一致导致的“图对但就是匹配不上”。
//

#include "Matcher.h"
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <math.h>

#define kMaxCand 10      /* 粗定位保留的候选点个数 */

typedef struct {
    long sad;
    int x;
    int y;
} Cand;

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
        if (sum > limit) return sum;   /* 已比当前最差候选还差，直接放弃 */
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

/* 平均法降采样：f×f 块取均值，比跳采样稳得多 */
static uint8_t *gray_down(const uint8_t *src, int sw, int sh, int f, int *ow, int *oh)
{
    int w = sw / f;
    int h = sh / f;
    int x, y, dx, dy, k;
    uint8_t *dst;

    if (w < 1 || h < 1) return NULL;

    dst = (uint8_t *)malloc((size_t)w * (size_t)h);
    if (!dst) return NULL;

    k = f * f;
    for (y = 0; y < h; y++) {
        for (x = 0; x < w; x++) {
            int sum = 0;

            for (dy = 0; dy < f; dy++) {
                const uint8_t *r = src + (size_t)(y * f + dy) * sw + x * f;

                for (dx = 0; dx < f; dx++) sum += r[dx];
            }
            dst[(size_t)y * w + x] = (uint8_t)(sum / k);
        }
    }

    *ow = w;
    *oh = h;
    return dst;
}

/* 模板双线性缩放，用于尺度兜底 */
static uint8_t *tmpl_scale(const uint8_t *T, int tw, int th, double s, int *ow, int *oh)
{
    int w = (int)((double)tw * s + 0.5);
    int h = (int)((double)th * s + 0.5);
    int x, y;
    uint8_t *dst;

    if (w < 4) w = 4;
    if (h < 4) h = 4;

    dst = (uint8_t *)malloc((size_t)w * (size_t)h);
    if (!dst) return NULL;

    for (y = 0; y < h; y++) {
        double sy = ((double)y + 0.5) / s - 0.5;
        int y0 = (int)floor(sy);
        double fy = sy - (double)y0;

        if (y0 < 0) { y0 = 0; fy = 0.0; }
        if (y0 > th - 1) { y0 = th - 1; fy = 0.0; }

        {
            const uint8_t *r0 = T + (size_t)y0 * tw;
            const uint8_t *r1 = T + (size_t)((y0 + 1 < th) ? (y0 + 1) : y0) * tw;

            for (x = 0; x < w; x++) {
                double sx = ((double)x + 0.5) / s - 0.5;
                int x0 = (int)floor(sx);
                double fx = sx - (double)x0;
                double v;

                if (x0 < 0) { x0 = 0; fx = 0.0; }
                if (x0 > tw - 1) { x0 = tw - 1; fx = 0.0; }

                v = (1.0 - fy) * ((1.0 - fx) * r0[x0] + fx * r0[(x0 + 1 < tw) ? (x0 + 1) : x0])
                  + fy * ((1.0 - fx) * r1[x0] + fx * r1[(x0 + 1 < tw) ? (x0 + 1) : x0]);

                dst[(size_t)y * w + x] = (uint8_t)(v < 0.0 ? 0.0 : (v > 255.0 ? 255.0 : v));
            }
        }
    }

    *ow = w;
    *oh = h;
    return dst;
}

/* 梯度幅值图：|dx| + |dy|。粗定位在它上面比，整体亮度变化、
   游戏里的压暗/泛光/半透明遮罩都不会把真目标挤下去 */
static uint8_t *edge_map(const uint8_t *g, int w, int h)
{
    uint8_t *e;
    int x, y;

    if (w < 3 || h < 3) return NULL;

    e = (uint8_t *)malloc((size_t)w * (size_t)h);
    if (!e) return NULL;

    for (y = 0; y < h; y++) {
        int ym = (y > 0) ? y - 1 : 0;
        int yp = (y + 1 < h) ? y + 1 : h - 1;
        const uint8_t *rm = g + (size_t)ym * w;
        const uint8_t *rp = g + (size_t)yp * w;
        const uint8_t *rc = g + (size_t)y * w;

        for (x = 0; x < w; x++) {
            int xm = (x > 0) ? x - 1 : 0;
            int xp = (x + 1 < w) ? x + 1 : w - 1;
            int gx = (int)rc[xp] - (int)rc[xm];
            int gy = (int)rp[x] - (int)rm[x];
            int v = (gx < 0 ? -gx : gx) + (gy < 0 ? -gy : gy);

            e[(size_t)y * w + x] = (uint8_t)(v > 255 ? 255 : v);
        }
    }

    return e;
}

/* 维护一个按 SAD 升序的小顶堆（这里是简单插入排序，K 很小） */
static void push_cand(Cand *out, int *n, int k, long sad, int x, int y)
{
    int i;

    if (*n >= k && sad >= out[k - 1].sad) return;

    i = (*n < k) ? *n : (k - 1);
    while (i > 0 && out[i - 1].sad > sad) {
        out[i] = out[i - 1];
        i--;
    }
    out[i].sad = sad;
    out[i].x = x;
    out[i].y = y;

    if (*n < k) (*n)++;
}

/* 粗定位：跳格 SAD，收 K 个候选 */
static int coarse_cands(const uint8_t *S, int sw, int sh,
                        const uint8_t *T, int tw, int th,
                        int stepPos, int stepPix,
                        Cand *out, int k)
{
    int n = 0;
    int mx = sw - tw;
    int my = sh - th;
    int x, y;
    long limit;

    if (mx < 0 || my < 0 || k <= 0) return 0;

    for (y = 0; y <= my; y += stepPos) {
        for (x = 0; x <= mx; x += stepPos) {
            limit = (n < k) ? LONG_MAX : out[n - 1].sad;
            push_cand(out, &n, k,
                      sad_sampled(S + (size_t)y * sw + x, sw, T, tw, tw, th, stepPix, limit),
                      x, y);
        }

        /* 补最右一列，别让右边界上的目标落在网格缝里 */
        limit = (n < k) ? LONG_MAX : out[n - 1].sad;
        push_cand(out, &n, k,
                  sad_sampled(S + (size_t)y * sw + mx, sw, T, tw, tw, th, stepPix, limit),
                  mx, y);
    }

    for (x = 0; x <= mx; x += stepPos) {
        limit = (n < k) ? LONG_MAX : out[n - 1].sad;
        push_cand(out, &n, k,
                  sad_sampled(S + (size_t)my * sw + x, sw, T, tw, tw, th, stepPix, limit),
                  x, my);
    }

    limit = (n < k) ? LONG_MAX : out[n - 1].sad;
    push_cand(out, &n, k,
              sad_sampled(S + (size_t)my * sw + mx, sw, T, tw, tw, th, stepPix, limit),
              mx, my);

    /* 去重：相隔不到半个模板的点属于同一个热点，
       不去重的话 K 个候选会全挤在一处，真目标就被挤出去了 */
    if (n > 1) {
        int keep = 1;
        int i, j;
        int rx = tw / 2, ry = th / 2;

        if (rx < 1) rx = 1;
        if (ry < 1) ry = 1;

        for (i = 1; i < n; i++) {
            int dup = 0;

            for (j = 0; j < keep; j++) {
                int dx = out[i].x - out[j].x;
                int dy = out[i].y - out[j].y;

                if (dx < 0) dx = -dx;
                if (dy < 0) dy = -dy;
                if (dx < rx && dy < ry) { dup = 1; break; }
            }
            if (!dup) out[keep++] = out[i];
        }
        n = keep;
    }

    return n;
}

/* 单点周边做 NCC 精修，返回最高分 */
static double refine_near(const uint8_t *S, int sw, int sh,
                          const uint8_t *T, int tw, int th,
                          int cx, int cy, int rad, int *fx, int *fy)
{
    int mx = sw - tw;
    int my = sh - th;
    int x0 = cx - rad, y0 = cy - rad, x1 = cx + rad, y1 = cy + rad;
    int x, y;
    double best = -2.0;
    int bx = cx, by = cy;

    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > mx) x1 = mx;
    if (y1 > my) y1 = my;

    for (y = y0; y <= y1; y++) {
        for (x = x0; x <= x1; x++) {
            double s = ncc_at(S, sw, x, y, T, tw, tw, th);

            if (s > best) {
                best = s;
                bx = x;
                by = y;
            }
        }
    }

    *fx = bx;
    *fy = by;
    return best;
}

/* 像素级复核：NCC 只看整体相关，界面里大量「白底 + 一行字」的卡片
   互相之间 NCC 也偏高，所以命中后再按块逐像素比一遍，
   差异过大就判为误命中（返回 0），宁可漏一次也别点错地方 */
static int verify_patch(const uint8_t *S, int sw, int sh,
                        const uint8_t *T, int tw, int th, int ox, int oy,
                        double score)
{
    long near = 0;
    long sum = 0;
    long n = (long)tw * (long)th;
    int x, y;

    if (!S || !T || tw <= 0 || th <= 0) return 0;
    if (ox < 0 || oy < 0) return 0;
    if (ox + tw > sw || oy + th > sh) return 0;
    /* 相关性已经高到这个份上，是同一块图，别被主题色/蒙层这种整体偏色卡掉 */
    if (score >= 0.93) return 1;

    for (y = 0; y < th; y++) {
        const uint8_t *rs = S + (size_t)(oy + y) * (size_t)sw + (size_t)ox;
        const uint8_t *rt = T + (size_t)y * (size_t)tw;

        for (x = 0; x < tw; x++) {
            int d = (int)rs[x] - (int)rt[x];

            if (d < 0) d = -d;
            sum += d;
            if (d <= 14) near++;
        }
    }

    if (n <= 0) return 0;
    if (sum / n <= 10) return 1;                       /* 几乎一样，直接过 */
    if ((double)near / (double)n < 0.85) return 0;     /* 大面积对不上 */
    if ((double)sum / (double)n > 20.0) return 0;      /* 整体偏差过大 */
    return 1;
}

/* 一个尺度上的完整匹配；返回 1 命中，0 未达阈值 */
static int match_once(const uint8_t *S, int sw, int sh,
                      const uint8_t *T0, int tw0, int th0,
                      double scale, double threshold,
                      double *score, int *hx, int *hy)
{
    uint8_t *T = NULL;
    uint8_t *sd = NULL;
    uint8_t *td = NULL;
    uint8_t *se = NULL;
    uint8_t *te = NULL;
    int tw = tw0, th = th0;
    int sdw = 0, sdh = 0, tdw = 0, tdh = 0;
    int f = 2;
    int longest, stepPos, stepPix;
    Cand cands[kMaxCand];
    int n = 0, i;
    double best = -2.0;
    int bx = 0, by = 0;
    int ok = 0;

    if (scale > 0.999 && scale < 1.001) {
        T = (uint8_t *)T0;                 /* 原尺度不复制，直接用 */
    } else {
        T = tmpl_scale(T0, tw0, th0, scale, &tw, &th);
        if (!T) return 0;
    }

    if (tw < 8 || th < 8 || tw > sw || th > sh) goto done;

    /* 小模板不分层，半分辨率会把细节抹平 */
    if (tw < 40 || th < 24) f = 1;
    /* 模板几乎铺满屏幕时别分层，否则半分辨率下只剩几个落点 */
    if (f == 2 && (sw - tw < 16 || sh - th < 16)) f = 1;

    if (f == 2) {
        sd = gray_down(S, sw, sh, 2, &sdw, &sdh);
        td = gray_down(T, tw, th, 2, &tdw, &tdh);
        if (!sd || !td) goto done;
    } else {
        sd = (uint8_t *)S;
        td = T;
        sdw = sw;
        sdh = sh;
        tdw = tw;
        tdh = th;
    }

    se = edge_map(sd, sdw, sdh);
    te = edge_map(td, tdw, tdh);
    if (!se || !te) goto done;

    longest = (tdw > tdh) ? tdw : tdh;
    stepPos = (f == 2) ? 2 : (longest / 8);
    if (stepPos < 1) stepPos = 1;
    if (stepPos > 8) stepPos = 8;

    stepPix = 1;
    if ((long)tdw * tdh > 1200) stepPix = 2;
    if ((long)tdw * tdh > 4000) stepPix = 3;

    n = coarse_cands(se, sdw, sdh, te, tdw, tdh, stepPos, stepPix, cands, kMaxCand);
    if (n <= 0) goto done;

    /* 候选先用半分辨率 NCC 排个序，只把最像的两个送去全分辨率精修，
       既保住多候选带来的命中率，又不会因为候选多而变慢 */
    if (n > 3 && f == 2) {
        int bestIdx = -1, secondIdx = -1;
        double s1 = -2.0, s2 = -2.0;

        for (i = 0; i < n; i++) {
            int px = cands[i].x, py = cands[i].y;
            double s = refine_near(sd, sdw, sdh, td, tdw, tdh,
                                   px, py, 2, &px, &py);

            cands[i].x = px;
            cands[i].y = py;

            if (s > s1) {
                s2 = s1;
                secondIdx = bestIdx;
                s1 = s;
                bestIdx = i;
            } else if (s > s2) {
                s2 = s;
                secondIdx = i;
            }
        }

        {
            int keep[2];
            int kn = 0;

            keep[kn++] = (bestIdx >= 0) ? bestIdx : 0;
            if (secondIdx >= 0 && secondIdx != bestIdx) keep[kn++] = secondIdx;

            for (i = 0; i < kn; i++) {
                int cx = cands[keep[i]].x * f;
                int cy = cands[keep[i]].y * f;
                int fx = cx, fy = cy;
                double s = refine_near(S, sw, sh, T, tw, th, cx, cy, stepPos * f + 3, &fx, &fy);

                if (s > best) {
                    best = s;
                    bx = fx;
                    by = fy;
                }
            }
        }
    } else {
        int kn = (n > 3) ? 3 : n;

        for (i = 0; i < kn; i++) {
            int cx = cands[i].x * f;
            int cy = cands[i].y * f;
            int fx = cx, fy = cy;
            double s = refine_near(S, sw, sh, T, tw, th, cx, cy, stepPos * f + 3, &fx, &fy);

            if (s > best) {
                best = s;
                bx = fx;
                by = fy;
            }
        }
    }

    *score = best;
    *hx = bx;
    *hy = by;
    if (best >= threshold && verify_patch(S, sw, sh, T, tw, th, bx, by, best)) ok = 1;

done:
    if (se) free(se);
    if (te) free(te);
    if (sd && sd != S) free(sd);
    if (td && td != T) free(td);
    if (T && T != T0) free(T);
    return ok;
}

int MatchTemplateGray(const uint8_t *screen, int sw, int sh,
                      const uint8_t *tmpl, int tw, int th,
                      double threshold, MatchHit *hits, int maxHits)
{
    static const double scales[] = {1.0, 0.92, 1.08};
    int i;
    int found = 0;
    double bestScore = -2.0;
    int bx = 0, by = 0;

    if (!screen || !tmpl || !hits || maxHits <= 0) return 0;
    if (tw < 4 || th < 4) return 0;
    if (tw > sw || th > sh) return 0;
    if (threshold <= 0.0) threshold = 0.80;

    /* 先原尺度；差一点点（阈值往下 0.18 以内）再换 0.92 / 1.08 各试一次，
       完全不沾边的模板不用白跑两轮 */
    for (i = 0; i < (int)(sizeof(scales) / sizeof(scales[0])); i++) {
        double s = -2.0;
        int x = 0, y = 0;
        /* 缩放后的匹配天生更松，要求高一点点，避免靠缩放凑出假命中 */
        double need = (i == 0) ? threshold : (threshold + 0.04);

        if (match_once(screen, sw, sh, tmpl, tw, th, scales[i], need, &s, &x, &y)) {
            found = 1;
            if (s > bestScore) {
                bestScore = s;
                bx = x;
                by = y;
            }
            break;
        }
        if (s > bestScore) bestScore = s;
        if (i == 0 && s < threshold - 0.18) return 0;   /* 差太远，别试了 */
    }

    if (!found) return 0;                               /* 没有一个尺度真正过复核 */
    if (bestScore < threshold) return 0;

    hits[0].x = bx;
    hits[0].y = by;
    hits[0].score = bestScore;
    return 1;
}