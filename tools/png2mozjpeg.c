#include <png.h>
#include <setjmp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <jpeglib.h>

typedef struct {
    const uint8_t *data;
    size_t size;
    size_t offset;
} MemReader;

static void png_mem_read(png_structp png_ptr, png_bytep out, png_size_t len) {
    MemReader *r = (MemReader *)png_get_io_ptr(png_ptr);
    if (r->offset + len > r->size) {
        png_error(png_ptr, "unexpected EOF");
    }
    memcpy(out, r->data + r->offset, len);
    r->offset += len;
}

static void png_silent_warn(png_structp png_ptr, png_const_charp msg) {
    (void)png_ptr;
    (void)msg;
}

typedef struct {
    struct jpeg_error_mgr pub;
    jmp_buf setjmp_buf;
} JpegErrMgr;

static void jpeg_err_exit(j_common_ptr cinfo) {
    JpegErrMgr *err = (JpegErrMgr *)cinfo->err;
    longjmp(err->setjmp_buf, 1);
}

static void jpeg_silent_msg(j_common_ptr cinfo) {
    (void)cinfo;
}

static int read_exact(FILE *f, void *buf, size_t n) {
    return fread(buf, 1, n, f) == n;
}

static int write_exact(FILE *f, const void *buf, size_t n) {
    return fwrite(buf, 1, n, f) == n;
}

static int transcode_png_to_mozjpeg(
    const uint8_t *in_buf,
    size_t in_size,
    int quality,
    uint8_t **out_buf,
    unsigned long *out_size
) {
    *out_buf = NULL;
    *out_size = 0;

    if (in_size < 8 || png_sig_cmp((png_const_bytep)in_buf, 0, 8) != 0) {
        return 0;
    }

    png_structp png_ptr = png_create_read_struct(
        PNG_LIBPNG_VER_STRING, NULL, NULL, png_silent_warn
    );
    if (!png_ptr) return 0;

    png_infop info_ptr = png_create_info_struct(png_ptr);
    if (!info_ptr) {
        png_destroy_read_struct(&png_ptr, NULL, NULL);
        return 0;
    }

    uint8_t *pixels = NULL;
    png_bytep *rows = NULL;

    if (setjmp(png_jmpbuf(png_ptr))) {
        free(rows);
        free(pixels);
        png_destroy_read_struct(&png_ptr, &info_ptr, NULL);
        return 0;
    }

    MemReader reader = { in_buf, in_size, 0 };
    png_set_read_fn(png_ptr, &reader, png_mem_read);
    png_read_info(png_ptr, info_ptr);

    png_uint_32 width = png_get_image_width(png_ptr, info_ptr);
    png_uint_32 height = png_get_image_height(png_ptr, info_ptr);
    int bit_depth = png_get_bit_depth(png_ptr, info_ptr);
    int color_type = png_get_color_type(png_ptr, info_ptr);

    if (width == 0 || height == 0 || width > 32768 || height > 32768) {
        png_destroy_read_struct(&png_ptr, &info_ptr, NULL);
        return 0;
    }

    if (bit_depth == 16) png_set_strip_16(png_ptr);
    if (color_type == PNG_COLOR_TYPE_PALETTE) png_set_palette_to_rgb(png_ptr);
    if (color_type == PNG_COLOR_TYPE_GRAY && bit_depth < 8)
        png_set_expand_gray_1_2_4_to_8(png_ptr);
    if (png_get_valid(png_ptr, info_ptr, PNG_INFO_tRNS))
        png_set_tRNS_to_alpha(png_ptr);

    int is_gray = (color_type == PNG_COLOR_TYPE_GRAY ||
                   color_type == PNG_COLOR_TYPE_GRAY_ALPHA) &&
                  !png_get_valid(png_ptr, info_ptr, PNG_INFO_tRNS);

    png_color_16 white = { 0, 255, 255, 255, 255 };
    png_set_background(png_ptr, &white, PNG_BACKGROUND_GAMMA_SCREEN, 0, 1.0);
    if (!is_gray && (color_type == PNG_COLOR_TYPE_GRAY ||
                     color_type == PNG_COLOR_TYPE_GRAY_ALPHA)) {
        png_set_gray_to_rgb(png_ptr);
    }

    png_read_update_info(png_ptr, info_ptr);
    int channels = png_get_channels(png_ptr, info_ptr);
    if (channels != 1 && channels != 3) {
        png_destroy_read_struct(&png_ptr, &info_ptr, NULL);
        return 0;
    }

    size_t rowbytes = png_get_rowbytes(png_ptr, info_ptr);
    if (rowbytes == 0 || (size_t)height > SIZE_MAX / rowbytes) {
        png_destroy_read_struct(&png_ptr, &info_ptr, NULL);
        return 0;
    }

    pixels = (uint8_t *)malloc(rowbytes * (size_t)height);
    rows = (png_bytep *)malloc(sizeof(png_bytep) * (size_t)height);
    if (!pixels || !rows) {
        free(rows);
        free(pixels);
        png_destroy_read_struct(&png_ptr, &info_ptr, NULL);
        return 0;
    }
    for (png_uint_32 y = 0; y < height; y++) {
        rows[y] = pixels + (size_t)y * rowbytes;
    }

    png_read_image(png_ptr, rows);
    png_read_end(png_ptr, NULL);
    png_destroy_read_struct(&png_ptr, &info_ptr, NULL);

    struct jpeg_compress_struct cinfo;
    JpegErrMgr jerr;
    cinfo.err = jpeg_std_error(&jerr.pub);
    jerr.pub.error_exit = jpeg_err_exit;
    jerr.pub.output_message = jpeg_silent_msg;

    if (setjmp(jerr.setjmp_buf)) {
        jpeg_destroy_compress(&cinfo);
        free(*out_buf);
        *out_buf = NULL;
        *out_size = 0;
        free(rows);
        free(pixels);
        return 0;
    }

    jpeg_create_compress(&cinfo);
    jpeg_mem_dest(&cinfo, out_buf, out_size);

    cinfo.image_width = (JDIMENSION)width;
    cinfo.image_height = (JDIMENSION)height;
    cinfo.input_components = channels;
    cinfo.in_color_space = (channels == 1) ? JCS_GRAYSCALE : JCS_RGB;

    /* mozjpeg defaults enable trellis quantization, Robidoux quant tables,
       and optimized progressive scan script (JCP_MAX_COMPRESSION). */
    jpeg_set_defaults(&cinfo);
    jpeg_set_quality(&cinfo, quality, TRUE);
    jpeg_simple_progression(&cinfo);
    cinfo.optimize_coding = TRUE;

    jpeg_start_compress(&cinfo, TRUE);
    while (cinfo.next_scanline < cinfo.image_height) {
        JSAMPROW row_ptr = rows[cinfo.next_scanline];
        jpeg_write_scanlines(&cinfo, &row_ptr, 1);
    }
    jpeg_finish_compress(&cinfo);
    jpeg_destroy_compress(&cinfo);

    free(rows);
    free(pixels);
    return (*out_buf != NULL && *out_size > 0);
}

int main(int argc, char **argv) {
    int quality = 80;
    if (argc >= 2) {
        quality = atoi(argv[1]);
        if (quality < 1 || quality > 100) {
            fprintf(stderr, "invalid quality: %s\n", argv[1]);
            return 2;
        }
    }

    uint8_t *in_buf = NULL;
    size_t in_cap = 0;

    for (;;) {
        uint32_t in_len = 0;
        if (!read_exact(stdin, &in_len, sizeof(in_len))) {
            break;
        }
        if (in_len == 0) {
            break;
        }
        if (in_len > in_cap) {
            uint8_t *nb = (uint8_t *)realloc(in_buf, in_len);
            if (!nb) {
                free(in_buf);
                return 1;
            }
            in_buf = nb;
            in_cap = in_len;
        }
        if (!read_exact(stdin, in_buf, in_len)) {
            break;
        }

        uint8_t *out_buf = NULL;
        unsigned long out_size = 0;
        int ok = transcode_png_to_mozjpeg(in_buf, in_len, quality, &out_buf, &out_size);
        uint32_t resp_len = (ok && out_size <= UINT32_MAX) ? (uint32_t)out_size : 0;
        if (!write_exact(stdout, &resp_len, sizeof(resp_len))) {
            free(out_buf);
            break;
        }
        if (resp_len > 0) {
            if (!write_exact(stdout, out_buf, resp_len)) {
                free(out_buf);
                break;
            }
        }
        fflush(stdout);
        free(out_buf);
    }

    free(in_buf);
    return 0;
}
