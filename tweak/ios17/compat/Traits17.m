// UITraitListEnvironment, the one trait class iOS 18 added. An app that registers for changes of every trait passes it too, and iOS 17 ends an app
// whose trait has no name (Chrome). Here it is a trait like an app's own: nothing sets it, so everybody reads the default, "unspecified".
#import <UIKit/UIKit.h>

__attribute__((visibility("default"), objc_runtime_name("UITraitListEnvironment")))
@interface EncoreListEnvironmentTrait : NSObject <UINSIntegerTraitDefinition>
@end
@implementation EncoreListEnvironmentTrait
+ (NSInteger)defaultValue { return 0; }
+ (NSString *)name { return @"ListEnvironment"; }
+ (NSString *)identifier { return @"UITraitListEnvironment"; }
@end

// iOS 18's +[NSAttributedString attributedStringWithAttachment:attributes:]. An app whose minimum is newer is told that every
// version up to it is available, so Valdi (ChatGPT) takes its iOS 18 path and calls this. Without it the call came back nil
// (the zero responder) and appending that nil attributed string raised NSInvalidArgumentException when a chat opened.
#import <objc/message.h>
#import <objc/runtime.h>

static id encoreAttributedAttachment(Class cls, SEL selector, id attachment, id attributes) {
    id run = ((id (*)(Class, SEL, id))objc_msgSend)(cls, sel_registerName("attributedStringWithAttachment:"), attachment);
    if (!attributes || !run) return run;
    id styled = ((id (*)(id, SEL))objc_msgSend)(run, sel_registerName("mutableCopy"));
    ((void (*)(id, SEL, id, NSRange))objc_msgSend)(styled, sel_registerName("addAttributes:range:"), attributes, NSMakeRange(0, 1));
    return ((id (*)(id, SEL))objc_msgSend)(styled, sel_registerName("copy"));
}

__attribute__((constructor)) static void encoreTextAttachment(void) {
    Class cls = objc_getClass("NSAttributedString");
    if (!cls) return;
    SEL sel = sel_registerName("attributedStringWithAttachment:attributes:");
    if (class_getClassMethod(cls, sel)) return;
    class_addMethod(object_getClass((id)cls), sel, (IMP)encoreAttributedAttachment, "@@:@@");
}
