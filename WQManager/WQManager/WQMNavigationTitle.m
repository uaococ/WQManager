#import "WQMNavigationTitle.h"

void WQMInstallLeadingTitle(UIViewController *controller)
{
    UINavigationItem *item = controller.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    item.titleView = [UIView new];   // The centred title gives way to the leading one.
    UILabel *title = [UILabel new];
    title.text = controller.title;
    title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle3]
        scaledFontForFont:[UIFont systemFontOfSize:20 weight:UIFontWeightSemibold] maximumPointSize:28];
    title.textColor = UIColor.labelColor;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UIBarButtonItem *titleItem = [[UIBarButtonItem alloc] initWithCustomView:title];
    titleItem.hidesSharedBackground = YES;
    item.leftBarButtonItem = titleItem;
    item.leftItemsSupplementBackButton = YES;
}
