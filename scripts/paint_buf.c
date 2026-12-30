#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define BUF_SIZE 3686400u   /* 1280 * 720 * 4 */
#define STRIDE   5120u      /* 1280 * 4 */

static unsigned BAR_ROW = 100;
static unsigned BAR_ROWS = 64;
static unsigned COL_OFF = 640;   /* byte offset within a row */
static unsigned COL_W  = 32;     /* pixels */
static uint32_t COLOR  = 0xFFFFFFFFu;

static void usage(const char *p) {
    fprintf(stderr, "Usage: %s <base> paint|restore <backup-path> [bar_row] [col_off] [color]\n", p);
    fprintf(stderr, "  base must be a 32-bit aligned phys address; range is exactly %u bytes.\n", BUF_SIZE);
}

static int read_file(const char *path, void *buf, size_t n) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) { perror("open backup (read)"); return -1; }
    size_t got = 0;
    while (got < n) {
        ssize_t r = read(fd, (char*)buf + got, n - got);
        if (r <= 0) { if (r < 0) perror("read backup"); close(fd); return -1; }
        got += (size_t)r;
    }
    close(fd);
    return 0;
}

static int write_file(const char *path, const void *buf, size_t n) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) { perror("open backup (write)"); return -1; }
    size_t done = 0;
    while (done < n) {
        ssize_t r = write(fd, (const char*)buf + done, n - done);
        if (r <= 0) { if (r < 0) perror("write backup"); close(fd); return -1; }
        done += (size_t)r;
    }
    if (fsync(fd) != 0) { perror("fsync backup"); close(fd); return -1; }
    close(fd);
    return 0;
}

static size_t file_size(const char *path) {
    struct stat st;
    if (stat(path, &st) != 0) return 0;
    return (size_t)st.st_size;
}

int main(int argc, char **argv) {
    if (argc < 4 || argc > 7) { usage(argv[0]); return 2; }
    char *end = NULL;
    unsigned long base = strtoul(argv[1], &end, 0);
    if (end == argv[1] || *end != '\0') { fprintf(stderr, "bad base address\n"); return 2; }
    if (base & 0x3) { fprintf(stderr, "base must be 4-byte aligned\n"); return 2; }
    const char *mode = argv[2];
    const char *backup = argv[3];
    if (argc >= 5) BAR_ROW = (unsigned)strtoul(argv[4], NULL, 0);
    if (argc >= 6) COL_OFF  = (unsigned)strtoul(argv[5], NULL, 0);
    if (argc >= 7) COLOR   = (uint32_t)strtoul(argv[6], NULL, 0);

    long page_size = sysconf(_SC_PAGESIZE);
    if (page_size <= 0) page_size = 4096;
    unsigned long page_base = base & ~(page_size - 1);
    unsigned long page_off  = base - page_base;
    size_t map_len = BUF_SIZE + page_off;

    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) { perror("open /dev/mem"); return 1; }
    void *map = mmap(NULL, map_len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)page_base);
    if (map == MAP_FAILED) { perror("mmap /dev/mem"); close(fd); return 1; }
    void *ptr = (char*)map + page_off;

    if (strcmp(mode, "paint") == 0) {
        /* Save whole buffer first */
        if (write_file(backup, ptr, BUF_SIZE) != 0) {
            munmap(map, map_len); close(fd); return 1;
        }
        if (file_size(backup) != BUF_SIZE) {
            fprintf(stderr, "backup size mismatch: expected %u, got %zu\n", BUF_SIZE, file_size(backup));
            munmap(map, map_len); close(fd); return 1;
        }
        /* (a) 64-row white bar at row 100 */
        for (unsigned r = BAR_ROW; r < BAR_ROW + BAR_ROWS; r++) {
            uint32_t *row = (uint32_t *)((char*)ptr + r * STRIDE);
            for (unsigned x = 0; x < 1280; x++) row[x] = COLOR;
        }
        /* (b) 32-px white column at byte offset 640 on every row */
        for (unsigned r = 0; r < 720; r++) {
            uint32_t *col = (uint32_t *)((char*)ptr + r * STRIDE + COL_OFF);
            for (unsigned x = 0; x < COL_W; x++) col[x] = COLOR;
        }
        msync(map, map_len, MS_SYNC);
        printf("paint: saved %u bytes to %s; bar_row=%u col_off=%u color=0x%08x\n",
               BUF_SIZE, backup, BAR_ROW, COL_OFF, COLOR);
    } else if (strcmp(mode, "restore") == 0) {
        if (file_size(backup) != BUF_SIZE) {
            fprintf(stderr, "backup size mismatch: expected %u, got %zu\n", BUF_SIZE, file_size(backup));
            munmap(map, map_len); close(fd); return 1;
        }
        /* read backup into temp, then write back */
        void *tmp = malloc(BUF_SIZE);
        if (!tmp) { perror("malloc"); munmap(map, BUF_SIZE); close(fd); return 1; }
        if (read_file(backup, tmp, BUF_SIZE) != 0) {
            free(tmp); munmap(map, BUF_SIZE); close(fd); return 1;
        }
        memcpy(ptr, tmp, BUF_SIZE);
        msync(map, map_len, MS_SYNC);
        /* verify */
        if (memcmp(ptr, tmp, BUF_SIZE) != 0) {
            fprintf(stderr, "restore verify FAILED\n");
            free(tmp); munmap(map, BUF_SIZE); close(fd); return 1;
        }
        free(tmp);
        printf("restore: wrote %u bytes from %s back to 0x%lx; verified by compare.\n",
               BUF_SIZE, backup, base);
    } else {
        fprintf(stderr, "unknown mode: %s (expected paint or restore)\n", mode);
        munmap(map, BUF_SIZE); close(fd); return 2;
    }

    munmap(map, BUF_SIZE);
    close(fd);
    return 0;
}