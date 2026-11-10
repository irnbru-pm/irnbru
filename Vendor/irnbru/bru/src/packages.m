#import <Foundation/Foundation.h>
#include <stdlib.h>
#include <string.h>

@protocol PackageService
- (void)packageInstallationState:(NSString *)package reply:(void (^)(NSData *, NSString *))reply;
- (void)installPackage:(NSString *)package candidate:(NSString *)candidate reply:(void (^)(NSString *, NSString *))reply;
@end

// A transport adapter only. The helper owns review, catalog validation and publication.
char *bru_package_request(const char *operation, const char *name) {
    @autoreleasepool {
        NSXPCConnection *connection = [[NSXPCConnection alloc] initWithMachServiceName:@"com.automicvault.av5.packages" options:0];
        [connection setCodeSigningRequirement:@"anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"com.automicvault.av5.helper\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"];
        connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(PackageService)];
        [connection resume];
        __block NSString *failure;
        __block NSDictionary *state;
        id<PackageService> peer = [connection synchronousRemoteObjectProxyWithErrorHandler:^(NSError *error) {
            (void)error;
            failure = @"Package service unavailable. Open the current IrnBru app.";
        }];
        NSString *package = [NSString stringWithUTF8String:name];
        [peer packageInstallationState:package reply:^(NSData *data, NSString *error) {
            if (error) { failure = error; return; }
            if (!data || data.length > 8192) { failure = @"Invalid package response."; return; }
            id decoded = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (![decoded isKindOfClass:NSDictionary.class]) { failure = @"Invalid package state."; return; }
            state = decoded;
        }];
        __block NSDictionary *result = state;
        if (!failure && strcmp(operation, "install") == 0) {
            id candidate = state[@"candidate"];
            id digest = [candidate isKindOfClass:NSDictionary.class] ? candidate[@"digest"] : nil;
            if (![digest isKindOfClass:NSString.class] || [digest length] != 64) {
                failure = @"Invalid package candidate.";
            } else {
                [peer installPackage:package candidate:digest reply:^(NSString *message, NSString *error) {
                    if (error || !message) { failure = error ?: @"Installation failed."; return; }
                    result = @{@"result": message};
                }];
            }
        }
        [connection invalidate];
        NSDictionary *response = failure ? @{@"error": failure} : result;
        NSData *json = response ? [NSJSONSerialization dataWithJSONObject:response options:0 error:nil] : nil;
        NSString *text = json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : @"{\"error\":\"Missing package reply\"}";
        return strdup(text.UTF8String);
    }
}
