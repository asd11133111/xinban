#import "OTAHTTPServer.h"
#import "OTARootHelper.h"
#import "OTALicense.h"
#import "OTAAssets.h"
#import <UIKit/UIKit.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <ifaddrs.h>
#import <unistd.h>
#import <string.h>
#import <stdint.h>

@interface OTAHTTPServer ()
@property (nonatomic, assign) int listenFD;
@property (nonatomic, assign) uint16_t port;
@end

@implementation OTAHTTPServer

- (NSString *)localIP {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) return @"127.0.0.1";
    NSString *result = nil;
    for (struct ifaddrs *ifa = interfaces; ifa; ifa = ifa->ifa_next) {
        if (ifa->ifa_addr && ifa->ifa_addr->sa_family == AF_INET &&
            strcmp(ifa->ifa_name, "en0") == 0) {
            struct sockaddr_in *addr = (struct sockaddr_in *)ifa->ifa_addr;
            result = [NSString stringWithUTF8String:inet_ntoa(addr->sin_addr)];
            break;
        }
    }
    freeifaddrs(interfaces);
    return result ?: @"127.0.0.1";
}

- (BOOL)startOnPort:(uint16_t)port error:(NSError **)error {
    self.port = port;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:@"小旺数码" code:1
                                            userInfo:@{NSLocalizedDescriptionKey:@"socket 创建失败"}];
        return NO;
    }
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = INADDR_ANY;

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        if (error) *error = [NSError errorWithDomain:@"小旺数码" code:2
                                            userInfo:@{NSLocalizedDescriptionKey:
                                                [NSString stringWithFormat:@"端口 %d 被占用", port]}];
        close(fd);
        return NO;
    }
    if (listen(fd, 8) < 0) {
        if (error) *error = [NSError errorWithDomain:@"小旺数码" code:3
                                            userInfo:@{NSLocalizedDescriptionKey:@"listen 失败"}];
        close(fd);
        return NO;
    }
    self.listenFD = fd;

    dispatch_queue_t q = dispatch_queue_create("com.xiaowang.ota.http", DISPATCH_QUEUE_CONCURRENT);
    dispatch_async(q, ^{
        while (1) {
            struct sockaddr_in clientAddr;
            socklen_t len = sizeof(clientAddr);
            int cfd = accept(self.listenFD, (struct sockaddr *)&clientAddr, &len);
            if (cfd < 0) break;
            dispatch_async(q, ^{
                [self handleClient:cfd];
            });
        }
    });
    return YES;
}

- (uint16_t)boundPort { return self.port; }

#pragma mark - 极简 HTTP

- (void)handleClient:(int)fd {
    @autoreleasepool {
        NSMutableData *buf = [NSMutableData data];
        char tmp[8192];
        NSString *header = nil;
        NSUInteger contentLength = 0;
        NSUInteger headerEnd = NSNotFound;
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:15];

        while ([deadline timeIntervalSinceNow] > 0) {
            NSString *s = [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding];
            NSRange r = [s rangeOfString:@"\r\n\r\n"];
            if (r.location != NSNotFound) {
                header = [s substringToIndex:r.location];
                headerEnd = r.location + 4;
                for (NSString *line in [header componentsSeparatedByString:@"\r\n"]) {
                    if ([[line lowercaseString] hasPrefix:@"content-length:"]) {
                        contentLength = [[[line componentsSeparatedByString:@":"] lastObject] integerValue];
                    }
                }
                break;
            }
            ssize_t n = read(fd, tmp, sizeof(tmp));
            if (n <= 0) break;
            [buf appendBytes:tmp length:n];
        }
        if (!header || headerEnd == NSNotFound) { close(fd); return; }

        NSString *method = @"", *path = @"/";
        NSArray *lines = [header componentsSeparatedByString:@"\r\n"];
        if (lines.count) {
            NSArray *parts = [lines[0] componentsSeparatedByString:@" "];
            if (parts.count > 1) { method = parts[0]; path = parts[1]; }
        }
        // 去掉查询串
        NSRange qm = [path rangeOfString:@"?"];
        if (qm.location != NSNotFound) path = [path substringToIndex:qm.location];

        while (buf.length < headerEnd + contentLength) {
            ssize_t n = read(fd, tmp, sizeof(tmp));
            if (n <= 0) break;
            [buf appendBytes:tmp length:n];
        }

        NSString *ctype = @"text/plain; charset=utf-8";
        NSData *body = nil;
        NSString *text = nil;
        BOOL isPost = [method isEqualToString:@"POST"];

        BOOL isWrite = isPost && ([path isEqualToString:@"/apply"] || [path isEqualToString:@"/revert"] ||
                                  [path isEqualToString:@"/step1"] || [path isEqualToString:@"/step2"] ||
                                  [path isEqualToString:@"/step3"] || [path isEqualToString:@"/step4"]);

        if ((isWrite || [path isEqualToString:@"/profile.mobileconfig"]) && ![OTALicense isActivated]) {
            text = @"未激活：请在手机「小旺数码」App 里输入激活码后再操作。\n"
                    "获取激活码请联系 库克远房老表 · 微信号 13319551049";
        } else if ([path isEqualToString:@"/license"]) {
            text = [NSString stringWithFormat:@"品牌: 小旺数码\n机器码: %@\n激活状态: %@\n联系方式: %@",
                    [OTALicense machineCode],
                    [OTALicense isActivated] ? @"已激活" : @"未激活",
                    [OTALicense contactText]];
        } else if ([path isEqualToString:@"/status"]) {
            text = [OTARootHelper statusSummary];
        } else if ([path isEqualToString:@"/step1"] && isPost) {
            BOOL ok = NO;
            text = [OTARootHelper step1EnableSupervision:&ok log:nil];
            if (self.onLog) self.onLog(@"电脑端：已执行 ① 开启监管");
        } else if ([path isEqualToString:@"/step2"] && isPost) {
            BOOL ok = NO;
            text = [OTARootHelper step2PrepareProfile:&ok log:nil];
            if (self.onLog) self.onLog(@"电脑端：已准备 ② 描述文件");
        } else if ([path isEqualToString:@"/step3"] && isPost) {
            BOOL ok = NO;
            text = [OTARootHelper step3InstallAsset:&ok log:nil];
            if (self.onLog) self.onLog(@"电脑端：已执行 ③ 无感安装");
        } else if ([path isEqualToString:@"/step4"] && isPost) {
            BOOL ok = NO;
            text = [OTARootHelper step4RemoveSupervision:&ok log:nil];
            if (self.onLog) self.onLog(@"电脑端：已执行 ④ 关闭监管");
        } else if ([path isEqualToString:@"/apply"] && isPost) {
            BOOL ok = NO;
            NSMutableString *m = [NSMutableString string];
            [m appendString:[OTARootHelper step1EnableSupervision:&ok log:nil]];
            [m appendString:@"\n----\n"];
            [m appendString:[OTARootHelper step2PrepareProfile:&ok log:nil]];
            [m appendString:@"\n----\n"];
            [m appendString:[OTARootHelper step3InstallAsset:&ok log:nil]];
            text = m;
            if (self.onLog) self.onLog(@"电脑端：已执行 1-3 步");
        } else if ([path isEqualToString:@"/revert"] && isPost) {
            BOOL ok = NO;
            text = [OTARootHelper resetAll:&ok log:nil];
            if (self.onLog) self.onLog(@"电脑端：已全部还原");
        } else if ([path isEqualToString:@"/profile.mobileconfig"]) {
            BOOL pad = ([[UIDevice currentDevice] userInterfaceIdiom] == UIUserInterfaceIdiomPad);
            body = [OTAAssets profileDataForPad:pad];
            ctype = @"application/x-apple-aspen-config";
        } else {
            text = [NSString stringWithFormat:
                    @"小旺数码 OTA 助手运行中 · %@\n"
                    @"GET  /status  /license  /profile.mobileconfig\n"
                    @"POST /step1  /step2  /step3  /step4  /apply  /revert\n"
                    @"库克远房老表 · 微信号 13319551049",
                    [OTALicense isActivated] ? @"已激活" : @"未激活"];
        }

        if (!body) {
            body = [(text ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
        }

        NSMutableData *resp = [NSMutableData data];
        NSString *head = [NSString stringWithFormat:
            @"HTTP/1.1 200 OK\r\nContent-Type: %@\r\nContent-Length: %lu\r\n"
            @"Cache-Control: no-store\r\nConnection: close\r\n\r\n",
            ctype, (unsigned long)body.length];
        [resp appendData:[head dataUsingEncoding:NSUTF8StringEncoding]];
        [resp appendData:body];
        write(fd, resp.bytes, resp.length);
        close(fd);
    }
}

@end
