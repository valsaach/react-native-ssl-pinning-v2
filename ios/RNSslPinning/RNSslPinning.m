//
//  Created by Max Toyberman on 13/10/16.

#import "RNSslPinning.h"
#import "RNSslPinning-Swift.h"

static void (^_requestObserver)(NSURLRequest *) = nil;
static void (^_responseObserver)(NSURLRequest *, NSHTTPURLResponse *, NSData *, NSTimeInterval) = nil;

@interface RNSslPinning()

@property (nonatomic, strong) NSURLSessionConfiguration *sessionConfig;

@end

@implementation RNSslPinning
RCT_EXPORT_MODULE();

+ (void)setRequestObserver:(void (^)(NSURLRequest *))observer {
#if DEBUG
  _requestObserver = [observer copy];
#endif
}

+ (void)setResponseObserver:(void (^)(NSURLRequest *, NSHTTPURLResponse *, NSData *, NSTimeInterval))observer {
#if DEBUG
  _responseObserver = [observer copy];
#endif
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        self.sessionConfig = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        self.sessionConfig.HTTPCookieStorage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    }
    return self;
}

RCT_EXPORT_METHOD(getCookies: (NSURL *)url resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject){
    
    NSHTTPCookie *cookie;
    NSHTTPCookieStorage* cookieJar  =  NSHTTPCookieStorage.sharedHTTPCookieStorage;
    
    NSMutableDictionary* dictionary = @{}.mutableCopy;
    
    for (cookie in [cookieJar cookiesForURL:url]) {
        [dictionary setObject:cookie.value forKey:cookie.name];
    }
    
    if ([dictionary count] > 0){
        resolve(dictionary);
    }
    else{
        NSError *error = nil;
        reject(@"no_cookies", @"There were no cookies", error);
    }
}



RCT_EXPORT_METHOD(removeCookieByName: (NSString *)cookieName
                  resolver:(RCTPromiseResolveBlock)resolve
                  rejecter:(RCTPromiseRejectBlock)reject) {
    
    NSHTTPCookieStorage *cookieStorage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    for (NSHTTPCookie *cookie in cookieStorage.cookies) {
        // [cookieStorage deleteCookie:each];
        NSString * name = cookie.name;
        
        if([cookieName isEqualToString:name]) {
            [cookieStorage deleteCookie:cookie];
        }
    }
    
    resolve(nil);
    
}


-(void)performRequest:(NSDictionary *)obj request:(NSMutableURLRequest*) request pkPinning:(BOOL)pkPinning disableAllSecurity:(BOOL)disableAllSecurity callback:(RCTResponseSenderBlock) callback  {
#if DEBUG
    if (_requestObserver) {
        _requestObserver(request);
    }
#endif

    NSURLRequest *capturedRequest = [request copy]; // 🧠 Save the original request - for interceptors purposes
    NSTimeInterval startTime = [[NSDate date] timeIntervalSince1970] * 1000.0;

    [RNSslPinningNetworking performRequest:request pkPinning:pkPinning disableAllSecurity:disableAllSecurity completion:^(NSHTTPURLResponse * _Nullable httpResp, NSData * _Nullable responseObject, NSError * _Nullable error) {
        NSString *bodyString = responseObject ? [[NSString alloc] initWithData:responseObject encoding:NSUTF8StringEncoding] : nil;
        NSInteger statusCode = httpResp.statusCode;

        // Don't create a synthetic response - pass the real one to observer along with error
        if (error && (!httpResp || httpResp.statusCode == 0)) {
            bodyString = error.localizedDescription;
        }

#if DEBUG
        if (_responseObserver) {
            NSData *rawData = responseObject ?: [(error.localizedDescription ?: @"Unknown error") dataUsingEncoding:NSUTF8StringEncoding];

            // Pass the raw error to our observer with the start time
            _responseObserver(capturedRequest, httpResp, rawData ?: [NSData new], startTime);
        }
#endif

        if (!error) {
            NSString * responseType = obj[@"responseType"];

            if ([responseType isEqualToString:@"base64"]){
                NSString* base64String = [responseObject base64EncodedStringWithOptions:0];
                callback(@[[NSNull null], @{
                               @"status": @(statusCode),
                               @"headers": httpResp.allHeaderFields ?: @{},
                               @"data": base64String ?: @""
                }]);
            }
            else {
                callback(@[[NSNull null], @{
                               @"status": @(statusCode),
                               @"headers": httpResp.allHeaderFields ?: @{},
                               @"bodyString": bodyString ? bodyString : @""
                }]);
            }
        } else if (httpResp) {
            dispatch_async(dispatch_get_main_queue(), ^{
                callback(@[@{
                               @"status": @(statusCode),
                               @"headers": httpResp.allHeaderFields ?: @{},
                               @"bodyString": bodyString ? bodyString : @""
                }, [NSNull null]]);
            });
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                callback(@[error.localizedDescription, [NSNull null]]);
            });
        }
    }];
}


-(void) setHeaders: (NSDictionary *)obj request:(NSMutableURLRequest*) request {
    
    if (obj[@"headers"] && [obj[@"headers"] isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *m = [obj[@"headers"] mutableCopy];
        for (NSString *key in [m allKeys]) {
            if (![m[key] isKindOfClass:[NSString class]]) {
                m[key] = [m[key] stringValue];
            }
        }
        [request setAllHTTPHeaderFields:m];
    }
    
}

-(void) performMultipartRequest:(NSDictionary *)obj request:(NSMutableURLRequest*) request pkPinning:(BOOL)pkPinning disableAllSecurity:(BOOL)disableAllSecurity callback:(RCTResponseSenderBlock) callback formData:(NSDictionary*) formData {
    NSString * method = obj[@"method"] ? obj[@"method"] : @"POST";
    [request setHTTPMethod:method];

    NSArray *parts = [formData objectForKey:@"_parts"] ? formData[@"_parts"] : @[];

    [RNSslPinningNetworking performMultipartRequest:request pkPinning:pkPinning disableAllSecurity:disableAllSecurity parts:parts completion:^(NSHTTPURLResponse * _Nullable httpResp, NSData * _Nullable responseObject, NSError * _Nullable error) {
        NSString *bodyString = responseObject ? [[NSString alloc] initWithData:responseObject encoding:NSUTF8StringEncoding] : nil;
        NSInteger statusCode = httpResp.statusCode;

        if (!error) {
            NSDictionary *res = @{
                @"status": @(statusCode),
                @"headers": httpResp.allHeaderFields ?: @{},
                @"bodyString": bodyString ? bodyString : @""
            };
            callback(@[[NSNull null], res]);
        }
        else if (httpResp) {
            dispatch_async(dispatch_get_main_queue(), ^{
                callback(@[@{
                               @"status": @(statusCode),
                               @"headers": httpResp.allHeaderFields ?: @{},
                               @"bodyString": bodyString ? bodyString : @""
                }, [NSNull null]]);
            });
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                callback(@[error.localizedDescription, [NSNull null]]);
            });
        }
    }];
}

RCT_EXPORT_METHOD(fetch:(NSString *)url obj:(NSDictionary *)obj callback:(RCTResponseSenderBlock)callback) {
    NSURL *u = [NSURL URLWithString:url];
    NSMutableURLRequest *request = [[NSMutableURLRequest alloc] initWithURL:u];

    BOOL pkPinning = [[obj objectForKey:@"pkPinning"] boolValue];
    BOOL disableAllSecurity = [[obj objectForKey:@"disableAllSecurity"] boolValue];

    if (obj[@"method"]) {
        [request setHTTPMethod:obj[@"method"]];
    }
    if (obj[@"timeoutInterval"]) {
        [request setTimeoutInterval:[obj[@"timeoutInterval"] doubleValue] / 1000];
    }
    
    if(obj[@"headers"]) {
        [self setHeaders:obj request:request];
    }
    
    if (obj) {
        
        if ([obj objectForKey:@"body"]) {
            NSDictionary * body = obj[@"body"];
            
            // this is a multipart form data request
            if([body isKindOfClass:[NSDictionary class]]){
                // post multipart
                if ([body objectForKey:@"formData"]) {
                    [self performMultipartRequest:obj request:request pkPinning:pkPinning disableAllSecurity:disableAllSecurity callback:callback formData:body[@"formData"]];
                } else if ([body objectForKey:@"_parts"]) {
                    [self performMultipartRequest:obj request:request pkPinning:pkPinning disableAllSecurity:disableAllSecurity callback:callback formData:body];
                }
            }
            else {

                // post a string
                NSData *data = [obj[@"body"] dataUsingEncoding:NSUTF8StringEncoding];
                [request setHTTPBody:data];
                [self performRequest:obj request:request pkPinning:pkPinning disableAllSecurity:disableAllSecurity callback:callback];
                //TODO: if no body
            }

        }
        else {
            [self performRequest:obj request:request pkPinning:pkPinning disableAllSecurity:disableAllSecurity callback:callback];
        }
    }
    else {
        
    }
    
}

+ (BOOL)requiresMainQueueSetup
{
    return YES;
}

@end
