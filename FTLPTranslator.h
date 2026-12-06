#import <Foundation/Foundation.h>

typedef void (^FTLongPressCompletion)(NSString *translated, NSError *error);

@interface FTLPTranslator : NSObject

/// 翻译一段文字。未配置百度 id/key 时自动回退到免费接口。
+ (void)translate:(NSString *)text completion:(FTLongPressCompletion)completion;

+ (BOOL)isChineseText:(NSString *)text;

@end
