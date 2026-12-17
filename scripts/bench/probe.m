// Small macOS bindings for the stdlib driver. Keep sampling in-process so
// command startup isn't part of each window poll or idle measurement.
#import <AppKit/AppKit.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <libproc.h>
#import <unistd.h>
#import <sys/proc.h>
#import <mach/mach_time.h>

int running(const char *identifier) {
    @autoreleasepool {
        return (int)[NSRunningApplication runningApplicationsWithBundleIdentifier:
                      [NSString stringWithUTF8String:identifier]].count;
    }
}

int locate(const char *identifier, char *path, int size) {
    @autoreleasepool {
        NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:
                      [NSString stringWithUTF8String:identifier]];
        return [url getFileSystemRepresentation:path maxLength:size];
    }
}

// Unlike the GUI process (a child we waitpid), a shell or helper may be
// reparented and its PID reused while we wait for the PTY to hang up.
uint64_t birth(pid_t pid, pid_t parent) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info)
        || info.pbi_status == SZOMB || info.pbi_uid != getuid()
        || (parent && info.pbi_ppid != (uint32_t)parent)) return 0;
    return info.pbi_start_tvsec * 1000000 + info.pbi_start_tvusec;
}

int window_id(pid_t pid, double *bounds) {
    @autoreleasepool {
        NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
            kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
        for (NSDictionary *w in windows) {
            if ([w[(id)kCGWindowOwnerPID] intValue] != pid ||
                [w[(id)kCGWindowLayer] intValue] != 0 ||
                [w[(id)kCGWindowAlpha] doubleValue] <= 0) continue;
            CGRect frame;
            if (CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &frame)
                && frame.size.width >= 160 && frame.size.height >= 100) {
                if (bounds) {
                    bounds[0] = frame.origin.x;
                    bounds[1] = frame.origin.y;
                    bounds[2] = frame.size.width;
                    bounds[3] = frame.size.height;
                }
                return [w[(id)kCGWindowNumber] intValue];
            }
        }
        return 0;
    }
}

int sample(pid_t pid, double *out) {
    struct rusage_info_v2 r;
    struct proc_taskinfo task;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&r) ||
        proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, sizeof(task)) != sizeof(task)) return 0;
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    out[0] = r.ri_resident_size / 1048576.;
    out[1] = r.ri_phys_footprint / 1048576.;
    out[2] = task.pti_threadnum;
    out[3] = (r.ri_user_time + r.ri_system_time) * 1e-9 * tb.numer / tb.denom;
    out[4] = r.ri_interrupt_wkups;
    out[5] = r.ri_pkg_idle_wkups;
    return 1;
}

// Do not prompt for privacy permissions, or send keys to the frontmost app.
int can_post(void) { return CGPreflightPostEventAccess(); }

void key(pid_t pid, int tab) {
    for (int down = 1; down >= 0; --down) {
        CGEventRef event = CGEventCreateKeyboardEvent(NULL, tab ? 17 : 7, down);
        if (!event) return;
        CGEventSetFlags(event, tab ? kCGEventFlagMaskCommand : 0);
        CGEventPostToPid(pid, event); // Command-T or X on a US keyboard
        CFRelease(event);
    }
}

// Experimental. Observe only the selected window. Downsample and test a
// central patch for a strong red/blue transition, ignoring cursor/title churn.
static SCContentFilter *filter;
static SCStreamConfiguration *config;
static BOOL waitFor(dispatch_semaphore_t done) {
    return dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0;
}

int capture_window(CGWindowID wid) {
    if (@available(macOS 14, *)) {
        if (!CGPreflightScreenCaptureAccess()) return 0;
        @autoreleasepool {
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            __block SCWindow *match;
            [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
                completionHandler:^(SCShareableContent *content, NSError * __unused error) {
                    for (SCWindow *w in content.windows) if (w.windowID == wid) match = w;
                    dispatch_semaphore_signal(done);
                }];
            if (!waitFor(done) || !match) return 0;
            filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:match];
            config = [SCStreamConfiguration new];
            config.width = config.height = 64;
            config.showsCursor = NO;
            return 1;
        }
    }
    return 0;
}

int color(void) {
    if (@available(macOS 14, *)) {
        @autoreleasepool {
            __block int result = 0;
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            [SCScreenshotManager captureImageWithFilter:filter configuration:config
                completionHandler:^(CGImageRef image, NSError * __unused error) {
                    if (image) {
                        uint8_t pixels[64][64][4] = {};
                        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
                        CGContextRef ctx = CGBitmapContextCreate(pixels, 64, 64, 8, 256, space,
                            kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
                        CGColorSpaceRelease(space);
                        if (ctx) {
                            CGContextDrawImage(ctx, CGRectMake(0, 0, 64, 64), image);
                            CGContextRelease(ctx);
                            int sum = 0;
                            for (int y = 28; y < 36; y++)
                                for (int x = 28; x < 36; x++)
                                    sum += pixels[y][x][0] - pixels[y][x][2];
                            result = sum > 64*80 ? 1 : sum < -64*80 ? -1 : 0;
                        }
                    }
                    dispatch_semaphore_signal(done);
                }];
            if (waitFor(done)) return result;
        }
    }
    return 0;
}
