/* Fast in-process LD_PRELOAD interceptor for Alpine 3.24+ gdk-pixbuf 2.44+.
 *
 * gdk-pixbuf 2.44 routes gdk_pixbuf_new_from_{file,stream,resource}* directly
 * through built-in libglycin (which spawns bwrap + Rust sandbox loaders over
 * D-Bus, taking 20-60s per icon under QEMU TCG — or failing with "No image
 * loaders are configured" when GLYCIN_DATA_DIR is emptied), bypassing
 * loaders.cache completely.
 *
 * This preload intercepts those 7 entry points for PNG/SVG/SVGZ data and
 * decodes them in-process via already-installed libcairo.so.2 and
 * librsvg-2.so.2 (~1-5ms per icon), falling back to RTLD_NEXT for all other
 * formats.
 *
 * Build (pure ELF aarch64-linux-musl, zero Bionic symbols):
 *   clang --target=aarch64-linux-musl -O2 -fPIC -fno-stack-protector \
 *     -ffreestanding -nostdlib -c scripts/linxr_pixbuf_preload.c -o /tmp/p.o
 *   ld.lld -shared -soname liblinxr-pixbuf-preload.so --as-needed \
 *     /tmp/p.o -o /tmp/liblinxr-pixbuf-preload.so -rpath /lib:/usr/lib \
 *     --unresolved-symbols=ignore-in-object-files
 */

typedef unsigned char uint8_t;
typedef unsigned int uint32_t;
typedef unsigned long size_t;
typedef long ssize_t;
typedef int gboolean;
typedef int gint;

#define NULL ((void *)0)
#define TRUE 1
#define FALSE 0
#define RTLD_LAZY 1
#define RTLD_NEXT ((void *)-1)

extern void *malloc(size_t size);
extern void *realloc(void *ptr, size_t size);
extern void free(void *ptr);
extern void *memcpy(void *dst, const void *src, size_t n);
extern void *memset(void *s, int c, size_t n);
extern void *fopen(const char *path, const char *mode);
extern size_t fread(void *ptr, size_t size, size_t nmemb, void *stream);
extern int ferror(void *stream);
extern int fclose(void *stream);
extern void *dlopen(const char *filename, int flags);
extern void *dlsym(void *handle, const char *symbol);

typedef struct {
    int width;
    int height;
    double em;
    double ex;
} RsvgDimensionData;

typedef struct {
    double x;
    double y;
    double width;
    double height;
} RsvgRectangle;

typedef struct {
    const uint8_t *data;
    size_t len;
    size_t pos;
} MemReader;

static volatile int g_inited = 0;

static void *(*p_gdk_pixbuf_new)(int colorspace, gboolean has_alpha, int bps, int w, int h);
static uint8_t *(*p_gdk_pixbuf_get_pixels)(void *pb);
static int (*p_gdk_pixbuf_get_rowstride)(void *pb);
static int (*p_gdk_pixbuf_get_width)(void *pb);
static int (*p_gdk_pixbuf_get_height)(void *pb);
static void *(*p_gdk_pixbuf_scale_simple)(void *src, int w, int h, int interp);
static uint32_t (*p_gdk_pixbuf_error_quark)(void);
static void (*p_g_object_unref)(void *obj);
static void (*p_g_set_error_literal)(void **err, uint32_t domain, int code, const char *msg);
static void (*p_g_clear_error)(void **err);

static void (*p_cairo_surface_flush)(void *surf);
static uint8_t *(*p_cairo_image_surface_get_data)(void *surf);
static int (*p_cairo_image_surface_get_width)(void *surf);
static int (*p_cairo_image_surface_get_height)(void *surf);
static int (*p_cairo_image_surface_get_stride)(void *surf);
static int (*p_cairo_surface_status)(void *surf);
static void (*p_cairo_surface_destroy)(void *surf);
static void *(*p_cairo_image_surface_create)(int format, int w, int h);
static void *(*p_cairo_image_surface_create_from_png_stream)(int (*read_fn)(void *, uint8_t *, uint32_t), void *closure);
static void *(*p_cairo_create)(void *target);
static void (*p_cairo_destroy)(void *cr);

static void *(*p_rsvg_handle_new_from_data)(const uint8_t *data, size_t len, void **err);
static void (*p_rsvg_handle_get_dimensions)(void *h, RsvgDimensionData *dim);
static gboolean (*p_rsvg_handle_render_document)(void *h, void *cr, const RsvgRectangle *vp, void **err);
static gboolean (*p_rsvg_handle_close)(void *h, void **err);

static ssize_t (*p_g_input_stream_read)(void *stream, void *buf, size_t count, void *cancellable, void **err);
static void *(*p_g_memory_input_stream_new_from_data)(const void *data, ssize_t len, void (*destroy)(void *));
static void *(*p_g_resources_lookup_data)(const char *path, uint32_t flags, void **err);
static const uint8_t *(*p_g_bytes_get_data)(void *bytes, size_t *size);
static void (*p_g_bytes_unref)(void *bytes);

static void *(*n_from_file)(const char *, void **);
static void *(*n_from_file_at_size)(const char *, int, int, void **);
static void *(*n_from_file_at_scale)(const char *, int, int, gboolean, void **);
static void *(*n_from_stream)(void *, void *, void **);
static void *(*n_from_stream_at_scale)(void *, gint, gint, gboolean, void *, void **);
static void *(*n_from_resource)(const char *, void **);
static void *(*n_from_resource_at_scale)(const char *, int, int, gboolean, void **);

static int ensure_syms(void) {
    int st = __atomic_load_n(&g_inited, __ATOMIC_ACQUIRE);
    if (st) return st > 0;

    void *h_pb = dlopen("libgdk_pixbuf-2.0.so.0", RTLD_LAZY);
    void *h_gl = dlopen("libglib-2.0.so.0", RTLD_LAZY);
    void *h_go = dlopen("libgobject-2.0.so.0", RTLD_LAZY);
    void *h_gio = dlopen("libgio-2.0.so.0", RTLD_LAZY);
    void *h_ca = dlopen("libcairo.so.2", RTLD_LAZY);
    void *h_rs = dlopen("librsvg-2.so.2", RTLD_LAZY);

    if (h_pb) {
        p_gdk_pixbuf_new = dlsym(h_pb, "gdk_pixbuf_new");
        p_gdk_pixbuf_get_pixels = dlsym(h_pb, "gdk_pixbuf_get_pixels");
        p_gdk_pixbuf_get_rowstride = dlsym(h_pb, "gdk_pixbuf_get_rowstride");
        p_gdk_pixbuf_get_width = dlsym(h_pb, "gdk_pixbuf_get_width");
        p_gdk_pixbuf_get_height = dlsym(h_pb, "gdk_pixbuf_get_height");
        p_gdk_pixbuf_scale_simple = dlsym(h_pb, "gdk_pixbuf_scale_simple");
        p_gdk_pixbuf_error_quark = dlsym(h_pb, "gdk_pixbuf_error_quark");
    }
    if (h_go) p_g_object_unref = dlsym(h_go, "g_object_unref");
    if (h_gl) {
        p_g_set_error_literal = dlsym(h_gl, "g_set_error_literal");
        p_g_clear_error = dlsym(h_gl, "g_clear_error");
        p_g_bytes_get_data = dlsym(h_gl, "g_bytes_get_data");
        p_g_bytes_unref = dlsym(h_gl, "g_bytes_unref");
    }
    if (h_gio) {
        p_g_input_stream_read = dlsym(h_gio, "g_input_stream_read");
        p_g_memory_input_stream_new_from_data = dlsym(h_gio, "g_memory_input_stream_new_from_data");
        p_g_resources_lookup_data = dlsym(h_gio, "g_resources_lookup_data");
    }
    if (h_ca) {
        p_cairo_surface_flush = dlsym(h_ca, "cairo_surface_flush");
        p_cairo_image_surface_get_data = dlsym(h_ca, "cairo_image_surface_get_data");
        p_cairo_image_surface_get_width = dlsym(h_ca, "cairo_image_surface_get_width");
        p_cairo_image_surface_get_height = dlsym(h_ca, "cairo_image_surface_get_height");
        p_cairo_image_surface_get_stride = dlsym(h_ca, "cairo_image_surface_get_stride");
        p_cairo_surface_status = dlsym(h_ca, "cairo_surface_status");
        p_cairo_surface_destroy = dlsym(h_ca, "cairo_surface_destroy");
        p_cairo_image_surface_create = dlsym(h_ca, "cairo_image_surface_create");
        p_cairo_image_surface_create_from_png_stream = dlsym(h_ca, "cairo_image_surface_create_from_png_stream");
        p_cairo_create = dlsym(h_ca, "cairo_create");
        p_cairo_destroy = dlsym(h_ca, "cairo_destroy");
    }
    if (h_rs) {
        p_rsvg_handle_new_from_data = dlsym(h_rs, "rsvg_handle_new_from_data");
        p_rsvg_handle_get_dimensions = dlsym(h_rs, "rsvg_handle_get_dimensions");
        p_rsvg_handle_render_document = dlsym(h_rs, "rsvg_handle_render_document");
        p_rsvg_handle_close = dlsym(h_rs, "rsvg_handle_close");
    }

    n_from_file = dlsym(RTLD_NEXT, "gdk_pixbuf_new_from_file");
    n_from_file_at_size = dlsym(RTLD_NEXT, "gdk_pixbuf_new_from_file_at_size");
    n_from_file_at_scale = dlsym(RTLD_NEXT, "gdk_pixbuf_new_from_file_at_scale");
    n_from_stream = dlsym(RTLD_NEXT, "gdk_pixbuf_new_from_stream");
    n_from_stream_at_scale = dlsym(RTLD_NEXT, "gdk_pixbuf_new_from_stream_at_scale");
    n_from_resource = dlsym(RTLD_NEXT, "gdk_pixbuf_new_from_resource");
    n_from_resource_at_scale = dlsym(RTLD_NEXT, "gdk_pixbuf_new_from_resource_at_scale");

    /* Fallback to direct handle lookup if RTLD_NEXT missed (e.g. direct ctypes dlopen). */
    if (h_pb) {
        if (!n_from_file) n_from_file = dlsym(h_pb, "gdk_pixbuf_new_from_file");
        if (!n_from_file_at_size) n_from_file_at_size = dlsym(h_pb, "gdk_pixbuf_new_from_file_at_size");
        if (!n_from_file_at_scale) n_from_file_at_scale = dlsym(h_pb, "gdk_pixbuf_new_from_file_at_scale");
        if (!n_from_stream) n_from_stream = dlsym(h_pb, "gdk_pixbuf_new_from_stream");
        if (!n_from_stream_at_scale) n_from_stream_at_scale = dlsym(h_pb, "gdk_pixbuf_new_from_stream_at_scale");
        if (!n_from_resource) n_from_resource = dlsym(h_pb, "gdk_pixbuf_new_from_resource");
        if (!n_from_resource_at_scale) n_from_resource_at_scale = dlsym(h_pb, "gdk_pixbuf_new_from_resource_at_scale");
    }

    int ok = (p_gdk_pixbuf_new && p_cairo_image_surface_get_data && p_g_object_unref) ? 1 : -1;
    __atomic_store_n(&g_inited, ok, __ATOMIC_RELEASE);
    return ok > 0;
}

static int c_starts_with(const uint8_t *buf, size_t len, const char *lit, size_t llen) {
    if (len < llen) return 0;
    for (size_t i = 0; i < llen; i++) {
        if (buf[i] != (uint8_t)lit[i]) return 0;
    }
    return 1;
}

static int is_png(const uint8_t *buf, size_t len) {
    return len >= 8 &&
        buf[0] == 0x89 && buf[1] == 'P' && buf[2] == 'N' && buf[3] == 'G' &&
        buf[4] == 0x0d && buf[5] == 0x0a && buf[6] == 0x1a && buf[7] == 0x0a;
}

static int is_svg_or_svgz(const uint8_t *buf, size_t len) {
    if (len >= 2 && buf[0] == 0x1f && buf[1] == 0x8b) return 1; /* gzip (svgz) */
    size_t i = 0;
    while (i < len && i < 64 && (buf[i] == ' ' || buf[i] == '\t' || buf[i] == '\r' || buf[i] == '\n')) i++;
    if (i == 0 && len >= 3 && buf[0] == 0xef && buf[1] == 0xbb && buf[2] == 0xbf) i = 3;
    while (i < len && i < 64 && (buf[i] == ' ' || buf[i] == '\t' || buf[i] == '\r' || buf[i] == '\n')) i++;
    const uint8_t *p = buf + i;
    size_t rem = len - i;
    if (c_starts_with(p, rem, "<svg", 4)) return 1;
    if (c_starts_with(p, rem, "<?xml", 5)) {
        size_t maxs = rem < 1024 ? rem : 1024;
        for (size_t j = 0; j + 4 <= maxs; j++) {
            if (p[j] == '<' && p[j+1] == 's' && p[j+2] == 'v' && p[j+3] == 'g') return 1;
        }
        /* Also catch DOCTYPE svg */
        for (size_t j = 0; j + 12 <= maxs; j++) {
            if (c_starts_with(p + j, maxs - j, "<!DOCTYPE svg", 13)) return 1;
        }
    }
    if (c_starts_with(p, rem, "<!DOCTYPE svg", 13)) return 1;
    return 0;
}

static void compute_target_size(int ow, int oh, int req_w, int req_h, gboolean preserve, int *out_w, int *out_h) {
    if (ow <= 0) ow = 48;
    if (oh <= 0) oh = 48;
    int tw = ow, th = oh;
    if (req_w > 0 && req_h > 0) {
        if (preserve) {
            /* Fit inside req_w x req_h preserving aspect ratio. */
            long lhs = (long)req_w * oh;
            long rhs = (long)req_h * ow;
            if (lhs <= rhs) {
                tw = req_w;
                th = (int)(((long)req_w * oh + ow / 2) / ow);
            } else {
                th = req_h;
                tw = (int)(((long)req_h * ow + oh / 2) / oh);
            }
        } else {
            tw = req_w;
            th = req_h;
        }
    } else if (req_w > 0) {
        tw = req_w;
        th = (int)(((long)req_w * oh + ow / 2) / ow);
    } else if (req_h > 0) {
        th = req_h;
        tw = (int)(((long)req_h * ow + oh / 2) / oh);
    }
    if (tw < 1) tw = 1;
    if (th < 1) th = 1;
    if (tw > 4096) tw = 4096;
    if (th > 4096) th = 4096;
    *out_w = tw;
    *out_h = th;
}

static void *pixbuf_from_cairo_argb32(void *surf) {
    p_cairo_surface_flush(surf);
    int w = p_cairo_image_surface_get_width(surf);
    int h = p_cairo_image_surface_get_height(surf);
    int s_stride = p_cairo_image_surface_get_stride(surf);
    const uint8_t *src = p_cairo_image_surface_get_data(surf);
    if (w <= 0 || h <= 0 || !src) return NULL;
    void *pb = p_gdk_pixbuf_new(0, TRUE, 8, w, h);
    if (!pb) return NULL;
    uint8_t *dst = p_gdk_pixbuf_get_pixels(pb);
    int d_stride = p_gdk_pixbuf_get_rowstride(pb);
    for (int y = 0; y < h; y++) {
        const uint8_t *sr = src + y * s_stride;
        uint8_t *dr = dst + y * d_stride;
        for (int x = 0; x < w; x++) {
            uint8_t b = sr[0], g = sr[1], r = sr[2], a = sr[3];
            if (a == 0) {
                dr[0] = dr[1] = dr[2] = dr[3] = 0;
            } else if (a == 255) {
                dr[0] = r; dr[1] = g; dr[2] = b; dr[3] = 255;
            } else {
                uint32_t half = a >> 1;
                uint32_t rr = ((uint32_t)r * 255u + half) / a;
                uint32_t gg = ((uint32_t)g * 255u + half) / a;
                uint32_t bb = ((uint32_t)b * 255u + half) / a;
                dr[0] = rr > 255u ? 255 : (uint8_t)rr;
                dr[1] = gg > 255u ? 255 : (uint8_t)gg;
                dr[2] = bb > 255u ? 255 : (uint8_t)bb;
                dr[3] = a;
            }
            sr += 4;
            dr += 4;
        }
    }
    return pb;
}

static int mem_read_fn(void *closure, uint8_t *out, uint32_t length) {
    MemReader *mr = (MemReader *)closure;
    if (mr->pos + length > mr->len) return 11;
    memcpy(out, mr->data + mr->pos, length);
    mr->pos += length;
    return 0;
}

static void *decode_png_mem(const uint8_t *data, size_t len, int req_w, int req_h, gboolean preserve, void **err) {
    (void)err;
    if (!p_cairo_image_surface_create_from_png_stream) return NULL;
    MemReader mr = { data, len, 0 };
    void *surf = p_cairo_image_surface_create_from_png_stream(mem_read_fn, &mr);
    if (!surf || p_cairo_surface_status(surf) != 0) {
        if (surf) p_cairo_surface_destroy(surf);
        return NULL;
    }
    void *pb = pixbuf_from_cairo_argb32(surf);
    p_cairo_surface_destroy(surf);
    if (!pb) return NULL;
    if (req_w > 0 || req_h > 0) {
        int ow = p_gdk_pixbuf_get_width(pb);
        int oh = p_gdk_pixbuf_get_height(pb);
        int tw = ow, th = oh;
        compute_target_size(ow, oh, req_w, req_h, preserve, &tw, &th);
        if ((tw != ow || th != oh) && p_gdk_pixbuf_scale_simple) {
            void *sc = p_gdk_pixbuf_scale_simple(pb, tw, th, 2);
            if (sc) {
                p_g_object_unref(pb);
                pb = sc;
            }
        }
    }
    return pb;
}

static void *decode_svg_mem(const uint8_t *data, size_t len, int req_w, int req_h, gboolean preserve, void **err) {
    if (!p_rsvg_handle_new_from_data || !p_rsvg_handle_get_dimensions || !p_rsvg_handle_render_document) return NULL;
    void *local_err = NULL;
    void *handle = p_rsvg_handle_new_from_data(data, len, &local_err);
    if (!handle) {
        if (local_err && p_g_clear_error) p_g_clear_error(&local_err);
        return NULL;
    }
    if (p_rsvg_handle_close) p_rsvg_handle_close(handle, NULL);
    RsvgDimensionData dim;
    memset(&dim, 0, sizeof(dim));
    p_rsvg_handle_get_dimensions(handle, &dim);
    int tw = 48, th = 48;
    compute_target_size(dim.width, dim.height, req_w, req_h, preserve, &tw, &th);

    void *surf = p_cairo_image_surface_create(0, tw, th);
    if (!surf || p_cairo_surface_status(surf) != 0) {
        if (surf) p_cairo_surface_destroy(surf);
        p_g_object_unref(handle);
        return NULL;
    }
    void *cr = p_cairo_create(surf);
    RsvgRectangle vp = { 0.0, 0.0, (double)tw, (double)th };
    gboolean ok = p_rsvg_handle_render_document(handle, cr, &vp, &local_err);
    p_cairo_destroy(cr);
    p_g_object_unref(handle);
    if (!ok) {
        if (local_err && p_g_clear_error) p_g_clear_error(&local_err);
        p_cairo_surface_destroy(surf);
        return NULL;
    }
    void *pb = pixbuf_from_cairo_argb32(surf);
    p_cairo_surface_destroy(surf);
    (void)err;
    return pb;
}

/* Returns decoded pixbuf if PNG/SVG/SVGZ decoded cleanly, else NULL (caller falls back). */
static void *try_decode_mem(const uint8_t *data, size_t len, int req_w, int req_h, gboolean preserve, void **err) {
    if (!data || len < 4) return NULL;
    if (is_png(data, len)) return decode_png_mem(data, len, req_w, req_h, preserve, err);
    if (is_svg_or_svgz(data, len)) return decode_svg_mem(data, len, req_w, req_h, preserve, err);
    return NULL;
}

static uint8_t *read_entire_file(const char *filename, size_t *out_len) {
    if (!filename) return NULL;
    void *f = fopen(filename, "rb");
    if (!f) return NULL;
    size_t cap = 4096, len = 0;
    uint8_t *buf = malloc(cap);
    if (!buf) { fclose(f); return NULL; }
    for (;;) {
        if (len == cap) {
            if (cap > 32u * 1024u * 1024u) { free(buf); fclose(f); return NULL; }
            size_t ncap = cap * 2;
            uint8_t *nb = realloc(buf, ncap);
            if (!nb) { free(buf); fclose(f); return NULL; }
            buf = nb; cap = ncap;
        }
        size_t n = fread(buf + len, 1, cap - len, f);
        len += n;
        if (n == 0) break;
    }
    int bad = ferror(f);
    fclose(f);
    if (bad || len == 0) { free(buf); return NULL; }
    *out_len = len;
    return buf;
}

static uint8_t *read_entire_stream(void *stream, void *cancellable, size_t *out_len, void **err) {
    if (!stream || !p_g_input_stream_read) return NULL;
    size_t cap = 4096, len = 0;
    uint8_t *buf = malloc(cap);
    if (!buf) return NULL;
    for (;;) {
        if (len == cap) {
            if (cap > 32u * 1024u * 1024u) { free(buf); return NULL; }
            size_t ncap = cap * 2;
            uint8_t *nb = realloc(buf, ncap);
            if (!nb) { free(buf); return NULL; }
            buf = nb; cap = ncap;
        }
        ssize_t n = p_g_input_stream_read(stream, buf + len, cap - len, cancellable, err);
        if (n < 0) { free(buf); return NULL; }
        if (n == 0) break;
        len += (size_t)n;
    }
    *out_len = len;
    return buf;
}

void *gdk_pixbuf_new_from_file(const char *filename, void **error) {
    if (ensure_syms()) {
        size_t len = 0;
        uint8_t *buf = read_entire_file(filename, &len);
        if (buf) {
            void *pb = try_decode_mem(buf, len, -1, -1, TRUE, error);
            free(buf);
            if (pb) return pb;
        }
        if (n_from_file) return n_from_file(filename, error);
    }
    return NULL;
}

void *gdk_pixbuf_new_from_file_at_size(const char *filename, int width, int height, void **error) {
    if (ensure_syms()) {
        size_t len = 0;
        uint8_t *buf = read_entire_file(filename, &len);
        if (buf) {
            void *pb = try_decode_mem(buf, len, width, height, TRUE, error);
            free(buf);
            if (pb) return pb;
        }
        if (n_from_file_at_size) return n_from_file_at_size(filename, width, height, error);
    }
    return NULL;
}

void *gdk_pixbuf_new_from_file_at_scale(const char *filename, int width, int height, gboolean preserve_aspect_ratio, void **error) {
    if (ensure_syms()) {
        size_t len = 0;
        uint8_t *buf = read_entire_file(filename, &len);
        if (buf) {
            void *pb = try_decode_mem(buf, len, width, height, preserve_aspect_ratio, error);
            free(buf);
            if (pb) return pb;
        }
        if (n_from_file_at_scale) return n_from_file_at_scale(filename, width, height, preserve_aspect_ratio, error);
    }
    return NULL;
}

void *gdk_pixbuf_new_from_stream(void *stream, void *cancellable, void **error) {
    if (ensure_syms()) {
        size_t len = 0;
        uint8_t *buf = read_entire_stream(stream, cancellable, &len, error);
        if (!buf) return NULL;
        void *pb = try_decode_mem(buf, len, -1, -1, TRUE, error);
        if (pb) {
            free(buf);
            return pb;
        }
        if (n_from_stream && p_g_memory_input_stream_new_from_data) {
            void *ms = p_g_memory_input_stream_new_from_data(buf, (ssize_t)len, free);
            pb = n_from_stream(ms, cancellable, error);
            p_g_object_unref(ms);
            return pb;
        }
        free(buf);
    }
    return NULL;
}

void *gdk_pixbuf_new_from_stream_at_scale(void *stream, gint width, gint height, gboolean preserve_aspect_ratio, void *cancellable, void **error) {
    if (ensure_syms()) {
        size_t len = 0;
        uint8_t *buf = read_entire_stream(stream, cancellable, &len, error);
        if (!buf) return NULL;
        void *pb = try_decode_mem(buf, len, width, height, preserve_aspect_ratio, error);
        if (pb) {
            free(buf);
            return pb;
        }
        if (n_from_stream_at_scale && p_g_memory_input_stream_new_from_data) {
            void *ms = p_g_memory_input_stream_new_from_data(buf, (ssize_t)len, free);
            pb = n_from_stream_at_scale(ms, width, height, preserve_aspect_ratio, cancellable, error);
            p_g_object_unref(ms);
            return pb;
        }
        free(buf);
    }
    return NULL;
}

void *gdk_pixbuf_new_from_resource(const char *resource_path, void **error) {
    if (ensure_syms()) {
        if (p_g_resources_lookup_data && p_g_bytes_get_data && p_g_bytes_unref) {
            void *lerr = NULL;
            void *bytes = p_g_resources_lookup_data(resource_path, 0, &lerr);
            if (bytes) {
                size_t len = 0;
                const uint8_t *data = p_g_bytes_get_data(bytes, &len);
                void *pb = try_decode_mem(data, len, -1, -1, TRUE, error);
                p_g_bytes_unref(bytes);
                if (pb) return pb;
            } else if (lerr && p_g_clear_error) {
                p_g_clear_error(&lerr);
            }
        }
        if (n_from_resource) return n_from_resource(resource_path, error);
    }
    return NULL;
}

void *gdk_pixbuf_new_from_resource_at_scale(const char *resource_path, int width, int height, gboolean preserve_aspect_ratio, void **error) {
    if (ensure_syms()) {
        if (p_g_resources_lookup_data && p_g_bytes_get_data && p_g_bytes_unref) {
            void *lerr = NULL;
            void *bytes = p_g_resources_lookup_data(resource_path, 0, &lerr);
            if (bytes) {
                size_t len = 0;
                const uint8_t *data = p_g_bytes_get_data(bytes, &len);
                void *pb = try_decode_mem(data, len, width, height, preserve_aspect_ratio, error);
                p_g_bytes_unref(bytes);
                if (pb) return pb;
            } else if (lerr && p_g_clear_error) {
                p_g_clear_error(&lerr);
            }
        }
        if (n_from_resource_at_scale) return n_from_resource_at_scale(resource_path, width, height, preserve_aspect_ratio, error);
    }
    return NULL;
}
