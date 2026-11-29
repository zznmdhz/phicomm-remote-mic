#import <Foundation/Foundation.h>
#import <IOKit/hid/IOHIDLib.h>
#import <IOKit/hid/IOHIDKeys.h>
#import <stdio.h>
#import <stdlib.h>

typedef struct {
    uint32_t page, usage;
    BOOL skipVoice, found, other;
} Capture;

static BOOL isKey(uint32_t page, uint32_t usage) {
    return (page == 7 && usage > 3 && usage <= 255) || (page == 12 && usage > 0 && usage <= 1023);
}

static BOOL accepts(Capture *capture, uint32_t page, uint32_t usage, CFIndex value) {
    if (!isKey(page,usage) || !value) return NO;
    if ((capture->page && (capture->page != page || capture->usage != usage)) ||
        (capture->skipVoice && page == 7 && usage == 62)) {
        capture->other = YES;
        return NO;
    }
    return YES;
}

static void input(void *ctx, IOReturn result, void *sender, IOHIDValueRef value) {
    Capture *capture = ctx;
    if (result != kIOReturnSuccess || capture->found) return;
    IOHIDElementRef element = IOHIDValueGetElement(value);
    uint32_t page = IOHIDElementGetUsagePage(element), usage = IOHIDElementGetUsage(element);
    if (!accepts(capture,page,usage,IOHIDValueGetIntegerValue(value))) return;
    capture->found = YES;
    printf("KEY %u %u\n", page, usage);
    fflush(stdout);
    CFRunLoopStop(CFRunLoopGetCurrent());
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        BOOL check = (argc == 2 && strcmp(argv[1], "--check") == 0);
        Capture capture = {0};
        if (argc == 2 && strcmp(argv[1], "--self-test") == 0) {
            Capture up = {.page=7,.usage=82}, voice = {.page=7,.usage=62}, unknown = {.skipVoice=YES};
            if (accepts(&up,7,62,1) || !up.other || accepts(&up,7,82,0) || !accepts(&up,7,82,1) ||
                !accepts(&voice,7,62,1) || accepts(&unknown,7,62,1) || !accepts(&unknown,12,233,1)) return 8;
            puts("PASS expected ↑ ignores F5; voice accepts F5; unknown skips F5");
            return 0;
        }
        if (argc == 4 && strcmp(argv[1], "--expect") == 0) {
            char *endPage, *endUsage;
            unsigned long page = strtoul(argv[2],&endPage,10), usage = strtoul(argv[3],&endUsage,10);
            if (*endPage || *endUsage || page > UINT32_MAX || usage > UINT32_MAX || !isKey((uint32_t)page,(uint32_t)usage)) return 5;
            capture.page = (uint32_t)page;
            capture.usage = (uint32_t)usage;
        } else if (argc == 2 && strcmp(argv[1], "--skip-voice") == 0) capture.skipVoice = YES;
        else if (argc != 1 && !check) return 5;
        IOHIDManagerRef manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
        NSDictionary *match = @{@kIOHIDVendorIDKey:@93, @kIOHIDProductIDKey:@1,
                                 @kIOHIDTransportKey:@"Bluetooth Low Energy", @kIOHIDProductKey:@"斐讯遥控器"};
        IOHIDManagerSetDeviceMatching(manager, (__bridge CFDictionaryRef)match);
        CFSetRef set = IOHIDManagerCopyDevices(manager);
        NSSet *devices = CFBridgingRelease(set);
        if (devices.count != 1) {
            puts(devices.count == 0 ? "OFFLINE" : "AMBIGUOUS");
            CFRelease(manager);
            return 2;
        }
        IOHIDDeviceRef device = (__bridge IOHIDDeviceRef)devices.anyObject;
        IOReturn result = IOHIDDeviceOpen(device, kIOHIDOptionsTypeNone);
        if (result != kIOReturnSuccess) {
            printf("OPEN_ERROR 0x%08x\n", (unsigned int)result);
            CFRelease(manager);
            return 3;
        }
        if (!check) {
            IOHIDDeviceRegisterInputValueCallback(device, input, &capture);
            IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
            puts("READY");
            fflush(stdout);
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 20.0, false);
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
            if (!capture.found) puts(capture.other ? "TIMEOUT_OTHER" : "TIMEOUT");
        } else puts("READY");
        IOHIDDeviceClose(device, kIOHIDOptionsTypeNone);
        CFRelease(manager);
        return (check || capture.found) ? 0 : 4;
    }
}
