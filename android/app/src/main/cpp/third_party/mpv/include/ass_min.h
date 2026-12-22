// Minimal libass API declarations. The libmpv.so bundled in this project
// exports libass symbols directly (ass_*), so the subtitle layer can render
// ASS/SSA scripts without a second mpv instance.
#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ass_library ASS_Library;
typedef struct ass_renderer ASS_Renderer;
typedef struct ass_track ASS_Track;

typedef struct ass_image {
    int w, h;
    int stride;
    unsigned char *bitmap;
    uint32_t color;
    int dst_x, dst_y;
    struct ass_image *next;
    int type;
} ASS_Image;

ASS_Library *ass_library_init(void);
void ass_library_done(ASS_Library *priv);
void ass_set_fonts_dir(ASS_Library *priv, const char *dir);
void ass_set_extract_fonts(ASS_Library *priv, int extract);
void ass_add_font(ASS_Library *priv, const char *name, const char *data, int size);
void ass_clear_fonts(ASS_Library *priv);
int ass_library_version(void);

ASS_Renderer *ass_renderer_init(ASS_Library *priv);
void ass_renderer_done(ASS_Renderer *priv);
void ass_set_frame_size(ASS_Renderer *priv, int w, int h);
void ass_set_storage_size(ASS_Renderer *priv, int w, int h);
void ass_set_pixel_aspect(ASS_Renderer *priv, double par);
void ass_set_aspect_ratio(ASS_Renderer *priv, double dar, double sar);
void ass_set_margins(ASS_Renderer *priv, int t, int b, int l, int r);
void ass_set_use_margins(ASS_Renderer *priv, int use);
void ass_set_fonts(ASS_Renderer *priv, const char *default_font,
                   const char *default_family, int default_fonts,
                   const char *config, int update);

ASS_Track *ass_read_memory(ASS_Library *library, char *buf, size_t bufsize,
                           const char *codepage);
void ass_free_track(ASS_Track *track);
ASS_Image *ass_render_frame(ASS_Renderer *priv, ASS_Track *track,
                            long long now, int *detect_change);

#ifdef __cplusplus
}
#endif