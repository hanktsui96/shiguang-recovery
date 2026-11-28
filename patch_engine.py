#!/usr/bin/env python3
"""Minimal PhotoRec 7.2 integration patches; never change the carving algorithms."""
from pathlib import Path

root = Path(__file__).resolve().parent / "vendor/testdisk-7.2/src"


def replace(name, before, after):
    path = root / name
    contents = path.read_text()
    if after in contents:
        return
    if contents.count(before) != 1:
        raise SystemExit(f"Patch context mismatch: {name}")
    path.write_text(contents.replace(before, after))


progress = r'''
/* Shiguang integration, 2026: structured progress for a native, headless UI. */
static void shiguang_progress(const struct ph_param *p, unsigned int pass,
    uint64_t offset, time_t now)
{
  printf("{\"event\":\"progress\",\"pass\":%u,\"offset\":%llu,\"total\":%llu,\"found\":%u,\"elapsed\":%llu}\n",
      pass, (unsigned long long)(offset-p->partition->part_offset),
      (unsigned long long)p->partition->part_size, p->file_nbr,
      (unsigned long long)(now-p->real_start_time));
  fflush(stdout);
}
'''
for name in ("psearchn.c", "phbs.c", "phbf.c"):
    path = root / name
    contents = path.read_text()
    if "static void shiguang_progress" not in contents:
        marker = "extern int need_to_stop;"
        assert contents.count(marker) == 1, name
        path.write_text(contents.replace(marker, marker + "\n" + progress))

replace("psearchn.c", "          previous_time=current_time;\n#ifdef HAVE_NCURSES",
        "          previous_time=current_time;\n          shiguang_progress(params, params->pass, offset, current_time);\n#ifdef HAVE_NCURSES")
replace("phbs.c", "#ifdef HAVE_NCURSES\n      {\n        time_t current_time;",
        "      {\n        time_t now=time(NULL);\n        if(now>previous_time) {\n          previous_time=now;\n          shiguang_progress(params, 0, offset, now);\n        }\n      }\n#ifdef HAVE_NCURSES\n      {\n        time_t current_time;")
replace("phbf.c", "\t  previous_time=current_time;\n#ifdef HAVE_NCURSES",
        "\t  previous_time=current_time;\n          shiguang_progress(params, params->pass, file_recovery->location.start, current_time);\n#ifdef HAVE_NCURSES")

for name in ("psearchn.c", "phbs.c"):
    replace(name,
        "if(params->disk->pread(params->disk, buffer, READ_SIZE, offset) != READ_SIZE)\n      {\n#ifdef HAVE_NCURSES",
        'if(params->disk->pread(params->disk, buffer, READ_SIZE, offset) != READ_SIZE)\n      {\n'
        '        if(offset + READ_SIZE <= params->disk->disk_size) {\n'
        '          printf("{\\\"event\\\":\\\"read_error\\\",\\\"offset\\\":%llu}\\n", (unsigned long long)offset);\n'
        '          fflush(stdout);\n          need_to_stop=1;\n        }\n#ifdef HAVE_NCURSES')

# /dev/fd on Darwin can re-check raw-device Unix permissions when opened.
# Duplicate the already-authorized read-only capability instead of reopening
# its path after uid drop. Never accept a writable inherited descriptor.
replace("hdaccess.c", '''  if((testdisk_mode&TESTDISK_O_RDWR)==TESTDISK_O_RDWR)
  {
    mode=O_RDWR|O_EXCL|mode_basic;''', '''  if(strcmp(device, "/dev/fd/0")==0 && getenv("SHIGUANG_UID")!=NULL)
  {
    int inherited_mode=fcntl(STDIN_FILENO, F_GETFL);
    if(inherited_mode<0 || (inherited_mode&O_ACCMODE)!=O_RDONLY)
    {
      errno=EACCES;
      return NULL;
    }
    hd_h=dup(STDIN_FILENO);
    if(hd_h<0)
      return NULL;
    testdisk_mode&=~TESTDISK_O_RDWR;
    try_readonly=0;
  }
  if(hd_h<0 && (testdisk_mode&TESTDISK_O_RDWR)==TESTDISK_O_RDWR)
  {
    mode=O_RDWR|O_EXCL|mode_basic;''')

replace("phrecn.c", "  free(params->file_stats);\n  params->file_stats=NULL;",
    '  printf("{\\\"event\\\":\\\"result\\\",\\\"ok\\\":%s,\\\"stopped\\\":%s,\\\"files\\\":%u,\\\"code\\\":%d}\\n",\n'
    '      ind_stop==PSTATUS_OK ? "true" : "false", ind_stop==PSTATUS_STOP ? "true" : "false", params->file_nbr, ind_stop);\n'
    '  fflush(stdout);\n  free(params->file_stats);\n  params->file_stats=NULL;')

# The privileged engine opens its one source O_RDONLY, then irrevocably drops
# root before creating logs, session files, or recovered output. No chmod/chown
# of the source, no installed root service, no privileged output traversal.
replace("phmain.c", "#include <errno.h>\n", "#include <errno.h>\n#include <grp.h>\n")
replace("phmain.c", '''  if(need_to_stop==1)
  {
    action.sa_handler=SIG_DFL;
    sigaction(sig,&action,NULL);
    kill(0, sig);
    return ;
  }''', '''  if(need_to_stop==1)
  {
    /* Shiguang: cancellation is idempotent; never signal the parent's group. */
    return ;
  }''')
replace("phmain.c", "  /*@ assert valid_ph_param(&params); */\n#if defined(ENABLE_DFXML)", r'''  /* Shiguang: the source descriptor is already open read-only at this point. */
  if(geteuid()==0 && getenv("SHIGUANG_UID")!=NULL)
  {
    char *end_uid=NULL, *end_gid=NULL;
    const char *gid_text=getenv("SHIGUANG_GID");
    unsigned long uid=strtoul(getenv("SHIGUANG_UID"), &end_uid, 10);
    unsigned long gid=gid_text ? strtoul(gid_text, &end_gid, 10) : 0;
    if(list_disk==NULL || uid==0 || uid>0x7fffffffUL || gid>0x7fffffffUL ||
        end_uid==NULL || *end_uid!='\0' || gid_text==NULL || end_gid==NULL || *end_gid!='\0' ||
        setgroups(0, NULL)!=0 || setgid((gid_t)gid)!=0 || setuid((uid_t)uid)!=0 || geteuid()==0)
    {
      fprintf(stderr, "Unable to drop administrator privileges safely.\n");
      return 1;
    }
  }
  /*@ assert valid_ph_param(&params); */
#if defined(ENABLE_DFXML)''')
print("PhotoRec integration patches applied.")
