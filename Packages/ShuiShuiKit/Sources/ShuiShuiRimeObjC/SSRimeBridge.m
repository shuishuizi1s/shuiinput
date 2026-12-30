#import "SSRimeBridge.h"
#import "C/rime_api.h"

@implementation SSRimeCandidateObjC
- (instancetype)initWithIndex:(NSInteger)index text:(NSString *)text comment:(nullable NSString *)comment {
    self = [super init];
    if (self) {
        _index = index;
        _text = [text copy];
        _comment = [comment copy];
    }
    return self;
}
@end

@implementation SSRimeSnapshotObjC
- (instancetype)initWithPreedit:(NSString *)preedit
                  committedText:(nullable NSString *)committedText
                     candidates:(NSArray<SSRimeCandidateObjC *> *)candidates
                        hasMore:(BOOL)hasMore {
    self = [super init];
    if (self) {
        _preedit = [preedit copy];
        _committedText = [committedText copy];
        _candidates = [candidates copy];
        _hasMore = hasMore;
    }
    return self;
}
@end

static BOOL sDidSetupRimeTraits = NO;

static SSRimeCandidateObjC *SSCopyCandidate(RimeCandidate item, NSInteger index) {
    NSString *text = item.text ? [NSString stringWithUTF8String:item.text] : nil;
    if (!text.length) return nil;
    NSString *comment = item.comment ? [NSString stringWithUTF8String:item.comment] : nil;
    return [[SSRimeCandidateObjC alloc] initWithIndex:index text:text comment:comment];
}

@interface SSRimeBridge () {
    RimeSessionId _sessionId;
    BOOL _started;
}
@property (nonatomic, copy, nullable) NSString *currentSchemaID;
@end

@implementation SSRimeBridge

- (BOOL)isStarted {
    return _started;
}

- (void)setupWithSharedDataDir:(NSString *)sharedDataDir
                   userDataDir:(NSString *)userDataDir
                        logDir:(NSString *)logDir
               fullMaintenance:(BOOL)fullMaintenance {
    [self setupWithSharedDataDir:sharedDataDir
                     userDataDir:userDataDir
                          logDir:logDir
                 fullMaintenance:fullMaintenance
                  runMaintenance:YES];
}

- (void)setupWithSharedDataDir:(NSString *)sharedDataDir
                   userDataDir:(NSString *)userDataDir
                        logDir:(NSString *)logDir
               fullMaintenance:(BOOL)fullMaintenance
                runMaintenance:(BOOL)runMaintenance {
    if (_started) {
        return;
    }

    RIME_STRUCT(RimeTraits, traits);
    traits.shared_data_dir = sharedDataDir.UTF8String;
    traits.user_data_dir = userDataDir.UTF8String;
    traits.log_dir = logDir.UTF8String;
    traits.distribution_name = "ShuiShuiInput";
    traits.distribution_code_name = "ShuiShuiInput";
    traits.distribution_version = "1.0.0";
    traits.app_name = "rime.shuishui";
    traits.min_log_level = 2; // ERROR only to reduce disk I/O & RAM

    if (!sDidSetupRimeTraits) {
        rime_get_api()->setup(&traits);
        sDidSetupRimeTraits = YES;
    }

    rime_get_api()->initialize(&traits);
    if (runMaintenance && rime_get_api()->start_maintenance(fullMaintenance ? True : False)) {
        rime_get_api()->join_maintenance_thread();
    }

    _started = YES;
    [self ensureSession];
}

- (BOOL)ensureSession {
    if (!_started) {
        return NO;
    }
    if (_sessionId != 0 && rime_get_api()->find_session(_sessionId)) {
        return YES;
    }
    _sessionId = rime_get_api()->create_session();
    return _sessionId != 0;
}

- (BOOL)selectSchema:(NSString *)schemaID {
    if (![self ensureSession]) {
        return NO;
    }
    if ([self.currentSchemaID isEqualToString:schemaID]) {
        return YES;
    }
    // Clear any in-flight composition before switching schemas to avoid stale state.
    rime_get_api()->clear_composition(_sessionId);
    BOOL ok = rime_get_api()->select_schema(_sessionId, schemaID.UTF8String) == True;
    if (ok) {
        self.currentSchemaID = schemaID;
    }
    return ok;
}

- (void)setOption:(NSString *)option value:(BOOL)value {
    if (![self ensureSession] || !option.length) {
        return;
    }
    rime_get_api()->set_option(_sessionId, option.UTF8String, value ? True : False);
}

- (nullable NSString *)consumeCommitText {
    if (_sessionId == 0) {
        return nil;
    }
    RIME_STRUCT(RimeCommit, commit);
    NSString *result = nil;
    if (rime_get_api()->get_commit(_sessionId, &commit)) {
        if (commit.text != NULL) {
            result = [NSString stringWithUTF8String:commit.text];
        }
        rime_get_api()->free_commit(&commit);
    }
    return result;
}

- (SSRimeSnapshotObjC *)readSnapshotWithCommitted:(nullable NSString *)committed limit:(NSInteger)limit {
    if (_sessionId == 0) {
        return [[SSRimeSnapshotObjC alloc] initWithPreedit:@"" committedText:committed candidates:@[] hasMore:NO];
    }

    NSInteger fetchCount = MAX(1, limit);
    NSString *preedit = @"";
    NSArray<SSRimeCandidateObjC *> *candidates = nil;
    BOOL hasMore = NO;
    RIME_STRUCT(RimeContext, context);
    if (rime_get_api()->get_context(_sessionId, &context)) {
        if (context.composition.preedit != NULL) {
            preedit = [NSString stringWithUTF8String:context.composition.preedit] ?: @"";
        }
        // get_context already materializes a page. Copy it before free_context
        // instead of walking the candidate iterator a second time on every key.
        RimeMenu menu = context.menu;
        if (menu.page_no == 0 && (menu.num_candidates >= fetchCount || menu.is_last_page)) {
            NSInteger count = MIN(fetchCount, menu.num_candidates);
            NSMutableArray<SSRimeCandidateObjC *> *items = [NSMutableArray arrayWithCapacity:count];
            for (NSInteger i = 0; i < count; ++i) {
                SSRimeCandidateObjC *item = SSCopyCandidate(menu.candidates[i], i);
                if (!item) break;
                [items addObject:item];
            }
            if (items.count == (NSUInteger)count) {
                candidates = items;
                hasMore = menu.num_candidates > count || !menu.is_last_page;
            }
        }
        rime_get_api()->free_context(&context);
    }

    if (!candidates) {
        NSArray<SSRimeCandidateObjC *> *raw = [self fetchCandidatesWithOffset:0 limit:fetchCount + 1];
        hasMore = raw.count > (NSUInteger)fetchCount;
        candidates = hasMore ? [raw subarrayWithRange:NSMakeRange(0, (NSUInteger)fetchCount)] : raw;
    }

    return [[SSRimeSnapshotObjC alloc] initWithPreedit:preedit
                                         committedText:committed
                                            candidates:candidates
                                               hasMore:hasMore];
}

- (SSRimeSnapshotObjC *)processKeyCode:(int)keyCode mask:(int)mask candidateLimit:(NSInteger)limit {
    if (![self ensureSession]) {
        return [[SSRimeSnapshotObjC alloc] initWithPreedit:@"" committedText:nil candidates:@[] hasMore:NO];
    }
    rime_get_api()->process_key(_sessionId, keyCode, mask);
    NSString *committed = [self consumeCommitText];
    return [self readSnapshotWithCommitted:committed limit:limit];
}

// Set the entire query once. Older Rime builds fall back to key events in Swift.
- (nullable SSRimeSnapshotObjC *)replaceInput:(NSString *)input candidateLimit:(NSInteger)limit {
    RimeApi *api = rime_get_api();
    if (![self ensureSession] || !RIME_API_AVAILABLE(api, set_input) ||
        !api->set_input(_sessionId, input.UTF8String)) {
        return nil;
    }
    return [self readSnapshotWithCommitted:[self consumeCommitText] limit:limit];
}

- (SSRimeSnapshotObjC *)selectCandidateAtIndex:(NSUInteger)index candidateLimit:(NSInteger)limit {
    if (![self ensureSession]) {
        return [[SSRimeSnapshotObjC alloc] initWithPreedit:@"" committedText:nil candidates:@[] hasMore:NO];
    }
    rime_get_api()->select_candidate(_sessionId, (size_t)index);
    NSString *committed = [self consumeCommitText];
    return [self readSnapshotWithCommitted:committed limit:limit];
}

- (NSArray<SSRimeCandidateObjC *> *)fetchCandidatesWithOffset:(NSInteger)offset limit:(NSInteger)limit {
    if (_sessionId == 0 || limit <= 0) {
        return @[];
    }
    NSMutableArray<SSRimeCandidateObjC *> *items = [NSMutableArray arrayWithCapacity:(NSUInteger)limit];
    RimeCandidateListIterator iterator = {0};
    if (rime_get_api()->candidate_list_from_index(_sessionId, &iterator, (int)MAX(0, offset))) {
        NSInteger fetched = 0;
        while (fetched < limit && rime_get_api()->candidate_list_next(&iterator)) {
            SSRimeCandidateObjC *item = SSCopyCandidate(iterator.candidate, iterator.index);
            if (item) {
                [items addObject:item];
                fetched += 1;
            }
        }
        rime_get_api()->candidate_list_end(&iterator);
    }
    return items;
}

- (nullable NSString *)commitComposition {
    if (_sessionId == 0) {
        return nil;
    }
    if (rime_get_api()->commit_composition(_sessionId)) {
        return [self consumeCommitText];
    }
    return nil;
}

- (void)clearComposition {
    if (_sessionId != 0) {
        rime_get_api()->clear_composition(_sessionId);
    }
}

- (void)cleanupSessionForMemoryPressure {
    if (_sessionId != 0) {
        rime_get_api()->clear_composition(_sessionId);
        rime_get_api()->destroy_session(_sessionId);
        _sessionId = 0;
        self.currentSchemaID = nil;
    }
    rime_get_api()->cleanup_stale_sessions();
}

- (void)syncUserData {
    if (_started) {
        rime_get_api()->sync_user_data();
    }
}

- (void)shutdown {
    if (_sessionId != 0) {
        rime_get_api()->destroy_session(_sessionId);
        _sessionId = 0;
    }
    if (_started) {
        rime_get_api()->finalize();
        _started = NO;
    }
    self.currentSchemaID = nil;
}

- (void)dealloc {
    [self shutdown];
}

@end
