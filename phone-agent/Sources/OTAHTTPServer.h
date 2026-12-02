#import <Foundation/Foundation.h>

@interface OTAHTTPServer : NSObject

@property (nonatomic, copy) void (^onLog)(NSString *line);

- (BOOL)startOnPort:(uint16_t)port error:(NSError **)error;
- (uint16_t)boundPort;
- (NSString *)localIP;

@end
