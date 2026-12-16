#import "CAnisetteBridge.h"
#import <dlfcn.h>
#import <objc/message.h>
#import <IOKit/IOKitLib.h>

@implementation BeamIPANativeAnisetteBridge

+ (BOOL)isAuthKitRuntimeAvailable
{
    void *handle = dlopen("/System/Library/PrivateFrameworks/AuthKit.framework/AuthKit", RTLD_LAZY);
    if (!handle) {
        return NO;
    }
    return NSClassFromString(@"AKAnisetteProvisioningController") != nil;
}

+ (nullable NSString *)hardwareSerialNumber
{
    io_service_t platformExpert = IOServiceGetMatchingService(
        kIOMainPortDefault,
        IOServiceMatching("IOPlatformExpertDevice")
    );
    if (!platformExpert) {
        return nil;
    }
    CFTypeRef serialRef = IORegistryEntryCreateCFProperty(
        platformExpert,
        CFSTR(kIOPlatformSerialNumberKey),
        kCFAllocatorDefault,
        0
    );
    IOObjectRelease(platformExpert);
    if (!serialRef) {
        return nil;
    }
    NSString *serial = nil;
    if (CFGetTypeID(serialRef) == CFStringGetTypeID()) {
        serial = [(__bridge NSString *)serialRef copy];
    }
    CFRelease(serialRef);
    return serial;
}

+ (nullable NSDictionary<NSString *, NSString *> *)fetchNativeAnisetteWithError:(NSError * _Nullable * _Nullable)error
{
    dlopen("/System/Library/PrivateFrameworks/AuthKit.framework/AuthKit", RTLD_LAZY);
    dlopen("/System/Library/PrivateFrameworks/AOSKit.framework/AOSKit", RTLD_LAZY);

    NSError *akError = nil;

    // 1. Try AuthKit AKAnisetteProvisioningController
    Class akClass = NSClassFromString(@"AKAnisetteProvisioningController");
    if (akClass) {
        id controller = [[akClass alloc] init];
        SEL anisetteSel = NSSelectorFromString(@"anisetteDataWithError:");
        if (controller && [controller respondsToSelector:anisetteSel]) {
            typedef id (*AnisetteFn)(id, SEL, NSError **);
            AnisetteFn fn = (AnisetteFn)objc_msgSend;
            id dataObj = fn(controller, anisetteSel, &akError);
            if (dataObj) {
                NSString *machineID = [dataObj valueForKey:@"machineID"];
                NSString *otp = [dataObj valueForKey:@"oneTimePassword"];
                NSNumber *routing = [dataObj valueForKey:@"routingInfo"];
                if (machineID.length > 0 && otp.length > 0) {
                    NSString *udid = nil;
                    Class aosClass = NSClassFromString(@"AOSUtilities");
                    SEL udidSel = NSSelectorFromString(@"machineUDID");
                    if (aosClass && [aosClass respondsToSelector:udidSel]) {
                        typedef id (*NoArgFn)(id, SEL);
                        udid = ((NoArgFn)objc_msgSend)(aosClass, udidSel);
                    }
                    NSString *serial = [self hardwareSerialNumber] ?: @"";
                    NSString *rinfo = routing ? [routing stringValue] : @"17106176";
                    NSString *localUserID = @"";
                    return @{
                        @"machineID": machineID,
                        @"oneTimePassword": otp,
                        @"routingInfo": rinfo,
                        @"deviceUniqueIdentifier": udid ?: @"",
                        @"localUserID": localUserID,
                        @"serialNumber": serial,
                    };
                }
            }
        }
    }

    // 2. Try AOSKit AOSUtilities.retrieveOTPHeadersForDSID:
    Class aosClass = NSClassFromString(@"AOSUtilities");
    SEL otpSel = NSSelectorFromString(@"retrieveOTPHeadersForDSID:");
    if (aosClass && [aosClass respondsToSelector:otpSel]) {
        typedef id (*OneArgFn)(id, SEL, id);
        id result = ((OneArgFn)objc_msgSend)(aosClass, otpSel, @"-2");
        if ([result isKindOfClass:[NSDictionary class]]) {
            NSDictionary *dict = (NSDictionary *)result;
            NSString *machineID = dict[@"X-Apple-I-MD-M"];
            NSString *otp = dict[@"X-Apple-I-MD"];
            if (machineID.length > 0 && otp.length > 0) {
                NSString *rinfo = [dict[@"X-Apple-I-MD-RINFO"] description] ?: @"17106176";
                NSString *lu = dict[@"X-Apple-I-MD-LU"] ?: @"";
                NSString *devID = dict[@"X-Mme-Device-Id"] ?: @"";
                if (devID.length == 0) {
                    SEL udidSel = NSSelectorFromString(@"machineUDID");
                    if ([aosClass respondsToSelector:udidSel]) {
                        typedef id (*NoArgFn)(id, SEL);
                        devID = ((NoArgFn)objc_msgSend)(aosClass, udidSel) ?: @"";
                    }
                }
                return @{
                    @"machineID": machineID,
                    @"oneTimePassword": otp,
                    @"routingInfo": rinfo,
                    @"deviceUniqueIdentifier": devID,
                    @"localUserID": lu,
                    @"serialNumber": [self hardwareSerialNumber] ?: @"",
                };
            }
        }
    }

    if (error) {
        if (akError && [akError.domain isEqualToString:NSCocoaErrorDomain] && (akError.code == 4099 || akError.code == 4097)) {
            *error = [NSError errorWithDomain:@"com.beamipa.anisette"
                                         code:-45070
                                     userInfo:@{
                NSLocalizedDescriptionKey: @"macOS blocked direct AuthKit Anisette access (XPC 4099) because third-party apps lack Apple's private entitlement. Start a local anisette-v3-server on http://localhost:6969 or enter an Anisette Server URL under Anisette Source."
            }];
        } else if (akError) {
            *error = akError;
        } else {
            *error = [NSError errorWithDomain:@"com.beamipa.anisette"
                                         code:-45070
                                     userInfo:@{
                NSLocalizedDescriptionKey: @"Local macOS Anisette daemon denied access (com.apple.private.ak.anisette entitlement or Anisette server required)."
            }];
        }
    }
    return nil;
}

@end
