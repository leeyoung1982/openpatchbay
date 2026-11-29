#pragma once

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <vector>

// Single-writer, multi-reader buffer addressed by sample time.
// The writer overwrites (the HAL has already mixed all clients); readers get
// silence for any time the writer has not covered within the last
// `capacityFrames`, so a stopped writer never leaves stale audio looping.
class RingBuffer
{
public:
    RingBuffer(uint32_t channels, uint32_t capacityFrames)
        : channels_(channels)
        , capacity_(capacityFrames)
        , data_(size_t(channels) * capacityFrames, 0.0f)
    {
    }

    uint32_t Channels() const noexcept
    {
        return channels_;
    }

    void Write(const float* interleaved, uint32_t frames, int64_t sampleTime) noexcept
    {
        if (frames > capacity_) {
            interleaved += size_t(frames - capacity_) * channels_;
            sampleTime += frames - capacity_;
            frames = capacity_;
        }

        const int64_t end = end_.load(std::memory_order_relaxed);
        const int64_t start = start_.load(std::memory_order_relaxed);

        if (start == end || sampleTime - end >= capacity_ || sampleTime < start) {
            // first write, or a jump: nothing older stays valid
            start_.store(sampleTime, std::memory_order_release);
        } else if (sampleTime > end) {
            Zero(end, uint32_t(sampleTime - end));
        }

        Copy(interleaved, frames, sampleTime);
        end_.store(sampleTime + frames, std::memory_order_release);
    }

    void Read(float* interleaved, uint32_t frames, int64_t sampleTime) const noexcept
    {
        const int64_t end = end_.load(std::memory_order_acquire);
        const int64_t start =
            std::max(start_.load(std::memory_order_acquire), end - int64_t(capacity_));

        for (uint32_t i = 0; i < frames; i++) {
            const int64_t t = sampleTime + i;
            float* out = interleaved + size_t(i) * channels_;
            if (t >= start && t < end) {
                memcpy(out, &data_[Index(t)], sizeof(float) * channels_);
            } else {
                memset(out, 0, sizeof(float) * channels_);
            }
        }
    }

private:
    size_t Index(int64_t t) const noexcept
    {
        int64_t m = t % int64_t(capacity_);
        if (m < 0) {
            m += capacity_;
        }
        return size_t(m) * channels_;
    }

    void Copy(const float* in, uint32_t frames, int64_t t) noexcept
    {
        for (uint32_t i = 0; i < frames; i++) {
            memcpy(&data_[Index(t + i)], in + size_t(i) * channels_,
                sizeof(float) * channels_);
        }
    }

    void Zero(int64_t t, uint32_t frames) noexcept
    {
        for (uint32_t i = 0; i < frames; i++) {
            memset(&data_[Index(t + i)], 0, sizeof(float) * channels_);
        }
    }

    const uint32_t channels_;
    const uint32_t capacity_;
    std::vector<float> data_;
    std::atomic<int64_t> start_ { 0 };
    std::atomic<int64_t> end_ { 0 };
};
