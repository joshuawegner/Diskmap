#ifndef BULKSCAN_H
#define BULKSCAN_H
#include <stddef.h>
#include <stdint.h>

enum { BS_FILE = 0, BS_DIR = 1, BS_SYMLINK = 2, BS_OTHER = 3 };

typedef struct {
    uint64_t inode;
    uint64_t clone_id;  // shared by files that are complete APFS clones of each other
    int64_t  alloc;     // bytes actually occupied on disk
    int64_t  logical;   // apparent file size
    uint32_t name_off;  // offset into bs_dir.names
    uint32_t nlink;
    uint32_t clones;    // files sharing clone_id, or 0 if unknown
    int32_t  dev;
    uint16_t name_len;
    uint8_t  type;      // BS_*
    uint8_t  exec;      // any execute bit set
} bs_entry;

// Reusable per-thread directory reader.
typedef struct {
    bs_entry *entries;
    size_t    count, cap;
    char     *names;
    size_t    names_len, names_cap;
    void     *buf;
} bs_dir;

void bs_init(bs_dir *d);
void bs_free(bs_dir *d);

// Reads every entry of `path` (metadata included) into `d`, replacing its
// previous contents. Returns 0 or an errno; entries read before an error are kept.
int bs_read(bs_dir *d, const char *path);

// Stops this process from downloading cloud-only files merely by listing them.
void bs_disable_dataless_materialization(void);
#endif
