// C-callable iOS settings bridge shared between Portal 2's in-game VGUI Options
// menus (runtime/ios/p2_vgui_options.c) and the iOS runtime subsystems.
#pragma once
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE

#ifdef __cplusplus
extern "C" {
#endif

// Touch controls & HUD (touch_controls.m)
int   p2_ios_fps_visible_get(void);
void  p2_ios_fps_visible_set(int visible);

int   p2_ios_game_instructor_get(void);
void  p2_ios_game_instructor_set(int enabled);

int   p2_ios_trackpad_mode_get(void);
void  p2_ios_trackpad_mode_set(int trackpad);

float p2_ios_look_speed_get(void);
void  p2_ios_look_speed_set(float speed);

int   p2_ios_vis_mode_get(void);          // 0 = Auto, 1 = Always, 2 = Hidden
void  p2_ios_vis_mode_set(int mode);

// Orientation & custom landscape viewport (scene_ios.m)
const char *p2_ios_rotation_get(void);    // "auto", "landscape", "portrait"
void        p2_ios_rotation_set(const char *value);

int   p2_ios_viewport_custom_get(void);
float p2_ios_viewport_scale_get(void);
void  p2_ios_viewport_preset_set(int custom, float scale);

// Native VGUI .res VPK builder & mounter (p2_vgui_options.c)
void  p2_vgui_install_res_files(const char *user_dir);
void  p2_vgui_mount_vpk_if_needed(void *cpu_ptr);

#ifdef __cplusplus
}
#endif
#endif
