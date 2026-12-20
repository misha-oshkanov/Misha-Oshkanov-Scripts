/*
 * macOS platform helpers for the REAPER extension
 * "Misha: Track selection follows item selection (extension)".
 */

#import <Cocoa/Cocoa.h>
#include <ApplicationServices/ApplicationServices.h>

// True while the left mouse button is held down.
extern "C" bool MishaPlatformIsLeftMouseDown()
{
    return CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,
                                    kCGMouseButtonLeft);
}

// True while REAPER is the frontmost application.
extern "C" bool MishaPlatformIsAppActive()
{
    @autoreleasepool
    {
        NSRunningApplication* app = [NSRunningApplication currentApplication];
        if (app)
            return [app isActive] == YES;
        return true;
    }
}
