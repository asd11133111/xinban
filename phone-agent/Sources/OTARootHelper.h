#import <Foundation/Foundation.h>

// 小旺数码 · 四步延迟升级核心
//
// 提权方式与 TrollStore 完全一致：App 用 persona override 把自己再拉起一次，
// 子进程 uid=0，直接做文件操作（iOS 里没有 /bin/sh，不能走 shell）。
//
// 四步流程（与商家操作顺序严格一致）：
//   ① 开启监管        → CloudConfigurationDetails.plist: IsSupervised = true
//   ② 装延迟描述文件  → 内置 iOS / iPadOS 18.7.8 描述文件，本地起服务给 Safari 装
//   ③ 无感装 MobileAsset → /var/Managed Preferences/mobile/com.apple.MobileAsset.plist
//   ④ 关监管（安装中）→ IsSupervised = false，让更新继续跑完
typedef void (^XWLogBlock)(NSString *line);

@interface OTARootHelper : NSObject

#pragma mark - 环境
+ (BOOL)isRootCapable;              // TrollStore 装的可提权，普通签名不行
+ (NSString *)probeText;            // 一行诊断文案
+ (NSString *)workDir;

#pragma mark - 四步
+ (NSString *)step1EnableSupervision:(BOOL *)ok log:(XWLogBlock)log;
+ (NSString *)step2PrepareProfile:(BOOL *)ok log:(XWLogBlock)log;
+ (NSString *)step3InstallAsset:(BOOL *)ok log:(XWLogBlock)log;
+ (NSString *)step4RemoveSupervision:(BOOL *)ok log:(XWLogBlock)log;

#pragma mark - 状态
+ (BOOL)isSupervised;
+ (NSInteger)installedProfileCount;
+ (BOOL)assetInstalled;
+ (NSString *)delayValueText;
+ (NSString *)statusSummary;

#pragma mark - 下载进度（第四步判断时机用）
+ (unsigned long long)updateDownloadedBytes;
+ (NSString *)updateProgressText;

#pragma mark - 收尾
+ (NSString *)cleanupAfterUpdate:(BOOL *)ok log:(XWLogBlock)log;   // 升级完成后清残留
+ (NSString *)resetAll:(BOOL *)ok log:(XWLogBlock)log;             // 全部还原

#pragma mark - root helper 入口（main.m 调用）
+ (int)runRootHelperMain:(NSArray *)argv;

@end
