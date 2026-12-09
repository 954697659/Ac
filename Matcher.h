//
//  Matcher.h
//  灰度模板匹配（找图）——纯 C 实现，无第三方依赖
//

#ifndef MATCHER_H
#define MATCHER_H

#include <stdint.h>

typedef struct {
    int x;          /* 命中区域左上角 X（与输入灰度图同坐标系） */
    int y;          /* 命中区域左上角 Y */
    double score;   /* 相似度 0 ~ 1，越大越像 */
} MatchHit;

/**
 * 在 screen 灰度图中查找 tmpl 灰度图。
 *
 * 策略：先按步长缩小做粗匹配（SAD + 提前剪枝），再在候选点附近用
 * NCC（归一化互相关）做全分辨率精修，因此对整体亮度/对比度变化不敏感。
 *
 * @param screen   屏幕灰度图，行优先，stride = sw
 * @param sw, sh   屏幕宽高（像素）
 * @param tmpl     模板灰度图，行优先，stride = tw
 * @param tw, th   模板宽高（像素）
 * @param threshold 接受阈值，建议 0.80 ~ 0.92
 * @param hits     输出结果数组（按 score 降序）
 * @param maxHits  结果数组容量
 * @return 命中数量；0 表示没找到
 */
int MatchTemplateGray(const uint8_t *screen, int sw, int sh,
                      const uint8_t *tmpl, int tw, int th,
                      double threshold, MatchHit *hits, int maxHits);

#endif /* MATCHER_H */