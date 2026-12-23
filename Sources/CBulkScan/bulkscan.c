#include "bulkscan.h"
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/resource.h>
#include <sys/vnode.h>
#include <unistd.h>

#define BUF_SIZE (256 * 1024)

void bs_init(bs_dir *d) {
    memset(d, 0, sizeof *d);
    d->buf = malloc(BUF_SIZE);
}

void bs_free(bs_dir *d) {
    free(d->entries);
    free(d->names);
    free(d->buf);
    memset(d, 0, sizeof *d);
}

void bs_disable_dataless_materialization(void) {
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
                   IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
}

// Attributes are packed on 4-byte boundaries, so 8-byte values may be unaligned.
#define TAKE(p, var) do { memcpy(&(var), (p), sizeof(var)); (p) += sizeof(var); } while (0)

static int append(bs_dir *d, const bs_entry *e, const char *name) {
    if (d->count == d->cap) {
        size_t cap = d->cap ? d->cap * 2 : 256;
        void *p = realloc(d->entries, cap * sizeof(bs_entry));
        if (!p) return ENOMEM;
        d->entries = p;
        d->cap = cap;
    }
    if (d->names_len + e->name_len > d->names_cap) {
        size_t cap = d->names_cap ? d->names_cap * 2 : 16384;
        while (cap < d->names_len + e->name_len) cap *= 2;
        void *p = realloc(d->names, cap);
        if (!p) return ENOMEM;
        d->names = p;
        d->names_cap = cap;
    }
    bs_entry *out = &d->entries[d->count++];
    *out = *e;
    out->name_off = (uint32_t)d->names_len;
    memcpy(d->names + d->names_len, name, e->name_len);
    d->names_len += e->name_len;
    return 0;
}

int bs_read(bs_dir *d, const char *path) {
    d->count = 0;
    d->names_len = 0;
    if (!d->buf) return ENOMEM;

    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return errno;

    struct attrlist al = {0};
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_DEVID |
                    ATTR_CMN_OBJTYPE | ATTR_CMN_ACCESSMASK | ATTR_CMN_FILEID;
    al.fileattr = ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE;
    al.forkattr = ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT; // FSOPT_ATTR_CMN_EXTENDED reuses forkattr

    int result = 0;
    for (;;) {
        int n = getattrlistbulk(fd, &al, d->buf, BUF_SIZE, FSOPT_ATTR_CMN_EXTENDED);
        if (n < 0) {
            if (errno == EINTR) continue;
            result = errno;
            break;
        }
        if (n == 0) break;

        const char *rec = d->buf;
        for (int i = 0; i < n; i++) {
            const char *p = rec;
            uint32_t length;
            attribute_set_t got;
            TAKE(p, length);
            TAKE(p, got);

            uint32_t err = 0;
            if (got.commonattr & ATTR_CMN_ERROR) TAKE(p, err);

            bs_entry e = {0};
            const char *name = NULL;
            if (got.commonattr & ATTR_CMN_NAME) {
                attrreference_t ref;
                const char *base = p;
                TAKE(p, ref);
                name = base + ref.attr_dataoffset;
                e.name_len = ref.attr_length ? (uint16_t)(ref.attr_length - 1) : 0; // drop NUL
            }
            if (got.commonattr & ATTR_CMN_DEVID) TAKE(p, e.dev);
            e.type = BS_OTHER;
            if (got.commonattr & ATTR_CMN_OBJTYPE) {
                uint32_t t;
                TAKE(p, t);
                e.type = t == VDIR ? BS_DIR : t == VREG ? BS_FILE : t == VLNK ? BS_SYMLINK : BS_OTHER;
            }
            if (got.commonattr & ATTR_CMN_ACCESSMASK) {
                uint32_t mode;
                TAKE(p, mode);
                e.exec = (mode & 0111) != 0;
            }
            if (got.commonattr & ATTR_CMN_FILEID) TAKE(p, e.inode);
            if (got.fileattr & ATTR_FILE_LINKCOUNT) TAKE(p, e.nlink);
            if (got.fileattr & ATTR_FILE_TOTALSIZE) TAKE(p, e.logical);
            if (got.fileattr & ATTR_FILE_ALLOCSIZE) TAKE(p, e.alloc);
            if (got.forkattr & ATTR_CMNEXT_CLONEID) TAKE(p, e.clone_id);
            if (got.forkattr & ATTR_CMNEXT_CLONE_REFCNT) TAKE(p, e.clones);

            if (name && e.name_len) {
                int r = append(d, &e, name);
                if (r) { close(fd); return r; }
            }
            rec += length;
        }
    }
    close(fd);
    return result;
}
