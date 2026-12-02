#import <Foundation/Foundation.h>

// 内嵌资源：两个延迟描述文件（iOS / iPadOS 18.7.8）+ com.apple.MobileAsset.plist
// 全部 base64 内嵌在二进制里，手机没网也能装，不会因为漏拷文件失败。
@interface OTAAssets : NSObject

+ (NSData *)iOSProfileData;
+ (NSData *)iPadProfileData;
+ (NSData *)profileDataForPad:(BOOL)pad;
+ (NSString *)profileFileNameForPad:(BOOL)pad;
+ (NSData *)mobileAssetPlistData;

// 备用：爱锋科技官网链接（本机服务打不开时用）
+ (NSString *)remoteProfileURLForPad:(BOOL)pad;

@end
