#import <Foundation/Foundation.h>
#import <IOKit/hid/IOHIDLib.h>
#import <IOKit/hid/IOHIDKeys.h>
#include <stdio.h>

// Values from the one matched remote, never a session-wide keyboard tap.
static bool allowed(uint32_t page, uint32_t usage) {
    if (page == 7) return usage == 0x66 || (usage >= 0x4f && usage <= 0x52);
    return page == 12 && (usage == 0x223 || usage == 0x224 || usage == 0xe9 || usage == 0xea);
}

static void input(void *ctx, IOReturn result, void *sender, IOHIDValueRef val) {
    if (result != kIOReturnSuccess) return;
    IOHIDElementRef el = IOHIDValueGetElement(val);
    uint32_t page = IOHIDElementGetUsagePage(el), usage = IOHIDElementGetUsage(el);
    if (!allowed(page, usage)) return;
    NSMutableSet *depressed = (__bridge NSMutableSet *)ctx;
    NSNumber *code = @(((uint64_t)page << 32) | usage);
    if (!IOHIDValueGetIntegerValue(val)) { [depressed removeObject:code]; return; }
    if ([depressed containsObject:code]) return;
    [depressed addObject:code];
    printf("PRESS %llu\n", code.unsignedLongLongValue);
    fflush(stdout);
}

static void removed(void *ctx, IOReturn result, void *sender) {
    CFRunLoopStop(CFRunLoopGetCurrent());
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        bool check = argc == 2 && strcmp(argv[1], "--check") == 0;
        if (!check && argc != 1) return 5;
        IOHIDManagerRef manager = IOHIDManagerCreate(NULL,kIOHIDOptionsTypeNone);
        if (!manager) return 3;
        NSDictionary *match = @{@kIOHIDVendorIDKey:@93, @kIOHIDProductIDKey:@1,
            @kIOHIDTransportKey:@"Bluetooth Low Energy", @kIOHIDProductKey:@"斐讯遥控器"};
        IOHIDManagerSetDeviceMatching(manager, (__bridge CFDictionaryRef)match);
        NSSet *devices = CFBridgingRelease(IOHIDManagerCopyDevices(manager));
        if (devices.count != 1) { puts(devices.count ? "AMBIGUOUS" : "OFFLINE"); CFRelease(manager); return 2; }
        IOHIDDeviceRef device = (__bridge IOHIDDeviceRef)devices.anyObject;
        IOReturn status = IOHIDDeviceOpen(device,kIOHIDOptionsTypeNone);
        if (status != kIOReturnSuccess) { printf("OPEN_ERROR 0x%08x\n", (unsigned)status); CFRelease(manager); return 3; }
        NSMutableSet *depressed = [NSMutableSet set];
        if (!check) {
            IOHIDDeviceRegisterInputValueCallback(device,input,(__bridge void *)depressed);
            IOHIDDeviceRegisterRemovalCallback(device,removed,NULL);
            IOHIDDeviceScheduleWithRunLoop(device,CFRunLoopGetCurrent(),kCFRunLoopDefaultMode);
        }
        puts("READY"); fflush(stdout);
        if (!check) {
            CFRunLoopRun();
            IOHIDDeviceUnscheduleFromRunLoop(device,CFRunLoopGetCurrent(),kCFRunLoopDefaultMode);
        }
        IOHIDDeviceClose(device,kIOHIDOptionsTypeNone);
        CFRelease(manager);
    }
    return 0;
}
