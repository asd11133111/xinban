#import <UIKit/UIKit.h>
#import <string.h>
#import "OTAAppDelegate.h"
#import "OTARootHelper.h"

int main(int argc, char * argv[]) {
    @autoreleasepool {
        // root helper 模式：本进程被 persona override 以 uid 0 重新拉起，
        // 只负责执行一次文件操作然后退出，不进入 UI。
        // （iOS 系统里没有 /bin/sh，无法用 shell 提权，只能走二进制方式）
        //
        // 传入数组的布局必须与 spawnSelfAsRoot 一致：
        //   [0] = 自身可执行路径
        //   [1] = "--root-helper"
        //   [2] = 操作名
        //   [3...] = 操作参数
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--root-helper") == 0) {
                NSMutableArray *args = [NSMutableArray array];
                [args addObject:[NSString stringWithUTF8String:argv[0]]];
                [args addObject:@"--root-helper"];
                for (int j = i + 1; j < argc; j++) {
                    [args addObject:[NSString stringWithUTF8String:argv[j]]];
                }
                return [OTARootHelper runRootHelperMain:args];
            }
        }
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([OTAAppDelegate class]));
    }
}
