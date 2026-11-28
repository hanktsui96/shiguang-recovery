/* SPDX-License-Identifier: GPL-2.0-or-later
 * Read-only mapping hints. A mapping never proves a content match by itself.
 * Input: absolute UTF-8 paths, NUL separated. Output: one JSON record per path.
 */
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <errno.h>
#include <stdint.h>
#include <inttypes.h>

typedef struct { int64_t logical, physical, length; } Extent;
static int same(const struct stat *a, const struct stat *b) {
  return a->st_size==b->st_size && a->st_ino==b->st_ino &&
    a->st_mtimespec.tv_sec==b->st_mtimespec.tv_sec && a->st_mtimespec.tv_nsec==b->st_mtimespec.tv_nsec;
}
int main(void) {
  char *path=NULL; size_t capacity=0, index=0; ssize_t read;
  while((read=getdelim(&path,&capacity,0,stdin))>0) {
    int error=0,fd=-1; struct stat before={0},after={0};
    Extent *extents=NULL; size_t count=0,allocated=0;
    if(path[0]!='/') error=EINVAL;
    else if((fd=open(path,O_RDONLY|O_NOFOLLOW))<0) error=errno;
    else if(fstat(fd,&before)!=0) error=errno;
    else if(!S_ISREG(before.st_mode)) error=EINVAL;
    else {
      int64_t offset=0;
      while(offset<before.st_size) {
        if(count>=100000) {error=E2BIG;break;}
        struct log2phys map={0};
        map.l2p_devoffset=offset; map.l2p_contigbytes=before.st_size-offset;
        if(fcntl(fd,F_LOG2PHYS_EXT,&map)!=0){error=errno;break;}
        int64_t length=map.l2p_contigbytes;
        if(length<=0){error=ENOTSUP;break;}
        if(length>before.st_size-offset)length=before.st_size-offset;
        if(map.l2p_devoffset>=0) {
          if(count==allocated) {
            size_t next=allocated?allocated*2:8;
            Extent *memory=realloc(extents,next*sizeof(Extent));
            if(!memory){error=ENOMEM;break;}extents=memory;allocated=next;
          }
          extents[count++]=(Extent){offset,map.l2p_devoffset,length};
        }
        offset+=length;
      }
      if(fstat(fd,&after)!=0 || !same(&before,&after)) {error=ESTALE;count=0;}
    }
    if(fd>=0)close(fd);
    int64_t mtime=(int64_t)before.st_mtimespec.tv_sec*1000000000+before.st_mtimespec.tv_nsec;
    printf("{\"index\":%zu,\"error\":%d,\"size\":%lld,\"mtime\":%lld,\"inode\":%llu,\"extents\":[",index++,error,(long long)before.st_size,(long long)mtime,(unsigned long long)before.st_ino);
    for(size_t i=0;i<count;i++)printf("%s[%lld,%lld,%lld]",i?",":"",(long long)extents[i].logical,(long long)extents[i].physical,(long long)extents[i].length);
    puts("]}");fflush(stdout);free(extents);
  }
  free(path);return ferror(stdin)?1:0;
}
