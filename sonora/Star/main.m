#import <Cocoa/Cocoa.h>
#import "SNAppController.h"

#include "ppctls.h"
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>

/* ---- the log and the hang watchdog ----
 * Started from the Finder, stderr goes nowhere useful: send it (and so NSLog) to
 * ~/Library/Logs/Sonora/Sonora.log (the last run's kept as Sonora.1.log). A thread
 * checks the main thread answers; if it hasn't for 6 s, /usr/bin/sample records what
 * every thread was doing into hang-<time>.txt next to it (once per stall). Hand-test
 * builds also copy both into /Users/Shared/Sonora-handtest/logs when that folder exists,
 * so they can be read from another account. */

static NSString *logDir;
static volatile double lastPong;

static NSString *sharedLogDir(void)
{
    NSString *d = @"/Users/Shared/Sonora-handtest";
    BOOL isDir = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:d isDirectory:&isDir] || !isDir)
        return nil;
    d = [d stringByAppendingPathComponent:@"logs"];
    mkdir([d fileSystemRepresentation], 0777);
    chmod([d fileSystemRepresentation], 0777);
    return [[NSFileManager defaultManager] isWritableFileAtPath:d] ? d : nil;
}

static void copyToShared(NSString *path)
{
    NSString *d = sharedLogDir(), *to;
    if (!d)
        return;
    to = [d stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@", NSUserName(), [path lastPathComponent]]];
    [[NSFileManager defaultManager] removeFileAtPath:to handler:nil];
    [[NSFileManager defaultManager] copyPath:path toPath:to handler:nil];
    chmod([to fileSystemRepresentation], 0666);
}

static void startLog(void)
{
    NSString *log, *old;
    int fd;
    logDir = [[@"~/Library/Logs/Sonora" stringByExpandingTildeInPath] retain];
    [[NSFileManager defaultManager] createDirectoryAtPath:logDir attributes:nil];
    if (isatty(2) || getenv("SONORA_NO_LOGFILE"))
        return;                                    /* a terminal or a test script has it */
    log = [logDir stringByAppendingPathComponent:@"Sonora.log"];
    old = [logDir stringByAppendingPathComponent:@"Sonora.1.log"];
    [[NSFileManager defaultManager] removeFileAtPath:old handler:nil];
    [[NSFileManager defaultManager] movePath:log toPath:old handler:nil];
    copyToShared(old);
    fd = open([log fileSystemRepresentation], O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) {
        dup2(fd, 2);
        close(fd);
    }
}

@interface SNWatchdog : NSObject
@end

@implementation SNWatchdog
+ (void)pong { lastPong = [NSDate timeIntervalSinceReferenceDate]; }

+ (void)watch
{
    NSAutoreleasePool *outer = [[NSAutoreleasePool alloc] init];
    BOOL sampled = NO;
    unsigned long long copiedSize = 0;
    int turn = 0;
    lastPong = [NSDate timeIntervalSinceReferenceDate];
    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        double stall;
        [self performSelectorOnMainThread:@selector(pong) withObject:nil waitUntilDone:NO
                                    modes:[NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode,
                                           NSEventTrackingRunLoopMode, nil]];
        {
            double before = [NSDate timeIntervalSinceReferenceDate];
            sleep(2);
            if ([NSDate timeIntervalSinceReferenceDate] - before > 5) {   /* the Mac slept: not a hang */
                lastPong = [NSDate timeIntervalSinceReferenceDate];
                [pool release];
                continue;
            }
        }
        if (++turn % 15 == 0) {                /* every 30 s: the log as it is now, readable from other accounts */
            NSString *log = [logDir stringByAppendingPathComponent:@"Sonora.log"];
            unsigned long long size = [[[NSFileManager defaultManager] fileAttributesAtPath:log traverseLink:NO] fileSize];
            if (size != copiedSize) {
                copiedSize = size;
                copyToShared(log);
            }
        }
        stall = [NSDate timeIntervalSinceReferenceDate] - lastPong;
        if (stall < 6)
            sampled = NO;
        else if (!sampled) {
            NSCalendarDate *now = [NSCalendarDate calendarDate];
            NSString *f = [logDir stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"hang-%@.txt", [now descriptionWithCalendarFormat:@"%Y%m%d-%H%M%S"]]];
            NSTask *t;
            sampled = YES;
            NSLog(@"Sonora: the main thread hasn't answered for %.0f s; sampling to %@", stall, f);
            t = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/sample"
                                         arguments:[NSArray arrayWithObjects:[NSString stringWithFormat:@"%d", getpid()],
                                                    @"3", @"-file", f, nil]];
            [t waitUntilExit];
            copyToShared(f);
            copyToShared([logDir stringByAppendingPathComponent:@"Sonora.log"]);
        }
        [pool release];
    }
    [outer release];
}
@end

/* Media keys (F7-F9 on Apple keyboards): system-defined events, subtype 8. */
@interface SNApplication : NSApplication
@end

@implementation SNApplication
/* An exception AppKit caught (it logs only the reason): where it came from, for atos */
- (void)reportException:(NSException *)x
{
    NSArray *a = [x respondsToSelector:@selector(callStackReturnAddresses)] ? [x callStackReturnAddresses] : nil;
    NSMutableString *st = [NSMutableString string];
    NSEnumerator *e = [a objectEnumerator];
    NSNumber *n;
    while ((n = [e nextObject]))
        [st appendFormat:@" 0x%lx", (unsigned long)[n unsignedLongValue]];
    NSLog(@"Sonora: exception %@: %@; stack:%@", [x name], [x reason], st);
    [super reportException:x];
}

- (void)sendEvent:(NSEvent *)e
{
    if ([e type] == NSSystemDefined && [e subtype] == 8) {
        int code = (int)(([e data1] & 0xFFFF0000) >> 16);
        int down = (([e data1] & 0xFF00) >> 8) == 0xA;
        if (down) {
            [(SNAppController *)[self delegate] mediaKey:code];
            return;
        }
    }
    [super sendEvent:e];
}
@end

int main(int argc, char **argv)
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    SNAppController *c;
    ppctls_global_init();
    startLog();
    [SNApplication sharedApplication];
    {   /* Settings > Debugging > Stall Watchdog (on unless turned off) */
        Boolean set = false, on = CFPreferencesGetAppBooleanValue(CFSTR("Watchdog"), kCFPreferencesCurrentApplication, &set);
        if (!set || on)
            [NSThread detachNewThreadSelector:@selector(watch) toTarget:[SNWatchdog class] withObject:nil];
    }
    c = [[SNAppController alloc] init];
    [NSApp setDelegate:c];
    [NSApp run];
    [pool release];
    return 0;
}
