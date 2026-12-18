#pragma once

#include <cstddef>

namespace bitchord::smart {

/// Non-owning read-only view over contiguous float PCM samples. Avoids heap-copying entire
/// tracks across the C/C++ bridge boundary.
struct FloatView {
  const float* ptr = nullptr;
  size_t length = 0;

  FloatView() = default;
  FloatView(const float* data, size_t count)
      : ptr(data), length(data == nullptr ? 0 : count) {}

  size_t size() const { return length; }
  bool empty() const { return length == 0; }
  float operator[](size_t index) const { return ptr[index]; }
  const float* data() const { return ptr; }
  const float* begin() const { return ptr; }
  const float* end() const { return ptr + length; }
};

}  // namespace bitchord::smart
