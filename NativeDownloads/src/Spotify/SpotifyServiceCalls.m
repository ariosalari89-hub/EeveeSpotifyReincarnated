#import "SpotifyTransport.h"
#import "TrackJournal.h"
#import "WireProto.h"
#import "PlayerTrace.h"
#import "Diagnostics.h"
#import "Deadline.h"
#import "DiagnosticTrace.h"
#include <stdatomic.h>

#ifdef SAP_TESTING
#ifndef SAP_TEST_SERVICE_TIMEOUT_SECONDS
#define SAP_TEST_SERVICE_TIMEOUT_SECONDS .04
#endif
static const double serviceTimeoutSeconds=SAP_TEST_SERVICE_TIMEOUT_SECONDS,streamFirstResponseTimeoutSeconds=.12;
#else
static const double serviceTimeoutSeconds=8,streamFirstResponseTimeoutSeconds=8;
#endif

@interface SAPReadOnlyCall : NSObject { atomic_bool _cancelled; }
@property(nonatomic,copy) NSString *serviceName, *method;
@property(nonatomic,strong) NSData *payload;
@property(nonatomic,strong) NSArray *endpoints;
@property(nonatomic,strong) id lifetime;
@property(nonatomic,strong) dispatch_source_t deadline;
@property(nonatomic,copy) void (^completion)(NSData *, NSString *);
@property(nonatomic,copy) void (^commandCompletion)(NSData *, NSString *, SAPCommandInvocationDisposition);
@property(nonatomic) NSUInteger endpointIndex, attempt;
@property(nonatomic) BOOL finished, invoked;
@property(nonatomic) SAPTraceID traceOperation;
- (BOOL)markCancelled;
- (BOOL)isCancelled;
@end
@implementation SAPReadOnlyCall
- (instancetype)init { if((self=[super init])) atomic_init(&_cancelled,false); return self; }
- (BOOL)markCancelled { return !atomic_exchange(&_cancelled,true); }
- (BOOL)isCancelled { return atomic_load(&_cancelled); }
@end
static NSMutableSet<SAPReadOnlyCall *> *readOnlyCalls;

// Spotify 9.2.2 es_local_files.proto. Keep these reads separate from
// download commands: a working file index is not proof of an Offline route.
static NSString *const localService = @"spotify.local_files_esperanto.proto.LocalFiles";
static __weak id documentsEndpoint;
static NSTimeInterval documentsChecked, idleChecked;

static NSString *localReply(NSString *method, NSData *data) {
    if (![data isKindOfClass:NSData.class] || data.length > 65536) return nil;
    if ([method isEqual:@"NotifyDefaultSources"]) return data.length == 0 ? @"notified" : nil;
    NSArray *fields = SAPProtoFields(data);
    if (!fields) return nil;
    if ([method isEqual:@"GetSources"]) {
        NSString *state = nil;
        for (NSDictionary *entry in fields) {
            if ([entry[@"number"] unsignedIntValue] != 1) continue;
            if ([entry[@"wire"] unsignedIntValue] != 2) return nil;
            NSArray *source = SAPProtoFields(entry[@"value"]);
            if (!source) return nil;
            if (SAPProtoNumber(source,1,0) != 6) continue; // IOS_DOCUMENTS
            if (state) return nil;
            unsigned ids = 0, flags = 0;
            for (NSDictionary *field in source) {
                unsigned n = [field[@"number"] unsignedIntValue];
                if ((n == 1 || n == 2) && [field[@"wire"] unsignedIntValue] != 0) return nil;
                if (n == 1) ids++;
                if (n == 2) flags++;
            }
            uint64_t enabled = SAPProtoNumber(source,2,0);
            if (ids != 1 || flags > 1 || enabled > 1) return nil;
            state = enabled ? @"enabled" : @"disabled";
        }
        return state;
    }
    if ([method isEqual:@"GetScannerStatus"]) {
        uint64_t status = SAPProtoNumber(fields,1,0);
        return fields.count == 1 ? (status == 1 ? @"idle" : status == 2 ? @"busy" : nil) : nil;
    }
    if (!fields.count) return @"";
    if (fields.count != 1) return nil;
    NSString *value = SAPProtoString(fields,1);
    if (!value || value.length > 16384) return nil;
    if ([method isEqual:@"GetLocalFileUri"] && value.length && ![value hasPrefix:@"spotify:local:"]) return nil;
    return value;
}

@interface SAPReadOnlyStream : NSObject { atomic_bool _cancelled; }
@property(nonatomic,copy) NSString *serviceName, *method;
@property(nonatomic,strong) NSData *payload;
@property(nonatomic,strong) id endpoint, lifetime;
@property(nonatomic,strong) NSArray *endpoints, *verifiedEndpoints;
@property(nonatomic,strong) dispatch_source_t deadline;
@property(nonatomic,copy) void (^onResponse)(NSData *, NSString *);
@property(nonatomic) BOOL finished, receivedFirstResponse;
@property(nonatomic) NSUInteger endpointIndex, attempt, candidateCount;
- (BOOL)markCancelled;
- (BOOL)isCancelled;
@end
@implementation SAPReadOnlyStream
- (instancetype)init { if((self=[super init])) atomic_init(&_cancelled,false); return self; }
- (BOOL)markCancelled { return !atomic_exchange(&_cancelled,true); }
- (BOOL)isCancelled { return atomic_load(&_cancelled); }
@end
static NSMutableSet<SAPReadOnlyStream *> *readOnlyStreams;

static BOOL supportedReadOnlyStream(NSString *serviceName, NSString *method) {
    return [serviceName isEqual:SAPOfflineService] &&
        ([method isEqual:@"SubscribeContexts"] || [method isEqual:@"SubscribeContextsProgress"] || [method isEqual:@"SubscribeItems"]);
}

static void noteStream(SAPReadOnlyStream *stream,NSString *stage,NSString *reason) {
    if(!SAPDiagnosticsEnabled())return;
    SEL selector=NSSelectorFromString(@"callStream:method:payload:onResponse:");Method method;
    BOOL valid=stream.endpoint && SAPTransportSignature(object_getClass(stream.endpoint),selector,6,'@',&method);
    SAP_JOURNAL_ACTION(@"artist_stream_transport",@{@"stage":stage,@"reason":reason?:@"",@"method":stream.method?:@"",
        @"endpoint_present":@(stream.endpoint!=nil),@"endpoint_class":stream.endpoint?NSStringFromClass(object_getClass(stream.endpoint)):@"",
        @"endpoint_identity":stream.endpoint?[NSString stringWithFormat:@"%p",(__bridge void *)stream.endpoint]:@"",
        @"stream_signature_valid":@(valid),@"candidates":@(stream.candidateCount),@"candidate_attempt":@(stream.endpointIndex)});
}
static void finishReadOnlyStream(SAPReadOnlyStream *stream, NSString *error) {
    if (stream.finished) return;
    noteStream(stream,@"cancel",error?:@"caller_cancelled_or_replaced");
    stream.finished = YES;
    stream.attempt++;
    if (stream.deadline) { dispatch_source_cancel(stream.deadline); stream.deadline = nil; }
    SAPCancelTransportHandle(stream.lifetime); stream.lifetime = nil;
    stream.endpoint = nil; stream.endpoints=nil;stream.verifiedEndpoints=nil;stream.payload = nil;
    void (^callback)(NSData *, NSString *) = stream.onResponse;
    if (error && callback && !stream.isCancelled) dispatch_async(dispatch_get_main_queue(), ^{
        if (!stream.isCancelled) callback(nil, error);
    });
    stream.onResponse = nil;
    [readOnlyStreams removeObject:stream];
}

static void deliverReadOnlyStreamResponse(SAPReadOnlyStream *stream, NSData *response) {
    if (stream.finished || stream.isCancelled) {
        if (stream.isCancelled) finishReadOnlyStream(stream, nil);
        return;
    }
    if (![response isKindOfClass:NSData.class] || response.length > 8 * 1024 * 1024) {
        finishReadOnlyStream(stream, @"Invalid or oversized Spotify stream response");
        return;
    }
    stream.receivedFirstResponse = YES;
    SAPRememberReadOnlyTransport(stream.endpoint,stream.serviceName,stream.method);
    // The active stream owns its endpoint. Candidate snapshots are retained
    // only during this finite handoff, never by a global strong cache.
    stream.endpoints=nil;stream.verifiedEndpoints=nil;
    if (stream.deadline) { dispatch_source_cancel(stream.deadline); stream.deadline = nil; }
    void (^callback)(NSData *, NSString *) = stream.onResponse;
    if (callback) dispatch_async(dispatch_get_main_queue(), ^{
        if (!stream.isCancelled) callback(response, nil);
    });
}

static void tryReadOnlyStream(SAPReadOnlyStream *stream,NSString *reason);
static void openReadOnlyStream(SAPReadOnlyStream *stream,NSUInteger attempt) {
    if(stream.finished || stream.isCancelled){finishReadOnlyStream(stream,nil);return;}
    if(stream.deadline){dispatch_source_cancel(stream.deadline);stream.deadline=nil;}
    SAPCancelTransportHandle(stream.lifetime);stream.lifetime=nil;
    SEL selector=NSSelectorFromString(@"callStream:method:payload:onResponse:");
    BOOL (^responseBlock)(NSData *)=^BOOL(NSData *response){
        dispatch_async(SAPTransportWorker(),^{if(!stream.finished && stream.attempt==attempt)deliverReadOnlyStreamResponse(stream,response);});
        return !stream.isCancelled;
    };
    noteStream(stream,@"subscribe",nil);
    @try {
        stream.lifetime=((id (*)(id,SEL,id,id,id,id))objc_msgSend)(stream.endpoint,selector,stream.serviceName,stream.method,stream.payload,responseBlock);
        if(!stream.lifetime){tryReadOnlyStream(stream,@"stream_lifetime_missing");return;}
        SAPAcquireTransportHandle(stream.lifetime);
    } @catch(__unused NSException *exception){tryReadOnlyStream(stream,@"stream_exception");return;}
    if(stream.isCancelled){finishReadOnlyStream(stream,nil);return;}
    stream.deadline=SAPScheduleDeadline(SAPTransportWorker(),streamFirstResponseTimeoutSeconds,^{
        if(!stream.finished && stream.attempt==attempt && !stream.receivedFirstResponse)tryReadOnlyStream(stream,@"first_response_timeout");
    });
}
static void tryReadOnlyStream(SAPReadOnlyStream *stream,NSString *reason) {
    if(stream.finished)return;
    if(stream.isCancelled){finishReadOnlyStream(stream,nil);return;}
    noteStream(stream,@"candidate_finished",reason);
    if(stream.deadline){dispatch_source_cancel(stream.deadline);stream.deadline=nil;}
    SAPCancelTransportHandle(stream.lifetime);stream.lifetime=nil;stream.endpoint=nil;
    NSUInteger attempt=++stream.attempt;
    if(stream.receivedFirstResponse || stream.endpointIndex>=stream.endpoints.count){
        finishReadOnlyStream(stream,@"No Spotify stream candidate passed read-only verification.");return;
    }
    stream.endpoint=stream.endpoints[stream.endpointIndex++];
    if([stream.verifiedEndpoints containsObject:stream.endpoint]){openReadOnlyStream(stream,attempt);return;}
    // An observed candidate is not proof of a working route. Probe only an
    // unproven fallback, using the corresponding exact read-only request.
    SEL selector=NSSelectorFromString(@"callSingle:method:payload:onResponse:");Method method;
    if(!SAPTransportSignature(object_getClass(stream.endpoint),selector,6,'@',&method)){tryReadOnlyStream(stream,@"single_signature_mismatch");return;}
    NSString *readMethod=[stream.method isEqual:@"SubscribeItems"]?@"GetItems":[stream.method isEqual:@"SubscribeContexts"]?@"GetContexts":@"GetContextsProgress";
    noteStream(stream,@"verify",nil);
    void (^responseBlock)(NSData *)=^(NSData *response){dispatch_async(SAPTransportWorker(),^{
        if(stream.finished || stream.attempt!=attempt)return;
        if(stream.isCancelled){finishReadOnlyStream(stream,nil);return;}
        NSArray *fields=[response isKindOfClass:NSData.class] && response.length<=8*1024*1024?SAPProtoFields(response):nil;
        if(!fields || ([readMethod isEqual:@"GetContexts"] && SAPProtoNumber(fields,2,0))){tryReadOnlyStream(stream,@"invalid_verification_response");return;}
        SAPRememberTransport(stream.endpoint,NO,YES);openReadOnlyStream(stream,attempt);
    });};
    @try {
        stream.lifetime=((id (*)(id,SEL,id,id,id,id))objc_msgSend)(stream.endpoint,selector,stream.serviceName,readMethod,stream.payload,responseBlock);
        if(!stream.lifetime){tryReadOnlyStream(stream,@"verification_lifetime_missing");return;}
        SAPAcquireTransportHandle(stream.lifetime);
    } @catch(__unused NSException *exception){tryReadOnlyStream(stream,@"verification_exception");return;}
    if(stream.isCancelled){finishReadOnlyStream(stream,nil);return;}
    stream.deadline=SAPScheduleDeadline(SAPTransportWorker(),serviceTimeoutSeconds,^{if(!stream.finished && stream.attempt==attempt)tryReadOnlyStream(stream,@"verification_timeout");});
}

dispatch_block_t SAPSubscribeReadOnlyService(NSString *serviceName, NSString *method, NSData *payload,
                                              void (^onResponse)(NSData *response, NSString *error)) {
    SAPInstallTrackDownloader();
    SAPReadOnlyStream *stream = [SAPReadOnlyStream new];
    stream.onResponse = onResponse;
    if (!supportedReadOnlyStream(serviceName, method) || ![payload isKindOfClass:NSData.class] || payload.length > 8 * 1024 * 1024) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!stream.isCancelled && stream.onResponse) stream.onResponse(nil, @"Unsupported or invalid Spotify stream request");
            stream.onResponse = nil;
        });
        return ^{ [stream markCancelled]; };
    }
    stream.serviceName = serviceName; stream.method = method; stream.payload = payload;
    dispatch_async(SAPTransportWorker(), ^{
        if (stream.isCancelled) { finishReadOnlyStream(stream, nil); return; }
        if (!readOnlyStreams) readOnlyStreams = [NSMutableSet set];
        [readOnlyStreams addObject:stream];
        NSArray *available=SAPTransportCandidates();NSMutableArray *verified=[NSMutableArray array],*usable=[NSMutableArray array];
        id proven,bridge;SAPTransportVerifiedEndpoints(&proven,&bridge);
        if(proven)[verified addObject:proven];
        // Existing stream owners remain alive until replacement selection is
        // queued. They are verified only for this active observation handoff.
        for(SAPReadOnlyStream *old in readOnlyStreams)if(old!=stream && !old.finished && old.receivedFirstResponse && old.endpoint && ![verified containsObject:old.endpoint])[verified addObject:old.endpoint];
        if(bridge && ![verified containsObject:bridge])[verified addObject:bridge];
        NSMutableOrderedSet *ordered=[NSMutableOrderedSet orderedSetWithArray:verified];[ordered addObjectsFromArray:available];
        SEL selector=NSSelectorFromString(@"callStream:method:payload:onResponse:");Method method;
        for(id endpoint in ordered){
            stream.endpoint=endpoint;stream.candidateCount=ordered.count;
            if(!SAPTransportSignature(object_getClass(endpoint),selector,6,'@',&method)){noteStream(stream,@"candidate_rejected",@"stream_signature_mismatch");continue;}
            [usable addObject:endpoint];if(usable.count==2)break;
        }
        if(SAPDiagnosticsEnabled()){
            BOOL provenSignature=proven && SAPTransportSignature(object_getClass(proven),selector,6,'@',&method);
            SAP_JOURNAL_ACTION(@"artist_stream_transport_selection",@{@"method":stream.method,@"proven_endpoint_present":@(proven!=nil),@"proven_endpoint_class":proven?NSStringFromClass(object_getClass(proven)):@"",@"proven_stream_signature_valid":@(provenSignature),@"candidates":@(ordered.count),@"usable_candidates":@(usable.count),@"max_candidate_attempts":@2});
        }
        stream.endpoint=nil;stream.endpoints=usable;stream.verifiedEndpoints=verified;
        tryReadOnlyStream(stream,@"initial");
    });
    return ^{
        if (![stream markCancelled]) return;
        dispatch_async(SAPTransportWorker(), ^{ if (!stream.finished) finishReadOnlyStream(stream, nil); });
    };
}

static void finishReadOnlyCall(SAPReadOnlyCall *call, NSData *response, NSString *error) {
    if (call.finished) return;
    call.finished = YES;
    if (call.deadline) { dispatch_source_cancel(call.deadline); call.deadline = nil; }
    SAPCancelTransportHandle(call.lifetime); call.lifetime = nil;
    void (^completion)(NSData *, NSString *) = call.completion;
    void (^commandCompletion)(NSData *, NSString *, SAPCommandInvocationDisposition) = call.commandCompletion;
    SAPCommandInvocationDisposition disposition=call.invoked?SAPCommandInvoked:SAPCommandNotInvoked;
    call.completion = nil; call.commandCompletion=nil; call.endpoints = nil; call.payload = nil;
    [readOnlyCalls removeObject:call];
    if ((completion || commandCompletion) && !call.isCancelled) dispatch_async(dispatch_get_main_queue(), ^{
        // Cancellation may race with a response already queued for main.
        if(call.isCancelled)return;
        SAPTraceWithOperation(call.traceOperation,^{
            if(completion)completion(response,error);
            if(commandCompletion)commandCompletion(response,error,disposition);
        });
    });
}

static void tryReadOnlyCall(SAPReadOnlyCall *call) {
    if (call.finished) return;
    if (call.isCancelled) { finishReadOnlyCall(call,nil, nil); return; }
    if (call.deadline) { dispatch_source_cancel(call.deadline); call.deadline = nil; }
    SAPCancelTransportHandle(call.lifetime); call.lifetime = nil;
    if (call.endpointIndex >= call.endpoints.count) {
        finishReadOnlyCall(call, nil, @"Spotify did not answer the request");
        return;
    }
    id endpoint = call.endpoints[call.endpointIndex++];
    SEL selector = NSSelectorFromString(@"callSingle:method:payload:onResponse:");
    Method method;
    if (!SAPTransportSignature(object_getClass(endpoint), selector, 6, '@', &method)) {
        tryReadOnlyCall(call);
        return;
    }
    NSUInteger attempt = ++call.attempt;
    SAP_TRACE("service_call","attempt",call.traceOperation,@{@"method":call.method,@"service":call.serviceName,@"attempt":@(attempt),@"transport":NSStringFromClass(object_getClass(endpoint)),@"replay_policy":call.endpoints.count==1?@"single_endpoint":@"read_only_fallback"});
    void (^responseBlock)(NSData *) = ^(NSData *response) {
        dispatch_async(SAPTransportWorker(), ^{
            if (call.finished || call.isCancelled || call.attempt != attempt) {
                if(!call.finished && call.isCancelled)finishReadOnlyCall(call,nil,nil);
                return;
            }
            if (![response isKindOfClass:NSData.class] || response.length > 8 * 1024 * 1024) {
                tryReadOnlyCall(call);
                return;
            }
            if ([call.serviceName isEqual:localService]) {
                NSString *result = localReply(call.method,response);
                if (!result && [call.method isEqual:@"GetSources"]) { tryReadOnlyCall(call); return; }
                if ([call.method isEqual:@"GetSources"] && [result isEqual:@"enabled"]) {
                    documentsEndpoint = endpoint;
                    documentsChecked = NSProcessInfo.processInfo.systemUptime;
                }
                if ([call.method isEqual:@"GetScannerStatus"] && endpoint == documentsEndpoint)
                    idleChecked = [result isEqual:@"idle"] ? NSProcessInfo.processInfo.systemUptime : 0;
                finishReadOnlyCall(call,response,nil);
                return;
            }
            SAPRememberTransport(endpoint, NO, YES);
            if(!call.commandCompletion)SAPRememberReadOnlyTransport(endpoint,call.serviceName,call.method);
            finishReadOnlyCall(call, response, nil);
        });
    };
    @try {
        SAPTraceWithOperation(call.traceOperation,^{
            // From this point a failed response cannot prove the command was unsent.
            call.invoked=YES;
            call.lifetime=((id (*)(id,SEL,id,id,id,id))objc_msgSend)(endpoint,selector,call.serviceName,call.method,call.payload,responseBlock);
        });
        SAPAcquireTransportHandle(call.lifetime);
    } @catch (__unused NSException *exception) {
        tryReadOnlyCall(call);
        return;
    }
    if(call.isCancelled) { finishReadOnlyCall(call,nil,nil); return; }
    double timeout = [call.serviceName isEqual:localService] ? MIN(2.5, serviceTimeoutSeconds) : serviceTimeoutSeconds;
    call.deadline = SAPScheduleDeadline(SAPTransportWorker(), timeout, ^{
        if (!call.finished && call.attempt == attempt) tryReadOnlyCall(call);
    });
}

// Only the local scanner's lookups and empty change notification are exposed.
// No service name, arbitrary messages, source edits or file operations cross
// this boundary. An idle result is consumed by a single notification.
void SAPLocalFilesLookup(NSString *method, NSString *value, void (^completion)(NSString *)) {
    if (!completion) return;
    SAPInstallTrackDownloader();
    method = [method copy];
    value = [value copy];
    dispatch_async(SAPTransportWorker(), ^{
        void (^unavailable)(void) = ^{ dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); }); };
        BOOL sources = [method isEqual:@"GetSources"];
        BOOL scanner = [method isEqual:@"GetScannerStatus"];
        BOOL notify = [method isEqual:@"NotifyDefaultSources"];
        BOOL path = [method isEqual:@"GetLocalFilePath"];
        BOOL uri = [method isEqual:@"GetLocalFileUri"];
        if (!(sources || scanner || notify || path || uri) ||
            ((sources || scanner || notify) && value != nil) ||
            ((path || uri) && (![value isKindOfClass:NSString.class] || !value.length || value.length > 16384)) ||
            (path && ![value hasPrefix:@"spotify:local:"]) ||
            (uri && ![value hasPrefix:@"/"] && ![value hasPrefix:@"file:///"])) {
            unavailable(); return;
        }
        id endpoint = documentsEndpoint;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        NSArray *routes;
        if (sources) {
            documentsEndpoint = nil; idleChecked = 0;
            NSMutableArray *available = [SAPTransportCandidatesForRead(localService,method) mutableCopy];
            if (endpoint && [available indexOfObjectIdenticalTo:endpoint] != NSNotFound) {
                [available removeObjectIdenticalTo:endpoint];
                [available insertObject:endpoint atIndex:0];
            }
            routes = [available copy];
        } else {
            if (!endpoint || now - documentsChecked > 120 ||
                (notify && (idleChecked <= 0 || now - idleChecked > 5 || now - documentsChecked > 10))) {
                unavailable(); return;
            }
            if (scanner || notify) idleChecked = 0;
            routes = @[endpoint];
        }
        SAPReadOnlyCall *call = [SAPReadOnlyCall new];
        call.serviceName = localService;
        call.method = method;
        call.payload = value ? SAPProtoBytes(1,[value dataUsingEncoding:NSUTF8StringEncoding]) : NSData.data;
        call.endpoints = routes;
        call.completion = ^(NSData *data,NSString *error) {
            completion(error ? nil : localReply(method,data));
        };
        if (!readOnlyCalls) readOnlyCalls = [NSMutableSet set];
        [readOnlyCalls addObject:call];
        tryReadOnlyCall(call);
    });
}

dispatch_block_t SAPCallReadOnlyServiceCancellable(NSString *serviceName, NSString *method, NSData *payload,
                                                    void (^completion)(NSData *response, NSString *error)) {
    SAPInstallTrackDownloader();
    SAPReadOnlyCall *call = [SAPReadOnlyCall new];
    call.completion = completion;
    if (!serviceName.length || !method.length || ![payload isKindOfClass:NSData.class]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if(!call.isCancelled && call.completion)call.completion(nil, @"Invalid metadata request");
            call.completion=nil;
        });
        return ^{ [call markCancelled]; };
    }
    call.serviceName = serviceName; call.method = method; call.payload = payload;
    SAPTraceID parent=SAPTraceCurrentOperation();
    if(!parent&&SAPTraceIsActive())parent=SAPTraceBegin(@"read_only_service",@"pixie",@{@"service":serviceName,@"method":method});
    call.traceOperation=parent;
    dispatch_async(SAPTransportWorker(), ^{
        if(call.isCancelled) { finishReadOnlyCall(call,nil,nil); return; }
        call.endpoints = SAPTransportCandidatesForRead(serviceName,method); call.completion = completion;
        if (!readOnlyCalls) readOnlyCalls = [NSMutableSet set];
        [readOnlyCalls addObject:call];
        tryReadOnlyCall(call);
    });
    return ^{
        if(![call markCancelled])return;
        dispatch_async(SAPTransportWorker(), ^{ if(!call.finished)finishReadOnlyCall(call,nil,nil); });
    };
}
void SAPCallReadOnlyService(NSString *serviceName, NSString *method, NSData *payload,
                            void (^completion)(NSData *response, NSString *error)) {
    SAPCallReadOnlyServiceCancellable(serviceName,method,payload,completion);
}
void SAPInvokeServiceOnce(NSString *serviceName,NSString *method,NSData *payload,
    void (^completion)(NSData *,NSString *,SAPCommandInvocationDisposition)) {
    SAPInstallTrackDownloader();
    BOOL offline=[serviceName isEqual:SAPOfflineService];
    BOOL playlist=[serviceName hasPrefix:@"spotify.playlist_esperanto.proto."];
    BOOL storage=[serviceName hasPrefix:@"spotify.storage.esperanto.proto."];
    NSString *requestedEvent=offline?@"offline_explicit_command_requested":playlist?@"playlist_explicit_command_requested":storage?@"storage_explicit_command_requested":@"collection_explicit_command_requested";
    NSString *replyEvent=offline?@"offline_explicit_command_reply":playlist?@"playlist_explicit_command_reply":storage?@"storage_explicit_command_reply":@"collection_explicit_command_reply";
    SAPTraceID parent=SAPTraceCurrentOperation();
    if(!parent&&SAPTraceIsActive())parent=SAPTraceBegin(offline?@"explicit_offline_command":playlist?@"explicit_playlist_command":storage?@"explicit_storage_command":@"explicit_collection_command",@"pixie",@{@"service":serviceName,@"method":method});
    dispatch_async(SAPTransportWorker(),^{
        id endpoint=SAPProvenTransport();
        if(!endpoint){if(completion)dispatch_async(dispatch_get_main_queue(),^{completion(nil,@"No verified Spotify transport. Refresh the device state first.",SAPCommandNotInvoked);});return;}
        SAPReadOnlyCall *call=[SAPReadOnlyCall new];
        call.serviceName=serviceName;call.method=method;call.payload=payload;call.endpoints=@[endpoint];
        call.traceOperation=parent;
        call.commandCompletion=^(NSData *data,NSString *error,SAPCommandInvocationDisposition disposition){
            SAP_JOURNAL_ACTION(replyEvent,@{@"service":serviceName,@"method":method,@"response_received":@(data!=nil),@"response_bytes":@(data.length),@"error":error?:@"",@"automatic_replay":@NO,@"transport_invoked":@(disposition==SAPCommandInvoked)});
            if(completion)completion(data,error,disposition);
        };
        if(!readOnlyCalls)readOnlyCalls=[NSMutableSet set];[readOnlyCalls addObject:call];
        SAP_JOURNAL_ACTION(requestedEvent,@{@"service":serviceName,@"method":method,@"automatic_replay":@NO,@"transport_class":NSStringFromClass(object_getClass(endpoint))});
        tryReadOnlyCall(call); // Its endpoint list contains exactly one entry.
    });
}
