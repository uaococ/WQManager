#import "WQMConsentStore.h"

static NSString *const kWQMAcceptedDisclaimerVersion = @"WQMAcceptedDisclaimerVersion";

@interface WQMDisclaimerSection ()
@property (nonatomic, readwrite) WQMDisclaimerSectionKind kind;
@property (nonatomic, copy, readwrite, nullable) NSString *title;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *items;
@end

@implementation WQMDisclaimerSection

+ (instancetype)kind:(WQMDisclaimerSectionKind)kind title:(nullable NSString *)title items:(NSArray<NSString *> *)items
{
    WQMDisclaimerSection *section = [self new];
    section.kind = kind;
    section.title = title;
    section.items = items;
    return section;
}

@end

@interface WQMDisclaimerPoint ()
@property (nonatomic, copy, readwrite) NSString *title;
@property (nonatomic, copy, readwrite) NSString *detail;
@property (nonatomic, copy, readwrite) NSString *symbolName;
@property (nonatomic, readwrite) WQMDisclaimerPointTone tone;
@end

@implementation WQMDisclaimerPoint

+ (instancetype)symbol:(NSString *)symbol tone:(WQMDisclaimerPointTone)tone title:(NSString *)title detail:(NSString *)detail
{
    WQMDisclaimerPoint *point = [self new];
    point.symbolName = symbol;
    point.tone = tone;
    point.title = title;
    point.detail = detail;
    return point;
}

@end

@implementation WQMConsentStore

// Bump together with the text below: every user accepts the new text once.
+ (NSString *)currentDisclaimerVersion
{
    return @"2026-12-02-v2";
}

+ (NSString *)currentDisclaimerDate
{
    return @"2026-12-02";
}

+ (NSArray<WQMDisclaimerSection *> *)disclaimerSections
{
    return @[
        [WQMDisclaimerSection kind:WQMDisclaimerSectionKindWarning title:nil items:@[
            @"WQManager 是实验性开源软件，可以读取、复制、修改、替换或删除 App 数据，**操作可能导致数据丢失**。",
            @"因使用本软件导致的数据丢失、账号异常、App 故障或其他损失，**由你自行承担**。",
        ]],
        [WQMDisclaimerSection kind:WQMDisclaimerSectionKindUserDuty title:@"你需要做的" items:@[
            @"重要数据先**另外保留一份独立备份**。",
            @"备份、恢复、替换和清理时，**先完全关闭目标 App**。",
            @"清理、替换和恢复前，**核对选中的项目和确认提示**。",
            @"把多个 App 共用的数据（App Group）移到回收站，**会影响所有共用它的 App**。",
        ]],
        [WQMDisclaimerSection kind:WQMDisclaimerSectionKindLimitation title:@"WQManager 做不到的" items:@[
            @"恢复成功**不代表能找回**登录状态、购买记录、钥匙串（Keychain，保存的密码）或多个 App 共用的数据（App Group）。",
            @"系统数据、系统缓存、崩溃日志和钥匙串**不在处理范围内**。",
        ]],
        [WQMDisclaimerSection kind:WQMDisclaimerSectionKindNote title:nil items:@[
            @"WQManager 与 Apple 及被管理的 App 开发者无关联。",
        ]],
    ];
}

+ (NSArray<WQMDisclaimerPoint *> *)disclaimerPoints
{
    return @[
        [WQMDisclaimerPoint symbol:@"exclamationmark.triangle" tone:WQMDisclaimerPointToneRed
                             title:@"操作可能导致数据丢失"
                            detail:@"WQManager 是实验性开源软件，会读取、复制、修改、替换或删除 App 数据。"],
        [WQMDisclaimerPoint symbol:@"person.crop.circle.badge.checkmark" tone:WQMDisclaimerPointToneOrange
                             title:@"后果由你自行承担"
                            detail:@"因使用本软件导致的数据丢失、账号异常、App 故障或其他损失。"],
        [WQMDisclaimerPoint symbol:@"archivebox" tone:WQMDisclaimerPointToneBlue
                             title:@"先另外保留一份备份"
                            detail:@"重要数据请先用其他方式独立备份。"],
        [WQMDisclaimerPoint symbol:@"xmark.app" tone:WQMDisclaimerPointToneIndigo
                             title:@"先完全关闭目标 App"
                            detail:@"备份、恢复、替换和清理时，目标 App 不能在运行。"],
        [WQMDisclaimerPoint symbol:@"checklist" tone:WQMDisclaimerPointToneGreen
                             title:@"核对后再确认"
                            detail:@"清理、替换和恢复前，检查选中的项目和确认提示。"],
        [WQMDisclaimerPoint symbol:@"square.stack.3d.up" tone:WQMDisclaimerPointToneTeal
                             title:@"共用数据会一起受影响"
                            detail:@"把多个 App 共用的数据（App Group）移到回收站，会影响所有共用它的 App。"],
        [WQMDisclaimerPoint symbol:@"key" tone:WQMDisclaimerPointTonePurple
                             title:@"有些东西恢复不了"
                            detail:@"登录状态、购买记录、钥匙串（保存的密码）和 App Group 数据，恢复也找不回。"],
    ];
}

+ (NSString *)disclaimerFootnote
{
    return @"系统数据、系统缓存、崩溃日志和钥匙串不在处理范围内。WQManager 与 Apple 及被管理的 App 开发者无关联。";
}


+ (BOOL)hasAcceptedCurrentDisclaimer
{
    NSString *accepted = [NSUserDefaults.standardUserDefaults stringForKey:kWQMAcceptedDisclaimerVersion];
    return [accepted isEqualToString:self.currentDisclaimerVersion];
}

+ (BOOL)acceptedOlderDisclaimer
{
    NSString *accepted = [NSUserDefaults.standardUserDefaults stringForKey:kWQMAcceptedDisclaimerVersion];
    return accepted.length > 0 && ![accepted isEqualToString:self.currentDisclaimerVersion];
}

+ (void)acceptCurrentDisclaimer
{
    [NSUserDefaults.standardUserDefaults setObject:self.currentDisclaimerVersion
                                            forKey:kWQMAcceptedDisclaimerVersion];
}


@end
