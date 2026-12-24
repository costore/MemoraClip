/* macOS verification helper for the Clip USB mass storage function.
 * Start before AT+USB=on. Keep this session alive until safe eject.
 * Apple's Disk Arbitration implements a no-write mount decision in DARequest.c
 * https://github.com/apple-oss-distributions/DiskArbitration/blob/main/diskarbitrationd/DARequest.c
 * This return value is not a public SDK constant. On unsupported versions
 * it may just block the mount. Always verify ST_RDONLY before opening files.
 * No filesystem access, persistent settings or handling of unrelated disks.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <DiskArbitration/DiskArbitration.h>
#include <IOKit/IOKitLib.h>
#include <stdio.h>

static int usb_id(io_service_t media, CFStringRef property)
{
    int value = -1;
    CFTypeRef number = IORegistryEntrySearchCFProperty(
        media, kIOServicePlane, property, kCFAllocatorDefault,
        kIORegistryIterateRecursively | kIORegistryIterateParents);
    if (number) {
        if (CFGetTypeID(number) == CFNumberGetTypeID()) {
            CFNumberGetValue(number, kCFNumberIntType, &value);
        }
        CFRelease(number);
    }
    return value;
}

static Boolean is_clip(DADiskRef disk)
{
    io_service_t media = DADiskCopyIOMedia(disk);
    if (!media) return false;
    int vendor = usb_id(media, CFSTR("idVendor"));
    int product = usb_id(media, CFSTR("idProduct"));
    IOObjectRelease(media);
    return vendor == 0x2886 && product == 0x0069;
}

static DADissenterRef hold_clip(DADiskRef disk, void *context)
{
    (void)context;
    if (!is_clip(disk)) return NULL;
    const char *name = DADiskGetBSDName(disk);
    if (name) printf("REQUESTED %s\n", name);
    return DADissenterCreate(NULL, (DAReturn)0xF8DAFF02,
                            CFSTR("Clip read-only verification"));
}

int main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    DASessionRef session = DASessionCreate(NULL);
    if (!session) return 1;
    DARegisterDiskMountApprovalCallback(session, NULL, hold_clip, NULL);
    DASessionScheduleWithRunLoop(session, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.3, false);
    puts("READY");
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 90.0, false);
    DASessionUnscheduleFromRunLoop(session, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    CFRelease(session);
    return 0;
}
