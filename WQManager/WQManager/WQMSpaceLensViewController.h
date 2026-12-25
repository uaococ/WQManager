//
//  WQMSpaceLensViewController.h
//  WQManager
//
//  File browser: browse an app's data container as a folder list, one
//  level at a time. (Historical class name: the Space Lens bubble map
//  is gone; this is the plain folder list everywhere it appears.)
//

#import <UIKit/UIKit.h>

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

@interface WQMSpaceLensViewController : UIViewController

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (instancetype)initWithApp:(WQMAppModel *)app NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithApp:(WQMAppModel *)app relativePath:(NSString *)relativePath;
/// 直接列出这个 App 的 Library/Caches，沿用文件浏览的查看与回收站操作。
- (instancetype)initWithCacheForApp:(WQMAppModel *)app;
/// 任意路径（共享容器等）：同一个文件浏览界面，面包屑按真实路径分段。
- (instancetype)initWithPath:(NSString *)path title:(NSString *)title;
/// 打开目录并定位到其中一个文件（常用路径输入文件路径时用）：
/// 列表载入后滚动到该行并短暂高亮。
- (instancetype)initWithPath:(NSString *)path
                       title:(NSString *)title
           highlightFileName:(NSString *)fileName;
/// 只读受限根目录（浏览备份内容）：路径栏显示缩写前缀段（不可点，末段
/// 回到根目录），不能跳出根目录，写操作入口全部隐藏，搜索结果按大小
/// 从大到小。
- (instancetype)initWithReadOnlyPath:(NSString *)path
                               title:(NSString *)title
             displayPrefixSegments:(NSArray<NSString *> *)segments;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil
    NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
