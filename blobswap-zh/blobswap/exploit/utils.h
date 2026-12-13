//
//  utils.h
//  blobswap
//
//  Created by ruter on 12.12.26.
//

#pragma once

#import <CoreFoundation/CoreFoundation.h>
#import <stdbool.h>

#if __has_include(<Security/SecTask.h>)
#import <Security/SecTask.h>
#else
typedef const struct __SecTask *SecTaskRef;
SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);
#endif

static bool get_entitlement_val(NSString *key) {
    SecTaskRef task = SecTaskCreateFromSelf(NULL);
    if (!task) return false;

    CFTypeRef value = SecTaskCopyValueForEntitlement(task, (__bridge CFStringRef)key, NULL);
    if (!value) return false;

    BOOL result = false;
    if (CFGetTypeID(value) == CFBooleanGetTypeID()) {
        result = CFBooleanGetValue((CFBooleanRef)value);
    }

    CFRelease(value);
    return result;
}
