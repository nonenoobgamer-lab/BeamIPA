#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface BeamIPANativeAnisetteBridge : NSObject

+ (BOOL)isAuthKitRuntimeAvailable;
+ (nullable NSDictionary<NSString *, NSString *> *)fetchNativeAnisetteWithError:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
