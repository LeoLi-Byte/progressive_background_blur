#version 460 core
#include <flutter/runtime_effect.glsl>

// Progressive background blur，配合 ImageFilter.shader + BackdropFilter 使用。
//
// 【引擎自动绑定，Dart 侧不要设置】
//   1. 第一个 vec2       u_size    ：输入纹理尺寸；
//   2. 第一个 sampler2D  u_texture ：待模糊的背景输入。
//
// 【坐标空间】
//   作为背景滤镜时，u_texture 是整屏快照；ImageFilter.compose 第二遍（垂直 pass）的
//   中间快照同样按整屏覆盖域分配。FlutterFragCoord() 取的是几何顶点 position（矩形从
//   (0,0) 排到 u_size），并非 gl_FragCoord，因此两个 pass 中它都是相对整屏纹理的像素
//   坐标。组件自身只占屏幕一小块，不能直接用 fragCoord / u_size 当作组件内 0..1 的渐变
//   位置；u_begin / u_end 由 Dart 侧换算为整屏纹理中的归一化坐标后传入。

// 单方向卷积的最大半径；127 对应 255 个采样点（含中心采样）。
// GLSL 要求循环上界为常量，因此主循环使用该常量并在内部按实际半径 break。
#define MAX_KERNEL_RADIUS 127

uniform vec2 u_size;           // 引擎自动写入：输入纹理尺寸（背景快照，通常为整屏物理像素）
uniform sampler2D u_texture;   // 引擎自动绑定：待模糊的背景

uniform float u_sigma_start;   // 渐变起点 u_begin 处的高斯 sigma，对应 Figma Start；单位为输入纹理像素（物理像素），由调用方原样传入
uniform float u_sigma_end;     // 渐变终点 u_end 处的高斯 sigma，对应 Figma End；单位同上
uniform float u_direction;     // 0 = 横向卷积，1 = 纵向卷积（compose 两次实现可分离高斯）
uniform vec2 u_begin;          // 渐变起点在输入纹理中的归一化坐标（0..1，y 自上而下）
uniform vec2 u_end;            // 渐变终点在输入纹理中的归一化坐标（0..1，y 自上而下）

out vec4 frag_color;

void main() {
  vec2 uv = FlutterFragCoord().xy / u_size;

  // 采样坐标：Impeller 在 OpenGL(ES) 后端下纹理 y 轴反向；
  // 而 FlutterFragCoord 的 y 始终自上而下，不受影响。
  vec2 sample_uv = uv;
#ifdef IMPELLER_TARGET_OPENGLES
  sample_uv.y = 1.0 - uv.y;
#endif

  // 渐变参数 t：片元坐标在 begin->end 连线上的投影比例，仅在两点之间从 0 线性变化到 1。
  // begin/end 重合（区域宽或高塌缩为 0）时分母兜底，防止除零产生 NaN。
  vec2 axis = u_end - u_begin;
  float t = clamp(dot(uv - u_begin, axis) / max(dot(axis, axis), 1e-10), 0.0, 1.0);
  float sigma = mix(u_sigma_start, u_sigma_end, t);
  vec2 dir = u_direction == 0.0 ? vec2(1.0, 0.0) : vec2(0.0, 1.0);

  // 当前片元 sigma 近似为 0（清晰端）：跳过卷积，直接采样输出。
  if (sigma < 1e-5) {
    frag_color = texture(u_texture, sample_uv);
    return;
  }

  // 高斯核半径取 3σ（覆盖 99.7% 权重）。GLSL 的循环上界必须是常量，因此半径最多
  // 127（共 255 个采样点，对应 σ≈42.3）；触顶后把有效 σ 一并钳制到 127/3，
  // 使更大的输入不会改变权重形状。
  int kernel_radius = int(ceil(3.0 * sigma));
  if (kernel_radius > MAX_KERNEL_RADIUS) {
    kernel_radius = MAX_KERNEL_RADIUS;
    sigma = float(MAX_KERNEL_RADIUS) / 3.0;
  }

  // 利用高斯核的对称性：中心采样一次，正负偏移共用同一个权重，
  // 将 exp 计算和循环次数减半，纹理采样次数保持不变。
  float inverse_two_sigma_squared = 1.0 / (2.0 * sigma * sigma);
  vec2 sample_step = dir / u_size;
  vec4 color = texture(u_texture, sample_uv);
  float total_weight = 1.0;

  for (int i = 1; i <= MAX_KERNEL_RADIUS; i++) {
    if (i > kernel_radius) {
      break;
    }

    float distance = float(i);
    float weight = exp(-distance * distance * inverse_two_sigma_squared);
    vec2 offset = sample_step * distance;
    color += texture(u_texture, sample_uv + offset) * weight;
    color += texture(u_texture, sample_uv - offset) * weight;
    total_weight += 2.0 * weight;
  }

  frag_color = color / total_weight;
}
