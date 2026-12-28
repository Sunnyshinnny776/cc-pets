// 跨会话消息的小信使：把 Bridge 送达接到 CCPetsCourier。
#import "CCPetsAppDelegate+Private.h"

@implementation AppDelegate (Courier)
// 合并还是加派由 CCPetsCourier 按时机决定。准确数量、来源和跳转都由状态卡的 Bridge 角标
// 与会话菜单负责，这里只是动画。
- (BOOL)courierAvailable {
    return CCPetsPrefBool(PetMessengerEnabledKey) && [self petVisible] && !self.petView.reduceMotion;
}
// landed 在信到达时调用；这次不派信使就立即调用，角标照常马上亮。
- (void)deliverMessengerLetters:(NSArray<NSDictionary *> *)deliveries landed:(dispatch_block_t)landed {
    if (!deliveries.count || ![self courierAvailable]) {
        landed();
        return;
    }
    if (!self.courier) {
        NSString *sprite = [self.binaryDirectory stringByAppendingPathComponent:@"BundledPets/ByteMochi/spritesheet.webp"];
        self.courier = [[CCPetsCourier alloc] initWithPetView:self.petView spritePath:sprite];
    }
    __weak typeof(self) weakSelf = self;
    [self.courier deliverLetters:deliveries.count target:^NSValue *{ return [weakSelf courierTarget]; } landed:landed];
}
// 信飞向状态卡的圆形图标；状态卡没显示就交给桌宠。
- (NSValue *)courierTarget {
    if (!self.statusPanel.isVisible) return nil;
    NSRect icon = [self.statusIconButton convertRect:self.statusIconButton.bounds toView:nil];
    icon = [self.statusPanel convertRectToScreen:icon];
    return [NSValue valueWithPoint:NSMakePoint(NSMidX(icon), NSMidY(icon))];
}
- (void)toggleBridgeCourier:(NSButton *)sender {
    BOOL enabled = !CCPetsPrefBool(PetMessengerEnabledKey);
    CCPetsPrefSetBool(PetMessengerEnabledKey, enabled);
    sender.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
    if (enabled) return;
    [self.courier cancel];
    [self.courier releaseFrames];
}
@end
