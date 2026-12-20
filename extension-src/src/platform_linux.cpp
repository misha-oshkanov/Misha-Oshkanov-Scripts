/*
 * Linux platform helpers for the REAPER extension
 * "Misha: Track selection follows item selection (extension)".
 *
 * Uses Xlib directly. REAPER for Linux runs as an X11 application (also under
 * XWayland), where the pointer button state and the focused window can be
 * queried through Xlib.
 */

#include <X11/Xlib.h>
#include <X11/Xatom.h>

#include <unistd.h>

namespace
{

Display* GetDisplay()
{
    static Display* display = XOpenDisplay(nullptr);
    return display;
}

// Checks whether the given window (or one of its ancestors up to the
// top-level window) belongs to the given process. Returns true if no window
// with a _NET_WM_PID property could be found, since then the owner is
// unknown and we do not want to disable the feature.
bool WindowBelongsToProcess(Display* display, Window window, unsigned long pid)
{
    const Atom pidAtom = XInternAtom(display, "_NET_WM_PID", True);
    if (pidAtom == None)
        return true;

    for (int depth = 0; depth < 32 && window != 0; ++depth)
    {
        Atom actualType = None;
        int actualFormat = 0;
        unsigned long itemCount = 0;
        unsigned long bytesAfter = 0;
        unsigned char* data = nullptr;

        if (XGetWindowProperty(display, window, pidAtom, 0, 1, False, XA_CARDINAL,
                               &actualType, &actualFormat, &itemCount, &bytesAfter,
                               &data) == Success && data)
        {
            bool match = false;
            if (actualType == XA_CARDINAL && actualFormat == 32 && itemCount >= 1)
                match = *reinterpret_cast<unsigned long*>(data) == pid;
            XFree(data);
            return match;
        }

        Window root = 0;
        Window parent = 0;
        Window* children = nullptr;
        unsigned int childCount = 0;
        if (!XQueryTree(display, window, &root, &parent, &children, &childCount))
            break;
        if (children)
            XFree(children);

        // Stop at the top-level window; the root window carries no PID.
        if (parent == 0 || parent == root)
            break;

        window = parent;
    }

    return true;
}

} // namespace

// True while the left mouse button is held down.
extern "C" bool MishaPlatformIsLeftMouseDown()
{
    Display* display = GetDisplay();
    if (!display)
        return false;

    Window rootReturn = 0;
    Window childReturn = 0;
    int rootX = 0, rootY = 0, winX = 0, winY = 0;
    unsigned int mask = 0;

    if (!XQueryPointer(display, DefaultRootWindow(display), &rootReturn, &childReturn,
                       &rootX, &rootY, &winX, &winY, &mask))
        return false;

    return (mask & Button1Mask) != 0;
}

// True while REAPER is the focused application.
extern "C" bool MishaPlatformIsAppActive()
{
    Display* display = GetDisplay();
    if (!display)
        return true;

    Window focus = 0;
    int revertTo = 0;
    XGetInputFocus(display, &focus, &revertTo);

    // PointerRoot/None: focus follows the pointer or cannot be determined.
    // Assume REAPER is active rather than disabling the feature.
    if (focus == None || focus == PointerRoot)
        return true;

    return WindowBelongsToProcess(display, focus,
                                  static_cast<unsigned long>(getpid()));
}
