#include "../shared/Pixel.h"
#include <csetjmp>
#include <emscripten.h>
#include <jpeglib.h>
#include <libheif/heif.h>
#include <memory>
#include <string>
#include <ultrahdr/gainmapmath.h>

#define API extern "C" EMSCRIPTEN_KEEPALIVE
using namespace std;
using Byte = uint8_t;
static vector<Byte> encoded;
static string error;
API const char *message() { return error.c_str(); }
API const Byte *result() { return encoded.data(); }
static RGB rgb(const Byte *p) {
  return {p[0] / 255.f, p[1] / 255.f, p[2] / 255.f};
}

// The same parameter order is used by the worker's WGSL compute pipeline.
API void adjust(Byte *rgba, int count, const float *v) {
  const unsigned n = v[11] ? 12 : 0;
  GPUEditParams p{unsigned(count),
                  n,
                  n,
                  n,
                  v[0],
                  v[1],
                  v[2],
                  v[3],
                  v[4],
                  v[5],
                  v[6],
                  v[7],
                  v[8]};
  vector<float> hs(v + 12, v + 24), hl(v + 24, v + 36), hr(v + 36, v + 48);
  for (int i = 0; i < count; ++i, rgba += 4) {
    auto b = editPixel(rgb(rgba), p, hs, hl, hr, v[9], v[10]);
    rgba[0] = lrintf(255 * b.r);
    rgba[1] = lrintf(255 * b.g);
    rgba[2] = lrintf(255 * b.b);
  }
}

// Apply the 13 native regression features to the web sRGB base.
API void coefficients(Byte *pixels, int count, const float *matrix) {
  for (int i = 0; i < count; i++, pixels += 4) {
    auto v = rgb(pixels);
    float l = lum(v), r = v.r - l, g = v.g - l, b = v.b - l;
    float terms[] = {1,     l,     l * l, r,     g,     b,    r * l,
                     g * l, b * l, r * r, g * g, b * b, r * b};
    for (int ch = 0; ch < 3; ch++) {
      float delta = 0;
      for (int k = 0; k < 13; k++)
        delta += terms[k] * matrix[k * 3 + ch];
      pixels[ch] =
          lrintf(255 * clip(pixels[ch] / 255.f + clip(delta, -.18f, .18f)));
    }
  }
}

struct JpegFailure {
  jpeg_error_mgr base;
  jmp_buf target;
};
API int jpeg(Byte *pixels, int w, int h, int quality, int sampling,
             int optimize, int progressive) {
  jpeg_compress_struct c{};
  JpegFailure failure{};
  c.err = jpeg_std_error(&failure.base);
  failure.base.error_exit = [](j_common_ptr info) {
    longjmp(reinterpret_cast<JpegFailure *>(info->err)->target, 1);
  };
  if (setjmp(failure.target)) {
    jpeg_destroy_compress(&c);
    error = "JPEG compression failed";
    return 0;
  }
  jpeg_create_compress(&c);
  unsigned char *data = nullptr;
  unsigned long length = 0;
  jpeg_mem_dest(&c, &data, &length);
  c.image_width = w;
  c.image_height = h;
  c.input_components = 4;
  c.in_color_space = JCS_EXT_RGBA;
  jpeg_set_defaults(&c);
  jpeg_set_quality(&c, quality, TRUE);
  c.comp_info[0].h_samp_factor = sampling == 0 ? 1 : 2;
  c.comp_info[0].v_samp_factor = sampling == 2 ? 2 : 1;
  c.optimize_coding = optimize;
  if (progressive)
    jpeg_simple_progression(&c);
  jpeg_start_compress(&c, TRUE);
  while (c.next_scanline < c.image_height) {
    JSAMPROW row = pixels + c.next_scanline * w * 4;
    jpeg_write_scanlines(&c, &row, 1);
  }
  jpeg_finish_compress(&c);
  jpeg_destroy_compress(&c);
  encoded.assign(data, data + length);
  free(data);
  return encoded.size();
}

static bool ok(uhdr_error_info_t status) {
  if (status.error_code == UHDR_CODEC_OK)
    return true;
  error = status.has_detail ? status.detail : "Ultra HDR codec failed";
  return false;
}
static bool ok(heif_error status) {
  if (status.code == heif_error_Ok)
    return true;
  error = status.message;
  return false;
}

// Probe and decode the real full-resolution linear rendition before applying
// source orientation, quarter turns and normalized crop. Refuse incompatible
// dimensions instead of using generated highlights for an embedded map.
API int sourceLight(Byte *bytes, int size, float *light, int w, int h, int sw,
                    int sh, const float *mapping) {
  if (!is_uhdr_image(bytes, size))
    return 0;
  unique_ptr<uhdr_codec_private_t, decltype(&uhdr_release_decoder)> dec(
      uhdr_create_decoder(), uhdr_release_decoder);
  auto d = dec.get();
  uhdr_compressed_image_t in{bytes,
                             unsigned(size),
                             unsigned(size),
                             UHDR_CG_UNSPECIFIED,
                             UHDR_CT_UNSPECIFIED,
                             UHDR_CR_UNSPECIFIED};
  if (!ok(uhdr_dec_set_image(d, &in)) ||
      !ok(uhdr_dec_set_out_img_format(d, UHDR_IMG_FMT_64bppRGBAHalfFloat)) ||
      !ok(uhdr_dec_set_out_color_transfer(d, UHDR_CT_LINEAR)) ||
      !ok(uhdr_dec_probe(d)))
    return -1;
  if (uhdr_dec_get_image_width(d) != sw || uhdr_dec_get_image_height(d) != sh) {
    error = "HDR geometry or orientation unsupported";
    return -1;
  }
  if (!ok(uhdr_decode(d)))
    return -1;
  auto out = uhdr_get_decoded_image(d);
  for (int y = 0; y < h; y++)
    for (int x = 0; x < w; x++) {
      float u = mapping[0] + (x + .5f) * mapping[2] / w,
            v = mapping[1] + (y + .5f) * mapping[3] / h;
      for (int t = 0; t < int(mapping[4]); t++) {
        float f = u;
        u = v;
        v = 1 - f;
      }
      int sx = clamp(int(u * sw), 0, sw - 1),
          sy = clamp(int(v * sh), 0, sh - 1);
      auto p = static_cast<uint16_t *>(out->planes[0]) +
               4 * (sx + sy * out->stride[0]);
      light[x + y * w] =
          lum({ultrahdr::halfToFloat(p[0]), ultrahdr::halfToFloat(p[1]),
               ultrahdr::halfToFloat(p[2])});
    }
  return 1;
}
API void expand(const Byte *raw, const Byte *styled, const float *source,
                int count, float cap, float strength, uint16_t *hdr,
                float sceneScale, float threshold, float transition) {
  for (int i = 0; i < count; i++, raw += 4, styled += 4, hdr += 4) {
    auto a = lin(rgb(raw)), b = lin(rgb(styled));
    float gain =
        source
            ? powf(clip((source[i] + .0001f) / (lum(a) + .0001f), 1.f / 64, 64),
                   strength)
            : highlightGain(a, b, cap, sceneScale, threshold, transition,
                            strength);
    auto channel = [&](float x) {
      return ultrahdr::floatToHalf(clip(x * gain, 0, source ? 64 : cap));
    };
    hdr[0] = channel(b.r);
    hdr[1] = channel(b.g);
    hdr[2] = channel(b.b);
    hdr[3] = 0x3c00;
  }
}

API int ultra(Byte *sdr, uint16_t *hdr, int w, int h, int quality, float cap,
              Byte *exif, int length, int mapScale, int mapQuality,
              float mapGamma, int preset, int multi) {
  unique_ptr<uhdr_codec_private_t, decltype(&uhdr_release_encoder)> enc(
      uhdr_create_encoder(), uhdr_release_encoder);
  auto e = enc.get();
  uhdr_raw_image_t a{};
  a.cg = UHDR_CG_BT_709;
  a.range = UHDR_CR_FULL_RANGE;
  a.w = w;
  a.h = h;
  a.stride[0] = w;
  a.fmt = UHDR_IMG_FMT_64bppRGBAHalfFloat;
  a.ct = UHDR_CT_LINEAR;
  a.planes[0] = hdr;
  if (!ok(uhdr_enc_set_raw_image(e, &a, UHDR_HDR_IMG)))
    return 0;
  a.fmt = UHDR_IMG_FMT_32bppRGBA8888;
  a.ct = UHDR_CT_SRGB;
  a.planes[0] = sdr;
  uhdr_mem_block_t metadata{exif, unsigned(length), unsigned(length)};
  if ((length && !ok(uhdr_enc_set_exif_data(e, &metadata))) ||
      !ok(uhdr_enc_set_raw_image(e, &a, UHDR_SDR_IMG)) ||
      !ok(uhdr_enc_set_quality(e, quality, UHDR_BASE_IMG)) ||
      !ok(uhdr_enc_set_quality(e, mapQuality, UHDR_GAIN_MAP_IMG)) ||
      !ok(uhdr_enc_set_gainmap_scale_factor(e, mapScale)) ||
      !ok(uhdr_enc_set_gainmap_gamma(e, mapGamma)) ||
      !ok(uhdr_enc_set_preset(e, static_cast<uhdr_enc_preset_t>(preset))) ||
      !ok(uhdr_enc_set_using_multi_channel_gainmap(e, multi)) ||
      !ok(uhdr_enc_set_target_display_peak_brightness(e, cap * 203)) ||
      !ok(uhdr_encode(e)))
    return 0;
  auto out = uhdr_get_encoded_stream(e);
  if (!out || !is_uhdr_image(out->data, out->data_sz)) {
    error = "Missing gain map";
    return 0;
  }
  auto start = static_cast<Byte *>(out->data);
  encoded.assign(start, start + out->data_sz);
  return encoded.size();
}
static heif_error writeData(heif_context *, const void *data, size_t n,
                            void *) {
  auto src = static_cast<const Byte *>(data);
  encoded.insert(encoded.end(), src, src + n);
  return {heif_error_Ok, heif_suberror_Unspecified, "OK"};
}
// ST 2084 absolute transfer, with SDR diffuse white at 203 nits.
static float pq(float linear) {
  float p = powf(clip(linear * 203 / 10000), 2610.f / 16384);
  return powf((3424.f / 4096 + 2413.f / 128 * p) / (1 + 2392.f / 128 * p),
              2523.f / 32);
}
API int heic(Byte *pixels, uint16_t *hdr, int w, int h, int quality, Byte *exif,
             int length) {
  encoded.clear();
  unique_ptr<heif_context, decltype(&heif_context_free)> context(
      heif_context_alloc(), heif_context_free);
  auto ctx = context.get();
  heif_encoder *e = nullptr;
  if (!ok(heif_context_get_encoder_for_format(ctx, heif_compression_HEVC, &e)))
    return 0;
  unique_ptr<heif_encoder, decltype(&heif_encoder_release)> encoder(
      e, heif_encoder_release);
  if (!ok(heif_encoder_set_lossy_quality(e, quality)))
    return 0;
  heif_image *im = nullptr;
  if (!ok(heif_image_create(w, h, heif_colorspace_RGB,
                            heif_chroma_interleaved_RRGGBB_LE, &im)))
    return 0;
  unique_ptr<heif_image, decltype(&heif_image_release)> image(
      im, heif_image_release);
  if (!ok(heif_image_add_plane(im, heif_channel_interleaved, w, h, 10)))
    return 0;
  int stride = 0;
  auto data = heif_image_get_plane(im, heif_channel_interleaved, &stride);
  for (int y = 0; y < h; y++) {
    auto row = reinterpret_cast<uint16_t *>(data + y * stride);
    for (int x = 0; x < w; x++)
      for (int c = 0; c < 3; c++) {
        int i = 4 * (x + w * y) + c;
        row[3 * x + c] = lrintf(1023 * (hdr ? pq(ultrahdr::halfToFloat(hdr[i]))
                                            : pixels[i] / 255.f));
      }
  }
  auto profile = heif_nclx_color_profile_alloc();
  profile->color_primaries = heif_color_primaries_ITU_R_BT_709_5;
  profile->transfer_characteristics =
      static_cast<heif_transfer_characteristics>(hdr ? 16 : 13);
  profile->matrix_coefficients = heif_matrix_coefficients_ITU_R_BT_709_5;
  profile->full_range_flag = 1;
  auto status = heif_image_set_nclx_color_profile(im, profile);
  unique_ptr<heif_color_profile_nclx, decltype(&heif_nclx_color_profile_free)>
      owned(profile, heif_nclx_color_profile_free);
  if (!ok(status))
    return 0;
  heif_image_handle *hnd = nullptr;
  unique_ptr<heif_encoding_options, decltype(&heif_encoding_options_free)>
      options(heif_encoding_options_alloc(), heif_encoding_options_free);
  options->output_nclx_profile = profile;
  options->macOS_compatibility_workaround_no_nclx_profile = 0;
  if (!ok(heif_context_encode_image(ctx, im, e, options.get(), &hnd)))
    return 0;
  unique_ptr<heif_image_handle, decltype(&heif_image_handle_release)> handle(
      hnd, heif_image_handle_release);
  if (length > 6 &&
      !ok(heif_context_add_exif_metadata(ctx, hnd, exif + 6, length - 6)))
    return 0;
  heif_writer writer{1, writeData};
  if (!ok(heif_context_write(ctx, &writer, nullptr)))
    return 0;
  return encoded.size();
}
