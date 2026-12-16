//
//  WQMAppPanelSummary.h
//  WQManager
//
//  单个 App 的「当前情况」，供应用操作面板顶部使用。
//  只读、可取消：面板一打开就先给出便宜的数字（体积/增长/备份/回收站），
//  缓存体积单独量一次，量到之前不阻塞界面。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

@interface WQMAppPanelSummary : NSObject

@property (nonatomic) unsigned long long dataBytes;
@property (nonatomic) BOOL sizeKnown;
/// 最近 7 天变化；nil 表示历史样本不够，无法对比。
@property (nonatomic, copy, nullable) NSNumber *sevenDayChange;
@property (nonatomic) NSUInteger backupCount;
@property (nonatomic, strong, nullable) NSDate *latestBackupAt;
/// nil 表示还没量出来（读取中或无法读取）。
@property (nonatomic, copy, nullable) NSNumber *cacheBytes;
@property (nonatomic) BOOL cacheLimited;
@property (nonatomic) unsigned long long trashBytes;
@property (nonatomic) NSUInteger trashItemCount;

- (NSString *)dataLine;
- (NSString *)growthLine;

/// 面板头部的紧凑瓦片用：只给数值，不带「已有…」这类长句。
- (NSString *)compactDataValue;
- (NSString *)compactGrowthValue;
- (NSString *)compactBackupValue;
- (NSString *)compactCacheValue;
- (NSString *)compactTrashValue;

@end

@interface WQMAppPanelSummaryLoader : NSObject

/// progress 先回调一次不含缓存体积的结果，completion 再回调含缓存体积的最终结果。
- (void)loadForApp:(WQMAppModel *)app
          progress:(nullable void (^)(WQMAppPanelSummary *summary))progress
        completion:(void (^)(WQMAppPanelSummary *summary))completion;
- (void)cancel;

@end

NS_ASSUME_NONNULL_END
