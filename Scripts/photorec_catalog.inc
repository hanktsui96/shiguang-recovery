/* SPDX-License-Identifier: GPL-2.0-or-later
 * Included by PhotoRec's photorec.c. The carver already records every data
 * run. Give its validators a seekable view of those runs instead of a file
 * containing a second copy of the source bytes.
 */
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#include <fcntl.h>
#include <sys/stat.h>
#endif

int sg_catalog_enabled(void)
{
  static int enabled = -1;
  if (enabled < 0) {
    const char *mode = getenv("SHIGUANG_CATALOG");
    enabled = mode != NULL && strcmp(mode, "1") == 0;
  }
  return enabled;
}

#ifdef __APPLE__
struct sg_catalog_stream {
  disk_t *disk;
  const file_recovery_t *file;
  uint64_t pos;
  uint64_t cached_offset;
  unsigned int cached_size;
  char cache[16384];
};

static FILE *sg_catalog_output;
static uint64_t *sg_existing_sizes;
static size_t sg_existing_count;
static int sg_catalog_failed;
extern int need_to_stop;

static void sg_catalog_error(const char *event, uint64_t offset)
{
  if (!sg_catalog_failed) {
    printf("{\"event\":\"%s\",\"offset\":%llu}\n", event, (unsigned long long)offset);
    fflush(stdout);
  }
  sg_catalog_failed = 1;
  need_to_stop = 1;
}

static int sg_catalog_read(void *cookie, char *buffer, int count)
{
  struct sg_catalog_stream *stream = cookie;
  const struct td_list_head *node;
  uint64_t skip = stream->pos;
  int done = 0;
  if (sg_catalog_failed) { errno = EIO; return -1; }
  td_list_for_each(node, &stream->file->location.list) {
    const alloc_list_t *run = td_list_entry_const(node, const alloc_list_t, list);
    const uint64_t length = run->end - run->start + 1;
    if (run->data == 0) continue;
    if (skip >= length) { skip -= length; continue; }
    const uint64_t offset = run->start + skip;
    const uint64_t available = length - skip;
    const int n = available < (uint64_t)(count - done) ? (int)available : count - done;
    const uint64_t disk_size = stream->disk->disk_size;
    if (offset > disk_size || (uint64_t)n > disk_size - offset) break;
    if (n < 4096 && (offset < stream->cached_offset || offset - stream->cached_offset + (uint64_t)n > stream->cached_size)) {
      const uint64_t max = available < disk_size - offset ? available : disk_size - offset;
      const unsigned int bytes = max < sizeof(stream->cache) ? (unsigned int)max : (unsigned int)sizeof(stream->cache);
      const int read = stream->disk->pread(stream->disk, stream->cache, bytes, offset);
      stream->cached_offset = offset;
      stream->cached_size = read > 0 ? (unsigned int)read : 0;
    }
    if (offset >= stream->cached_offset && offset - stream->cached_offset + (uint64_t)n <= stream->cached_size) {
      memcpy(buffer + done, stream->cache + (offset - stream->cached_offset), (size_t)n);
    } else if (stream->disk->pread(stream->disk, buffer + done, (unsigned int)n, offset) != n) {
      sg_catalog_error("read_error", offset);
      errno = EIO;
      return -1;
    }
    stream->pos += (uint64_t)n;
    done += n;
    skip = 0;
    if (done == count) break;
  }
  return done;
}

static fpos_t sg_catalog_seek(void *cookie, fpos_t offset, int whence)
{
  struct sg_catalog_stream *stream = cookie;
  uint64_t base = 0;
  if (whence == SEEK_CUR) base = stream->pos;
  else if (whence == SEEK_END) {
    const struct td_list_head *node;
    td_list_for_each(node, &stream->file->location.list) {
      const alloc_list_t *run = td_list_entry_const(node, const alloc_list_t, list);
      if (run->data != 0) base += run->end - run->start + 1;
    }
  } else if (whence != SEEK_SET) { errno = EINVAL; return -1; }
  if (base > INT64_MAX || offset < -(int64_t)base || offset > INT64_MAX - (int64_t)base) {
    errno = EINVAL;
    return -1;
  }
  stream->pos = (uint64_t)((int64_t)base + offset);
  return (fpos_t)stream->pos;
}

static int sg_catalog_close(void *cookie)
{
  free(cookie);
  return 0;
}

FILE *sg_catalog_open(disk_t *disk, const file_recovery_t *file)
{
  struct sg_catalog_stream *stream = calloc(1, sizeof(*stream));
  FILE *handle;
  if (stream == NULL) return NULL;
  stream->disk = disk;
  stream->file = file;
  handle = funopen(stream, sg_catalog_read, NULL, sg_catalog_seek, sg_catalog_close);
  if (handle == NULL) free(stream);
  else setvbuf(handle, NULL, _IONBF, 0);
  return handle;
}

int sg_catalog_start(void)
{
  struct stat info;
  int fd = open("existing-sizes.bin", O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
  if (fd < 0) return 0;
  FILE *sizes = fdopen(fd, "rb");
  if (sizes == NULL) { close(fd); return 0; }
  const int valid = fstat(fd, &info) == 0 && S_ISREG(info.st_mode) && info.st_size >= 0 &&
    info.st_size <= 64 * 1024 * 1024 && info.st_size % sizeof(uint64_t) == 0;
  if (!valid) { fclose(sizes); return 0; }
  sg_existing_count = (size_t)info.st_size / sizeof(uint64_t);
  if (sg_existing_count > 0) {
    sg_existing_sizes = malloc((size_t)info.st_size);
    if (sg_existing_sizes == NULL || fread(sg_existing_sizes, sizeof(uint64_t), sg_existing_count, sizes) != sg_existing_count) {
      fclose(sizes);
      return 0;
    }
  }
  fclose(sizes);
  fd = open("candidates.jsonl", O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
  if (fd < 0) return 0;
  sg_catalog_output = fdopen(fd, "a");
  if (sg_catalog_output == NULL) close(fd);
  return sg_catalog_output != NULL;
}

static int sg_maybe_existing(uint64_t size)
{
  size_t lo = 0, hi = sg_existing_count;
  while (lo < hi) {
    const size_t mid = lo + (hi - lo) / 2;
    if (sg_existing_sizes[mid] == size) return 1;
    if (sg_existing_sizes[mid] < size) lo = mid + 1;
    else hi = mid;
  }
  return 0;
}

static void sg_hex(const unsigned char *digest, char *text)
{
  const char *hex = "0123456789abcdef";
  for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) {
    text[i * 2] = hex[digest[i] >> 4];
    text[i * 2 + 1] = hex[digest[i] & 15];
  }
  text[CC_SHA256_DIGEST_LENGTH * 2] = '\0';
}

void sg_catalog_record(const file_recovery_t *file, disk_t *disk)
{
  const struct td_list_head *node;
  const char *name = strrchr(file->filename, '/');
  uint64_t remaining = file->file_size;
  unsigned int count = 0;
  if (sg_catalog_failed || sg_catalog_output == NULL || name == NULL || remaining == 0) return;
  ++name;
  if (!*name || strlen(name) > 128 || strspn(name, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-") != strlen(name)) return;
  /* Limit individual journal rows, bound all ranges, and check that the
   * validated byte count really is backed by the source runs. */
  td_list_for_each(node, &file->location.list) {
    const alloc_list_t *run = td_list_entry_const(node, const alloc_list_t, list);
    if (run->data == 0) continue;
    const uint64_t available = run->end - run->start + 1;
    const uint64_t n = available < remaining ? available : remaining;
    if (run->start > disk->disk_size || n > disk->disk_size - run->start || ++count > 8192) return;
    remaining -= n;
    if (remaining == 0) break;
  }
  if (remaining != 0 || count == 0) return;
  struct sg_catalog_stream stream = { .disk = disk, .file = file };
  unsigned char digest[CC_SHA256_DIGEST_LENGTH];
  char sample[CC_SHA256_DIGEST_LENGTH * 2 + 1], full[CC_SHA256_DIGEST_LENGTH * 2 + 1];
  char buffer[65536];
  CC_SHA256_CTX sha;
  const int sample_size = file->file_size < 4096 ? (int)file->file_size : 4096;
  const uint64_t tail = file->file_size - (uint64_t)sample_size;
  const uint64_t positions[] = { 0, tail / 2, tail };
  CC_SHA256_Init(&sha);
  for (int i = 0; i < 3; ++i) {
    stream.pos = positions[i];
    if (sg_catalog_read(&stream, buffer, sample_size) != sample_size) return;
    CC_SHA256_Update(&sha, buffer, (CC_LONG)sample_size);
  }
  CC_SHA256_Final(digest, &sha);
  sg_hex(digest, sample);
  full[0] = '\0';
  if (sg_maybe_existing(file->file_size)) {
    stream.pos = 0;
    CC_SHA256_Init(&sha);
    while (stream.pos < file->file_size && !need_to_stop) {
      const uint64_t left = file->file_size - stream.pos;
      const int bytes = left < sizeof(buffer) ? (int)left : (int)sizeof(buffer);
      if (sg_catalog_read(&stream, buffer, bytes) != bytes) return;
      CC_SHA256_Update(&sha, buffer, (CC_LONG)bytes);
    }
    if (stream.pos == file->file_size) {
      CC_SHA256_Final(digest, &sha);
      sg_hex(digest, full);
    }
  }
  if (fprintf(sg_catalog_output, "{\"name\":\"%s\",\"size\":%llu,\"time\":%lld,\"sample\":\"%s\",\"digest\":\"%s\",\"runs\":[",
      name, (unsigned long long)file->file_size, (long long)file->time, sample, full) < 0) goto failed;
  remaining = file->file_size;
  count = 0;
  td_list_for_each(node, &file->location.list) {
    const alloc_list_t *run = td_list_entry_const(node, const alloc_list_t, list);
    if (run->data == 0) continue;
    const uint64_t available = run->end - run->start + 1;
    const uint64_t n = available < remaining ? available : remaining;
    if (fprintf(sg_catalog_output, "%s{\"offset\":%llu,\"length\":%llu}", count++ ? "," : "",
        (unsigned long long)run->start, (unsigned long long)n) < 0) goto failed;
    remaining -= n;
    if (remaining == 0) break;
  }
  if (fputs("]}\n", sg_catalog_output) >= 0 && fflush(sg_catalog_output) == 0) return;
failed:
  sg_catalog_error("catalog_error", file->location.start);
}

void sg_catalog_finish(void)
{
  if (sg_catalog_output != NULL) { fclose(sg_catalog_output); sg_catalog_output = NULL; }
  free(sg_existing_sizes);
  sg_existing_sizes = NULL;
  sg_existing_count = 0;
}
#else
int sg_catalog_start(void) { errno = ENOTSUP; return 0; }
FILE *sg_catalog_open(disk_t *disk, const file_recovery_t *file) { (void)disk; (void)file; errno = ENOTSUP; return NULL; }
void sg_catalog_record(const file_recovery_t *file, disk_t *disk) { (void)file; (void)disk; }
void sg_catalog_finish(void) {}
#endif
