#import "FTLPTranslator.h"
#import "FTLPConfig.h"
#import <CommonCrypto/CommonDigest.h>

static NSString *FTLPURLEncode(NSString *s) {
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
                               @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"];
    return [s stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

static NSString *FTLPMD5(NSString *s) {
    const char *c = [s UTF8String];
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
    CC_MD5(c, (CC_LONG)strlen(c), digest);
    NSMutableString *out = [NSMutableString stringWithCapacity:CC_MD5_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) {
        [out appendFormat:@"%02x", digest[i]];
    }
    return out;
}

@interface FTLPTranslator ()
@property (nonatomic, strong) NSURLSession *session;
@end

@implementation FTLPTranslator

+ (instancetype)shared {
    static FTLPTranslator *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [[FTLPTranslator alloc] init];
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest = 15;
        cfg.timeoutIntervalForResource = 20;
        s.session = [NSURLSession sessionWithConfiguration:cfg];
    });
    return s;
}

+ (BOOL)isChineseText:(NSString *)text {
    if (!text.length) return NO;
    NSInteger han = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c >= 0x4E00 && c <= 0x9FFF) han++;
    }
    return han > 0;
}

+ (NSString *)targetLanguageForText:(NSString *)text {
    NSString *configured = [FTLPConfig targetLanguage];
    if ([self isChineseText:text]) {
        // 中文原文翻译成英文，避免中译中
        if ([configured.lowercaseString hasPrefix:@"zh"]) return @"en";
    }
    return configured;
}

+ (void)translate:(NSString *)text completion:(FTLongPressCompletion)completion {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!trimmed.length) {
        if (completion) completion(nil, [NSError errorWithDomain:@"FTLongPress"
                                                           code:-1
                                                       userInfo:@{NSLocalizedDescriptionKey: @"没有需要翻译的文本"}]);
        return;
    }

    NSString *service = [FTLPConfig service];
    NSString *appId = [FTLPConfig baiduAppId];
    NSString *key = [FTLPConfig baiduKey];

    if ([service isEqualToString:@"baidu"]) {
        if (appId.length && key.length) {
            [self baiduTranslate:trimmed appId:appId key:key completion:completion];
        } else if (completion) {
            completion(nil, [NSError errorWithDomain:@"FTLongPress"
                                               code:-11
                                           userInfo:@{NSLocalizedDescriptionKey: @"已选择百度接口，请先填写百度id与key"}]);
        }
        return;
    }
    if ([service isEqualToString:@"google"]) {
        [self googleTranslate:trimmed completion:completion];
        return;
    }

    // auto：填了百度 id/key 走百度，否则走免费接口
    if (appId.length && key.length) {
        [self baiduTranslate:trimmed appId:appId key:key completion:completion];
    } else {
        [self googleTranslate:trimmed completion:^(NSString *t, NSError *e) {
            if (t.length) {
                if (completion) completion(t, nil);
            } else if (completion) {
                completion(nil, e ?: [NSError errorWithDomain:@"FTLongPress"
                                                         code:-2
                                                     userInfo:@{NSLocalizedDescriptionKey: @"百度翻译ID或key不存在，请检查你的输入"}]);
            }
        }];
    }
}

#pragma mark - 百度翻译（与原插件一致的接口与签名规则）

+ (void)baiduTranslate:(NSString *)text
                 appId:(NSString *)appId
                   key:(NSString *)key
            completion:(FTLongPressCompletion)completion {
    NSString *to = [self targetLanguageForText:text];
    int salt = (int)([[NSDate date] timeIntervalSince1970]);
    NSString *sign = FTLPMD5([NSString stringWithFormat:@"%@%@%d%@", appId, text, salt, key]);
    NSString *urlStr = [NSString stringWithFormat:
                        @"https://fanyi-api.baidu.com/api/trans/vip/translate?q=%@&from=auto&to=%@&appid=%@&salt=%d&sign=%@",
                        FTLPURLEncode(text), to, appId, salt, sign];

    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        if (completion) completion(nil, [NSError errorWithDomain:@"FTLongPress" code:-3
                                                        userInfo:@{NSLocalizedDescriptionKey: @"翻译请求生成失败"}]);
        return;
    }

    NSURLSessionDataTask *task = [[[self shared] session] dataTaskWithURL:url
                                                       completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (err) {
                if (completion) completion(nil, err);
                return;
            }
            NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if (![json isKindOfClass:[NSDictionary class]]) {
                if (completion) completion(nil, [NSError errorWithDomain:@"FTLongPress" code:-4
                                                                userInfo:@{NSLocalizedDescriptionKey: @"翻译结果解析失败"}]);
                return;
            }
            NSString *errCode = json[@"error_code"];
            if (errCode && ![errCode isEqualToString:@"52000"]) {
                NSString *msg = json[@"error_msg"] ?: @"翻译失败";
                if ([errCode isEqualToString:@"54001"] || [errCode isEqualToString:@"52003"]) {
                    msg = @"百度翻译ID或key不存在，请检查你的输入";
                }
                if (completion) completion(nil, [NSError errorWithDomain:@"FTLongPress" code:-5
                                                                userInfo:@{NSLocalizedDescriptionKey: msg}]);
                return;
            }
            NSArray *results = json[@"trans_result"];
            if (![results isKindOfClass:[NSArray class]] || !results.count) {
                if (completion) completion(nil, [NSError errorWithDomain:@"FTLongPress" code:-6
                                                                userInfo:@{NSLocalizedDescriptionKey: @"没有需要翻译的文本"}]);
                return;
            }
            NSMutableArray *parts = [NSMutableArray array];
            for (NSDictionary *item in results) {
                if ([item isKindOfClass:[NSDictionary class]] && [item[@"dst"] isKindOfClass:[NSString class]]) {
                    [parts addObject:item[@"dst"]];
                }
            }
            NSString *out = [parts componentsJoinedByString:@"\n"];
            if (completion) completion(out.length ? out : nil, out.length ? nil :
                                       [NSError errorWithDomain:@"FTLongPress" code:-7
                                                       userInfo:@{NSLocalizedDescriptionKey: @"翻译结果为空"}]);
        });
    }];
    [task resume];
}

#pragma mark - 免费接口（未配置 key 时的兜底，无需任何密钥）

+ (void)googleTranslate:(NSString *)text completion:(FTLongPressCompletion)completion {
    NSString *to = [self targetLanguageForText:text];
    NSString *urlStr = [NSString stringWithFormat:
                        @"https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=%@&dt=t&q=%@",
                        to, FTLPURLEncode(text)];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        if (completion) completion(nil, [NSError errorWithDomain:@"FTLongPress" code:-8
                                                        userInfo:@{NSLocalizedDescriptionKey: @"翻译请求生成失败"}]);
        return;
    }
    NSURLSessionDataTask *task = [[[self shared] session] dataTaskWithURL:url
                                                       completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (err) {
                if (completion) completion(nil, err);
                return;
            }
            id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if (![json isKindOfClass:[NSArray class]] || ![json count]) {
                if (completion) completion(nil, [NSError errorWithDomain:@"FTLongPress" code:-9
                                                                userInfo:@{NSLocalizedDescriptionKey: @"翻译结果解析失败"}]);
                return;
            }
            NSArray *segments = json[0];
            NSMutableString *out = [NSMutableString string];
            if ([segments isKindOfClass:[NSArray class]]) {
                for (NSArray *seg in segments) {
                    if ([seg isKindOfClass:[NSArray class]] && seg.count &&
                        [seg[0] isKindOfClass:[NSString class]]) {
                        [out appendString:seg[0]];
                    }
                }
            }
            if (completion) completion(out.length ? out : nil, out.length ? nil :
                                       [NSError errorWithDomain:@"FTLongPress" code:-10
                                                       userInfo:@{NSLocalizedDescriptionKey: @"翻译结果为空"}]);
        });
    }];
    [task resume];
}

@end
