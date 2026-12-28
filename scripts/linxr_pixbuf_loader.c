/* Minimal standalone native GdkPixbuf PNG/SVG loader for Alpine aarch64.
 * Avoids gdk-pixbuf 2.44's glycin+bwrap out-of-process Rust spawns under QEMU TCG.
 */

typedef unsigned char uint8_t;
typedef unsigned int uint32_t;
typedef unsigned long uint64_t;
typedef unsigned long size_t;
typedef long ssize_t;
typedef int gboolean;

#define NULL ((void *)0)
#define TRUE 1
#define FALSE 0
#define RTLD_LAZY 1

extern void *malloc(size_t size);
extern void *realloc(void *ptr, size_t size);
extern void free(void *ptr);
extern void *memcpy(void *dst, const void *src, size_t n);
extern void *memset(void *s, int c, size_t n);
extern size_t fread(void *ptr, size_t size, size_t nmemb, void *stream);
extern int ferror(void *stream);
extern void *dlopen(const char *filename, int flags);
extern void *dlsym(void *handle, const char *symbol);

typedef void (*GdkPixbufModuleSizeFunc)(int *width, int *height, void *user_data);
typedef void (*GdkPixbufModulePreparedFunc)(void *pixbuf, void *anim, void *user_data);
typedef void (*GdkPixbufModuleUpdatedFunc)(void *pixbuf, int x, int y, int width, int height, void *user_data);

typedef struct {
    char *prefix;
    char *mask;
    int relevance;
} GdkPixbufModulePattern;

typedef struct {
    char *name;
    GdkPixbufModulePattern *signature;
    char *domain;
    char *description;
    char **mime_types;
    char **extensions;
    uint32_t flags;
    char *license;
    uint32_t disabled;
} GdkPixbufFormat;

typedef struct {
    char *module_name;
    char *module_path;
    void *module;
    void *info;
    void *(*load)(void *f, void **error);
    void *(*load_xpm_data)(const char **data);
    void *(*begin_load)(GdkPixbufModuleSizeFunc size_func,
                        GdkPixbufModulePreparedFunc prepared_func,
                        GdkPixbufModuleUpdatedFunc updated_func,
                        void *user_data, void **error);
    gboolean (*stop_load)(void *context, void **error);
    gboolean (*load_increment)(void *context, const uint8_t *buf, uint32_t size, void **error);
} GdkPixbufModule;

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

typedef struct {
    uint8_t *buf;
    size_t len;
    size_t cap;
    GdkPixbufModuleSizeFunc size_func;
    GdkPixbufModulePreparedFunc prepared_func;
    GdkPixbufModuleUpdatedFunc updated_func;
    void *user_data;
} LoaderCtx;

/* Cached resolved APIs via dlopen */
static int g_inited = 0;
static void *(*p_gdk_pixbuf_new)(int colorspace, gboolean has_alpha, int bps, int w, int h);
static uint8_t *(*p_gdk_pixbuf_get_pixels)(void *pb);
static int (*p_gdk_pixbuf_get_rowstride)(void *pb);
static int (*p_gdk_pixbuf_get_width)(void *pb);
static int (*p_gdk_pixbuf_get_height)(void *pb);
static void *(*p_gdk_pixbuf_scale_simple)(void *src, int w, int h, int interp);
static uint32_t (*p_gdk_pixbuf_error_quark)(void);
static void (*p_g_object_unref)(void *obj);
static void (*p_g_set_error_literal)(void **err, uint32_t domain, int code, const char *msg);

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

static int ensure_syms(void) {
    if (g_inited) return g_inited > 0;
    void *h_pb = dlopen("libgdk_pixbuf-2.0.so.0", RTLD_LAZY);
    void *h_gl = dlopen("libglib-2.0.so.0", RTLD_LAZY);
    void *h_go = dlopen("libgobject-2.0.so.0", RTLD_LAZY);
    void *h_ca = dlopen("libcairo.so.2", RTLD_LAZY);
    if (!h_pb || !h_gl || !h_go || !h_ca) { g_inited = -1; return 0; }

    p_gdk_pixbuf_new = dlsym(h_pb, "gdk_pixbuf_new");
    p_gdk_pixbuf_get_pixels = dlsym(h_pb, "gdk_pixbuf_get_pixels");
    p_gdk_pixbuf_get_rowstride = dlsym(h_pb, "gdk_pixbuf_get_rowstride");
    p_gdk_pixbuf_get_width = dlsym(h_pb, "gdk_pixbuf_get_width");
    p_gdk_pixbuf_get_height = dlsym(h_pb, "gdk_pixbuf_get_height");
    p_gdk_pixbuf_scale_simple = dlsym(h_pb, "gdk_pixbuf_scale_simple");
    p_gdk_pixbuf_error_quark = dlsym(h_pb, "gdk_pixbuf_error_quark");
    p_g_object_unref = dlsym(h_go, "g_object_unref");
    p_g_set_error_literal = dlsym(h_gl, "g_set_error_literal");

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

#ifdef MODE_SVG
    void *h_rsvg = dlopen("librsvg-2.so.2", RTLD_LAZY);
    if (!h_rsvg) { g_inited = -1; return 0; }
    p_rsvg_handle_new_from_data = dlsym(h_rsvg, "rsvg_handle_new_from_data");
    p_rsvg_handle_get_dimensions = dlsym(h_rsvg, "rsvg_handle_get_dimensions");
    p_rsvg_handle_render_document = dlsym(h_rsvg, "rsvg_handle_render_document");
    p_rsvg_handle_close = dlsym(h_rsvg, "rsvg_handle_close");
    if (!p_rsvg_handle_new_from_data || !p_rsvg_handle_get_dimensions || !p_rsvg_handle_render_document) {
        g_inited = -1; return 0;
    }
#endif
    if (!p_gdk_pixbuf_new || !p_cairo_image_surface_get_data) { g_inited = -1; return 0; }
    g_inited = 1;
    return 1;
}

static void set_err(void **err, const char *msg) {
    if (err && !*err && p_g_set_error_literal && p_gdk_pixbuf_error_quark) {
        p_g_set_error_literal(err, p_gdk_pixbuf_error_quark(), 0, msg);
    }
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

static void apply_target_size(int orig_w, int orig_h, GdkPixbufModuleSizeFunc size_func, void *user_data, int *out_w, int *out_h) {
    int tw = orig_w > 0 ? orig_w : 48;
    int th = orig_h > 0 ? orig_h : 48;
    if (size_func) {
        int rw = tw, rh = th;
        size_func(&rw, &rh, user_data);
        if (rw > 0 && rh > 0) {
            tw = rw; th = rh;
        } else if (rw > 0 && orig_w > 0) {
            tw = rw;
            th = (int)(((long)rw * orig_h + orig_w / 2) / orig_w);
            if (th < 1) th = 1;
        } else if (rh > 0 && orig_h > 0) {
            th = rh;
            tw = (int)(((long)rh * orig_w + orig_h / 2) / orig_h);
            if (tw < 1) tw = 1;
        }
    }
    *out_w = tw > 0 ? tw : 1;
    *out_h = th > 0 ? th : 1;
}

#ifdef MODE_PNG
static int mem_read_fn(void *closure, uint8_t *out, uint32_t length) {
    MemReader *mr = (MemReader *)closure;
    if (mr->pos + length > mr->len) return 11; /* CAIRO_STATUS_READ_ERROR */
    memcpy(out, mr->data + mr->pos, length);
    mr->pos += length;
    return 0;
}

static void *decode_mem(const uint8_t *data, size_t len, GdkPixbufModuleSizeFunc size_func, void *user_data, void **err) {
    if (!ensure_syms()) { set_err(err, "Symbol init failed"); return NULL; }
    MemReader mr = { data, len, 0 };
    void *surf = p_cairo_image_surface_create_from_png_stream(mem_read_fn, &mr);
    if (!surf || p_cairo_surface_status(surf) != 0) {
        if (surf) p_cairo_surface_destroy(surf);
        set_err(err, "Invalid PNG");
        return NULL;
    }
    void *pb = pixbuf_from_cairo_argb32(surf);
    p_cairo_surface_destroy(surf);
    if (!pb) { set_err(err, "Out of memory"); return NULL; }
    if (size_func) {
        int ow = p_gdk_pixbuf_get_width(pb);
        int oh = p_gdk_pixbuf_get_height(pb);
        int tw = ow, th = oh;
        apply_target_size(ow, oh, size_func, user_data, &tw, &th);
        if ((tw != ow || th != oh) && p_gdk_pixbuf_scale_simple) {
            void *scaled = p_gdk_pixbuf_scale_simple(pb, tw, th, 2);
            if (scaled) {
                p_g_object_unref(pb);
                pb = scaled;
            }
        }
    }
    return pb;
}
#endif

#ifdef MODE_SVG
static void *decode_mem(const uint8_t *data, size_t len, GdkPixbufModuleSizeFunc size_func, void *user_data, void **err) {
    if (!ensure_syms()) { set_err(err, "Symbol init failed"); return NULL; }
    void *handle = p_rsvg_handle_new_from_data(data, len, err);
    if (!handle) return NULL;
    if (p_rsvg_handle_close) p_rsvg_handle_close(handle, NULL);
    RsvgDimensionData dim;
    memset(&dim, 0, sizeof(dim));
    p_rsvg_handle_get_dimensions(handle, &dim);
    int tw = 48, th = 48;
    apply_target_size(dim.width, dim.height, size_func, user_data, &tw, &th);
    if (tw > 4096) tw = 4096;
    if (th > 4096) th = 4096;

    void *surf = p_cairo_image_surface_create(0, tw, th);
    if (!surf || p_cairo_surface_status(surf) != 0) {
        if (surf) p_cairo_surface_destroy(surf);
        p_g_object_unref(handle);
        set_err(err, "Cairo surface failed");
        return NULL;
    }
    void *cr = p_cairo_create(surf);
    RsvgRectangle vp = { 0.0, 0.0, (double)tw, (double)th };
    gboolean ok = p_rsvg_handle_render_document(handle, cr, &vp, err);
    p_cairo_destroy(cr);
    p_g_object_unref(handle);
    if (!ok) {
        p_cairo_surface_destroy(surf);
        return NULL;
    }
    void *pb = pixbuf_from_cairo_argb32(surf);
    p_cairo_surface_destroy(surf);
    return pb;
}
#endif

static void *mod_load(void *f, void **err) {
    if (!f) { set_err(err, "Null stream"); return NULL; }
    size_t cap = 4096, len = 0;
    uint8_t *buf = malloc(cap);
    if (!buf) { set_err(err, "Out of memory"); return NULL; }
    for (;;) {
        if (len == cap) {
            if (cap > 64u * 1024u * 1024u) { free(buf); set_err(err, "Image too large"); return NULL; }
            size_t ncap = cap * 2;
            uint8_t *nb = realloc(buf, ncap);
            if (!nb) { free(buf); set_err(err, "Out of memory"); return NULL; }
            buf = nb; cap = ncap;
        }
        size_t n = fread(buf + len, 1, cap - len, f);
        len += n;
        if (n == 0) break;
    }
    if (ferror(f)) { free(buf); set_err(err, "Read error"); return NULL; }
    void *pb = decode_mem(buf, len, NULL, NULL, err);
    free(buf);
    return pb;
}

static void *mod_begin_load(GdkPixbufModuleSizeFunc size_func,
                            GdkPixbufModulePreparedFunc prepared_func,
                            GdkPixbufModuleUpdatedFunc updated_func,
                            void *user_data, void **err) {
    LoaderCtx *ctx = malloc(sizeof(LoaderCtx));
    if (!ctx) { set_err(err, "Out of memory"); return NULL; }
    memset(ctx, 0, sizeof(*ctx));
    ctx->size_func = size_func;
    ctx->prepared_func = prepared_func;
    ctx->updated_func = updated_func;
    ctx->user_data = user_data;
    return ctx;
}

static gboolean mod_load_increment(void *context, const uint8_t *buf, uint32_t size, void **err) {
    LoaderCtx *ctx = (LoaderCtx *)context;
    if (!ctx || (!buf && size > 0)) return FALSE;
    if (size == 0) return TRUE;
    if (ctx->len + size > ctx->cap) {
        size_t ncap = ctx->cap ? ctx->cap * 2 : 4096;
        while (ncap < ctx->len + size) ncap *= 2;
        if (ncap > 64u * 1024u * 1024u) { set_err(err, "Image too large"); return FALSE; }
        uint8_t *nb = realloc(ctx->buf, ncap);
        if (!nb) { set_err(err, "Out of memory"); return FALSE; }
        ctx->buf = nb;
        ctx->cap = ncap;
    }
    memcpy(ctx->buf + ctx->len, buf, size);
    ctx->len += size;
    return TRUE;
}

static gboolean mod_stop_load(void *context, void **err) {
    LoaderCtx *ctx = (LoaderCtx *)context;
    if (!ctx) return FALSE;
    void *pb = NULL;
    if (ctx->buf && ctx->len > 0) {
        pb = decode_mem(ctx->buf, ctx->len, ctx->size_func, ctx->user_data, err);
    } else {
        set_err(err, "Empty image");
    }
    if (pb) {
        if (ctx->prepared_func) ctx->prepared_func(pb, NULL, ctx->user_data);
        if (ctx->updated_func) {
            int w = p_gdk_pixbuf_get_width(pb);
            int h = p_gdk_pixbuf_get_height(pb);
            ctx->updated_func(pb, 0, 0, w, h, ctx->user_data);
        }
        p_g_object_unref(pb);
    }
    free(ctx->buf);
    free(ctx);
    return pb != NULL;
}

void fill_vtable(GdkPixbufModule *module) {
    module->load = mod_load;
    module->load_xpm_data = NULL;
    module->begin_load = mod_begin_load;
    module->stop_load = mod_stop_load;
    module->load_increment = mod_load_increment;
}

#ifdef MODE_PNG
static GdkPixbufModulePattern sigs[] = {
    { "\x89PNG\r\n\x1a\n", NULL, 100 },
    { NULL, NULL, 0 }
};
static char *mimes[] = { "image/png", NULL };
static char *exts[] = { "png", NULL };

void fill_info(GdkPixbufFormat *info) {
    info->name = "png";
    info->signature = sigs;
    info->domain = "gdk-pixbuf";
    info->description = "PNG";
    info->mime_types = mimes;
    info->extensions = exts;
    info->flags = 4; /* THREADSAFE */
    info->license = "LGPL";
}
#endif

#ifdef MODE_SVG
static GdkPixbufModulePattern sigs[] = {
    { " <svg", "*    ", 100 },
    { " <!DOCTYPE svg", "*             ", 100 },
    { "<?xml", NULL, 60 },
    { NULL, NULL, 0 }
};
static char *mimes[] = {
    "image/svg+xml",
    "image/svg",
    "image/svg-xml",
    "image/vnd.adobe.svg+xml",
    "text/xml-svg",
    "image/svg+xml-compressed",
    NULL
};
static char *exts[] = { "svg", "svgz", "svg.gz", NULL };

void fill_info(GdkPixbufFormat *info) {
    info->name = "svg";
    info->signature = sigs;
    info->domain = "gdk-pixbuf";
    info->description = "Scalable Vector Graphics";
    info->mime_types = mimes;
    info->extensions = exts;
    info->flags = 6; /* SCALABLE | THREADSAFE */
    info->license = "LGPL";
}
#endif
