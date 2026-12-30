#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SSRimeCandidateObjC : NSObject
@property (nonatomic, assign, readonly) NSInteger index;
@property (nonatomic, copy, readonly) NSString *text;
@property (nonatomic, copy, nullable, readonly) NSString *comment;

- (instancetype)initWithIndex:(NSInteger)index
                         text:(NSString *)text
                      comment:(nullable NSString *)comment;
@end

@interface SSRimeSnapshotObjC : NSObject
@property (nonatomic, copy, readonly) NSString *preedit;
@property (nonatomic, copy, nullable, readonly) NSString *committedText;
@property (nonatomic, copy, readonly) NSArray<SSRimeCandidateObjC *> *candidates;
@property (nonatomic, assign, readonly) BOOL hasMore;

- (instancetype)initWithPreedit:(NSString *)preedit
                  committedText:(nullable NSString *)committedText
                     candidates:(NSArray<SSRimeCandidateObjC *> *)candidates
                        hasMore:(BOOL)hasMore;
@end

/// Minimal, thread-safe Objective-C bridge around librime C API.
@interface SSRimeBridge : NSObject

@property (nonatomic, assign, readonly) BOOL isStarted;
@property (nonatomic, copy, nullable, readonly) NSString *currentSchemaID;

- (void)setupWithSharedDataDir:(NSString *)sharedDataDir
                   userDataDir:(NSString *)userDataDir
                        logDir:(NSString *)logDir
                fullMaintenance:(BOOL)fullMaintenance;

- (void)setupWithSharedDataDir:(NSString *)sharedDataDir
                   userDataDir:(NSString *)userDataDir
                        logDir:(NSString *)logDir
                fullMaintenance:(BOOL)fullMaintenance
                runMaintenance:(BOOL)runMaintenance;

- (BOOL)ensureSession;
- (BOOL)selectSchema:(NSString *)schemaID;
- (void)setOption:(NSString *)option value:(BOOL)value;
- (SSRimeSnapshotObjC *)processKeyCode:(int)keyCode mask:(int)mask candidateLimit:(NSInteger)limit;
- (nullable SSRimeSnapshotObjC *)replaceInput:(NSString *)input candidateLimit:(NSInteger)limit;
- (SSRimeSnapshotObjC *)selectCandidateAtIndex:(NSUInteger)index candidateLimit:(NSInteger)limit;
- (NSArray<SSRimeCandidateObjC *> *)fetchCandidatesWithOffset:(NSInteger)offset limit:(NSInteger)limit;
- (nullable NSString *)commitComposition;
- (void)clearComposition;
- (void)cleanupSessionForMemoryPressure;
- (void)syncUserData;
- (void)shutdown;

@end

NS_ASSUME_NONNULL_END
