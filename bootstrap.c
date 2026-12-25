/* SPDX-License-Identifier: GPL-2.0-only
 * Run from the checkout with: tcc -run bootstrap.c [build-directory]
 * Only this first, digest-pinned archive needs a shell-free downloader. */
#define _GNU_SOURCE
#include <errno.h>
#include <limits.h>
#include <netdb.h>
#include <setjmp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include "seed/sha256.c"

static void stop(const char *what)
{
    perror(what);
    exit(1);
}

static FILE *open_file(const char *name, const char *mode)
{
    FILE *f = fopen(name, mode);
    if (!f) stop(name);
    return f;
}

static void directory(const char *name)
{
    if (mkdir(name, 0755) && errno != EEXIST) stop(name);
}

static void run(char **args)
{
    int status;
    pid_t pid = fork();
    if (pid < 0) stop("fork");
    if (!pid) {
        execvp(args[0], args);
        stop(args[0]);
    }
    if (waitpid(pid, &status, 0) != pid || status != 0) {
        fprintf(stderr, "Failed running %s\n", args[0]);
        exit(1);
    }
}

#define ARCHIVE "busybox-1.36.1.tar.bz2"
#define DIGEST "b8cc24c9574d809e7279c3be349795c5d5ceb6fdf19ca709f80cde50e47de314"

static FILE *download(void)
{
    const char *host = "sources.buildroot.net";
    struct addrinfo hints = { .ai_socktype = SOCK_STREAM }, *addresses;
    int err = getaddrinfo(host, "80", &hints, &addresses);
    if (err) {
        fprintf(stderr, "%s: %s\n", host, gai_strerror(err));
        exit(1);
    }
    int fd = -1;
    for (struct addrinfo *p = addresses; p; p = p->ai_next) {
        fd = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
        if (fd < 0) continue;
        if (!connect(fd, p->ai_addr, p->ai_addrlen)) break;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(addresses);
    if (fd < 0) stop(host);
    dprintf(fd, "GET /busybox/" ARCHIVE " HTTP/1.0\r\nHost: %s\r\nConnection: close\r\n\r\n", host);
    FILE *in = fdopen(fd, "r");
    char line[4096];
    if (!in || !fgets(line, sizeof line, in) || !strstr(line, " 200 ")) {
        fprintf(stderr, "Failed to fetch " ARCHIVE " from %s\n", host);
        exit(1);
    }
    while (fgets(line, sizeof line, in) && strcmp(line, "\r\n")) {}
    return in;
}

static int copy_verified(FILE *in)
{
    FILE *out = open_file(ARCHIVE ".part", "wb");
    SHA256_CTX ctx;
    sha256_init(&ctx);
    unsigned char buf[65536], digest[32];
    size_t n, total = 0;
    while ((n = fread(buf, 1, sizeof buf, in))) {
        total += n;
        if (total > 3000000) break;
        if (fwrite(buf, 1, n, out) != n) stop(ARCHIVE);
        sha256_update(&ctx, buf, n);
    }
    if (ferror(in) || fclose(out)) stop(ARCHIVE);
    fclose(in);
    alarm(0);
    sha256_final(&ctx, digest);
    char hex[65];
    for (int i = 0; i < 32; i++) sprintf(hex + 2*i, "%02x", digest[i]);
    if (total > 3000000 || strcmp(hex, DIGEST)) {
        unlink(ARCHIVE ".part");
        return 0;
    }
    if (rename(ARCHIVE ".part", ARCHIVE)) stop("rename");
    return 1;
}

static void fetch(void)
{
    FILE *in = fopen("../third_party/" ARCHIVE, "rb");
    if (in) {
        if (copy_verified(in)) {
            fprintf(stderr, "Using third_party/" ARCHIVE "\n");
            return;
        }
        fprintf(stderr, "Skipping third_party/" ARCHIVE " (LFS pointer or checksum mismatch)\n");
    }
    in = fopen(ARCHIVE, "rb");
    if (!in) {
        const char *dist = getenv("DISTFILES");
        char *path;
        if (!dist || !*dist) dist = "/var/cache/distfiles";
        asprintf(&path, "%s%s/" ARCHIVE, *dist == '/' ? "" : "../", dist);
        in = fopen(path, "rb");
        free(path);
    }
    if (!in) {
        alarm(180);
        in = download();
    }
    if (!copy_verified(in)) {
        fprintf(stderr, "Bad SHA-256 for " ARCHIVE "\n");
        exit(1);
    }
}

/* Adapt the BusyBox decoder to libc. The entire input is verified before use. */
#define FAST_FUNC
#define xzalloc(n) calloc(1, n)
#define malloc_or_warn malloc
#define xfunc_die() stop("bunzip")
static void crc32_filltable(uint32_t *table, int unused)
{
    for (unsigned i = 0; i < 256; i++) {
        uint32_t x = i << 24;
        for (int j = 0; j < 8; j++)
            x = (x << 1) ^ ((x >> 31) ? 0x04c11db7u : 0);
        table[i] = x;
    }
}
#include "seed/bunzip.c"

static void unpack(void)
{
    FILE *in = open_file(ARCHIVE, "rb");
    unsigned char *data = malloc(3000000);
    int len = fread(data, 1, 3000000, in);
    fclose(in);
    bunzip_data *bd;
    jmp_buf jump;
    if (setjmp(jump) || start_bunzip(&jump, &bd, -1, data + 2, len - 2)) stop("bunzip");
    const int limit = 40000000;
    char *tar = malloc(limit);
    int left = read_bunzip(bd, tar, limit);
    if (left < 1) stop("tar size");
    dealloc_bunzip(bd);
    free(data);
    for (char *p = tar; p + 512 <= tar + limit - left && *p; ) {
        size_t size = strtoul(p + 124, NULL, 8);
        if (p[156] == '5') directory(p);
        if (p[156] == '0' || !p[156]) {
            FILE *out = open_file(p, "wb");
            if (fwrite(p + 512, 1, size, out) != size || fclose(out)) stop(p);
        }
        p += 512 + ((size + 511) / 512) * 512;
    }
    free(tar);
}

static void configure(void)
{
    FILE *opts = open_file("seed/options", "r");
    FILE *out = open_file("include/autoconf.h", "w");
    char line[1024];
    fprintf(out, "#define AUTOCONF_TIMESTAMP \"\"\n");
    while (fgets(line, sizeof line, opts)) {
        line[strcspn(line, "\n")] = 0;
        char *value = strchr(line, ' ');
        if (value) {
            *value++ = 0;
            fprintf(out, "#define CONFIG_%s %s\n", line, value);
        }
        fprintf(out, "#define ENABLE_%s %d\n", line, value != NULL);
        fprintf(out, "#define IF_%s(...) %s\n", line, value ? "__VA_ARGS__" : "");
        fprintf(out, "#define IF_NOT_%s(...) %s\n", line, value ? "" : "__VA_ARGS__");
    }
    fclose(opts);
    fclose(out);
    out = open_file("include/common_bufsiz.h", "w");
    fputs("enum { COMMON_BUFSIZE=1024 };\nextern char bb_common_bufsiz1[];\n"
          "#define setup_common_bufsiz() ((void)0)\n", out);
    fclose(out);
    out = open_file("include/NUM_APPLETS.h", "w");
    fputs("#define NUM_APPLETS 71\n", out);
    fclose(out);
    fclose(open_file("include/usage_compressed.h", "w"));

    /* TCC needs explicit packing for this nested gzip header. */
    const char *gzip = "archival/libarchive/decompress_gunzip.c";
    FILE *in = open_file(gzip, "r");
    out = open_file("gzip.tmp", "w");
    int number = 0;
    while (fgets(line, sizeof line, in)) {
        number++;
        if (number == 1144) fputs("#pragma pack(push,1)\n", out);
        if (number == 1151) fputs("#pragma pack(pop)\n", out);
        fputs(line, out);
    }
    fclose(in);
    fclose(out);
    if (rename("gzip.tmp", gzip)) stop(gzip);
}

static int on_path(const char *name)
{
    char *dirs = strdup(getenv("PATH") ?: "");
    char *next = dirs, *dir;
    int found = 0;
    while ((dir = strsep(&next, ":"))) {
        char *file;
        if (*dir != '/') continue;
        asprintf(&file, "%s/%s", dir, name);
        found = !access(file, X_OK);
        free(file);
        if (found) break;
    }
    free(dirs);
    return found;
}

static int equipped(void)
{
    const char *tools[] = {
        "bash", "sh", "tar", "gzip", "awk", "sed", "grep", "flock", "xargs",
        "sha256sum", "mkdir", "cp", "mv", "rm", "ln", "chmod", "uname",
        "dirname", "mktemp", "ls", "tail", "date", "env", NULL
    };
    for (int i = 0; tools[i]; i++)
        if (!on_path(tools[i])) return 0;
    if (!on_path("wget") && !on_path("curl")) return 0;
    if (on_path("clang") && on_path("ld.lld") && on_path("llvm-ar") && !getenv("FROM_SOURCE"))
        return 1;
    return on_path("make") && on_path("m4") && on_path("xz") && on_path("bzip2");
}

int main(int argc, char **argv)
{
    char *root = getcwd(NULL, 0);
    if (argc > 2 || !root) {
        fprintf(stderr, "Usage: tcc -run bootstrap.c [build-directory]\n");
        return 2;
    }
    if (equipped()) {
        execlp("bash", "bash", "./bootstrap.sh", argv[1], NULL);
        stop("bash");
    }
    directory(".seed");
    if (chdir(".seed")) stop(".seed");
    char *base = getcwd(NULL, 0);
    directory("bin");
    if (!access("bin/busybox", X_OK)) goto ready;
    fprintf(stderr, "Checking " ARCHIVE "\n");
    fetch();
    unpack();
    if (chdir("busybox-1.36.1")) stop("BusyBox sources");
    char *headers;
    asprintf(&headers, "%s/seed", root);
    if (symlink(headers, "seed") && errno != EEXIST) stop("seed");
    configure();
    char *args[512] = {
        "tcc", "-w", "-funsigned-char", "-Iinclude", "-Ilibbb", "-Iseed",
        "-include", "include/autoconf.h", "-D_GNU_SOURCE", "-DNDEBUG",
        "-D_LARGEFILE_SOURCE", "-D_LARGEFILE64_SOURCE", "-D_FILE_OFFSET_BITS=64",
        "-DBB_VER=\"1.36.1\"", "-o", "../bin/busybox", "-lm"
    };
    int i = 0;
    while (args[i]) i++;
    FILE *list = open_file("seed/sources", "r");
    char name[256];
    while (fscanf(list, "%255s", name) == 1 && i < 510) args[i++] = strdup(name);
    fclose(list);
    run(args);
    if (chdir(base)) stop(base);
ready:
    run((char *[]){"bin/busybox", "--install", "-s", "bin", NULL});
    if (chdir(root)) stop(root);
    char *path;
    asprintf(&path, "%s%s%s/bin", getenv("PATH") ?: "", getenv("PATH") ? ":" : "", base);
    setenv("PATH", path, 1);
    execl(".seed/bin/ash", "ash", "seed/start.sh", argv[1], NULL);
    stop("ash");
}
