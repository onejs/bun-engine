#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <unordered_map>

namespace Bun {
struct ICUDictionary;
}

extern "C" const unsigned char bun_icu_zstd_dict[];
extern "C" const unsigned bun_icu_zstd_dict_size;
extern "C" int32_t Bun__ICUItem__size(const void* item, int32_t length);
extern "C" bool Bun__ICUItem__decompress(
    const void* item,
    int32_t length,
    const unsigned char* dictionary,
    size_t dictionarySize,
    Bun::ICUDictionary** parsed,
    void* out,
    size_t size);

extern "C" const void* bun_icu_maybe_decompress(const void* source, int32_t* length) {
  if (!source || (*length >= 0 && *length < 4)) return source;
  if (std::memcmp(source, "\x28\xB5\x2F\xFD", 4) != 0) return source;

  struct Item {
    const void* bytes;
    int32_t length;
  };
  static std::mutex lock;
  [[clang::no_destroy]] static std::unordered_map<const void*, Item> cache;
  static Bun::ICUDictionary* dictionary = nullptr;

  std::lock_guard<std::mutex> guard(lock);
  if (const auto hit = cache.find(source); hit != cache.end()) {
    *length = hit->second.length;
    return hit->second.bytes;
  }
  const int32_t size = Bun__ICUItem__size(source, *length);
  if (size <= 0) return source;
  void* output = std::malloc(static_cast<size_t>(size));
  if (!output) return source;
  if (!Bun__ICUItem__decompress(
          source,
          *length,
          bun_icu_zstd_dict,
          bun_icu_zstd_dict_size,
          &dictionary,
          output,
          static_cast<size_t>(size))) {
    std::free(output);
    return source;
  }
  *length = size;
  cache.emplace(source, Item{output, size});
  return output;
}
