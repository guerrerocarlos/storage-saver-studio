#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

struct RGB {
  float r, g, b;
};
static float clip(float v, float lo = 0, float hi = 1) {
  return std::clamp(v, lo, hi);
}
static float lum(RGB v) { return .2126f * v.r + .7152f * v.g + .0722f * v.b; }
static RGB mul(RGB v, float f) { return {v.r * f, v.g * f, v.b * f}; }
static float gamma(float x) {
  x = clip(x);
  return x <= .0031308f ? 12.92f * x : 1.055f * powf(x, 1.f / 2.4f) - .055f;
}
static float linear(float x) {
  return x <= .04045f ? x / 12.92f : powf((x + .055f) / 1.055f, 2.4f);
}
static RGB gam(RGB v) { return {gamma(v.r), gamma(v.g), gamma(v.b)}; }
static RGB lin(RGB v) { return {linear(v.r), linear(v.g), linear(v.b)}; }
static RGB lab(RGB v) {
  v = lin(v);
  float l = cbrtf(.4122214708f * v.r + .5363325363f * v.g + .0514459929f * v.b),
        m = cbrtf(.2119034982f * v.r + .6806995451f * v.g + .1073969566f * v.b),
        s = cbrtf(.0883024619f * v.r + .2817188376f * v.g + .6299787005f * v.b);
  return {.2104542553f * l + .7936177850f * m - .0040720468f * s,
          1.9779984951f * l - 2.4285922050f * m + .4505937099f * s,
          .0259040371f * l + .7827717662f * m - .8086757660f * s};
}
static RGB unlab(RGB v) {
  float l = v.r + .3963377774f * v.g + .2158037573f * v.b,
        m = v.r - .1055613458f * v.g - .0638541728f * v.b,
        s = v.r - .0894841775f * v.g - 1.2914855480f * v.b;
  l = l * l * l;
  m = m * m * m;
  s = s * s * s;
  return gam({4.0767416621f * l - 3.3077115913f * m + .2309699292f * s,
              -1.2684380046f * l + 2.6097574011f * m - .3413193965f * s,
              -.0041960863f * l - .7034186147f * m + 1.7076147010f * s});
}
static float hueValue(const std::vector<float> &v, float angle) {
  if (v.empty())
    return 0;
  float pos = (angle < 0 ? angle + 2 * M_PI : angle) * v.size() / (2 * M_PI);
  int i = int(pos) % v.size();
  float f = pos - floorf(pos);
  return v[i] * (1 - f) + v[(i + 1) % v.size()] * f;
}
struct GPUEditParams {
  uint32_t count, ns, nl, nr;
  float ev, wr, wg, wb, shadow, highlight, contrast, sat, vib;
};

// RGB at the creative edit boundary is sRGB. Exposure and tonal weights
// operate in linear light, then the two chroma stages use OKLab.
static RGB editPixel(RGB src, const GPUEditParams &p,
                     const std::vector<float> &hs, const std::vector<float> &hl,
                     const std::vector<float> &hr, float whites = 0,
                     float blacks = 0) {
  auto a = mul(lin(src), p.ev);
  a = {a.r * p.wr, a.g * p.wg, a.b * p.wb};
  float l = lum(a), x = clip(l);
  float stops = p.shadow * powf(1 - x, 3) + p.highlight * x * x;
  if (whites || blacks)
    stops += whites * powf(x, 4) + blacks * powf(1 - x, 8);
  float target = l * exp2f(stops);
  target = .18f * powf(std::max(target / .18f, 1e-7f), p.contrast);
  auto b = gam(mul(a, l > 1e-7 ? target / l : 0));
  if (p.sat || p.vib) {
    auto z = lab(b);
    float c = hypotf(z.g, z.b),
          factor = 1 + clip(c / .018f) * (p.sat + p.vib * clip(1 - c / .20f));
    z.g *= factor;
    z.b *= factor;
    b = unlab(z);
  }
  if (p.ns || p.nl || p.nr) {
    auto z = lab(b);
    float c = hypotf(z.g, z.b), angle = atan2f(z.b, z.g),
          gate = clip(c / .035f);
    c *= std::max(0.f, 1 + gate * hueValue(hs, angle));
    z.r = clip(z.r + gate * hueValue(hl, angle));
    angle += gate * hueValue(hr, angle) * M_PI / 180;
    z.g = c * cosf(angle);
    z.b = c * sinf(angle);
    b = unlab(z);
  }
  return b;
}

// Both inputs are linear. Never use a generated gain for calibrated sources.
static float highlightGain(RGB raw, RGB styled, float cap, float scale,
                           float threshold, float transition, float strength) {
  float light = lum(styled), scene = lum(raw) * scale;
  float w = clip((scene - threshold) / std::max(transition, 1e-6f));
  w = w * w * (3 - 2 * w);
  return clip((light + strength * w * std::max(scene - light, 0.f)) /
                  std::max(light, 1e-5f),
              1, cap);
}
