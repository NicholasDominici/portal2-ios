// Native in-game Portal 2 VGUI Options integration for iOS.
//
// Installs clean BaseModUI .res layouts into the user overlay
// (portal2/resource/ui/basemodui and update/resource/ui/basemodui) and hooks
// BaseModUI::Options, BaseModUI::ControllerOptions, and BaseModUI::OptionsCloud
// (repurposed as "iOS Options") so every iOS control, gyro, display, and
// Game Data / Steam Import setting lives directly inside Portal 2's own
// in-game Options menu with zero external UIKit overlay sheets.
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "gyro_ios.h"
#include "metal_ios.h"
#include "modules.h"
#include "p2_game_setup.h"
#include "p2_ios_settings.h"
#include "posix.h"
#include "rt.h"

// Verified RVAs in Portal 2 Linux depot 661 client.so (manifest 8940703274703023246).
enum {
    RVA_MODPANEL_GETSINGLETON     = 0xc39190u,
    RVA_MODPANEL_OPENWINDOW       = 0xc40450u,
    RVA_MODFRAME_APPLY_SCHEME     = 0xc35a10u,
    RVA_MODFRAME_ONCOMMAND        = 0xc34ce0u,
    RVA_MODFRAME_ONKEYCODEPRESSED = 0xc34410u,
    RVA_MODFRAME_SETDIALOGTITLE   = 0xc355b0u,
    RVA_OC_UPDATEFOOTER           = 0xcceb00u,
    RVA_PANEL_FINDCHILDBYNAME     = 0xf195d0u,
    RVA_HYBRIDBTN_SETCURRENTSEL   = 0xcb0570u,
    WT_OPTIONSCLOUD               = 24u,
};

// ---- Native Portal 2 BaseModUI .res overlays ----

static const char kOptionsRes[] =
"\"Resource/UI/options.res\"\n"
"{\n"
"	\"Options\"\n"
"	{\n"
"		\"ControlName\"		\"Frame\"\n"
"		\"fieldName\"			\"Options\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"0\"\n"
"		\"wide\"				\"5\"\n"
"		\"tall\"				\"4\"\n"
"		\"autoResize\"		\"0\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"dialogstyle\"		\"1\"\n"
"	}\n"
"\n"
"	\"BtnAudio\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"BtnAudio\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"25\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"autoResize\"		\"0\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"BtnIOSOptions\"\n"
"		\"navDown\"			\"BtnVideo\"\n"
"		\"labelText\"			\"#GameUI_Audio\"\n"
"		\"style\"				\"DefaultButton\"\n"
"		\"command\"			\"Audio\"\n"
"		\"ActivationType\"	\"1\"\n"
"	}\n"
"\n"
"	\"BtnVideo\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"BtnVideo\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"50\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"autoResize\"		\"0\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"BtnAudio\"\n"
"		\"navDown\"			\"BtnKeyboardMouse\"\n"
"		\"labelText\"			\"#GameUI_Video\"\n"
"		\"style\"				\"DefaultButton\"\n"
"		\"command\"			\"Video\"\n"
"		\"ActivationType\"	\"1\"\n"
"	}\n"
"\n"
"	\"BtnKeyboardMouse\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"BtnKeyboardMouse\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"75\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"autoResize\"		\"0\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"BtnVideo\"\n"
"		\"navDown\"			\"BtnController\"\n"
"		\"labelText\"			\"#L4D360UI_KeyboardMouse\"\n"
"		\"style\"				\"DefaultButton\"\n"
"		\"command\"			\"KeyboardMouse\"\n"
"		\"ActivationType\"	\"1\"\n"
"	}\n"
"\n"
"	\"BtnController\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"BtnController\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"100\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"autoResize\"		\"0\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"BtnKeyboardMouse\"\n"
"		\"navDown\"			\"BtnIOSOptions\"\n"
"		\"labelText\"			\"#L4D360UI_Controller\"\n"
"		\"style\"				\"DefaultButton\"\n"
"		\"command\"			\"Controller\"\n"
"		\"ActivationType\"	\"1\"\n"
"	}\n"
"\n"
"	\"BtnIOSOptions\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"BtnIOSOptions\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"125\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"autoResize\"		\"0\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"BtnController\"\n"
"		\"navDown\"			\"BtnAudio\"\n"
"		\"labelText\"			\"iOS Options\"\n"
"		\"style\"				\"DefaultButton\"\n"
"		\"command\"			\"IOSOptions\"\n"
"		\"ActivationType\"	\"1\"\n"
"	}\n"
"}\n";

static const char kControllerOptionsRes[] =
"\"Resource/UI/ControllerOptions.res\"\n"
"{\n"
"	\"ControllerOptions\"\n"
"	{\n"
"		\"ControlName\"		\"Frame\"\n"
"		\"fieldName\"			\"ControllerOptions\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"0\"\n"
"		\"wide\"				\"8\"\n"
"		\"tall\"				\"6\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"dialogstyle\"		\"1\"\n"
"	}\n"
"\n"
"	\"DrpController\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpController\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"20\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"DrpGyroSpeed\"\n"
"		\"navDown\"			\"BtnEditButtons\"\n"
"		\"labelText\"			\"#L4D360UI_Controller\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"OnlyActiveUser\"	\"1\"\n"
"		\"list\"\n"
"		{\n"
"			\"#L4D360UI_Disabled\"	\"ControllerDisabled\"\n"
"			\"#L4D360UI_Enabled\"		\"ControllerEnabled\"\n"
"		}\n"
"	}\n"
"\n"
"	\"BtnEditButtons\"\n"
"	{\n"
"		\"ControlName\"				\"BaseModHybridButton\"\n"
"		\"fieldName\"					\"BtnEditButtons\"\n"
"		\"xpos\"						\"0\"\n"
"		\"ypos\"						\"42\"\n"
"		\"zpos\"						\"3\"\n"
"		\"wide\"						\"0\"\n"
"		\"tall\"						\"20\"\n"
"		\"visible\"					\"1\"\n"
"		\"enabled\"					\"1\"\n"
"		\"tabPosition\"				\"0\"\n"
"		\"navUp\"						\"DrpController\"\n"
"		\"navDown\"					\"BtnEditSticks\"\n"
"		\"labelText\"					\"#L4D360UI_Controller_Edit_Buttons\"\n"
"		\"style\"						\"LeftDialogButton\"\n"
"		\"command\"					\"EditButtons\"\n"
"		\"ActivationType\"			\"1\"\n"
"		\"OnlyActiveUser\"			\"1\"\n"
"		\"FocusDisabledBorderSize\"	\"1\"\n"
"	}\n"
"\n"
"	\"BtnEditSticks\"\n"
"	{\n"
"		\"ControlName\"				\"BaseModHybridButton\"\n"
"		\"fieldName\"					\"BtnEditSticks\"\n"
"		\"xpos\"						\"0\"\n"
"		\"ypos\"						\"64\"\n"
"		\"zpos\"						\"3\"\n"
"		\"wide\"						\"0\"\n"
"		\"tall\"						\"20\"\n"
"		\"visible\"					\"1\"\n"
"		\"enabled\"					\"1\"\n"
"		\"tabPosition\"				\"0\"\n"
"		\"navUp\"						\"BtnEditButtons\"\n"
"		\"navDown\"					\"SldVertSens\"\n"
"		\"labelText\"					\"#L4D360UI_Controller_Edit_Sticks\"\n"
"		\"style\"						\"LeftDialogButton\"\n"
"		\"command\"					\"EditSticks\"\n"
"		\"ActivationType\"			\"1\"\n"
"		\"OnlyActiveUser\"			\"1\"\n"
"		\"FocusDisabledBorderSize\"	\"1\"\n"
"	}\n"
"\n"
"	\"SldVertSens\"\n"
"	{\n"
"		\"ControlName\"			\"SliderControl\"\n"
"		\"fieldName\"				\"SldVertSens\"\n"
"		\"xpos\"					\"0\"\n"
"		\"ypos\"					\"86\"\n"
"		\"zpos\"					\"3\"\n"
"		\"wide\"					\"0\"\n"
"		\"tall\"					\"20\"\n"
"		\"visible\"				\"1\"\n"
"		\"enabled\"				\"1\"\n"
"		\"tabPosition\"			\"0\"\n"
"		\"minValue\"				\"0.3\"\n"
"		\"maxValue\"				\"3.05\"\n"
"		\"inverseFill\"			\"0\"\n"
"		\"stepSize\"				\"0.25\"\n"
"		\"navUp\"					\"BtnEditSticks\"\n"
"		\"navDown\"				\"SldHorizSens\"\n"
"		\"conCommand\"			\"joy_pitchsensitivity\"\n"
"		\"conCommandDefault\"		\"joy_pitchsensitivity_default\"\n"
"		\"BtnDropButton\"\n"
"		{\n"
"			\"ControlName\"		\"BaseModHybridButton\"\n"
"			\"fieldName\"			\"BtnDropButton\"\n"
"			\"xpos\"				\"0\"\n"
"			\"ypos\"				\"0\"\n"
"			\"zpos\"				\"0\"\n"
"			\"wide\"				\"0\"\n"
"			\"tall\"				\"20\"\n"
"			\"autoResize\"		\"1\"\n"
"			\"visible\"			\"1\"\n"
"			\"enabled\"			\"1\"\n"
"			\"tabPosition\"		\"0\"\n"
"			\"labelText\"			\"#L4D360UI_Controller_Pitch\"\n"
"			\"style\"				\"LeftDialogButton\"\n"
"			\"command\"			\"\"\n"
"			\"ActivationType\"	\"1\"\n"
"			\"OnlyActiveUser\"	\"1\"\n"
"			\"usablePlayerIndex\"	\"nobody\"\n"
"		}\n"
"	}\n"
"\n"
"	\"SldHorizSens\"\n"
"	{\n"
"		\"ControlName\"			\"SliderControl\"\n"
"		\"fieldName\"				\"SldHorizSens\"\n"
"		\"xpos\"					\"0\"\n"
"		\"ypos\"					\"108\"\n"
"		\"zpos\"					\"3\"\n"
"		\"wide\"					\"0\"\n"
"		\"tall\"					\"20\"\n"
"		\"visible\"				\"1\"\n"
"		\"enabled\"				\"1\"\n"
"		\"tabPosition\"			\"0\"\n"
"		\"minValue\"				\"-3.0\"\n"
"		\"maxValue\"				\"-0.3\"\n"
"		\"stepSize\"				\"0.25\"\n"
"		\"inverseFill\"			\"1\"\n"
"		\"navUp\"					\"SldVertSens\"\n"
"		\"navDown\"				\"DrpVerticalLookType\"\n"
"		\"conCommand\"			\"joy_yawsensitivity\"\n"
"		\"conCommandDefault\"		\"joy_yawsensitivity_default\"\n"
"		\"BtnDropButton\"\n"
"		{\n"
"			\"ControlName\"		\"BaseModHybridButton\"\n"
"			\"fieldName\"			\"BtnDropButton\"\n"
"			\"xpos\"				\"0\"\n"
"			\"ypos\"				\"0\"\n"
"			\"zpos\"				\"0\"\n"
"			\"wide\"				\"0\"\n"
"			\"tall\"				\"20\"\n"
"			\"autoResize\"		\"1\"\n"
"			\"visible\"			\"1\"\n"
"			\"enabled\"			\"1\"\n"
"			\"tabPosition\"		\"0\"\n"
"			\"labelText\"			\"#L4D360UI_Controller_Yaw\"\n"
"			\"style\"				\"LeftDialogButton\"\n"
"			\"command\"			\"\"\n"
"			\"ActivationType\"	\"1\"\n"
"			\"OnlyActiveUser\"	\"1\"\n"
"			\"usablePlayerIndex\"	\"nobody\"\n"
"		}\n"
"	}\n"
"\n"
"	\"DrpVerticalLookType\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpVerticalLookType\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"130\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"SldHorizSens\"\n"
"		\"navDown\"			\"DrpHorizontalLookType\"\n"
"		\"labelText\"			\"#PORTAL2_Controller_VerticalLookType\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"OnlyActiveUser\"	\"1\"\n"
"		\"list\"\n"
"		{\n"
"			\"#L4D360UI_Controller_Normal\"		\"VerticalNormal\"\n"
"			\"#L4D360UI_Controller_Inverted\"	\"VerticalInverted\"\n"
"		}\n"
"	}\n"
"\n"
"	\"DrpHorizontalLookType\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpHorizontalLookType\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"152\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"DrpVerticalLookType\"\n"
"		\"navDown\"			\"DrpTouchControls\"\n"
"		\"labelText\"			\"#PORTAL2_Controller_HorizontalLookType\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"OnlyActiveUser\"	\"1\"\n"
"		\"list\"\n"
"		{\n"
"			\"#L4D360UI_Controller_Normal\"		\"HorizontalNormal\"\n"
"			\"#L4D360UI_Controller_Inverted\"	\"HorizontalInverted\"\n"
"		}\n"
"	}\n"
"\n"
"	\"DrpTouchControls\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpTouchControls\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"174\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"DrpHorizontalLookType\"\n"
"		\"navDown\"			\"DrpTouchLookSpeed\"\n"
"		\"labelText\"			\"Touch Controls\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"OnlyActiveUser\"	\"1\"\n"
"		\"list\"\n"
"		{\n"
"			\"Auto\"			\"P2CTL_VisAuto\"\n"
"			\"Always\"		\"P2CTL_VisAlways\"\n"
"			\"Hidden\"		\"P2CTL_VisHidden\"\n"
"		}\n"
"	}\n"
"\n"
"	\"DrpTouchLookSpeed\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpTouchLookSpeed\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"196\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"DrpTouchControls\"\n"
"		\"navDown\"			\"DrpGyro\"\n"
"		\"labelText\"			\"Touch Sensitivity\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"OnlyActiveUser\"	\"1\"\n"
"		\"list\"\n"
"		{\n"
"			\"0.5x\"			\"P2CTL_Look050\"\n"
"			\"0.75x\"			\"P2CTL_Look075\"\n"
"			\"1.0x\"			\"P2CTL_Look100\"\n"
"			\"1.5x\"			\"P2CTL_Look150\"\n"
"			\"2.0x\"			\"P2CTL_Look200\"\n"
"			\"2.5x\"			\"P2CTL_Look250\"\n"
"			\"3.0x\"			\"P2CTL_Look300\"\n"
"		}\n"
"	}\n"
"\n"
"	\"DrpGyro\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpGyro\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"218\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"DrpTouchLookSpeed\"\n"
"		\"navDown\"			\"DrpGyroSpeed\"\n"
"		\"labelText\"			\"Gyro Aiming\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"OnlyActiveUser\"	\"1\"\n"
"		\"list\"\n"
"		{\n"
"			\"Disabled\"		\"P2CTL_GyroOff\"\n"
"			\"Enabled\"		\"P2CTL_GyroOn\"\n"
"		}\n"
"	}\n"
"\n"
"	\"DrpGyroSpeed\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpGyroSpeed\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"240\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"DrpGyro\"\n"
"		\"navDown\"			\"DrpController\"\n"
"		\"labelText\"			\"Gyro Sensitivity\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"OnlyActiveUser\"	\"1\"\n"
"		\"list\"\n"
"		{\n"
"			\"0.5x\"			\"P2CTL_Gyro050\"\n"
"			\"0.75x\"			\"P2CTL_Gyro075\"\n"
"			\"1.0x\"			\"P2CTL_Gyro100\"\n"
"			\"1.5x\"			\"P2CTL_Gyro150\"\n"
"			\"2.0x\"			\"P2CTL_Gyro200\"\n"
"			\"2.5x\"			\"P2CTL_Gyro250\"\n"
"		}\n"
"	}\n"
"}\n";

static const char kIOSOptionsRes[] =
"\"Resource/UI/optionscloud.res\"\n"
"{\n"
"	\"OptionsCloud\"\n"
"	{\n"
"		\"ControlName\"		\"Frame\"\n"
"		\"fieldName\"			\"OptionsCloud\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"0\"\n"
"		\"wide\"				\"8\"\n"
"		\"tall\"				\"5\"\n"
"		\"autoResize\"		\"0\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"dialogstyle\"		\"1\"\n"
"	}\n"
"\n"
"	\"DrpOrientation\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpOrientation\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"25\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"BtnGameData\"\n"
"		\"navDown\"			\"DrpTouchAimMode\"\n"
"		\"labelText\"			\"Orientation\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"list\"\n"
"		{\n"
"			\"Auto\"			\"P2IOS_RotAuto\"\n"
"			\"Landscape\"		\"P2IOS_RotLandscape\"\n"
"			\"Portrait\"		\"P2IOS_RotPortrait\"\n"
"		}\n"
"	}\n"
"\n"
"	\"DrpTouchAimMode\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpTouchAimMode\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"50\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"DrpOrientation\"\n"
"		\"navDown\"			\"DrpTutorialHints\"\n"
"		\"labelText\"			\"Touch Aim Mode\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"list\"\n"
"		{\n"
"			\"Swipe Look\"	\"P2IOS_AimSwipe\"\n"
"			\"Virtual Stick\"	\"P2IOS_AimStick\"\n"
"		}\n"
"	}\n"
"\n"
"	\"DrpTutorialHints\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpTutorialHints\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"75\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"DrpTouchAimMode\"\n"
"		\"navDown\"			\"DrpFPSCounter\"\n"
"		\"labelText\"			\"Tutorial Hints\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"list\"\n"
"		{\n"
"			\"Disabled\"		\"P2IOS_HintsOff\"\n"
"			\"Enabled\"		\"P2IOS_HintsOn\"\n"
"		}\n"
"	}\n"
"\n"
"	\"DrpFPSCounter\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpFPSCounter\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"100\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"DrpTutorialHints\"\n"
"		\"navDown\"			\"DrpMetalHUD\"\n"
"		\"labelText\"			\"FPS Counter\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"list\"\n"
"		{\n"
"			\"Disabled\"		\"P2IOS_FPSOff\"\n"
"			\"Enabled\"		\"P2IOS_FPSOn\"\n"
"		}\n"
"	}\n"
"\n"
"	\"DrpMetalHUD\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpMetalHUD\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"125\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"DrpFPSCounter\"\n"
"		\"navDown\"			\"DrpLandscapeViewport\"\n"
"		\"labelText\"			\"Metal Performance HUD\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"list\"\n"
"		{\n"
"			\"Disabled\"		\"P2IOS_MetalHUDOff\"\n"
"			\"Enabled\"		\"P2IOS_MetalHUDOn\"\n"
"		}\n"
"	}\n"
"\n"
"	\"DrpLandscapeViewport\"\n"
"	{\n"
"		\"ControlName\"		\"BaseModHybridButton\"\n"
"		\"fieldName\"			\"DrpLandscapeViewport\"\n"
"		\"xpos\"				\"0\"\n"
"		\"ypos\"				\"150\"\n"
"		\"zpos\"				\"3\"\n"
"		\"wide\"				\"0\"\n"
"		\"tall\"				\"20\"\n"
"		\"visible\"			\"1\"\n"
"		\"enabled\"			\"1\"\n"
"		\"tabPosition\"		\"0\"\n"
"		\"navUp\"				\"DrpMetalHUD\"\n"
"		\"navDown\"			\"BtnGameData\"\n"
"		\"labelText\"			\"Landscape Viewport\"\n"
"		\"style\"				\"DialogListButton\"\n"
"		\"list\"\n"
"		{\n"
"			\"Full\"			\"P2IOS_VP100\"\n"
"			\"90%\"			\"P2IOS_VP90\"\n"
"			\"80%\"			\"P2IOS_VP80\"\n"
"			\"70%\"			\"P2IOS_VP70\"\n"
"			\"60%\"			\"P2IOS_VP60\"\n"
"		}\n"
"	}\n"
"\n"
"	\"BtnGameData\"\n"
"	{\n"
"		\"ControlName\"				\"BaseModHybridButton\"\n"
"		\"fieldName\"					\"BtnGameData\"\n"
"		\"xpos\"						\"0\"\n"
"		\"ypos\"						\"180\"\n"
"		\"zpos\"						\"3\"\n"
"		\"wide\"						\"0\"\n"
"		\"tall\"						\"20\"\n"
"		\"visible\"					\"1\"\n"
"		\"enabled\"					\"1\"\n"
"		\"tabPosition\"				\"0\"\n"
"		\"navUp\"						\"DrpLandscapeViewport\"\n"
"		\"navDown\"					\"DrpOrientation\"\n"
"		\"labelText\"					\"Game Data & Steam Import\"\n"
"		\"style\"						\"LeftDialogButton\"\n"
"		\"command\"					\"P2IOS_GameSetup\"\n"
"		\"ActivationType\"			\"1\"\n"
"		\"FocusDisabledBorderSize\"	\"1\"\n"
"	}\n"
"}\n";

static void mkdir_p(const char *dir) {
    char buf[PATH_MAX];
    snprintf(buf, sizeof(buf), "%s", dir);
    for (char *p = buf + 1; *p; ++p) {
        if (*p == '/') {
            *p = 0;
            mkdir(buf, 0755);
            *p = '/';
        }
    }
    mkdir(buf, 0755);
}

static char g_vpk_prefix[PATH_MAX];
static int g_vpk_mounted;

static uint32_t crc32_ieee(const uint8_t *data, size_t len) {
    uint32_t crc = 0xffffffffu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        for (int b = 0; b < 8; ++b) {
            crc = (crc >> 1) ^ (0xedb88320u & (uint32_t)(-(int32_t)(crc & 1u)));
        }
    }
    return ~crc;
}

static void put_u16(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xffu);
    p[1] = (uint8_t)((v >> 8) & 0xffu);
}

static void put_u32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xffu);
    p[1] = (uint8_t)((v >> 8) & 0xffu);
    p[2] = (uint8_t)((v >> 16) & 0xffu);
    p[3] = (uint8_t)((v >> 24) & 0xffu);
}

static void write_vpk_v1(const char *path) {
    struct { const char *name; const char *data; } entries[] = {
        {"options", kOptionsRes},
        {"controlleroptions", kControllerOptionsRes},
        {"optionscloud", kIOSOptionsRes},
    };
    const char *ext = "res";
    const char *dir = "resource/ui/basemodui";

    // Compute exact VPK v1 tree size.
    size_t tree_size = (strlen(ext) + 1) + (strlen(dir) + 1);
    for (size_t i = 0; i < sizeof(entries) / sizeof(*entries); ++i) {
        tree_size += (strlen(entries[i].name) + 1) + 18 + strlen(entries[i].data);
    }
    tree_size += 3; // filename terminator, path terminator, ext terminator

    size_t total = 12 + tree_size;
    uint8_t *buf = malloc(total);
    if (!buf) return;
    size_t off = 0;
    put_u32(buf + 0, 0x55aa1234u);
    put_u32(buf + 4, 1u);
    put_u32(buf + 8, (uint32_t)tree_size);
    off = 12;

    memcpy(buf + off, ext, strlen(ext) + 1); off += strlen(ext) + 1;
    memcpy(buf + off, dir, strlen(dir) + 1); off += strlen(dir) + 1;

    for (size_t i = 0; i < sizeof(entries) / sizeof(*entries); ++i) {
        size_t nlen = strlen(entries[i].name) + 1;
        size_t dlen = strlen(entries[i].data);
        memcpy(buf + off, entries[i].name, nlen); off += nlen;
        put_u32(buf + off + 0, crc32_ieee((const uint8_t *)entries[i].data, dlen));
        put_u16(buf + off + 4, (uint16_t)dlen);   // preload_bytes
        put_u16(buf + off + 6, 0x7fffu);          // archive_index (embedded in _dir.vpk)
        put_u32(buf + off + 8, 0u);               // entry_offset
        put_u32(buf + off + 12, 0u);              // entry_length
        put_u16(buf + off + 16, 0xffffu);         // terminator
        off += 18;
        memcpy(buf + off, entries[i].data, dlen); off += dlen;
    }
    buf[off++] = 0; // end of files in directory
    buf[off++] = 0; // end of directories in extension
    buf[off++] = 0; // end of extensions

    FILE *f = fopen(path, "wb");
    if (f) {
        fwrite(buf, 1, off, f);
        fclose(f);
        fprintf(stderr, "[ios] wrote BaseModUI override VPK %s (%zu bytes)\n", path, off);
    } else {
        fprintf(stderr, "[ios] failed to write VPK %s (%s)\n", path, strerror(errno));
    }
    free(buf);
}

void p2_vgui_install_res_files(const char *user_dir) {
    if (!user_dir || !*user_dir) return;
    mkdir_p(user_dir);
    char vpk_path[PATH_MAX];
    snprintf(g_vpk_prefix, sizeof(g_vpk_prefix), "%s/p2_ios_ui", user_dir);
    snprintf(vpk_path, sizeof(vpk_path), "%s_dir.vpk", g_vpk_prefix);
    write_vpk_v1(vpk_path);
    g_vpk_mounted = 0;
    rt_paths_invalidate();
}

// ---- Guest VGUI helpers ----

static int plausible(uint32_t addr) {
    return addr >= 0x10000u && addr < RT_IMPORT_BASE - 64u;
}

static uint32_t guest_strdup(const char *s) {
    size_t n = strlen(s) + 1;
    uint32_t addr = rt_alloc((uint32_t)n);
    if (addr) memcpy(GPTR(addr), s, n);
    return addr;
}

void p2_vgui_mount_vpk_if_needed(void *cpu_ptr) {
    if (g_vpk_mounted || !g_vpk_prefix[0]) return;
    CPU *c = (CPU *)cpu_ptr;
    const GuestModule *fs_mod = rt_find_module("filesystem_stdio.so");
    uint32_t create = fs_mod ? rt_module_symbol(fs_mod, "CreateInterface") : 0;
    if (!create) return;
    uint32_t iface_name = guest_strdup("VFileSystem017");
    if (!iface_name) return;
    uint32_t c_args[2] = {iface_name, 0};
    uint32_t fs = rt_invoke(c, create, c_args, 2);
    rt_free(iface_name);
    if (!plausible(fs) || !plausible(R32(fs))) return;

    // IFileSystem::AddVPKFile(const char *pszFileName, SearchPathAdd_t addType)
    // vtable offset 0x1b8, addType = 0 (PATH_ADD_TO_HEAD -> overrides update/ and portal2/ VPKs).
    uint32_t add_vpk = R32(R32(fs) + 0x1b8u);
    if (!plausible(add_vpk)) return;
    uint32_t path_guest = guest_strdup(g_vpk_prefix);
    if (!path_guest) return;
    uint32_t v_args[3] = {fs, path_guest, 0u};
    rt_invoke(c, add_vpk, v_args, 3);
    rt_free(path_guest);
    g_vpk_mounted = 1;
    fprintf(stderr, "[ios] mounted BaseModUI override VPK at HEAD: %s_dir.vpk\n", g_vpk_prefix);
}

static uint32_t client_base(void) {
    const GuestModule *client = rt_find_module("client.so");
    return client ? client->base : 0u;
}

static uint32_t find_child(CPU *c, uint32_t base, uint32_t frame, const char *name) {
    uint32_t s = guest_strdup(name);
    if (!s) return 0;
    uint32_t args[3] = {frame, s, 0};
    uint32_t child = rt_invoke(c, base + RVA_PANEL_FINDCHILDBYNAME, args, 3);
    rt_free(s);
    return plausible(child) ? child : 0;
}

static void set_dropdown(CPU *c, uint32_t base, uint32_t frame, const char *field, const char *selection) {
    uint32_t btn = find_child(c, base, frame, field);
    if (!btn) return;
    uint32_t s = guest_strdup(selection);
    if (!s) return;
    uint32_t args[2] = {btn, s};
    rt_invoke(c, base + RVA_HYBRIDBTN_SETCURRENTSEL, args, 2);
    rt_free(s);
}

static const char *nearest_label(float value, const float *vals, const char *const *labels, size_t count) {
    size_t best = 0;
    float best_diff = fabsf(value - vals[0]);
    for (size_t i = 1; i < count; ++i) {
        float d = fabsf(value - vals[i]);
        if (d < best_diff) {
            best_diff = d;
            best = i;
        }
    }
    return labels[best];
}

static const float kLookVals[] = {0.5f, 0.75f, 1.0f, 1.5f, 2.0f, 2.5f, 3.0f};
static const char *const kLookLabels[] = {"0.5x", "0.75x", "1.0x", "1.5x", "2.0x", "2.5x", "3.0x"};

static const float kGyroVals[] = {0.5f, 0.75f, 1.0f, 1.5f, 2.0f, 2.5f};
static const char *const kGyroLabels[] = {"0.5x", "0.75x", "1.0x", "1.5x", "2.0x", "2.5x"};

static void sync_controller_dropdowns(CPU *c, uint32_t base, uint32_t frame) {
    int vis = p2_ios_vis_mode_get();
    set_dropdown(c, base, frame, "DrpTouchControls",
                 vis == 1 ? "Always" : vis == 2 ? "Hidden" : "Auto");
    set_dropdown(c, base, frame, "DrpTouchLookSpeed",
                 nearest_label(p2_ios_look_speed_get(), kLookVals, kLookLabels,
                               sizeof(kLookVals) / sizeof(*kLookVals)));
    set_dropdown(c, base, frame, "DrpGyro",
                 (p2_gyro_hardware_available() && p2_gyro_is_enabled()) ? "Enabled" : "Disabled");
    set_dropdown(c, base, frame, "DrpGyroSpeed",
                 nearest_label(p2_gyro_speed_get(), kGyroVals, kGyroLabels,
                               sizeof(kGyroVals) / sizeof(*kGyroVals)));
}

static void sync_ios_options_dropdowns(CPU *c, uint32_t base, uint32_t frame) {
    const char *rot = p2_ios_rotation_get();
    set_dropdown(c, base, frame, "DrpOrientation",
                 !strcmp(rot, "landscape") ? "Landscape" : !strcmp(rot, "portrait") ? "Portrait" : "Auto");
    set_dropdown(c, base, frame, "DrpTouchAimMode",
                 p2_ios_trackpad_mode_get() ? "Swipe Look" : "Virtual Stick");
    set_dropdown(c, base, frame, "DrpTutorialHints",
                 p2_ios_game_instructor_get() ? "Enabled" : "Disabled");
    set_dropdown(c, base, frame, "DrpFPSCounter",
                 p2_ios_fps_visible_get() ? "Enabled" : "Disabled");
    set_dropdown(c, base, frame, "DrpMetalHUD",
                 (p2_metal_hud_available() && p2_metal_hud_enabled()) ? "Enabled" : "Disabled");

    const char *vp_label = "Full";
    if (p2_ios_viewport_custom_get()) {
        static const float vp_vals[] = {0.90f, 0.80f, 0.70f, 0.60f};
        static const char *const vp_labels[] = {"90%", "80%", "70%", "60%"};
        vp_label = nearest_label(p2_ios_viewport_scale_get(), vp_vals, vp_labels, 4);
    }
    set_dropdown(c, base, frame, "DrpLandscapeViewport", vp_label);
}

// ---- NATIVE_OVERRIDES hook implementations ----

int p2_vgui_options_on_command(CPU *c, uint32_t entry) {
    (void)entry;
    uint32_t frame = R32(c->esp + 4);
    uint32_t cmd_ptr = R32(c->esp + 8);
    if (!plausible(cmd_ptr)) return 0;
    rt_string_length(c, cmd_ptr);
    const char *cmd = GPTR(cmd_ptr);
    if (strcmp(cmd, "IOSOptions") != 0) return 0;

    uint32_t base = client_base();
    if (!base) return 0;
    uint32_t panel = rt_invoke(c, base + RVA_MODPANEL_GETSINGLETON, NULL, 0);
    if (!plausible(panel)) return 0;
    uint32_t wt_box = rt_alloc(4);
    if (!wt_box) return 0;
    W32(wt_box, WT_OPTIONSCLOUD);
    uint32_t args[5] = {panel, wt_box, frame, 1, 0};
    rt_invoke(c, base + RVA_MODPANEL_OPENWINDOW, args, 5);
    rt_free(wt_box);
    rt_return(c);
    return 1;
}

int p2_vgui_controller_apply_scheme(CPU *c, uint32_t entry) {
    static _Thread_local int active;
    if (active) return 0;
    uint32_t base = client_base();
    if (!base) return 0;
    uint32_t args[2] = {R32(c->esp + 4), R32(c->esp + 8)};
    active = 1;
    rt_invoke(c, entry, args, 2);
    active = 0;
    sync_controller_dropdowns(c, base, args[0]);
    rt_return(c);
    return 1;
}

int p2_vgui_controller_on_command(CPU *c, uint32_t entry) {
    (void)entry;
    uint32_t cmd_ptr = R32(c->esp + 8);
    if (!plausible(cmd_ptr)) return 0;
    rt_string_length(c, cmd_ptr);
    const char *cmd = GPTR(cmd_ptr);
    if (strncmp(cmd, "P2CTL_", 6) != 0) return 0;

    if (!strcmp(cmd, "P2CTL_VisAuto")) p2_ios_vis_mode_set(0);
    else if (!strcmp(cmd, "P2CTL_VisAlways")) p2_ios_vis_mode_set(1);
    else if (!strcmp(cmd, "P2CTL_VisHidden")) p2_ios_vis_mode_set(2);
    else if (!strcmp(cmd, "P2CTL_Look050")) p2_ios_look_speed_set(0.50f);
    else if (!strcmp(cmd, "P2CTL_Look075")) p2_ios_look_speed_set(0.75f);
    else if (!strcmp(cmd, "P2CTL_Look100")) p2_ios_look_speed_set(1.00f);
    else if (!strcmp(cmd, "P2CTL_Look150")) p2_ios_look_speed_set(1.50f);
    else if (!strcmp(cmd, "P2CTL_Look200")) p2_ios_look_speed_set(2.00f);
    else if (!strcmp(cmd, "P2CTL_Look250")) p2_ios_look_speed_set(2.50f);
    else if (!strcmp(cmd, "P2CTL_Look300")) p2_ios_look_speed_set(3.00f);
    else if (!strcmp(cmd, "P2CTL_GyroOff")) p2_gyro_set_enabled(0);
    else if (!strcmp(cmd, "P2CTL_GyroOn")) p2_gyro_set_enabled(1);
    else if (!strcmp(cmd, "P2CTL_Gyro050")) p2_gyro_speed_set(0.50f);
    else if (!strcmp(cmd, "P2CTL_Gyro075")) p2_gyro_speed_set(0.75f);
    else if (!strcmp(cmd, "P2CTL_Gyro100")) p2_gyro_speed_set(1.00f);
    else if (!strcmp(cmd, "P2CTL_Gyro150")) p2_gyro_speed_set(1.50f);
    else if (!strcmp(cmd, "P2CTL_Gyro200")) p2_gyro_speed_set(2.00f);
    else if (!strcmp(cmd, "P2CTL_Gyro250")) p2_gyro_speed_set(2.50f);
    rt_return(c);
    return 1;
}

int p2_vgui_ios_options_apply_scheme(CPU *c, uint32_t entry) {
    (void)entry;
    uint32_t base = client_base();
    if (!base) return 0;
    uint32_t frame = R32(c->esp + 4);
    uint32_t scheme = R32(c->esp + 8);

    // Run CBaseModFrame::ApplySchemeSettings (loads optionscloud.res cleanly without touching Steam Cloud).
    uint32_t apply_args[2] = {frame, scheme};
    rt_invoke(c, base + RVA_MODFRAME_APPLY_SCHEME, apply_args, 2);

    // Replace dialog title with "iOS Options" (SetDialogTitle auto-uppercases to "IOS OPTIONS").
    uint32_t title = guest_strdup("iOS Options");
    if (title) {
        uint32_t t_args[7] = {frame, title, 0, 0, 0, 0, 0};
        rt_invoke(c, base + RVA_MODFRAME_SETDIALOGTITLE, t_args, 7);
        rt_free(title);
    }

    // Update Done/Back footer & sync all dropdown states.
    rt_invoke(c, base + RVA_OC_UPDATEFOOTER, &frame, 1);
    sync_ios_options_dropdowns(c, base, frame);

    // Focus the first control cleanly for controller & touch navigation.
    uint32_t first_btn = find_child(c, base, frame, "DrpOrientation");
    if (first_btn && plausible(R32(first_btn))) {
        uint32_t nav_to = R32(R32(first_btn) + 0x2d4u);
        if (plausible(nav_to)) rt_invoke(c, nav_to, &first_btn, 1);
        W32(frame + 0x21cu, first_btn);
    }

    rt_return(c);
    return 1;
}

int p2_vgui_ios_options_on_command(CPU *c, uint32_t entry) {
    (void)entry;
    uint32_t base = client_base();
    if (!base) return 0;
    uint32_t frame = R32(c->esp + 4);
    uint32_t cmd_ptr = R32(c->esp + 8);
    if (!plausible(cmd_ptr)) return 0;
    rt_string_length(c, cmd_ptr);
    const char *cmd = GPTR(cmd_ptr);

    if (strncmp(cmd, "P2IOS_", 6) == 0) {
        if (!strcmp(cmd, "P2IOS_RotAuto")) p2_ios_rotation_set("auto");
        else if (!strcmp(cmd, "P2IOS_RotLandscape")) p2_ios_rotation_set("landscape");
        else if (!strcmp(cmd, "P2IOS_RotPortrait")) p2_ios_rotation_set("portrait");
        else if (!strcmp(cmd, "P2IOS_AimSwipe")) p2_ios_trackpad_mode_set(1);
        else if (!strcmp(cmd, "P2IOS_AimStick")) p2_ios_trackpad_mode_set(0);
        else if (!strcmp(cmd, "P2IOS_HintsOff")) p2_ios_game_instructor_set(0);
        else if (!strcmp(cmd, "P2IOS_HintsOn")) p2_ios_game_instructor_set(1);
        else if (!strcmp(cmd, "P2IOS_FPSOff")) p2_ios_fps_visible_set(0);
        else if (!strcmp(cmd, "P2IOS_FPSOn")) p2_ios_fps_visible_set(1);
        else if (!strcmp(cmd, "P2IOS_MetalHUDOff")) p2_metal_set_hud_enabled(0);
        else if (!strcmp(cmd, "P2IOS_MetalHUDOn")) p2_metal_set_hud_enabled(1);
        else if (!strcmp(cmd, "P2IOS_VP100")) p2_ios_viewport_preset_set(0, 1.00f);
        else if (!strcmp(cmd, "P2IOS_VP90")) p2_ios_viewport_preset_set(1, 0.90f);
        else if (!strcmp(cmd, "P2IOS_VP80")) p2_ios_viewport_preset_set(1, 0.80f);
        else if (!strcmp(cmd, "P2IOS_VP70")) p2_ios_viewport_preset_set(1, 0.70f);
        else if (!strcmp(cmd, "P2IOS_VP60")) p2_ios_viewport_preset_set(1, 0.60f);
        else if (!strcmp(cmd, "P2IOS_GameSetup")) rt_ios_present_game_setup_from_settings();
        rt_return(c);
        return 1;
    }

    // Forward Back/Cancel/etc. directly to CBaseModFrame::OnCommand (skipping Steam Cloud logic).
    uint32_t args[2] = {frame, cmd_ptr};
    rt_invoke(c, base + RVA_MODFRAME_ONCOMMAND, args, 2);
    rt_return(c);
    return 1;
}

int p2_vgui_ios_options_on_keycode(CPU *c, uint32_t entry) {
    (void)entry;
    uint32_t base = client_base();
    if (!base) return 0;
    uint32_t args[2] = {R32(c->esp + 4), R32(c->esp + 8)};
    rt_invoke(c, base + RVA_MODFRAME_ONKEYCODEPRESSED, args, 2);
    rt_return(c);
    return 1;
}
#endif
