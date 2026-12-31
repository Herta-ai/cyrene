#if !defined(_WIN32) && !defined(__APPLE__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif

#include <moonbit.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#ifndef CREATE_NO_WINDOW
#define CREATE_NO_WINDOW 0x08000000
#endif
#ifndef DETACHED_PROCESS
#define DETACHED_PROCESS 0x00000008
#endif
#ifndef CREATE_NEW_PROCESS_GROUP
#define CREATE_NEW_PROCESS_GROUP 0x00000200
#endif
#ifndef FILE_APPEND_DATA
#define FILE_APPEND_DATA 0x0004
#endif
#ifndef FILE_SHARE_DELETE
#define FILE_SHARE_DELETE 0x00000004
#endif
#ifndef MOVEFILE_REPLACE_EXISTING
#define MOVEFILE_REPLACE_EXISTING 0x00000001
#endif
typedef BOOLEAN (WINAPI *CyreneRtlGenRandomFn)(PVOID, ULONG);
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif
#endif

static uint64_t cyrene_rng_counter = 0x9E3779B97F4A7C15ULL;

static uint64_t cyrene_xorshift64(uint64_t *state) {
  uint64_t x = *state;
  x ^= x << 13;
  x ^= x >> 7;
  x ^= x << 17;
  *state = x;
  return x * 0x2545F4914F6CDD1DULL;
}

MOONBIT_FFI_EXPORT
int64_t cyrene_now_epoch_sec(void) {
  return (int64_t)time(NULL);
}

MOONBIT_FFI_EXPORT
int32_t cyrene_current_pid(void) {
#ifdef _WIN32
  return (int32_t)GetCurrentProcessId();
#else
  return (int32_t)getpid();
#endif
}

#ifdef _WIN32
static wchar_t *cyrene_utf8_to_wide(const char *src) {
  if (src == NULL) {
    return NULL;
  }
  int needed = MultiByteToWideChar(CP_UTF8, 0, src, -1, NULL, 0);
  if (needed <= 0) {
    return NULL;
  }
  wchar_t *out = (wchar_t *)malloc((size_t)needed * sizeof(wchar_t));
  if (out == NULL) {
    return NULL;
  }
  if (MultiByteToWideChar(CP_UTF8, 0, src, -1, out, needed) <= 0) {
    free(out);
    return NULL;
  }
  return out;
}

static moonbit_bytes_t cyrene_wide_to_mbt_bytes(const wchar_t *wstr, int wlen) {
  if (wstr == NULL || wlen <= 0) {
    return moonbit_make_bytes(0, 0);
  }
  int u8len = WideCharToMultiByte(CP_UTF8, 0, wstr, wlen, NULL, 0, NULL, NULL);
  if (u8len <= 0) {
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)u8len, 0);
  WideCharToMultiByte(CP_UTF8, 0, wstr, wlen, (char *)out, u8len, NULL, NULL);
  return out;
}

static int cyrene_buf_ensure(char **buf, size_t *cap, size_t needed) {
  if (needed <= *cap) {
    return 1;
  }
  size_t next_cap = (*cap == 0) ? 256 : *cap;
  while (next_cap < needed) {
    next_cap *= 2;
  }
  char *grown = (char *)realloc(*buf, next_cap);
  if (grown == NULL) {
    return 0;
  }
  *buf = grown;
  *cap = next_cap;
  return 1;
}

static int cyrene_buf_push_char(char **buf, size_t *len, size_t *cap, char ch) {
  if (!cyrene_buf_ensure(buf, cap, *len + 2)) {
    return 0;
  }
  (*buf)[*len] = ch;
  *len += 1;
  (*buf)[*len] = '\0';
  return 1;
}

static int cyrene_buf_push_str(char **buf, size_t *len, size_t *cap, const char *s, size_t slen) {
  if (!cyrene_buf_ensure(buf, cap, *len + slen + 1)) {
    return 0;
  }
  if (slen > 0) {
    memcpy(*buf + *len, s, slen);
    *len += slen;
  }
  (*buf)[*len] = '\0';
  return 1;
}

static int cyrene_append_win_quoted(char **buf, size_t *len, size_t *cap, const char *arg, size_t arg_len) {
  int needs_quote = (arg_len == 0);
  for (size_t i = 0; i < arg_len; i++) {
    if (arg[i] == ' ' || arg[i] == '\t' || arg[i] == '"') {
      needs_quote = 1;
      break;
    }
  }
  if (!needs_quote) {
    return cyrene_buf_push_str(buf, len, cap, arg, arg_len);
  }
  if (!cyrene_buf_push_char(buf, len, cap, '"')) {
    return 0;
  }
  size_t bs_count = 0;
  for (size_t i = 0; i < arg_len; i++) {
    char c = arg[i];
    if (c == '\\') {
      bs_count++;
    } else if (c == '"') {
      for (size_t k = 0; k < bs_count * 2 + 1; k++) {
        if (!cyrene_buf_push_char(buf, len, cap, '\\')) {
          return 0;
        }
      }
      if (!cyrene_buf_push_char(buf, len, cap, '"')) {
        return 0;
      }
      bs_count = 0;
    } else {
      for (size_t k = 0; k < bs_count; k++) {
        if (!cyrene_buf_push_char(buf, len, cap, '\\')) {
          return 0;
        }
      }
      bs_count = 0;
      if (!cyrene_buf_push_char(buf, len, cap, c)) {
        return 0;
      }
    }
  }
  for (size_t k = 0; k < bs_count * 2; k++) {
    if (!cyrene_buf_push_char(buf, len, cap, '\\')) {
      return 0;
    }
  }
  return cyrene_buf_push_char(buf, len, cap, '"');
}
#endif

MOONBIT_FFI_EXPORT
moonbit_bytes_t cyrene_current_exe_path(void) {
#ifdef _WIN32
  const DWORD max_chars = 32768;
  wchar_t *wbuf = (wchar_t *)malloc((size_t)max_chars * sizeof(wchar_t));
  if (wbuf == NULL) {
    return moonbit_make_bytes(0, 0);
  }
  DWORD len = GetModuleFileNameW(NULL, wbuf, max_chars);
  if (len == 0 || len >= max_chars) {
    free(wbuf);
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t res = cyrene_wide_to_mbt_bytes(wbuf, (int)len);
  free(wbuf);
  return res;
#elif defined(__APPLE__)
  uint32_t size = 0;
  _NSGetExecutablePath(NULL, &size);
  if (size == 0) {
    return moonbit_make_bytes(0, 0);
  }
  char *buf = (char *)malloc((size_t)size + 1);
  if (buf == NULL) {
    return moonbit_make_bytes(0, 0);
  }
  if (_NSGetExecutablePath(buf, &size) != 0) {
    free(buf);
    return moonbit_make_bytes(0, 0);
  }
  buf[size] = '\0';
  int32_t slen = (int32_t)strlen(buf);
  moonbit_bytes_t res = moonbit_make_bytes(slen, 0);
  memcpy(res, buf, (size_t)slen);
  free(buf);
  return res;
#else
  char buf[4096];
  ssize_t n = readlink("/proc/self/exe", buf, sizeof(buf) - 1);
  if (n <= 0) {
    return moonbit_make_bytes(0, 0);
  }
  buf[n] = '\0';
  moonbit_bytes_t res = moonbit_make_bytes((int32_t)n, 0);
  memcpy(res, buf, (size_t)n);
  return res;
#endif
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t cyrene_random_bytes(int32_t len) {
  if (len <= 0) {
    return moonbit_make_bytes(0, 0);
  }
  if (len > 1024) {
    len = 1024;
  }
  moonbit_bytes_t out = moonbit_make_bytes(len, 0);
  int filled = 0;

#ifdef _WIN32
  HMODULE hAdv = LoadLibraryA("advapi32.dll");
  if (hAdv != NULL) {
    CyreneRtlGenRandomFn fn = (CyreneRtlGenRandomFn)GetProcAddress(hAdv, "SystemFunction036");
    if (fn != NULL && fn((PVOID)out, (ULONG)len)) {
      filled = 1;
    }
    FreeLibrary(hAdv);
  }
  if (!filled) {
    LARGE_INTEGER qpc;
    FILETIME ft;
    QueryPerformanceCounter(&qpc);
    GetSystemTimeAsFileTime(&ft);
    cyrene_rng_counter += 0x9E3779B97F4A7C15ULL;
    uint64_t st = ((uint64_t)qpc.QuadPart) ^
                  (((uint64_t)ft.dwHighDateTime << 32) | (uint64_t)ft.dwLowDateTime) ^
                  ((uint64_t)GetCurrentProcessId() << 16) ^
                  ((uint64_t)GetCurrentThreadId()) ^
                  cyrene_rng_counter;
    if (st == 0) {
      st = 0xD1B54A32D192ED03ULL;
    }
    for (int32_t i = 0; i < len; i++) {
      out[i] = (uint8_t)(cyrene_xorshift64(&st) & 0xFFU);
    }
  }
#else
  int fd = open("/dev/urandom", O_RDONLY);
  if (fd >= 0) {
    int32_t total = 0;
    while (total < len) {
      ssize_t r = read(fd, (uint8_t *)out + total, (size_t)(len - total));
      if (r <= 0) {
        break;
      }
      total += (int32_t)r;
    }
    close(fd);
    if (total == len) {
      filled = 1;
    }
  }
  if (!filled) {
    cyrene_rng_counter += 0x9E3779B97F4A7C15ULL;
    uint64_t st = ((uint64_t)time(NULL) << 24) ^
                  ((uint64_t)getpid() << 8) ^
                  ((uint64_t)(uintptr_t)&st) ^
                  cyrene_rng_counter;
    if (st == 0) {
      st = 0xD1B54A32D192ED03ULL;
    }
    for (int32_t i = 0; i < len; i++) {
      out[i] = (uint8_t)(cyrene_xorshift64(&st) & 0xFFU);
    }
  }
#endif

  return out;
}

MOONBIT_FFI_EXPORT
int32_t cyrene_spawn_detached(
    moonbit_bytes_t exe_utf8,
    moonbit_bytes_t args_utf8,
    int32_t args_len,
    moonbit_bytes_t log_path_utf8) {
  if (exe_utf8 == NULL || exe_utf8[0] == '\0') {
    return -1;
  }
  const char *exe = (const char *)exe_utf8;
  const char *args_raw = (args_utf8 != NULL) ? (const char *)args_utf8 : "";
  if (args_len < 0) {
    args_len = 0;
  }
  const char *log_path = (log_path_utf8 != NULL) ? (const char *)log_path_utf8 : "";

#ifdef _WIN32
  char *cmd_utf8 = NULL;
  size_t cmd_len = 0;
  size_t cmd_cap = 0;

  if (!cyrene_append_win_quoted(&cmd_utf8, &cmd_len, &cmd_cap, exe, strlen(exe))) {
    free(cmd_utf8);
    return -1;
  }

  int has_nul = 0;
  for (int32_t i = 0; i < args_len; i++) {
    if (args_raw[i] == '\0') {
      has_nul = 1;
      break;
    }
  }

  if (args_len > 0) {
    if (has_nul) {
      int32_t start = 0;
      for (int32_t i = 0; i <= args_len; i++) {
        if (i == args_len || args_raw[i] == '\0') {
          if (i > start) {
            if (!cyrene_buf_push_char(&cmd_utf8, &cmd_len, &cmd_cap, ' ') ||
                !cyrene_append_win_quoted(
                    &cmd_utf8, &cmd_len, &cmd_cap, args_raw + start, (size_t)(i - start))) {
              free(cmd_utf8);
              return -1;
            }
          }
          start = i + 1;
        }
      }
    } else {
      if (!cyrene_buf_push_char(&cmd_utf8, &cmd_len, &cmd_cap, ' ') ||
          !cyrene_buf_push_str(&cmd_utf8, &cmd_len, &cmd_cap, args_raw, (size_t)args_len)) {
        free(cmd_utf8);
        return -1;
      }
    }
  }

  wchar_t *wexe = cyrene_utf8_to_wide(exe);
  wchar_t *wcmd = cyrene_utf8_to_wide(cmd_utf8);
  free(cmd_utf8);
  if (wexe == NULL || wcmd == NULL) {
    free(wexe);
    free(wcmd);
    return -1;
  }

  /* Use bInheritHandles = FALSE so the detached daemon NEVER inherits the
   * caller's stdout/stderr MCP pipes (mem daemon writes logs via RollingFileSink). */
  STARTUPINFOW si;
  PROCESS_INFORMATION pi;
  memset(&si, 0, sizeof(si));
  memset(&pi, 0, sizeof(pi));
  si.cb = sizeof(STARTUPINFOW);

  DWORD flags = CREATE_NO_WINDOW | DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP;
  BOOL ok = CreateProcessW(
      wexe,
      wcmd,
      NULL,
      NULL,
      FALSE,
      flags,
      NULL,
      NULL,
      &si,
      &pi);

  (void)log_path;
  free(wexe);
  free(wcmd);

  if (!ok) {
    return -1;
  }
  int32_t child_pid = (int32_t)pi.dwProcessId;
  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  return child_pid;
#else
  char *argv_buf[128];
  char *owned_copies[128];
  int argc = 0;
  int owned_count = 0;

  size_t exe_len = strlen(exe);
  char *exe_copy = (char *)malloc(exe_len + 1);
  if (exe_copy == NULL) {
    return -1;
  }
  memcpy(exe_copy, exe, exe_len + 1);
  argv_buf[argc++] = exe_copy;
  owned_copies[owned_count++] = exe_copy;

  int has_nul = 0;
  for (int32_t i = 0; i < args_len; i++) {
    if (args_raw[i] == '\0') {
      has_nul = 1;
      break;
    }
  }

  if (args_len > 0) {
    if (has_nul) {
      int32_t start = 0;
      for (int32_t i = 0; i <= args_len && argc < 126; i++) {
        if (i == args_len || args_raw[i] == '\0') {
          if (i > start) {
            size_t part_len = (size_t)(i - start);
            char *part = (char *)malloc(part_len + 1);
            if (part != NULL) {
              memcpy(part, args_raw + start, part_len);
              part[part_len] = '\0';
              argv_buf[argc++] = part;
              owned_copies[owned_count++] = part;
            }
          }
          start = i + 1;
        }
      }
    } else {
      int32_t i = 0;
      while (i < args_len && argc < 126) {
        while (i < args_len && (args_raw[i] == ' ' || args_raw[i] == '\t')) {
          i++;
        }
        if (i >= args_len) {
          break;
        }
        char *part = (char *)malloc((size_t)args_len + 1);
        if (part == NULL) {
          break;
        }
        size_t plen = 0;
        int in_quote = 0;
        while (i < args_len) {
          char c = args_raw[i++];
          if (c == '"') {
            in_quote = !in_quote;
          } else if (!in_quote && (c == ' ' || c == '\t')) {
            break;
          } else {
            part[plen++] = c;
          }
        }
        part[plen] = '\0';
        argv_buf[argc++] = part;
        owned_copies[owned_count++] = part;
      }
    }
  }
  argv_buf[argc] = NULL;

  pid_t pid = fork();
  if (pid < 0) {
    for (int k = 0; k < owned_count; k++) {
      free(owned_copies[k]);
    }
    return -1;
  }
  if (pid == 0) {
    (void)setsid();
    int fd_in = open("/dev/null", O_RDONLY);
    if (fd_in >= 0) {
      (void)dup2(fd_in, STDIN_FILENO);
      if (fd_in > 2) {
        close(fd_in);
      }
    }
    int fd_out = -1;
    if (log_path[0] != '\0') {
      fd_out = open(log_path, O_WRONLY | O_CREAT | O_APPEND, 0600);
    }
    if (fd_out < 0) {
      fd_out = open("/dev/null", O_WRONLY);
    }
    if (fd_out >= 0) {
      (void)dup2(fd_out, STDOUT_FILENO);
      (void)dup2(fd_out, STDERR_FILENO);
      if (fd_out > 2) {
        close(fd_out);
      }
    }
    execv(exe, argv_buf);
    _exit(127);
  }
  for (int k = 0; k < owned_count; k++) {
    free(owned_copies[k]);
  }
  return (int32_t)pid;
#endif
}

MOONBIT_FFI_EXPORT
void cyrene_append_rolling_log(
    moonbit_bytes_t log_path_utf8,
    moonbit_bytes_t line_utf8,
    int32_t line_len,
    int64_t max_bytes) {
  if (log_path_utf8 == NULL || log_path_utf8[0] == '\0') {
    return;
  }
  const char *log_path = (const char *)log_path_utf8;
  if (line_len < 0) {
    line_len = 0;
  }

#ifdef _WIN32
  wchar_t *wlog = cyrene_utf8_to_wide(log_path);
  if (wlog == NULL) {
    return;
  }
  if (max_bytes > 0) {
    WIN32_FILE_ATTRIBUTE_DATA fad;
    if (GetFileAttributesExW(wlog, GetFileExInfoStandard, &fad)) {
      int64_t cur_size = ((int64_t)fad.nFileSizeHigh << 32) | (int64_t)fad.nFileSizeLow;
      if (cur_size + (int64_t)line_len + 1 > max_bytes) {
        size_t wlen = wcslen(wlog);
        wchar_t *wbak = (wchar_t *)malloc((wlen + 3) * sizeof(wchar_t));
        if (wbak != NULL) {
          memcpy(wbak, wlog, wlen * sizeof(wchar_t));
          wbak[wlen] = L'.';
          wbak[wlen + 1] = L'1';
          wbak[wlen + 2] = L'\0';
          MoveFileExW(wlog, wbak, MOVEFILE_REPLACE_EXISTING);
          free(wbak);
        }
      }
    }
  }
  FILE *fp = _wfopen(wlog, L"ab");
  free(wlog);
  if (fp == NULL) {
    return;
  }
  if (line_utf8 != NULL && line_len > 0) {
    (void)fwrite((const void *)line_utf8, 1, (size_t)line_len, fp);
  }
  fputc('\n', fp);
  fflush(fp);
  fclose(fp);
#else
  if (max_bytes > 0) {
    struct stat st;
    if (stat(log_path, &st) == 0) {
      int64_t cur_size = (int64_t)st.st_size;
      if (cur_size + (int64_t)line_len + 1 > max_bytes) {
        size_t plen = strlen(log_path);
        char *bak = (char *)malloc(plen + 3);
        if (bak != NULL) {
          memcpy(bak, log_path, plen);
          bak[plen] = '.';
          bak[plen + 1] = '1';
          bak[plen + 2] = '\0';
          (void)rename(log_path, bak);
          free(bak);
        }
      }
    }
  }
  FILE *fp = fopen(log_path, "ab");
  if (fp == NULL) {
    return;
  }
  if (line_utf8 != NULL && line_len > 0) {
    (void)fwrite((const void *)line_utf8, 1, (size_t)line_len, fp);
  }
  fputc('\n', fp);
  fflush(fp);
  fclose(fp);
#endif
}
