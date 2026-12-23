// Run with Tests/Integration/test-package-progress.sh. Exercises callbacks during a synchronous XPC request.
#import "../../../bru-cli/src/packages.m"
#include <stdatomic.h>
#include <assert.h>
static atomic_int notices;
static dispatch_semaphore_t delivered;
@protocol ProgressProbe
- (void)run:(BOOL)prompt reply:(void (^)(BOOL))reply;
@end
@interface ProbeProgress : ApprovalProgress
@end
@implementation ProbeProgress
- (void)installationProgress:(NSString *)message {
    assert([message isEqualToString:@"Downloading node…"]);
    [super installationProgress:message];
    dispatch_semaphore_signal(delivered);
}
- (void)humanApprovalRequired {
    [super humanApprovalRequired];
    atomic_fetch_add(&notices, 1);
    dispatch_semaphore_signal(delivered);
}
@end
@interface ProbeServer : NSObject <ProgressProbe>
@property NSXPCConnection *connection;
@end
@implementation ProbeServer
- (void)run:(BOOL)prompt reply:(void (^)(BOOL))reply {
    if (!prompt) { reply(YES); return; }
    [(id<PackageProgress>)self.connection.remoteObjectProxy humanApprovalRequired];
    BOOL approved = dispatch_semaphore_wait(delivered, dispatch_time(DISPATCH_TIME_NOW, 3*NSEC_PER_SEC)) == 0;
    [(id<PackageProgress>)self.connection.remoteObjectProxy installationProgress:@"Downloading node…"];
    reply(approved && dispatch_semaphore_wait(delivered, dispatch_time(DISPATCH_TIME_NOW, 3*NSEC_PER_SEC)) == 0);
}
@end
@interface ProbeListener : NSObject <NSXPCListenerDelegate>
@end
@implementation ProbeListener
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    (void)listener;
    ProbeServer *server = [ProbeServer new]; server.connection = connection;
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ProgressProbe)];
    connection.exportedObject = server;
    connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(PackageProgress)];
    [connection resume]; return YES;
}
@end
int main(void) { @autoreleasepool {
    delivered = dispatch_semaphore_create(0);
    NSXPCListener *listener = NSXPCListener.anonymousListener;
    ProbeListener *delegate = [ProbeListener new]; listener.delegate = delegate; [listener resume];
    NSXPCConnection *client = [[NSXPCConnection alloc] initWithListenerEndpoint:listener.endpoint];
    client.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ProgressProbe)];
    client.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(PackageProgress)];
    client.exportedObject = [ProbeProgress new]; [client resume];
    id<ProgressProbe> peer = [client synchronousRemoteObjectProxyWithErrorHandler:^(NSError *error) { NSLog(@"%@", error); abort(); }];
    __block BOOL success = NO;
    [peer run:NO reply:^(BOOL ok) { success = ok; }]; assert(success && atomic_load(&notices) == 0);
    [peer run:YES reply:^(BOOL ok) { success = ok; }]; assert(success && atomic_load(&notices) == 1);
    [peer run:NO reply:^(BOOL ok) { success = ok; }]; assert(success && atomic_load(&notices) == 1);
    [client invalidate]; [listener invalidate];
    return 0;
} }
