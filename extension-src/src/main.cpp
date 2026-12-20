/*
 * REAPER extension: Track selection follows item selection
 *
 * Native port of the fixed Lua logic
 * ("misha - Track selection follows item selection (Lokasenna mod) - fixed.lua").
 *
 * Behavior:
 *  - When the selected items change, selects the tracks containing those items
 *    (unselecting all other tracks), sets the first selected track as last
 *    touched and scrolls the mixer to it.
 *  - Manual track selection changes (e.g. clicking below all tracks in the TCP)
 *    are honored.
 *  - A left mouse-button release inside the arrange area also re-syncs the
 *    track selection to the currently selected items, even if the item
 *    selection set itself did not change. This fixes the case where items are
 *    still selected after deselecting tracks in the TCP, and the user
 *    marquee-drags those already-selected items again.
 *
 * Registered as a toggleable action in the Actions list:
 *  "Misha: Track selection follows item selection (extension)"
 */

// On macOS/Linux reaper_plugin.h pulls in WDL/SWELL, whose min/max macros
// would clash with the C++ standard library headers.
#define WDL_NO_DEFINE_MINMAX

#define REAPERAPI_IMPLEMENT
#include "reaper_plugin.h"
#include "reaper_plugin_functions.h"

#ifdef _WIN32
#include <windows.h>
#else
// Platform helpers, implemented in platform_mac.mm / platform_linux.cpp.
extern "C" {
bool MishaPlatformIsLeftMouseDown();
bool MishaPlatformIsAppActive();
}
#endif

#include <cstring>
#include <vector>

static reaper_plugin_info_t* g_rec = nullptr;

static const char* kExtSection = "MishaTrackSelFollowsItemExt";
static const char* kExtEnabledKey = "enabled";

static int g_cmdId = 0;
static bool g_enabled = false;

static std::vector<MediaTrack*> g_selTracks;
static std::vector<MediaItem*> g_selItems;

static bool g_wasMouseDown = false;
static bool g_releasePending = false;

static gaccel_register_t g_gaccel = {};

static std::vector<MediaTrack*> GetSelectedTracks()
{
    std::vector<MediaTrack*> tracks;
    const int count = CountSelectedTracks(nullptr);
    tracks.reserve(count > 0 ? count : 0);
    for (int i = 0; i < count; ++i)
        tracks.push_back(GetSelectedTrack(nullptr, i));
    return tracks;
}

static std::vector<MediaItem*> GetSelectedItems()
{
    std::vector<MediaItem*> items;
    const int count = CountSelectedMediaItems(nullptr);
    items.reserve(count > 0 ? count : 0);
    for (int i = 0; i < count; ++i)
        items.push_back(GetSelectedMediaItem(nullptr, i));
    return items;
}

static bool SameSelection(const std::vector<MediaTrack*>& a,
                          const std::vector<MediaTrack*>& b)
{
    return a == b;
}

static bool SameSelection(const std::vector<MediaItem*>& a,
                          const std::vector<MediaItem*>& b)
{
    return a == b;
}

static void SyncTracksToItems(const std::vector<MediaItem*>& items)
{
    if (items.empty())
        return;

    std::vector<MediaTrack*> tracks;
    tracks.reserve(items.size());
    for (MediaItem* item : items)
    {
        if (item)
            tracks.push_back(GetMediaItem_Track(item));
    }

    PreventUIRefresh(1);

    // Unselect all tracks
    Main_OnCommand(40297, 0);

    for (MediaTrack* track : tracks)
    {
        if (track)
            SetTrackSelected(track, true);
    }

    // "Touch" the first track so we don't mess up things like pasting items
    // over multiple tracks
    Main_OnCommand(40914, 0);

    // Scroll the mixer to the first selected track
    MediaTrack* firstTrack = GetSelectedTrack(nullptr, 0);
    if (firstTrack)
        SetMixerScroll(firstTrack);

    PreventUIRefresh(-1);
    UpdateArrange();
}

static bool IsLeftMouseDown()
{
#ifdef _WIN32
    return (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0;
#else
    return MishaPlatformIsLeftMouseDown();
#endif
}

// False while another application has focus.
static bool IsReaperForeground()
{
#ifdef _WIN32
    HWND main = GetMainHwnd ? GetMainHwnd() : nullptr;
    HWND fg = GetForegroundWindow();
    return !(main && fg && fg != main && !IsChild(main, fg));
#else
    return MishaPlatformIsAppActive();
#endif
}

static bool IsMouseInArrange()
{
    if (!GetMousePosition || !GetThingFromPoint)
        return false;

    // Ignore releases while another application has focus.
    if (!IsReaperForeground())
        return false;

    int x = 0, y = 0;
    GetMousePosition(&x, &y);

    char info[256] = {};
    GetThingFromPoint(x, y, info, sizeof(info));
    return std::strncmp(info, "arrange", 7) == 0;
}

static void SaveEnabledState()
{
    if (SetExtState)
        SetExtState(kExtSection, kExtEnabledKey, g_enabled ? "1" : "0", true);
}

static bool LoadEnabledState()
{
    if (!GetExtState)
        return false;
    const char* value = GetExtState(kExtSection, kExtEnabledKey);
    return value && value[0] == '1';
}

static void ResetState()
{
    g_selTracks.clear();
    g_selItems.clear();
    g_wasMouseDown = IsLeftMouseDown();
    g_releasePending = false;
}

static void OnTimer()
{
    if (!g_enabled)
        return;

    // Process a mouse-up in the arrange area on the following tick, so REAPER
    // has already applied the item selection from the drag/click.
    const bool doMouseSync = g_releasePending;
    g_releasePending = false;

    const bool mouseDown = IsLeftMouseDown();
    if (g_wasMouseDown && !mouseDown)
    {
        if (IsMouseInArrange())
            g_releasePending = true;
    }
    g_wasMouseDown = mouseDown;

    std::vector<MediaTrack*> curTracks = GetSelectedTracks();
    std::vector<MediaItem*> curItems = GetSelectedItems();

    const bool itemsChanged = !SameSelection(g_selItems, curItems);

    // Always keep the snapshots current. In particular, a manual track
    // selection change (e.g. clicking below the tracks in the TCP) must not
    // leave a stale item-selection snapshot behind.
    g_selTracks = curTracks;
    g_selItems = curItems;

    if ((itemsChanged || doMouseSync) && !curItems.empty())
    {
        SyncTracksToItems(curItems);
        g_selTracks = GetSelectedTracks();
    }
}

static bool HookCommand(int command, int flag)
{
    (void)flag;
    if (command != g_cmdId)
        return false;

    g_enabled = !g_enabled;
    SaveEnabledState();

    if (g_enabled)
        ResetState();
    else
    {
        g_selTracks.clear();
        g_selItems.clear();
        g_releasePending = false;
    }

    if (RefreshToolbar)
        RefreshToolbar(g_cmdId);

    return true;
}

static int ToggleAction(int command)
{
    if (command != g_cmdId)
        return -1;
    return g_enabled ? 1 : 0;
}

extern "C" REAPER_PLUGIN_DLL_EXPORT int ReaperPluginEntry(
    REAPER_PLUGIN_HINSTANCE hInstance, reaper_plugin_info_t* rec)
{
    (void)hInstance;

    if (!rec)
    {
        // DLL unload
        g_enabled = false;
        g_selTracks.clear();
        g_selItems.clear();
        g_releasePending = false;
        g_rec = nullptr;
        return 0;
    }

    if (rec->caller_version != REAPER_PLUGIN_VERSION)
        return 0;

    g_rec = rec;

    if (REAPERAPI_LoadAPI(rec->GetFunc) != 0)
        return 0;

    if (!CountSelectedTracks || !GetSelectedTrack ||
        !CountSelectedMediaItems || !GetSelectedMediaItem ||
        !GetMediaItem_Track || !PreventUIRefresh || !Main_OnCommand ||
        !SetTrackSelected || !SetMixerScroll || !UpdateArrange)
        return 0;

    // Restore the toggle state from the previous REAPER session.
    g_enabled = LoadEnabledState();
    if (g_enabled)
        ResetState();

    static char cmdName[] = "MishaTrackSelFollowsItemExt";
    g_cmdId = rec->Register("command_id", (void*)cmdName);
    if (!g_cmdId)
        return 0;

    g_gaccel.desc = "Misha: Track selection follows item selection (extension)";
    g_gaccel.accel.cmd = g_cmdId;

    rec->Register("gaccel", (void*)&g_gaccel);
    rec->Register("hookcommand", (void*)HookCommand);
    rec->Register("toggleaction", (void*)ToggleAction);
    rec->Register("timer", (void*)OnTimer);

    return 1;
}
