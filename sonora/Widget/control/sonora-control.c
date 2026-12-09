/* sonora-control: tells a running Sonora to play/pause, skip or show itself (the
 * Dashboard widget's buttons). A distributed notification; nothing happens if Sonora
 * isn't running.
 *
 *   sonora-control playpause|next|previous|show
 */
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv)
{
    CFStringRef cmd;
    if (argc != 2 || (strcmp(argv[1], "playpause") && strcmp(argv[1], "next") && strcmp(argv[1], "previous") &&
                      strcmp(argv[1], "show"))) {
        fprintf(stderr, "usage: sonora-control playpause|next|previous|show\n");
        return 2;
    }
    cmd = CFStringCreateWithCString(NULL, argv[1], kCFStringEncodingUTF8);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDistributedCenter(),
                                         CFSTR("io.github.cmstuberg.Sonora.control"), cmd, NULL, true);
    CFRelease(cmd);
    return 0;
}
