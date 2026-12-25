//
//  WQMAppPickerViewController.h
//  WQManager
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

#import <UIKit/UIKit.h>

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

/// 备份页「新建备份」用的 App 选择器。
/// 直接复用应用页已有的缓存与扫描器：缓存有内容就立刻显示，缓存为空才扫一次，
/// 这样用户不用先去应用页把列表「预热」一遍。
@interface WQMAppPickerViewController : UITableViewController

- (instancetype)initWithCompletion:(void (^)(WQMAppModel * _Nullable app))completion;

@end

NS_ASSUME_NONNULL_END
