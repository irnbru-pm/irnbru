#import <Foundation/Foundation.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

// Shared with AppPreferences.preferCargoBinstall in the main app.
bool bru_prefer_cargo_binstall(void) {
    Boolean present = false;
    Boolean enabled = CFPreferencesGetAppBooleanValue(CFSTR("preferCargoBinstall"), CFSTR("dev.mxcl.irnbru"), &present);
    return !present || enabled;
}

@protocol PackageProgress
- (void)installationProgress:(NSString *)message;
- (void)preparationStarted;
- (void)humanApprovalRequired;
@end

@interface ApprovalProgress : NSObject <PackageProgress>
@end
@implementation ApprovalProgress
- (void)installationProgress:(NSString *)message {
    fprintf(stderr, "irnbru: %s\n", message.UTF8String);
    fflush(stderr);
}
- (void)preparationStarted {
    fputs("irnbru: Downloading and preparing approved packages…\n", stderr);
    fflush(stderr);
}
- (void)humanApprovalRequired {
    fputs("irnbru: human approval requested, waiting for response…\n", stderr);
    fflush(stderr);
}
@end

@protocol PackageService
- (void)planPackages:(NSData *)arguments reply:(void (^)(NSData *, NSString *))reply;
- (void)upgradeManagedPackage:(NSString *)tool allowRunning:(BOOL)allowRunning reply:(void (^)(NSString *, NSString *))reply;
- (void)uninstallPackages:(NSString *)names reply:(void (^)(NSString *, NSString *))reply;
- (void)cleanupPackages:(NSString *)names reply:(void (^)(NSString *, NSString *))reply;
- (void)formulaServicesWithReply:(void (^)(NSData *, NSString *))reply;
- (void)changeFormulaService:(NSString *)name action:(NSString *)action reply:(void (^)(NSString *, NSString *))reply;
- (void)upgradeBatch:(NSData *)request allowRunning:(BOOL)allowRunning reply:(void (^)(NSString *, NSString *))reply;
- (void)upgradeBottle:(NSString *)name allowRunning:(BOOL)allowRunning reply:(void (^)(NSString *, NSString *))reply;
- (void)installBottle:(NSString *)name reply:(void (^)(NSString *, NSString *))reply;
@end

// A transport adapter only. The helper owns review, catalog validation and publication.
char *bru_package_request(const char *operation, const char *name) {
    @autoreleasepool {
        NSXPCConnection *connection = [[NSXPCConnection alloc] initWithMachServiceName:@"dev.mxcl.irnbru.packages" options:0];
        [connection setCodeSigningRequirement:@"anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.helper\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"];
        connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(PackageService)];
        connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(PackageProgress)];
        connection.exportedObject = [ApprovalProgress new];
        [connection resume];
        __block NSString *failure;
        __block NSDictionary *state;
        BOOL changingService = strncmp(operation, "service-", 8) == 0;
        id<PackageService> peer = [connection synchronousRemoteObjectProxyWithErrorHandler:^(NSError *error) {
            (void)error;
            failure = changingService
                ? @"Lost contact with the IrnBru helper. Open IrnBru and check Services before retrying. The change may have completed."
                : @"Package service unavailable. Open the current IrnBru app.";
        }];
        NSString *package = [NSString stringWithUTF8String:name];
        if (strcmp(operation, "plan") == 0) {
            [peer planPackages:[package dataUsingEncoding:NSUTF8StringEncoding] reply:^(NSData *data, NSString *error) {
                if (error || !data || data.length > 2 * 1024 * 1024) { failure = error ?: @"Invalid package plan."; return; }
                id decoded = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if (![decoded isKindOfClass:NSDictionary.class]) { failure = @"Invalid package plan."; return; }
                state = decoded;
            }];
        } else if (strcmp(operation, "managed-upgrade") == 0 || strcmp(operation, "managed-upgrade-running") == 0) {
            [peer upgradeManagedPackage:package allowRunning:strcmp(operation, "managed-upgrade-running") == 0 reply:^(NSString *message, NSString *error) {
                if (error || !message) { failure = error ?: @"Upgrade failed."; return; }
                state = @{@"result": message};
            }];
        } else if (strcmp(operation, "services") == 0) {
            [peer formulaServicesWithReply:^(NSData *data, NSString *error) {
                id rows = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                if (error || ![rows isKindOfClass:NSArray.class]) { failure = error ?: @"Invalid services inventory."; return; }
                state = @{@"services": rows};
            }];
        } else if (changingService) {
            [peer changeFormulaService:package action:[NSString stringWithUTF8String:operation + 8] reply:^(NSString *message, NSString *error) {
                if (!message || error) { failure = error ?: @"Service request failed."; return; }
                state = @{@"result": message};
            }];
        } else if (strcmp(operation, "cleanup") == 0) {
            [peer cleanupPackages:package reply:^(NSString *message, NSString *error) {
                if (error || !message) { failure = error ?: @"Cleanup failed."; return; }
                state = @{@"result": message};
            }];
        } else if (strcmp(operation, "uninstall") == 0) {
            [peer uninstallPackages:package reply:^(NSString *message, NSString *error) {
                if (error || !message) { failure = error ?: @"Uninstall failed."; return; }
                state = @{@"result": message};
            }];
        } else if (strcmp(operation, "batch-upgrade") == 0 || strcmp(operation, "batch-upgrade-running") == 0) {
            [peer upgradeBatch:[package dataUsingEncoding:NSUTF8StringEncoding] allowRunning:strcmp(operation, "batch-upgrade-running") == 0 reply:^(NSString *message, NSString *error) {
                if (error || !message) { failure = error ?: @"Upgrade failed."; return; }
                state = @{@"result": message};
            }];
        } else if (strcmp(operation, "bottle-upgrade") == 0 || strcmp(operation, "bottle-upgrade-running") == 0) {
            [peer upgradeBottle:package allowRunning:strcmp(operation, "bottle-upgrade-running") == 0 reply:^(NSString *message, NSString *error) {
                failure = error;
                if (error || !message) { failure = error ?: @"Upgrade failed."; return; }
                state = @{@"result": message};
            }];
        } else if (strcmp(operation, "bottle-install") == 0) {
            [peer installBottle:package reply:^(NSString *message, NSString *error) {
                if (error || !message) { failure = error ?: @"Installation failed."; return; }
                state = @{@"result": message};
            }];
        } else { failure = @"Unknown package operation."; }
        [connection invalidate];
        NSDictionary *response = failure ? @{@"error": failure} : state;
        NSData *json = response ? [NSJSONSerialization dataWithJSONObject:response options:0 error:nil] : nil;
        NSString *text = json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : @"{\"error\":\"Missing package reply\"}";
        return strdup(text.UTF8String);
    }
}
