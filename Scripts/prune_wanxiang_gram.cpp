// Offline pruner & builder for Rime Octagram (.gram) Double-Array Trie (Rime::Grammar/1.0).
// Extracts high-value N-grams from a full Wanxiang .gram model using per-length top-K pruning
// and rebuilds a compact darts-clone binary .gram compatible with librime-octagram.
//
// Build & run:
//   clang++ -O3 -std=c++17 Scripts/prune_wanxiang_gram.cpp -o /tmp/prune_wanxiang_gram
//   /tmp/prune_wanxiang_gram \
//     Resources/RimeData/wanxiang-lts-zh-hans.gram \
//     Resources/RimeDataIOS/wanxiang-lts-zh-hans-lite.gram

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <fstream>
#include <iostream>
#include <limits>
#include <string>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace {

// --- darts-clone bit layout (identical to librime-octagram) ---
static inline uint32_t has_leaf(uint32_t u) { return (u >> 8) & 1U; }
static inline uint32_t value_of(uint32_t u) { return u & ((1U << 31) - 1U); }
static inline uint32_t label_of(uint32_t u) { return u & ((1U << 31) | 0xFFU); }
static inline uint32_t offset_of(uint32_t u) { return (u >> 10) << ((u & (1U << 9)) >> 6); }

struct Entry {
    std::string key; // gram-encoded bytes (no NUL)
    uint32_t value;
};

struct DecodedMeta {
    int char_count = 0;
    bool has_dollar = false;
    bool has_noise_ascii = false;
};

static DecodedMeta inspect_encoded_key(const std::string& enc) {
    DecodedMeta m;
    const unsigned char* p = reinterpret_cast<const unsigned char*>(enc.data());
    const unsigned char* end = p + enc.size();
    while (p < end) {
        unsigned char c = *p++;
        if (c < 0x80) {
            if (c == '$') {
                m.has_dollar = true;
            } else if (c == '#' || c == '-' || c == '.') {
                m.has_noise_ascii = true;
            }
        } else if ((c & 0xF0) == 0xE0) {
            int n = c & 0x0F;
            if (n > 0) {
                if (p + n > end) break;
                p += n;
            }
        } else {
            if (p >= end) break;
            ++p;
        }
        ++m.char_count;
    }
    return m;
}

static void extract_all(const uint32_t* arr, size_t da_size, size_t pos,
                        std::string& buf, std::array<std::vector<Entry>, 8>& buckets) {
    uint32_t unit = arr[pos];
    size_t base = pos ^ offset_of(unit);
    if (has_leaf(unit) && !buf.empty()) {
        uint32_t val = value_of(arr[base]);
        DecodedMeta meta = inspect_encoded_key(buf);
        if (!meta.has_noise_ascii) {
            if (meta.has_dollar || meta.char_count <= 2) {
                buckets[0].push_back({buf, val});
            } else if (meta.char_count == 3) {
                buckets[3].push_back({buf, val});
            } else if (meta.char_count == 4) {
                buckets[4].push_back({buf, val});
            } else if (meta.char_count == 5) {
                buckets[5].push_back({buf, val});
            } else {
                buckets[6].push_back({buf, val});
            }
        }
    }
    for (int b = 1; b < 256; ++b) {
        size_t next = base ^ static_cast<size_t>(b);
        if (next < da_size && label_of(arr[next]) == static_cast<uint32_t>(b)) {
            buf.push_back(static_cast<char>(b));
            extract_all(arr, da_size, next, buf, buckets);
            buf.pop_back();
        }
    }
}

// --- Compact darts-clone Double-Array Trie Builder ---
// Produces exact bit-compatible uint32_t array expected by Darts::DoubleArray::set_array.
class DoubleArrayBuilder {
public:
    static constexpr size_t BLOCK_SIZE = 256;
    static constexpr size_t NUM_EXTRA_BLOCKS = 16;
    static constexpr size_t NUM_EXTRAS = BLOCK_SIZE * NUM_EXTRA_BLOCKS;
    static constexpr size_t UPPER_MASK = 0xFFU << 21;
    static constexpr size_t LOWER_MASK = 0xFFU;

    std::vector<uint32_t> build(const std::vector<Entry>& entries) {
        units_.clear();
        extras_.clear();
        blocks_.clear();
        labels_.clear();
        extras_head_ = 0;

        // Reserve root block.
        reserve_id(0);
        extras_[0].is_used = true;
        units_[0] = set_offset(0, 1);
        units_[0] = set_label(units_[0], 0);

        if (!entries.empty()) {
            build_from_dawg(entries, 0, entries.size(), 0, 0);
        }
        fix_all_blocks();
        return std::move(units_);
    }

private:
    struct ExtraUnit {
        bool is_used = false;
        bool is_fixed = false;
        size_t next = 0;
        size_t prev = 0;
    };

    struct Block {
        size_t prev = 0;
        size_t next = 0;
        size_t num_free = 0;
        size_t reject_count = 0;
        size_t trial_count = 0;
        size_t e_head = 0;
    };

    std::vector<uint32_t> units_;
    std::vector<ExtraUnit> extras_;
    std::vector<Block> blocks_;
    std::vector<uint8_t> labels_;
    size_t extras_head_ = 0;
    size_t open_head_ = 0;
    size_t closed_head_ = 0;

    static inline uint32_t set_has_leaf(uint32_t u, bool v) {
        return v ? (u | (1U << 8)) : (u & ~(1U << 8));
    }
    static inline uint32_t set_value(uint32_t val) {
        return (1U << 31) | (val & ((1U << 31) - 1U));
    }
    static inline uint32_t set_label(uint32_t u, uint8_t label) {
        return (u & ~0xFFU) | label;
    }
    static inline uint32_t set_offset(uint32_t u, size_t offset) {
        u &= 0x1FFU; // preserve label (0..7) and has_leaf (8)
        if (offset < (1U << 21)) {
            u |= static_cast<uint32_t>(offset << 10);
        } else {
            u |= (1U << 9) | static_cast<uint32_t>((offset >> 8) << 10);
        }
        return u;
    }

    static inline bool is_valid_offset(size_t id, size_t offset) {
        size_t rel = id ^ offset;
        if ((rel & LOWER_MASK) != 0 && (rel & UPPER_MASK) != 0) {
            return false;
        }
        return rel < (1ULL << 29);
    }

    ExtraUnit& extra(size_t id) {
        return extras_[id % NUM_EXTRAS];
    }

    void expand_units() {
        size_t src_num_units = units_.size();
        size_t src_num_blocks = blocks_.size();
        size_t dest_num_units = src_num_units + BLOCK_SIZE;
        size_t dest_num_blocks = src_num_blocks + 1;

        if (dest_num_blocks > NUM_EXTRA_BLOCKS) {
            fix_block(src_num_blocks - NUM_EXTRA_BLOCKS);
        }

        units_.resize(dest_num_units, 0);
        blocks_.resize(dest_num_blocks);
        if (extras_.size() < NUM_EXTRAS) {
            extras_.resize(NUM_EXTRAS);
        }

        for (size_t i = src_num_units; i < dest_num_units; ++i) {
            ExtraUnit& e = extra(i);
            e.is_used = false;
            e.is_fixed = false;
            e.next = i + 1;
            e.prev = i - 1;
        }
        extra(src_num_units).prev = dest_num_units - 1;
        extra(dest_num_units - 1).next = src_num_units;

        Block& blk = blocks_[src_num_blocks];
        blk.num_free = BLOCK_SIZE;
        blk.e_head = src_num_units;
        blk.reject_count = 0;
        blk.trial_count = 0;

        // Insert block into open list.
        if (open_head_ == 0 && src_num_blocks == 0) {
            blk.prev = 0;
            blk.next = 0;
            open_head_ = 1; // 1-based sentinel; 0 means empty
        } else if (open_head_ == 0) {
            blk.prev = src_num_blocks;
            blk.next = src_num_blocks;
            open_head_ = src_num_blocks + 1;
        } else {
            size_t head = open_head_ - 1;
            size_t tail = blocks_[head].prev;
            blk.prev = tail;
            blk.next = head;
            blocks_[tail].next = src_num_blocks;
            blocks_[head].prev = src_num_blocks;
        }
    }

    void unlink_open(size_t block_id) {
        Block& blk = blocks_[block_id];
        if (blk.next == block_id) {
            open_head_ = 0;
        } else {
            if (open_head_ == block_id + 1) {
                open_head_ = blk.next + 1;
            }
            blocks_[blk.prev].next = blk.next;
            blocks_[blk.next].prev = blk.prev;
        }
    }

    void fix_block(size_t block_id) {
        Block& blk = blocks_[block_id];
        if (blk.num_free > 0) {
            unlink_open(block_id);
        }
        size_t begin = block_id * BLOCK_SIZE;
        size_t end = begin + BLOCK_SIZE;
        for (size_t i = begin; i < end; ++i) {
            extra(i).is_fixed = true;
        }
        blk.num_free = 0;
    }

    void fix_all_blocks() {
        size_t begin = 0;
        if (blocks_.size() > NUM_EXTRA_BLOCKS) {
            begin = blocks_.size() - NUM_EXTRA_BLOCKS;
        }
        for (size_t i = begin; i < blocks_.size(); ++i) {
            fix_block(i);
        }
    }

    void reserve_id(size_t id) {
        if (id >= units_.size()) {
            expand_units();
        }
        size_t block_id = id / BLOCK_SIZE;
        Block& blk = blocks_[block_id];
        ExtraUnit& e = extra(id);
        if (e.is_fixed) return;
        e.is_fixed = true;

        if (blk.num_free == 1) {
            unlink_open(block_id);
        } else {
            if (blk.e_head == id) {
                blk.e_head = e.next;
            }
            extra(e.prev).next = e.next;
            extra(e.next).prev = e.prev;
        }
        --blk.num_free;
    }

    size_t find_valid_offset(size_t id, const uint8_t* labels, size_t num_labels) {
        if (open_head_ == 0) {
            return units_.size() | (id & LOWER_MASK);
        }
        size_t head = open_head_ - 1;
        size_t block_id = head;
        size_t checked_blocks = 0;
        do {
            Block& blk = blocks_[block_id];
            if (blk.num_free >= num_labels) {
                size_t unfixed_id = blk.e_head;
                do {
                    size_t offset = unfixed_id ^ labels[0];
                    if (is_valid_offset(id, offset) && !extra(offset).is_used) {
                        bool ok = true;
                        for (size_t i = 1; i < num_labels; ++i) {
                            if (extra(offset ^ labels[i]).is_fixed) {
                                ok = false;
                                break;
                            }
                        }
                        if (ok) {
                            return offset;
                        }
                    }
                    unfixed_id = extra(unfixed_id).next;
                } while (unfixed_id != blk.e_head);
            }
            size_t next_block = blk.next;
            ++blk.reject_count;
            // Evict heavily rejected blocks from the open list to keep search O(1).
            if (blk.reject_count >= 16 && blk.num_free < BLOCK_SIZE / 4) {
                unlink_open(block_id);
                blk.num_free = 0;
                if (open_head_ == 0) break;
                head = open_head_ - 1;
            }
            block_id = next_block;
            if (++checked_blocks >= NUM_EXTRA_BLOCKS) break;
        } while (open_head_ != 0 && block_id != head);

        return units_.size() | (id & LOWER_MASK);
    }

    struct ChildRange {
        uint8_t label;
        size_t begin;
        size_t end;
    };

    void build_from_dawg(const std::vector<Entry>& entries,
                         size_t begin, size_t end, size_t depth, size_t id) {
        bool leaf = false;
        uint32_t leaf_val = 0;
        size_t idx = begin;
        if (entries[idx].key.size() == depth) {
            leaf = true;
            leaf_val = entries[idx].value;
            ++idx;
        }

        // Collect direct child byte transitions.
        std::vector<ChildRange> children;
        uint8_t local_labels[257];
        size_t num_labels = 0;
        if (leaf) {
            local_labels[num_labels++] = 0;
        }
        while (idx < end) {
            uint8_t c = static_cast<uint8_t>(entries[idx].key[depth]);
            size_t next = idx + 1;
            while (next < end && static_cast<uint8_t>(entries[next].key[depth]) == c) {
                ++next;
            }
            local_labels[num_labels++] = c;
            children.push_back({c, idx, next});
            idx = next;
        }

        if (num_labels == 0) return;

        size_t offset = find_valid_offset(id, local_labels, num_labels);
        while (offset >= units_.size()) {
            expand_units();
        }
        // Make sure all target slots exist.
        size_t max_slot = offset;
        for (size_t i = 0; i < num_labels; ++i) {
            size_t slot = offset ^ local_labels[i];
            if (slot > max_slot) max_slot = slot;
        }
        while (max_slot >= units_.size()) {
            expand_units();
        }

        extra(offset).is_used = true;
        units_[id] = set_offset(units_[id], id ^ offset);
        units_[id] = set_has_leaf(units_[id], leaf);

        for (size_t i = 0; i < num_labels; ++i) {
            size_t slot = offset ^ local_labels[i];
            reserve_id(slot);
            if (local_labels[i] == 0) {
                units_[slot] = set_value(leaf_val);
            } else {
                units_[slot] = set_label(0, local_labels[i]);
            }
        }

        for (const auto& ch : children) {
            size_t child_id = offset ^ ch.label;
            build_from_dawg(entries, ch.begin, ch.end, depth + 1, child_id);
        }
    }
};

static bool write_gram_file(const std::string& path, const std::vector<uint32_t>& arr) {
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    if (!out) return false;
    char magic[32] = {};
    std::memcpy(magic, "Rime::Grammar/1.0", 17);
    uint32_t header_u32[3] = {
        0U,
        static_cast<uint32_t>(arr.size()),
        4U
    };
    out.write(magic, 32);
    out.write(reinterpret_cast<const char*>(header_u32), sizeof(header_u32));
    out.write(reinterpret_cast<const char*>(arr.data()), arr.size() * sizeof(uint32_t));
    return out.good();
}

static bool verify_gram_file(const std::string& path, const std::vector<Entry>& entries) {
    int fd = open(path.c_str(), O_RDONLY);
    if (fd < 0) return false;
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size < 44) { close(fd); return false; }
    const char* data = static_cast<const char*>(mmap(nullptr, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0));
    if (data == MAP_FAILED) { close(fd); return false; }
    uint32_t da_size = *reinterpret_cast<const uint32_t*>(data + 36);
    const uint32_t* arr = reinterpret_cast<const uint32_t*>(data + 44);
    bool ok = true;
    for (size_t i = 0; i < entries.size(); ++i) {
        size_t pos = 0;
        for (unsigned char b : entries[i].key) {
            size_t next = (pos ^ offset_of(arr[pos])) ^ b;
            if (next >= da_size || label_of(arr[next]) != b) {
                std::cerr << "Verify MISS at index " << i << "\n";
                ok = false;
                break;
            }
            pos = next;
        }
        if (!ok) break;
        uint32_t u = arr[pos];
        if (!has_leaf(u) || value_of(arr[pos ^ offset_of(u)]) != entries[i].value) {
            std::cerr << "Verify VALUE mismatch at index " << i << "\n";
            ok = false;
            break;
        }
    }
    munmap(const_cast<char*>(data), st.st_size);
    close(fd);
    return ok;
}

} // namespace

int main(int argc, char** argv) {
    if (argc < 3) {
        std::cerr << "Usage: prune_wanxiang_gram <input.gram> <output.gram> "
                  << "[max_len3=1200000] [max_len4=1700000] [max_len5=350000] [max_len6p=20000]\n";
        return 1;
    }
    const char* in_path = argv[1];
    const char* out_path = argv[2];
    size_t max_len3 = argc > 3 ? std::stoull(argv[3]) : 1200000ULL;
    size_t max_len4 = argc > 4 ? std::stoull(argv[4]) : 1700000ULL;
    size_t max_len5 = argc > 5 ? std::stoull(argv[5]) : 350000ULL;
    size_t max_len6p = argc > 6 ? std::stoull(argv[6]) : 20000ULL;

    int fd = open(in_path, O_RDONLY);
    if (fd < 0) {
        std::cerr << "Failed to open " << in_path << "\n";
        return 1;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size < 44) {
        std::cerr << "Invalid gram file\n";
        close(fd);
        return 1;
    }
    const char* data = static_cast<const char*>(mmap(nullptr, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0));
    if (data == MAP_FAILED) {
        close(fd);
        return 1;
    }
    uint32_t da_size = *reinterpret_cast<const uint32_t*>(data + 36);
    const uint32_t* arr = reinterpret_cast<const uint32_t*>(data + 44);

    std::array<std::vector<Entry>, 8> buckets;
    buckets[0].reserve(100000);
    buckets[3].reserve(4500000);
    buckets[4].reserve(48000000);
    buckets[5].reserve(9000000);
    buckets[6].reserve(250000);

    std::cout << "Extracting entries from " << in_path << " ...\n";
    std::string buf;
    buf.reserve(64);
    extract_all(arr, da_size, 0, buf, buckets);
    munmap(const_cast<char*>(data), st.st_size);
    close(fd);

    auto prune_bucket = [](std::vector<Entry>& vec, size_t limit, const char* name) {
        size_t orig = vec.size();
        if (vec.size() > limit) {
            std::nth_element(vec.begin(), vec.begin() + limit, vec.end(),
                             [](const Entry& a, const Entry& b) { return a.value > b.value; });
            vec.resize(limit);
        }
        uint32_t min_v = std::numeric_limits<uint32_t>::max();
        uint32_t max_v = 0;
        for (const auto& e : vec) {
            if (e.value < min_v) min_v = e.value;
            if (e.value > max_v) max_v = e.value;
        }
        std::cout << "  " << name << ": " << orig << " -> " << vec.size()
                  << " (val " << min_v << ".." << max_v << ")\n";
    };

    std::cout << "Pruning buckets:\n";
    std::cout << "  len<=2 & $: " << buckets[0].size() << " (kept all)\n";
    prune_bucket(buckets[3], max_len3, "len=3");
    prune_bucket(buckets[4], max_len4, "len=4");
    prune_bucket(buckets[5], max_len5, "len=5");
    prune_bucket(buckets[6], max_len6p, "len>=6");

    std::vector<Entry> all;
    all.reserve(buckets[0].size() + buckets[3].size() + buckets[4].size() +
                buckets[5].size() + buckets[6].size());
    for (int idx : {0, 3, 4, 5, 6}) {
        for (auto& e : buckets[idx]) all.push_back(std::move(e));
        std::vector<Entry>().swap(buckets[idx]);
    }

    std::cout << "Sorting " << all.size() << " entries by encoded byte order ...\n";
    std::sort(all.begin(), all.end(), [](const Entry& a, const Entry& b) {
        return a.key < b.key;
    });

    std::cout << "Building Double-Array Trie ...\n";
    DoubleArrayBuilder builder;
    std::vector<uint32_t> out_arr = builder.build(all);
    size_t out_bytes = 44 + out_arr.size() * sizeof(uint32_t);
    std::cout << "Built da_size=" << out_arr.size()
              << " (" << (out_bytes / (1024.0 * 1024.0)) << " MB)\n";

    if (!write_gram_file(out_path, out_arr)) {
        std::cerr << "Failed to write " << out_path << "\n";
        return 1;
    }
    std::vector<uint32_t>().swap(out_arr);

    std::cout << "Verifying 100% of " << all.size() << " entries ...\n";
    if (!verify_gram_file(out_path, all)) {
        std::cerr << "VERIFICATION FAILED!\n";
        return 1;
    }
    std::cout << "VERIFICATION PASSED! Output: " << out_path << "\n";
    return 0;
}
