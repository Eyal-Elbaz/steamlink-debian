#define _POSIX_C_SOURCE 200809L
#define _FILE_OFFSET_BITS 64

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/time.h>
#include <unistd.h>

_Static_assert(sizeof(off_t) >= 8, "64-bit /dev/mem offsets are required");

static volatile sig_atomic_t timed_out;

static void handle_timeout(int signal_number)
{
    (void)signal_number;
    timed_out = 1;
}

static int parse_u64(const char *text, int base, uint64_t *value)
{
    char *end = NULL;
    unsigned long long parsed;

    errno = 0;
    parsed = strtoull(text, &end, base);
    if (errno != 0 || end == text || *end != '\0') {
        return -1;
    }

    *value = (uint64_t)parsed;
    return 0;
}

static int set_timeout(uint64_t timeout_ms)
{
    struct itimerval timer;

    memset(&timer, 0, sizeof(timer));
    timer.it_value.tv_sec = (time_t)(timeout_ms / 1000);
    timer.it_value.tv_usec = (suseconds_t)((timeout_ms % 1000) * 1000);
    if (setitimer(ITIMER_REAL, &timer, NULL) != 0) {
        perror("setitimer");
        return -1;
    }
    return 0;
}

static void clear_timeout(void)
{
    const struct itimerval timer = {0};
    setitimer(ITIMER_REAL, &timer, NULL);
}

static int write_all(const void *buffer, size_t length)
{
    const unsigned char *bytes = buffer;
    size_t written = 0;

    while (written < length) {
        ssize_t result;

        if (timed_out) {
            fprintf(stderr, "Dump timed out while writing to stdout.\n");
            return -1;
        }
        result = write(STDOUT_FILENO, bytes + written, length - written);
        if (result < 0 && errno == EINTR) {
            if (timed_out) {
                fprintf(stderr, "Dump timed out while writing to stdout.\n");
                return -1;
            }
            continue;
        }
        if (result <= 0) {
            if (result == 0) {
                errno = EIO;
            }
            perror("write stdout");
            return -1;
        }
        written += (size_t)result;
    }
    return 0;
}

static int dump_range(uint64_t address, uint64_t length)
{
    enum { DUMP_CHUNK_SIZE = 4096, DUMP_TIMEOUT_MS = 30000 };
    uint32_t words[DUMP_CHUNK_SIZE / sizeof(uint32_t)];
    struct sigaction action;
    uint64_t done = 0;
    long system_page_size;
    uint64_t page_size;
    int fd;

    if (length == 0 || address % sizeof(uint32_t) != 0 ||
        length % sizeof(uint32_t) != 0 || address > UINT64_MAX - length ||
        length > SIZE_MAX) {
        fprintf(stderr, "Dump address/length must be nonzero, 32-bit aligned, and non-overflowing.\n");
        return 2;
    }
    if (address + length > (uint64_t)INT64_MAX) {
        fprintf(stderr, "Dump address exceeds the mmap file-offset range.\n");
        return 2;
    }

    system_page_size = sysconf(_SC_PAGESIZE);
    if (system_page_size <= 0) {
        perror("sysconf(_SC_PAGESIZE)");
        return 1;
    }
    page_size = (uint64_t)system_page_size;

    fd = open("/dev/mem", O_RDONLY | O_SYNC);
    if (fd < 0) {
        perror("open /dev/mem");
        return 1;
    }

    memset(&action, 0, sizeof(action));
    action.sa_handler = handle_timeout;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGALRM, &action, NULL) != 0) {
        perror("sigaction");
        close(fd);
        return 1;
    }
    timed_out = 0;
    if (set_timeout(DUMP_TIMEOUT_MS) != 0) {
        close(fd);
        return 1;
    }

    while (done < length) {
        uint64_t current_address = address + done;
        uint64_t remaining = length - done;
        size_t chunk_length = remaining < DUMP_CHUNK_SIZE ?
            (size_t)remaining : DUMP_CHUNK_SIZE;
        uint64_t map_offset = current_address - current_address % page_size;
        uint64_t delta = current_address - map_offset;
        size_t map_length = (size_t)(delta + chunk_length);
        void *mapping;
        volatile uint32_t *source;
        size_t word_count = chunk_length / sizeof(uint32_t);
        size_t i;

        if (timed_out) {
            fprintf(stderr, "Dump timed out after %" PRIu64 " of %" PRIu64 " bytes.\n",
                    done, length);
            clear_timeout();
            close(fd);
            return 3;
        }

        mapping = mmap(NULL, map_length, PROT_READ, MAP_SHARED, fd, (off_t)map_offset);
        if (mapping == MAP_FAILED) {
            perror("mmap /dev/mem");
            clear_timeout();
            close(fd);
            return 1;
        }

        source = (volatile uint32_t *)((unsigned char *)mapping + delta);
        for (i = 0; i < word_count; i++) {
            if (timed_out) {
                fprintf(stderr, "Dump timed out after %" PRIu64 " of %" PRIu64 " bytes.\n",
                        done, length);
                munmap(mapping, map_length);
                clear_timeout();
                close(fd);
                return 3;
            }
            words[i] = source[i];
        }

        if (munmap(mapping, map_length) != 0) {
            perror("munmap /dev/mem");
            clear_timeout();
            close(fd);
            return 1;
        }
        if (write_all(words, chunk_length) != 0) {
            clear_timeout();
            close(fd);
            return timed_out ? 3 : 1;
        }
        done += chunk_length;
    }

    clear_timeout();
    close(fd);
    return timed_out ? 3 : 0;
}

int main(int argc, char **argv)
{
    uint64_t address;
    uint64_t words;
    uint64_t timeout_ms;
    uint64_t byte_count;
    uint64_t page_size;
    uint64_t map_offset;
    uint64_t delta;
    uint64_t map_length;
    struct sigaction action;
    struct itimerval timer;
    volatile uint32_t *registers;
    void *mapping;
    long system_page_size;
    int fd;
    uint64_t i;

    if (argc == 4 && strcmp(argv[1], "--dump") == 0) {
        uint64_t dump_address;
        uint64_t dump_length;

        if (parse_u64(argv[2], 0, &dump_address) != 0 ||
            parse_u64(argv[3], 0, &dump_length) != 0) {
            fprintf(stderr, "Usage: %s --dump <address> <length>\n", argv[0]);
            return 2;
        }
        return dump_range(dump_address, dump_length);
    }

    if (argc != 4 ||
        parse_u64(argv[1], 0, &address) != 0 ||
        parse_u64(argv[2], 10, &words) != 0 ||
        parse_u64(argv[3], 10, &timeout_ms) != 0 ||
        address % sizeof(uint32_t) != 0 ||
        words == 0 || words > 4096 ||
        timeout_ms == 0 || timeout_ms > 600000 ||
        words > UINT64_MAX / sizeof(uint32_t)) {
        fprintf(stderr, "Usage: %s <aligned-address> <word-count> <timeout-ms>\n", argv[0]);
        return 2;
    }

    byte_count = words * sizeof(uint32_t);
    if (address > UINT64_MAX - byte_count) {
        fprintf(stderr, "Address range overflows.\n");
        return 2;
    }

    system_page_size = sysconf(_SC_PAGESIZE);
    if (system_page_size <= 0) {
        perror("sysconf(_SC_PAGESIZE)");
        return 1;
    }
    page_size = (uint64_t)system_page_size;
    map_offset = address - address % page_size;
    delta = address - map_offset;
    map_length = delta + byte_count;

    fd = open("/dev/mem", O_RDONLY | O_SYNC);
    if (fd < 0) {
        perror("open /dev/mem");
        return 1;
    }

    mapping = mmap(NULL, (size_t)map_length, PROT_READ, MAP_SHARED, fd, (off_t)map_offset);
    if (mapping == MAP_FAILED) {
        perror("mmap /dev/mem");
        close(fd);
        return 1;
    }
    registers = (volatile uint32_t *)((unsigned char *)mapping + delta);

    memset(&action, 0, sizeof(action));
    action.sa_handler = handle_timeout;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGALRM, &action, NULL) != 0) {
        perror("sigaction");
        munmap(mapping, (size_t)map_length);
        close(fd);
        return 1;
    }
    memset(&timer, 0, sizeof(timer));
    timer.it_value.tv_sec = (time_t)(timeout_ms / 1000);
    timer.it_value.tv_usec = (suseconds_t)((timeout_ms % 1000) * 1000);
    if (setitimer(ITIMER_REAL, &timer, NULL) != 0) {
        perror("setitimer");
        munmap(mapping, (size_t)map_length);
        close(fd);
        return 1;
    }

    for (i = 0; i < words; i++) {
        uint32_t value;

        if (timed_out) {
            fprintf(stderr, "Read timed out after %" PRIu64 " of %" PRIu64 " words.\n", i, words);
            setitimer(ITIMER_REAL, &(struct itimerval){0}, NULL);
            munmap(mapping, (size_t)map_length);
            close(fd);
            return 3;
        }
        value = registers[i];
        if (printf("0x%08" PRIx64 " 0x%08" PRIx32 "\n",
                   address + i * sizeof(uint32_t), value) < 0) {
            perror("printf");
            setitimer(ITIMER_REAL, &(struct itimerval){0}, NULL);
            munmap(mapping, (size_t)map_length);
            close(fd);
            return 1;
        }
    }

    setitimer(ITIMER_REAL, &(struct itimerval){0}, NULL);
    munmap(mapping, (size_t)map_length);
    close(fd);
    return timed_out ? 3 : 0;
}
