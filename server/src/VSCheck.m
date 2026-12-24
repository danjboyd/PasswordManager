#import "VSCheck.h"
#include <sys/random.h>

static void
putHead(NSMutableData *out, unsigned major, uint64_t n)
{
  uint8_t b[9];
  size_t extra = n < 24 ? 0 : n < 256 ? 1 : n < 65536 ? 2 : n <= UINT32_MAX ? 4 : 8;

  b[0] = (uint8_t)(major << 5
    | (extra == 0 ? n : extra == 1 ? 24 : extra == 2 ? 25 : extra == 4 ? 26 : 27));
  for (size_t i = 0; i < extra; i++)
    b[1 + i] = (uint8_t)(n >> (8 * (extra - 1 - i)));
  [out appendBytes: b length: 1 + extra];
}

static void
put(NSMutableData *out, id v)
{
  if ([v isKindOfClass: [NSNumber class]])
    putHead(out, 0, [v unsignedLongLongValue]);
  else if ([v isKindOfClass: [NSData class]])
    {
      putHead(out, 2, [v length]);
      [out appendData: v];
    }
  else if ([v isKindOfClass: [NSString class]])
    {
      NSData *utf8 = [v dataUsingEncoding: NSUTF8StringEncoding];

      putHead(out, 3, [utf8 length]);
      [out appendData: utf8];
    }
  else if ([v isKindOfClass: [NSArray class]])
    {
      putHead(out, 4, [v count]);
      for (id each in v)
        put(out, each);
    }
  else if ([v isKindOfClass: [NSDictionary class]])
    {
      putHead(out, 5, [v count]);
      for (NSNumber *key in [[v allKeys] sortedArrayUsingSelector: @selector(compare:)])
        {
          put(out, key);
          put(out, v[key]);
        }
    }
  else
    [NSException raise: NSInvalidArgumentException
                format: @"no CBOR for %@", NSStringFromClass([v class])];
}

NSData *
VSEncode(id value)
{
  NSMutableData *out = [NSMutableData data];

  put(out, value);
  return out;
}

typedef struct { const uint8_t *at, *end; NSUInteger left; } Reader;

/* The Rust check comes after this one, so nothing here takes a length or a
 * depth at its word. */
static id
take(Reader *r, unsigned depth)
{
  if (r->at >= r->end || r->left == 0 || depth > 12)
    return nil;
  r->left--;
  uint8_t first = *r->at++;
  unsigned major = first >> 5, low = first & 31;
  uint64_t n = low;

  if (major == 7)
    return low == 22 ? [NSNull null] : low == 20 ? (id)@NO : low == 21 ? (id)@YES : nil;
  if (low >= 24)
    {
      size_t extra = low == 24 ? 1 : low == 25 ? 2 : low == 26 ? 4 : low == 27 ? 8 : 0;

      if (extra == 0 || (size_t)(r->end - r->at) < extra)
        return nil;
      n = 0;
      while (extra-- > 0)
        n = n << 8 | *r->at++;
    }
  if (major == 0)
    return @(n);
  if (n > (uint64_t)(r->end - r->at))
    return nil;               /* everything counted takes at least a byte */
  if (major == 2 || major == 3)
    {
      const uint8_t *from = r->at;

      r->at += n;
      if (major == 2)
        return [NSData dataWithBytes: from length: (NSUInteger)n];
      return [[NSString alloc] initWithBytes: from length: (NSUInteger)n
                                    encoding: NSUTF8StringEncoding];
    }
  if (major == 4)
    {
      NSMutableArray *a = [NSMutableArray array];

      while (n-- > 0)
        {
          id v = take(r, depth + 1);

          if (v == nil)
            return nil;
          [a addObject: v];
        }
      return a;
    }
  if (major == 5)
    {
      NSMutableDictionary *m = [NSMutableDictionary dictionary];

      while (n-- > 0)
        {
          id key = take(r, depth + 1), v = take(r, depth + 1);

          if (v == nil || ![key isKindOfClass: [NSNumber class]])
            return nil;
          m[key] = v;
        }
      return m;
    }
  return nil;
}

static NSData *
run(VSCheckKind kind, NSData *in, VSVerdict *verdict)
{
  uint8_t *out = NULL;
  size_t length = 0;
  VSVerdict v = (VSVerdict)vs_check(kind, [in bytes], [in length], &out, &length);
  NSData *data = v == VS_OK ? [NSData dataWithBytes: out length: length] : nil;

  vs_free(out, length);
  if (verdict != NULL)
    *verdict = v;
  return data;
}

/* A byte can stand for a whole object of ours, so they're counted. */
static id
decode(NSData *bytes, NSUInteger most)
{
  if (bytes == nil)
    return nil;
  Reader r = { [bytes bytes], (const uint8_t *)[bytes bytes] + [bytes length], most };
  id v = take(&r, 0);

  /* This says how large it is, and the Rust check whether it's strict. */
  return v != nil && r.at == r.end && run(VS_VALID, bytes, NULL) != nil ? v : nil;
}

id
VSDecode(NSData *bytes)
{
  /* The largest request: 1,000 statements, or 100 changes. */
  return decode(bytes, 20000);
}

NSDictionary *
VSCheck(VSCheckKind kind, NSDictionary *request, VSVerdict *verdict)
{
  NSData *out = run(kind, VSEncode(request), verdict);

  return out == nil ? nil : decode(out, NSUIntegerMax);
}

NSData *
VSHash(NSData *bytes)
{
  return run(VS_HASH, bytes, NULL);
}

NSData *
VSRandom(NSUInteger length)
{
  NSMutableData *d = [NSMutableData dataWithLength: length];

  /* Up to 256 bytes come whole or not at all. */
  if (length > 256 || getrandom([d mutableBytes], length, 0) != (ssize_t)length)
    [NSException raise: NSGenericException format: @"no randomness"];
  return d;
}

NSString *
VSHex(NSData *bytes)
{
  const uint8_t *b = [bytes bytes];
  NSMutableString *s = [NSMutableString stringWithCapacity: 2 * [bytes length]];

  for (NSUInteger i = 0; i < [bytes length]; i++)
    [s appendFormat: @"%02x", b[i]];
  return s;
}

NSData *
VSUnhex(NSString *text, NSUInteger length)
{
  if (![text isKindOfClass: [NSString class]] || [text length] != 2 * length)
    return nil;
  NSMutableData *d = [NSMutableData dataWithLength: length];
  uint8_t *b = [d mutableBytes];

  for (NSUInteger i = 0; i < 2 * length; i++)
    {
      unichar c = [text characterAtIndex: i];
      int v = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;

      if (v < 0)
        return nil;
      b[i / 2] = (uint8_t)(b[i / 2] << 4 | v);
    }
  return d;
}

NSString *
VSCode(NSInteger verdict)
{
  switch (verdict)
    {
      case VS_FORGED: return @"forged";
      case VS_NOT_ALLOWED: return @"not-allowed";
      case VS_CHAIN: return @"chain";
      case VS_LOG_HASH: return @"log-hash";
      case VS_KEY_NUMBER: return @"key-number";
      case VS_INTERNAL: return @"internal";
      default: return @"malformed";
    }
}

NSData *
VSBytes(NSDictionary *m, NSUInteger key, NSUInteger length)
{
  id v = [m isKindOfClass: [NSDictionary class]] ? m[@(key)] : nil;

  if (![v isKindOfClass: [NSData class]] || (length > 0 && [v length] != length))
    return nil;
  return v;
}

NSArray *
VSList(NSDictionary *m, NSUInteger key)
{
  id v = [m isKindOfClass: [NSDictionary class]] ? m[@(key)] : nil;

  return [v isKindOfClass: [NSArray class]] ? v : nil;
}
