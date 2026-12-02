#import <Foundation/Foundation.h>

// 小旺数码 · 一机一码离线激活
// 纯整数算法（FNV-1a 64 位 + 32 位混淆），无网络请求、无第三方依赖，
// 与「小旺数码发码器」以及电脑端内置算法逐位一致。
// 激活码绑定本机机器码，换设备 / 卸载重装后自动失效，需重新发码。

@interface OTALicense : NSObject

// 本机机器码，格式：XWM-XXXX-XXXX
+ (NSString *)machineCode;

// 当前是否已激活
+ (BOOL)isActivated;

// 校验并保存激活码，成功返回 YES
+ (BOOL)activateWithCode:(NSString *)code;

// 清除激活状态（售后 / 调试用）
+ (void)deactivate;

// 统一联系方式文案
+ (NSString *)contactText;
+ (NSString *)brandText;

@end
