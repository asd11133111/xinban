#import "OTARootHelper.h"
#import "OTAAssets.h"
#import <UIKit/UIKit.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>
#import <string.h>
#import <stdlib.h>
#import <errno.h>
#import <signal.h>
#import <dirent.h>
#import <stdio.h>
#import <limits.h>
#import <sys/stat.h>
#import <sys/sysctl.h>

// TrollStore 提权：persona override 到 uid 0
#define POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 1
extern int posix_spawnattr_set_persona_np(const posix_spawnattr_t * __restrict, uid_t, uint32_t);
extern int posix_spawnattr_set_persona_uid_np(const posix_spawnattr_t * __restrict, uid_t);
extern int posix_spawnattr_set_persona_gid_np(const posix_spawnattr_t * __restrict, gid_t);

#pragma mark - 系统路径

#define kCPDir        @"/var/containers/Shared/SystemGroup/systemgroup.com.apple.configurationprofiles/Library/ConfigurationProfiles"
#define kCloudPlist   @"/var/containers/Shared/SystemGroup/systemgroup.com.apple.configurationprofiles/Library/ConfigurationProfiles/CloudConfigurationDetails.plist"
#define kUserSettings @"/var/containers/Shared/SystemGroup/systemgroup.com.apple.configurationprofiles/Library/ConfigurationProfiles/UserSettings.plist"
#define kManagedDir   @"/var/Managed Preferences/mobile"
#define kManagedFile  @"/var/Managed Preferences/mobile/com.apple.MobileAsset.plist"
#define kUserAsset    @"/var/mobile/Library/Preferences/com.apple.MobileAsset.plist"

// 第三步要清掉的 OTA 下载/资产缓存（OTAEnabler 同款路径）
static NSString *const kAssetDirs[] = {
    @"/var/MobileAsset/Assets/com_apple_MobileAsset_SoftwareUpdate",
    @"/var/MobileAsset/Assets/com_apple_MobileAsset_SoftwareUpdateDocumentation",
    @"/var/MobileAsset/AssetsV2/com_apple_MobileAsset_SoftwareUpdate",
    @"/var/MobileAsset/AssetsV2/com_apple_MobileAsset_SoftwareUpdateDocumentation",
    @"/var/MobileSoftwareUpdate/MobileAsset/AssetsV2",
};

// 第四步监视下载进度用的目录
static NSString *const kProgressDirs[] = {
    @"/var/MobileSoftwareUpdate/MobileAsset/AssetsV2",
    @"/var/MobileAsset/AssetsV2",
};

#pragma mark - 小工具

static NSString *errnoName(int e) {
    switch (e) {
        case 0:   return @"OK";
        case 1:   return @"EPERM 操作不允许";
        case 2:   return @"ENOENT 路径不存在";
        case 13:  return @"EACCES 权限不足";
        case 30:  return @"EROFS 只读文件系统";
        case 78:  return @"ENOSYS 系统不支持";
        default:  return [NSString stringWithFormat:@"errno %d", e];
    }
}

static int killProcessesNamed(const char *name) {
    int killed = 0;
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t len = 0;
    if (sysctl(mib, 4, NULL, &len, NULL, 0) != 0 || len == 0) return 0;
    struct kinfo_proc *procs = (struct kinfo_proc *)malloc(len);
    if (!procs) return 0;
    if (sysctl(mib, 4, procs, &len, NULL, 0) == 0) {
        int count = (int)(len / sizeof(struct kinfo_proc));
        for (int i = 0; i < count; i++) {
            if (strcmp(procs[i].kp_proc.p_comm, name) == 0) {
                if (kill(procs[i].kp_proc.p_pid, SIGKILL) == 0) killed++;
            }
        }
    }
    free(procs);
    return killed;
}

// 递归统计目录大小（root 才能读 /var/MobileSoftwareUpdate）
static unsigned long long dirStat(const char *path, int *files, time_t *newest) {
    struct stat st;
    if (lstat(path, &st) != 0) return 0;
    if (S_ISDIR(st.st_mode)) {
        unsigned long long total = 0;
        DIR *d = opendir(path);
        if (!d) return 0;
        struct dirent *e;
        while ((e = readdir(d)) != NULL) {
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            char child[PATH_MAX];
            snprintf(child, sizeof(child), "%s/%s", path, e->d_name);
            total += dirStat(child, files, newest);
        }
        closedir(d);
        return total;
    }
    if (files) (*files)++;
    if (newest && st.st_mtime > *newest) *newest = st.st_mtime;
    return (unsigned long long)st.st_size;
}

// 递归删除，先清 schg/uchg/restricted 标志，再按 POSIX 删除
static int rmTree(const char *path) {
    struct stat st;
    if (lstat(path, &st) != 0) return (errno == ENOENT) ? 0 : -1;
    chflags(path, 0);
    if (S_ISDIR(st.st_mode)) {
        DIR *d = opendir(path);
        if (d) {
            struct dirent *e;
            while ((e = readdir(d)) != NULL) {
                if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
                char child[PATH_MAX];
                snprintf(child, sizeof(child), "%s/%s", path, e->d_name);
                rmTree(child);
            }
            closedir(d);
        }
        chflags(path, 0);
        return rmdir(path);
    }
    return unlink(path);
}

static BOOL ensureDir(const char *path, mode_t mode) {
    struct stat st;
    if (stat(path, &st) == 0) {
        if (S_ISDIR(st.st_mode)) return YES;
        return NO;
    }
    // 逐级创建
    NSString *p = [NSString stringWithUTF8String:path];
    NSArray *comps = [p pathComponents];
    NSString *cur = @"";
    for (NSString *c in comps) {
        if ([c isEqualToString:@"/"]) { cur = @"/"; continue; }
        cur = [cur stringByAppendingPathComponent:c];
        if (![[NSFileManager defaultManager] fileExistsAtPath:cur]) {
            mkdir([cur fileSystemRepresentation], mode);
        }
    }
    return stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

#pragma mark -

@implementation OTARootHelper

#pragma mark - 提权通道

// 拉起自身（uid 0），返回 stdout；spawn 失败返回 nil
+ (NSString *)spawnRootArgs:(NSArray *)args exitCode:(int *)code error:(NSString **)error {
    NSString *exe = [[NSBundle mainBundle] executablePath];
    if (exe.length == 0) {
        if (error) *error = @"ERR:找不到自身可执行路径";
        return nil;
    }

    NSMutableArray *all = [NSMutableArray arrayWithObject:exe];
    [all addObject:@"--root-helper"];
    [all addObjectsFromArray:args];

    NSUInteger n = all.count;
    char **argv = (char **)calloc(n + 1, sizeof(char *));
    for (NSUInteger i = 0; i < n; i++) {
        argv[i] = strdup([[all objectAtIndex:i] UTF8String]);
    }
    argv[n] = NULL;

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_set_persona_np(&attr, 99, POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
    posix_spawnattr_set_persona_uid_np(&attr, 0);
    posix_spawnattr_set_persona_gid_np(&attr, 0);

    posix_spawn_file_actions_t action;
    posix_spawn_file_actions_init(&action);
    int outPipe[2];
    if (pipe(outPipe) != 0) {
        posix_spawnattr_destroy(&attr);
        posix_spawn_file_actions_destroy(&action);
        for (NSUInteger i = 0; i < n; i++) free(argv[i]);
        free(argv);
        if (error) *error = @"ERR:pipe 创建失败";
        return nil;
    }
    posix_spawn_file_actions_adddup2(&action, outPipe[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&action, outPipe[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&action, outPipe[0]);

    pid_t pid = -1;
    int rc = posix_spawn(&pid, [exe fileSystemRepresentation], &action, &attr,
                         (char *const *)argv, NULL);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&action);
    for (NSUInteger i = 0; i < n; i++) free(argv[i]);
    free(argv);

    if (rc != 0) {
        close(outPipe[0]);
        close(outPipe[1]);
        if (error) {
            *error = [NSString stringWithFormat:@"ERR:提权失败 %d(%@)。这台机器上的 App 不是用 TrollStore 装的，拿不到 root。",
                      rc, errnoName(rc)];
        }
        return nil;
    }

    close(outPipe[1]);
    NSMutableData *buf = [NSMutableData data];
    char tmp[4096];
    ssize_t got;
    while ((got = read(outPipe[0], tmp, sizeof(tmp))) > 0) {
        [buf appendBytes:tmp length:got];
    }
    close(outPipe[0]);

    int status = 0;
    waitpid(pid, &status, 0);
    if (code) *code = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    return [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding] ?: @"";
}

// 执行一个 root 操作，成功返回 @"OK"，失败返回 @"ERR:..."
+ (NSString *)op:(NSArray *)args {
    int code = -1;
    NSString *err = nil;
    NSString *out = [self spawnRootArgs:args exitCode:&code error:&err];
    if (!out) return err ?: @"ERR:未知";
    NSString *trim = [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (code == 0 && [trim hasPrefix:@"OK"]) return @"OK";
    return [NSString stringWithFormat:@"ERR:%d %@", code, trim];
}

+ (BOOL)isOK:(NSString *)r {
    return [r hasPrefix:@"OK"];
}

+ (NSString *)workDir {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *dir = paths.firstObject ?: NSTemporaryDirectory();
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

+ (BOOL)isRootCapable {
    static int cached = -1;
    if (cached >= 0) return cached == 1;
    int code = -1;
    NSString *err = nil;
    NSString *out = [self spawnRootArgs:@[@"whoami"] exitCode:&code error:&err];
    BOOL ok = (out != nil && [out containsString:@"uid=0"]);
    cached = ok ? 1 : 0;
    return ok;
}

+ (NSString *)probeText {
    int code = -1;
    NSString *err = nil;
    NSString *out = [self spawnRootArgs:@[@"whoami"] exitCode:&code error:&err];
    if (!out) return err ?: @"ERR:未知";
    return [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

#pragma mark - 通用读写

+ (NSString *)pull:(NSString *)src to:(NSString *)dst {
    [[NSFileManager defaultManager] removeItemAtPath:dst error:nil];
    return [self op:@[@"pull", src, dst]];
}

+ (NSString *)push:(NSString *)dst from:(NSString *)src {
    // 原地覆盖写（与 defaults write 行为一致，不删原文件、不破坏 ACL）
    return [self op:@[@"write", src, dst]];
}

#pragma mark - ① 开启监管

+ (NSString *)step1EnableSupervision:(BOOL *)ok log:(XWLogBlock)log {
    NSMutableString *r = [NSMutableString string];

    NSString *mk = [self op:@[@"mkdir", kCPDir]];
    [r appendFormat:@"创建配置目录: %@\n", [self isOK:mk] ? @"OK" : mk];

    NSString *tmp = [[self workDir] stringByAppendingPathComponent:@"ccd_write.plist"];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    NSString *pull = [self pull:kCloudPlist to:tmp];
    [r appendFormat:@"读取原有的 CloudConfigurationDetails: %@\n", [self isOK:pull] ? @"OK" : @"不存在（将新建）"];

    NSDictionary *old = [NSDictionary dictionaryWithContentsOfFile:tmp];
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:(old ?: @{})];
    [d setObject:@YES forKey:@"IsSupervised"];

    BOOL wrote = [d writeToFile:tmp atomically:YES];
    [r appendFormat:@"写入 IsSupervised=true: %@\n", wrote ? @"OK" : @"失败"];
    if (!wrote) {
        if (ok) *ok = NO;
        return r;
    }

    NSString *push = [self push:kCloudPlist from:tmp];
    [r appendFormat:@"回写系统: %@\n", [self isOK:push] ? @"OK" : push];

    // 让 profiled 重新加载云端配置
    for (NSString *p in @[@"profiled", @"Preferences", @"cfprefsd"]) {
        NSString *k = [self op:@[@"kill", p]];
        [r appendFormat:@"刷新 %@: %@\n", p, [self isOK:k] ? @"OK" : k];
    }

    BOOL sup = [self isSupervised];
    [r appendFormat:@"复查: %@\n", sup ? @"已是监管状态 ✔" : @"未生效（建议重启手机后再试）"];
    if (ok) *ok = sup;
    if (log) log([r copy]);
    return r;
}

#pragma mark - ② 准备描述文件

+ (NSString *)step2PrepareProfile:(BOOL *)ok log:(XWLogBlock)log {
    NSMutableString *r = [NSMutableString string];
    BOOL pad = ([[UIDevice currentDevice] userInterfaceIdiom] == UIUserInterfaceIdiomPad);
    NSData *data = [OTAAssets profileDataForPad:pad];
    NSString *name = [OTAAssets profileFileNameForPad:pad];

    NSString *dir = [[self workDir] stringByAppendingPathComponent:@"profiles"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [dir stringByAppendingPathComponent:name];

    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    BOOL wrote = [data writeToFile:path atomically:YES];
    chmod([path fileSystemRepresentation], 0644);

    [r appendFormat:@"机型: %@\n", pad ? @"iPad → iPadOS 18.7.8" : @"iPhone → iOS 18.7.8"];
    [r appendFormat:@"描述文件: %@\n", name];
    [r appendFormat:@"内置数据: %lu 字节 %@\n", (unsigned long)data.length, wrote ? @"已就绪" : @"写入失败"];
    [r appendString:@"下一步：Safari 打开本机地址 → 允许 → 设置 → 已下载描述文件 → 安装"];

    if (ok) *ok = wrote;
    if (log) log([r copy]);
    return r;
}

+ (NSString *)profileFilePath {
    NSString *dir = [[self workDir] stringByAppendingPathComponent:@"profiles"];
    NSArray *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    for (NSString *n in items) {
        if ([n hasSuffix:@".mobileconfig"]) return [dir stringByAppendingPathComponent:n];
    }
    return nil;
}

#pragma mark - ③ 无感安装 MobileAsset

+ (NSString *)step3InstallAsset:(BOOL *)ok log:(XWLogBlock)log {
    NSMutableString *r = [NSMutableString string];

    // 先停掉会回写缓存的守护进程，避免写完被覆盖
    for (NSString *p in @[@"cfprefsd", @"mobileassetd", @"softwareupdated"]) {
        [self op:@[@"kill", p]];
    }

    // 1) 清掉旧的 MobileAsset 偏好
    NSString *rm1 = [self op:@[@"remove", kManagedFile]];
    NSString *rm2 = [self op:@[@"remove", kUserAsset]];
    [r appendFormat:@"清理旧 MobileAsset 偏好: 受管 %@ / 用户 %@\n",
        [self isOK:rm1] ? @"OK" : rm1, [self isOK:rm2] ? @"OK" : rm2];

    // 2) 清掉 OTA 资产缓存，强制重新拉取列表
    int cleaned = 0;
    for (NSUInteger i = 0; i < sizeof(kAssetDirs) / sizeof(kAssetDirs[0]); i++) {
        NSString *d = kAssetDirs[i];
        NSString *rc = [self op:@[@"rmtree", d]];
        if ([self isOK:rc]) {
            [self op:@[@"mkdir755", d]];
            cleaned++;
        }
    }
    [r appendFormat:@"清理 OTA 资产缓存: %d/%lu 个目录\n", cleaned,
        (unsigned long)(sizeof(kAssetDirs) / sizeof(kAssetDirs[0]))];

    // 3) 写入 com.apple.MobileAsset.plist
    //    优先用商家自己放进 Documents 的那份（用「文件」App 拖进去即可替换），
    //    没有就用内置的那份。
    NSString *userFile = [[self workDir] stringByAppendingPathComponent:@"com.apple.MobileAsset.plist"];
    NSData *asset = nil;
    BOOL custom = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:userFile]) {
        asset = [NSData dataWithContentsOfFile:userFile];
        custom = (asset.length > 0);
    }
    if (!custom) asset = [OTAAssets mobileAssetPlistData];

    // 先确认是合法的 plist 字典，别把坏文件写进系统
    id parsed = asset ? [NSPropertyListSerialization propertyListWithData:asset
                                                                  options:NSPropertyListImmutable
                                                                   format:NULL
                                                                    error:NULL] : nil;
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        [r appendFormat:@"资源校验失败：%@ 不是合法 plist 字典\n", custom ? @"Documents 里的文件" : @"内置资源"];
        if (ok) *ok = NO;
        if (log) log([r copy]);
        return r;
    }
    [r appendFormat:@"使用%@的 MobileAsset 配置（%lu 字节）\n",
        custom ? @"Documents 里" : @"内置", (unsigned long)asset.length];

    NSString *tmp = [[self workDir] stringByAppendingPathComponent:@"upload_asset.plist"];
    BOOL wrote = [asset writeToFile:tmp atomically:YES];
    [r appendFormat:@"准备临时文件: %@\n", wrote ? @"OK" : @"失败"];

    if (!wrote) {
        if (ok) *ok = NO;
        if (log) log([r copy]);
        return r;
    }

    NSString *i1 = [self op:@[@"install", tmp, kManagedFile]];      // root:wheel 0644
    NSString *i2 = [self op:@[@"installuser", tmp, kUserAsset]];    // 501:501 0600
    [r appendFormat:@"写入受管偏好 %@: %@\n", kManagedFile, [self isOK:i1] ? @"OK" : i1];
    [r appendFormat:@"写入用户偏好 %@: %@\n", kUserAsset, [self isOK:i2] ? @"OK" : i2];

    // 4) 再刷一次缓存
    for (NSString *p in @[@"cfprefsd", @"mobileassetd", @"softwareupdated", @"OTATaskingAgent", @"softwareupdateservicesd"]) {
        [self op:@[@"kill", p]];
    }

    BOOL inst = [self assetInstalled];
    [r appendFormat:@"复查: %@\n", inst ? @"MobileAsset 已就位 ✔" : @"未生效（看上面哪一步失败）"];

    if (ok) *ok = ([self isOK:i1] || [self isOK:i2]) && inst;
    if (log) log([r copy]);
    return r;
}

#pragma mark - ④ 关闭监管

+ (NSString *)step4RemoveSupervision:(BOOL *)ok log:(XWLogBlock)log {
    NSMutableString *r = [NSMutableString string];

    NSString *tmp = [[self workDir] stringByAppendingPathComponent:@"ccd_write.plist"];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    [self pull:kCloudPlist to:tmp];

    NSDictionary *old = [NSDictionary dictionaryWithContentsOfFile:tmp];
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:(old ?: @{})];
    [d setObject:@NO forKey:@"IsSupervised"];

    BOOL wrote = [d writeToFile:tmp atomically:YES];
    [r appendFormat:@"写入 IsSupervised=false: %@\n", wrote ? @"OK" : @"失败"];
    if (!wrote) {
        if (ok) *ok = NO;
        if (log) log([r copy]);
        return r;
    }

    NSString *push = [self push:kCloudPlist from:tmp];
    [r appendFormat:@"回写系统: %@\n", [self isOK:push] ? @"OK" : push];

    for (NSString *p in @[@"profiled", @"Preferences", @"cfprefsd"]) {
        NSString *k = [self op:@[@"kill", p]];
        [r appendFormat:@"刷新 %@: %@\n", p, [self isOK:k] ? @"OK" : k];
    }

    BOOL sup = [self isSupervised];
    [r appendFormat:@"复查: %@\n", sup ? @"仍显示监管（再点一次或重启后复查）" : @"已解除监管 ✔"];
    if (ok) *ok = !sup;
    if (log) log([r copy]);
    return r;
}

#pragma mark - 状态

+ (BOOL)isSupervised {
    NSString *tmp = [[self workDir] stringByAppendingPathComponent:@"ccd_read.plist"];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    [self pull:kCloudPlist to:tmp];
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:tmp];
    id v = [d objectForKey:@"IsSupervised"];
    if ([v isKindOfClass:[NSNumber class]]) return [v boolValue];
    if ([v isKindOfClass:[NSString class]]) return [(NSString *)v boolValue];
    return NO;
}

+ (NSInteger)installedProfileCount {
    int code = -1;
    NSString *err = nil;
    NSString *out = [self spawnRootArgs:@[@"ls", kCPDir] exitCode:&code error:&err];
    if (!out) return -1;
    NSInteger n = 0;
    for (NSString *line in [out componentsSeparatedByString:@"\n"]) {
        NSString *l = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (l.length == 0) continue;
        if ([l hasSuffix:@".stub"] || [l hasSuffix:@".mobileconfig"]) n++;
    }
    return n;
}

+ (BOOL)assetInstalled {
    NSString *tmp = [[self workDir] stringByAppendingPathComponent:@"ma_read.plist"];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    [self pull:kManagedFile to:tmp];
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:tmp];
    if (![d isKindOfClass:[NSDictionary class]]) return NO;
    NSString *aud = [d objectForKey:@"MobileAssetAssetAudience"];
    return aud.length > 0;
}

+ (NSString *)delayValueText {
    NSString *tmp = [[self workDir] stringByAppendingPathComponent:@"us_read.plist"];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    [self pull:kUserSettings to:tmp];
    NSDictionary *us = [NSDictionary dictionaryWithContentsOfFile:tmp];
    if ([us isKindOfClass:[NSDictionary class]]) {
        NSDictionary *rv = [us objectForKey:@"restrictedValue"];
        if ([rv isKindOfClass:[NSDictionary class]]) {
            id delay = [rv objectForKey:@"enforcedSoftwareUpdateDelay"];
            if ([delay isKindOfClass:[NSDictionary class]]) {
                id v = [(NSDictionary *)delay objectForKey:@"value"];
                if (v) return [NSString stringWithFormat:@"%@ 天", v];
            } else if (delay) {
                return [NSString stringWithFormat:@"%@", delay];
            }
        }
    }
    return @"未检测到";
}

+ (NSString *)statusSummary {
    BOOL sup = [self isSupervised];
    NSInteger cnt = [self installedProfileCount];
    BOOL asset = [self assetInstalled];
    return [NSString stringWithFormat:@"监管：%@   描述文件：%@   无感文件：%@",
            sup ? @"已开启" : @"未开启",
            cnt < 0 ? @"读取失败" : [NSString stringWithFormat:@"%ld 个", (long)cnt],
            asset ? @"已就位" : @"未安装"];
}

#pragma mark - 下载进度

+ (unsigned long long)updateDownloadedBytes {
    int code = -1;
    NSString *err = nil;
    NSString *out = [self spawnRootArgs:@[@"updateinfo", kProgressDirs[0], kProgressDirs[1]]
                               exitCode:&code error:&err];
    if (!out) return 0;
    NSRange r = [out rangeOfString:@"total="];
    if (r.location == NSNotFound) return 0;
    NSString *tail = [out substringFromIndex:r.location + 6];
    NSString *num = [[tail componentsSeparatedByCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]] firstObject];
    return strtoull([num UTF8String], NULL, 10);
}

+ (NSString *)updateProgressText {
    unsigned long long b = [self updateDownloadedBytes];
    if (b == 0) return @"还没有下载数据（去 设置→通用→软件更新 点下载）";
    if (b < 1024ULL * 1024ULL) return [NSString stringWithFormat:@"已下载 %llu KB", b / 1024ULL];
    if (b < 1024ULL * 1024ULL * 1024ULL) {
        return [NSString stringWithFormat:@"已下载 %.0f MB", (double)b / (1024.0 * 1024.0)];
    }
    return [NSString stringWithFormat:@"已下载 %.2f GB", (double)b / (1024.0 * 1024.0 * 1024.0)];
}

#pragma mark - 收尾 / 还原

+ (NSString *)cleanupAfterUpdate:(BOOL *)ok log:(XWLogBlock)log {
    NSMutableString *r = [NSMutableString string];
    NSString *a = [self op:@[@"remove", kManagedFile]];
    NSString *b = [self op:@[@"remove", kUserAsset]];
    [r appendFormat:@"删除受管 com.apple.MobileAsset.plist: %@\n", [self isOK:a] ? @"OK" : a];
    [r appendFormat:@"删除用户 com.apple.MobileAsset.plist: %@\n", [self isOK:b] ? @"OK" : b];
    for (NSString *p in @[@"cfprefsd", @"mobileassetd", @"softwareupdated"]) {
        [self op:@[@"kill", p]];
    }
    [r appendString:@"\n描述文件请自己到 设置→通用→VPN与设备管理 里删除（删掉后「软件更新」恢复正常）"];
    if (ok) *ok = YES;
    if (log) log([r copy]);
    return r;
}

+ (NSString *)resetAll:(BOOL *)ok log:(XWLogBlock)log {
    NSMutableString *r = [NSMutableString string];
    BOOL o1 = NO, o2 = NO;

    [r appendString:@"—— 关闭监管 ——\n"];
    [r appendString:[self step4RemoveSupervision:&o1 log:nil]];
    [r appendString:@"\n—— 清理无感文件 ——\n"];
    [r appendString:[self cleanupAfterUpdate:&o2 log:nil]];

    // 延迟值归零（如果之前被直接写进 UserSettings）
    NSString *tmp = [[self workDir] stringByAppendingPathComponent:@"us_write.plist"];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    [self pull:kUserSettings to:tmp];
    NSDictionary *us = [NSDictionary dictionaryWithContentsOfFile:tmp];
    if ([us isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *m = [NSMutableDictionary dictionaryWithDictionary:us];
        NSDictionary *rv = [m objectForKey:@"restrictedValue"];
        if ([rv isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *mrv = [NSMutableDictionary dictionaryWithDictionary:rv];
            [mrv removeObjectForKey:@"enforcedSoftwareUpdateDelay"];
            [m setObject:mrv forKey:@"restrictedValue"];
            if ([m writeToFile:tmp atomically:YES]) {
                [self push:kUserSettings from:tmp];
                [r appendString:@"\n延迟值已清除"];
            }
        }
    }

    if (ok) *ok = o1 && o2;
    if (log) log([r copy]);
    return r;
}

#pragma mark - root helper 模式（uid 0 下执行）

+ (int)runRootHelperMain:(NSArray *)argv {
    if (argv.count < 3) return 2;
    NSString *op = [argv objectAtIndex:2];
    NSFileManager *fm = [NSFileManager defaultManager];

    if ([op isEqualToString:@"whoami"]) {
        printf("uid=%d gid=%d\n", getuid(), getgid());
        return 0;
    }

    if ([op isEqualToString:@"pull"] && argv.count >= 5) {
        NSString *src = [argv objectAtIndex:3];
        NSString *dst = [argv objectAtIndex:4];
        [fm removeItemAtPath:dst error:nil];
        if (![fm copyItemAtPath:src toPath:dst error:nil]) {
            printf("copy %s -> %s 失败(%s)\n", [src UTF8String], [dst UTF8String], strerror(errno));
            return 3;
        }
        chmod([dst fileSystemRepresentation], 0666);
        printf("OK\n");
        return 0;
    }

    if ([op isEqualToString:@"write"] && argv.count >= 5) {
        // 原地覆盖写：读 src 的内容，原子写回 dst，再修正属主权限
        NSString *src = [argv objectAtIndex:3];
        NSString *dst = [argv objectAtIndex:4];
        NSData *data = [NSData dataWithContentsOfFile:src];
        if (!data) {
            printf("read %s 失败(%s)\n", [src UTF8String], strerror(errno));
            return 5;
        }
        if (![data writeToFile:dst atomically:YES]) {
            printf("write %s 失败(%s)\n", [dst UTF8String], strerror(errno));
            return 5;
        }
        chown([dst fileSystemRepresentation], 0, 0);
        chmod([dst fileSystemRepresentation], 0644);
        printf("OK\n");
        return 0;
    }

    if ([op isEqualToString:@"install"] && argv.count >= 5) {
        // 建父目录 + 拷文件 + root:wheel 0644
        NSString *src = [argv objectAtIndex:3];
        NSString *dst = [argv objectAtIndex:4];
        NSString *parent = [dst stringByDeletingLastPathComponent];
        if (!ensureDir([parent fileSystemRepresentation], 0755)) {
            printf("mkdir %s 失败(%s)\n", [parent UTF8String], strerror(errno));
            return 4;
        }
        chown([parent fileSystemRepresentation], 0, 0);
        chmod([parent fileSystemRepresentation], 0755);
        [fm removeItemAtPath:dst error:nil];
        if (![fm copyItemAtPath:src toPath:dst error:nil]) {
            printf("copy %s -> %s 失败(%s)\n", [src UTF8String], [dst UTF8String], strerror(errno));
            return 5;
        }
        chown([dst fileSystemRepresentation], 0, 0);
        chmod([dst fileSystemRepresentation], 0644);
        printf("OK\n");
        return 0;
    }

    if ([op isEqualToString:@"installuser"] && argv.count >= 5) {
        // 建父目录 + 拷文件 + mobile(501):mobile 0600
        NSString *src = [argv objectAtIndex:3];
        NSString *dst = [argv objectAtIndex:4];
        NSString *parent = [dst stringByDeletingLastPathComponent];
        if (!ensureDir([parent fileSystemRepresentation], 0755)) {
            printf("mkdir %s 失败(%s)\n", [parent UTF8String], strerror(errno));
            return 4;
        }
        [fm removeItemAtPath:dst error:nil];
        if (![fm copyItemAtPath:src toPath:dst error:nil]) {
            printf("copy %s -> %s 失败(%s)\n", [src UTF8String], [dst UTF8String], strerror(errno));
            return 5;
        }
        chown([dst fileSystemRepresentation], 501, 501);
        chmod([dst fileSystemRepresentation], 0600);
        printf("OK\n");
        return 0;
    }

    if ([op isEqualToString:@"mkdir"] && argv.count >= 4) {
        NSString *p = [argv objectAtIndex:3];
        if (!ensureDir([p fileSystemRepresentation], 0755)) {
            printf("mkdir %s 失败(%s)\n", [p UTF8String], strerror(errno));
            return 4;
        }
        printf("OK\n");
        return 0;
    }

    if ([op isEqualToString:@"mkdir755"] && argv.count >= 4) {
        NSString *p = [argv objectAtIndex:3];
        NSString *parent = [p stringByDeletingLastPathComponent];
        ensureDir([parent fileSystemRepresentation], 0755);
        chown([parent fileSystemRepresentation], 0, 0);
        mkdir([p fileSystemRepresentation], 0755);
        chown([p fileSystemRepresentation], 0, 0);
        chmod([p fileSystemRepresentation], 0755);
        struct stat st;
        if (stat([p fileSystemRepresentation], &st) == 0 && S_ISDIR(st.st_mode)) {
            printf("OK\n");
            return 0;
        }
        printf("mkdir755 %s 失败(%s)\n", [p UTF8String], strerror(errno));
        return 4;
    }

    if ([op isEqualToString:@"remove"] && argv.count >= 4) {
        NSString *p = [argv objectAtIndex:3];
        rmTree([p fileSystemRepresentation]);
        printf("OK\n");
        return 0;
    }

    if ([op isEqualToString:@"rmtree"] && argv.count >= 4) {
        NSString *p = [argv objectAtIndex:3];
        rmTree([p fileSystemRepresentation]);
        printf("OK\n");
        return 0;
    }

    if ([op isEqualToString:@"kill"] && argv.count >= 4) {
        NSString *name = [argv objectAtIndex:3];
        int killed = killProcessesNamed([name UTF8String]);
        printf("OK killed=%d\n", killed);
        return 0;
    }

    if ([op isEqualToString:@"ls"] && argv.count >= 4) {
        NSString *p = [argv objectAtIndex:3];
        DIR *d = opendir([p fileSystemRepresentation]);
        if (!d) {
            printf("opendir %s 失败(%s)\n", [p UTF8String], strerror(errno));
            return 7;
        }
        struct dirent *e;
        while ((e = readdir(d)) != NULL) {
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            printf("%s\n", e->d_name);
        }
        closedir(d);
        return 0;
    }

    if ([op isEqualToString:@"updateinfo"]) {
        unsigned long long total = 0;
        int files = 0;
        time_t newest = 0;
        for (NSUInteger i = 3; i < argv.count; i++) {
            total += dirStat([[argv objectAtIndex:i] fileSystemRepresentation], &files, &newest);
        }
        printf("XWINFO total=%llu files=%d newest=%ld\n", total, files, (long)newest);
        return 0;
    }

    printf("未知操作 %s\n", [op UTF8String]);
    return 6;
}

@end
