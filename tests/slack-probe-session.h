#import <Foundation/Foundation.h>

// The session double only accepts the three read-only checks and a transient WebSocket.
@interface SlackProbeTask : NSObject
@property(copy) void (^onResume)(void);
@end
@implementation SlackProbeTask
- (void)resume { if (self.onResume) self.onResume(); }
@end

@interface SlackProbeSocket : SlackProbeTask
@property(copy) NSString *frame;
@property BOOL closed;
@end
@implementation SlackProbeSocket
- (void)receiveMessageWithCompletionHandler:(void (^)(NSURLSessionWebSocketMessage *, NSError *))handler {
    handler([[NSURLSessionWebSocketMessage alloc] initWithString:self.frame], nil);
}
- (void)cancelWithCloseCode:(NSURLSessionWebSocketCloseCode)code reason:(NSData *)reason { self.closed = YES; }
@end

@interface SlackProbeSession : NSObject
@property(copy) NSString *failure;
@property(nonatomic) NSInteger requests;
@property(nonatomic) SlackProbeSocket *socket;
@end
@implementation SlackProbeSession
- (void)invalidateAndCancel {}
- (id)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))handler {
    ++self.requests;
    NSString *method = request.URL.lastPathComponent;
    NSDictionary *reply = nil;
    if ([method isEqual:@"auth.test"]) reply = @{@"ok": @YES, @"bot_id": @"B1", @"team_id": @"T1", @"user_id": @"U1"};
    if ([method isEqual:@"conversations.history"]) {
        NSCAssert([request.HTTPMethod isEqual:@"GET"] && [request.URL.query containsString:@"channel=C123"], @"channel read probe");
        reply = @{@"ok": @YES};
    }
    if ([method isEqual:@"apps.connections.open"]) reply = @{@"ok": @YES, @"url": @"wss://example.invalid/probe"};
    NSCAssert(reply, @"unexpected request");
    if ([method isEqual:self.failure]) reply = @{@"ok": @NO, @"error": @"invalid_auth"};
    SlackProbeTask *task = [SlackProbeTask new];
    task.onResume = ^{
        NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:nil];
        handler([NSJSONSerialization dataWithJSONObject:reply options:0 error:nil], response, nil);
    };
    return task;
}
- (id)webSocketTaskWithURL:(NSURL *)url {
    self.socket = [SlackProbeSocket new];
    self.socket.frame = [self.failure isEqual:@"socket"] ? @"{}" : @"{\"type\":\"hello\"}";
    return self.socket;
}
@end
