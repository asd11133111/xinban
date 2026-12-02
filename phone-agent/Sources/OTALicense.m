#import "OTALicense.h"
#import <UIKit/UIKit.h>

// 共享密钥：手机端 / 电脑端 / 发码器三处必须完全一致（全 ASCII，避免编码差异）
static NSString * const kXWSecret      = @"XW-2026-KuKeYuanFangLaoBiao-13319551049";
static NSString * const kXWActivated   = @"xw_activation_code_v1";
static NSString * const kXWDeviceSeed  = @"xw_device_seed_v1";

#pragma mark - 算法（与发码器逐位一致）

// FNV-1a 64 位，输入按 UTF-8 字节逐字节处理
static unsigned long long xw_fnv1a64(NSString *s) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned char *p = (const unsigned char *)d.bytes;
    NSUInteger len = d.length;
    unsigned long long h = 14695981039346656037ULL;
    for (NSUInteger i = 0; i < len; i++) {
        h ^= (unsigned long long)p[i];
        h *= 1099511628211ULL;   // 64 位无符号自然溢出，等价 mod 2^64
    }
    return h;
}

// 把 64 位摘要折叠混淆成 32 位
static unsigned int xw_mix32(unsigned long long n) {
    unsigned long long lo = n & 0xFFFFFFFFULL;
    unsigned long long hi = (n >> 32) & 0xFFFFFFFFULL;
    unsigned long long v  = (lo ^ hi ^ 0x5A3C7E19ULL) & 0xFFFFFFFFULL;
    v = (v * 0x9E3779B1ULL) & 0xFFFFFFFFULL;
    v = v ^ (v >> 16);
    v = (v * 0x85EBCA6BULL) & 0xFFFFFFFFULL;
    v = v ^ (v >> 13);
    return (unsigned int)(v & 0xFFFFFFFFULL);
}

// 8 位大写十六进制
static NSString *xw_hex8(unsigned int v) {
    return [NSString stringWithFormat:@"%08X", v];
}

// 只保留 0-9 / A-Z，小写转大写（用户手输的横线、空格、中文横线都能容错）
static NSString *xw_normalize(NSString *s) {
    NSMutableString *m = [NSMutableString string];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c >= '0' && c <= '9') {
            [m appendString:[NSString stringWithCharacters:&c length:1]];
        } else if (c >= 'A' && c <= 'Z') {
            [m appendString:[NSString stringWithCharacters:&c length:1]];
        } else if (c >= 'a' && c <= 'z') {
            unichar u = (unichar)(c - 32);
            [m appendString:[NSString stringWithCharacters:&u length:1]];
        }
    }
    return m;
}

#pragma mark - OTALicense

@implementation OTALicense

+ (NSString *)brandText {
    return @"小旺数码";
}

+ (NSString *)contactText {
    return @"库克远房老表 · 微信号 13319551049";
}

// 设备种子：优先用 identifierForVendor；取不到时生成并持久化一个随机 UUID
+ (NSString *)deviceSeed {
    NSString *s = [[[UIDevice currentDevice] identifierForVendor] UUIDString];
    if (s.length > 0) return s;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    s = [ud stringForKey:kXWDeviceSeed];
    if (s.length == 0) {
        s = [[NSUUID UUID] UUIDString];
        [ud setObject:s forKey:kXWDeviceSeed];
        [ud synchronize];
    }
    return s;
}

+ (NSString *)machineCode {
    NSString *seed = [self deviceSeed];
    unsigned long long n = xw_fnv1a64([NSString stringWithFormat:@"MACHINE|%@|%@", kXWSecret, seed]);
    NSString *h = xw_hex8(xw_mix32(n));
    return [NSString stringWithFormat:@"XWM-%@-%@",
            [h substringToIndex:4], [h substringFromIndex:4]];
}

// 本机对应的正确激活码（不存明文，每次按机器码现算）
+ (NSString *)expectedActivationCode {
    NSString *mc = xw_normalize([self machineCode]);
    NSString *h1 = xw_hex8(xw_mix32(xw_fnv1a64(
        [NSString stringWithFormat:@"KEY1|%@|%@", kXWSecret, mc])));
    NSString *h2 = xw_hex8(xw_mix32(xw_fnv1a64(
        [NSString stringWithFormat:@"KEY2|%@|%@", mc, kXWSecret])));
    NSString *raw = [[h1 stringByAppendingString:h2] substringToIndex:12];
    return [NSString stringWithFormat:@"XW-%@-%@-%@",
            [raw substringWithRange:NSMakeRange(0, 4)],
            [raw substringWithRange:NSMakeRange(4, 4)],
            [raw substringWithRange:NSMakeRange(8, 4)]];
}

+ (BOOL)isActivated {
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:kXWActivated];
    if (saved.length == 0) return NO;
    return [xw_normalize(saved) isEqualToString:xw_normalize([self expectedActivationCode])];
}

+ (BOOL)activateWithCode:(NSString *)code {
    NSString *input  = xw_normalize(code ?: @"");
    NSString *expect = xw_normalize([self expectedActivationCode]);
    if (input.length == 0 || ![input isEqualToString:expect]) return NO;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setObject:expect forKey:kXWActivated];
    [ud synchronize];
    return YES;
}

+ (void)deactivate {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud removeObjectForKey:kXWActivated];
    [ud synchronize];
}

@end
